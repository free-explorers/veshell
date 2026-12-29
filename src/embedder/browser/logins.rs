//! The logins of the pages (see `docs/specifications/password_managers.md`):
//! a script finds the one a page shows, and fills it with what the user chose;
//! or the field a page asks a login's one-time code in.
//!
//! It runs in a script world of its own, in the page's main frame. The page
//! sees neither the script nor what it says, and can ask it nothing: no
//! message of it wants a login, it only receives one.

use std::cell::RefCell;
use std::rc::Rc;

use gtk4::glib;
use serde::Deserialize;
use webkit6::prelude::*;

use super::asks;
use super::ipc::{LoginField, LoginKey};
use crate::vault::contract::{is_target, Secret};

/// The logins' script world, apart from the Browser's other one
/// ([`asks::WORLD`]).
const WORLD: &str = "veshell-logins";

/// What the script says of the login a page shows, each time it starts or
/// stops showing one: its site, and whether it asks a one-time code
/// ([`PageLogin`]).
const MESSAGE: &str = "login";

/// The fields are searched again as the page changes, at most this often (in
/// milliseconds, in the script). What shows or hides them without adding any
/// is followed only once the page has some.
///
/// A login is a visible password field which is not one to choose a new
/// password in, with the text field before it; or, for the sites asking for
/// the user name first, the field the page says it is; or, without either, a
/// field for a one-time code: the page says it is (`one-time-code`), or names
/// it so.
const SCRIPT: &str = r#"{
  const DELAY = 300;
  const SHADOW_ROOTS = new Set();

  // The page is told its name as it is shown: what is said before waits.
  let unsaid = [];
  const say = (message, text) => {
    if (globalThis.pageName) {
      webkit.messageHandlers[message].postMessage(
        JSON.stringify({ page: globalThis.pageName, text }));
    } else {
      unsaid.push([message, text]);
    }
  };
  globalThis.pageNamed = () => {
    const waiting = unsaid;
    unsaid = [];
    waiting.forEach(([message, text]) => say(message, text));
  };

  const tokens = (input) =>
    (input.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
  const isUsable = (input) =>
    !input.disabled && !input.readOnly && input.getClientRects().length > 0 &&
    getComputedStyle(input).visibility === 'visible';
  const isText = (input) => ['text', 'email', 'tel'].includes(input.type);
  const isCode = (input) =>
    ['text', 'tel', 'number', 'password'].includes(input.type) &&
    (tokens(input).includes('one-time-code') ||
      /otp|2fa|mfa|one.?time/i.test(`${input.name} ${input.id}`));

  const loginIn = (root) => {
    const inputs = [...root.querySelectorAll('input')].filter(
      (input) => (input.type === 'password' || input.type === 'number' || isText(input)) &&
        isUsable(input));
    const siblings = (input) => inputs.filter((other) => other.form === input.form);
    const passwords = inputs.filter((input) => {
      if (input.type !== 'password' || tokens(input).includes('new-password') || isCode(input)) {
        return false;
      }
      if (tokens(input).includes('current-password')) {
        return true;
      }
      // Several, or one next to a new one: an account to create or to change.
      return siblings(input).filter((other) => other.type === 'password').length === 1;
    });
    const focused = root.activeElement;
    const password =
      passwords.find((input) => input === focused || (input.form && input.form === focused?.form)) ||
      passwords.find((input) => tokens(input).includes('current-password')) ||
      passwords[0];
    if (!password) {
      const code = inputs.find(isCode);
      if (code) {
        return { code };
      }
      const userName = inputs.find(
        (input) => isText(input) && tokens(input).includes('username'));
      return userName && { userName };
    }
    const near = siblings(password);
    const before = near.slice(0, near.indexOf(password)).filter(
      (input) => isText(input) && !isCode(input));
    const userName = before.find((input) => tokens(input).includes('username')) || before.at(-1);
    return { userName, password };
  };

  const login = () => {
    for (const root of [document, ...SHADOW_ROOTS]) {
      if (root !== document && !root.host.isConnected) {
        SHADOW_ROOTS.delete(root);
        continue;
      }
      const found = loginIn(root);
      if (found) {
        return found;
      }
    }
  };

  let said = '';
  let timer;
  let followsAttributes = false;
  const observer = new MutationObserver(() => search());
  const observe = () => {
    const options = { childList: true, subtree: true };
    if (followsAttributes) {
      options.attributeFilter =
        ['class', 'style', 'hidden', 'disabled', 'readonly', 'type', 'autocomplete'];
    }
    for (const root of [document, ...SHADOW_ROOTS]) {
      observer.observe(root, options);
    }
  };
  const search = () => {
    timer ??= setTimeout(() => {
      timer = undefined;
      if (!followsAttributes &&
          document.querySelector(
            'input[type=password], input[autocomplete~=username i], ' +
            'input[autocomplete~=one-time-code i]')) {
        followsAttributes = true;
        observe();
      }
      const found = login();
      const text = found ? JSON.stringify({ origin: self.origin, code: !!found.code }) : '';
      if (text !== said) {
        said = text;
        say('login', text);
      }
    }, DELAY);
  };

  observe();
  addEventListener('DOMContentLoaded', search);
  addEventListener('load', search);
  // A page the history brings back as it was says it again.
  addEventListener('pageshow', (event) => {
    if (event.persisted) {
      said = '';
      search();
    }
  });
  // A field of a web component is found once it has the focus.
  addEventListener('focusin', (event) => {
    const root = event.composedPath()[0]?.getRootNode?.();
    if (root instanceof ShadowRoot && !SHADOW_ROOTS.has(root)) {
      SHADOW_ROOTS.add(root);
      followsAttributes = true;
      observe();
    }
    search();
  }, true);

  // The login field the user is in, for the shell's list below it: shown on
  // their click, or Down, never on the page's own focus; hidden as the field
  // loses the focus, as the user types, and while the page shows suggestions
  // of its own.
  let field = null;
  let fieldSaid = '';
  let frame;
  let listShown = false;
  let selected = false;
  const fieldObserver = new MutationObserver(() => followField());
  const hasOwnList = (input) =>
    input.getAttribute('role') === 'combobox' || input.hasAttribute('list') ||
    input.hasAttribute('aria-autocomplete') ||
    !['', 'false'].includes(input.getAttribute('aria-haspopup') ?? '');
  const focusedElement = () => {
    let element = document.activeElement;
    while (element?.shadowRoot?.activeElement) {
      element = element.shadowRoot.activeElement;
    }
    return element;
  };
  const isLoginField = (input) => {
    const found = login();
    return input instanceof HTMLInputElement && !hasOwnList(input) &&
      (input === found?.userName || input === found?.password || input === found?.code);
  };
  const sayField = () => {
    frame = undefined;
    let text = '';
    if (field?.isConnected && field === focusedElement() &&
        field.getAttribute('aria-expanded') !== 'true' && isUsable(field)) {
      // In what the view shows of the page: a pinch zooms into part of it.
      const view = visualViewport;
      const rect = field.getBoundingClientRect();
      const x = rect.left - view.offsetLeft;
      const y = rect.top - view.offsetTop;
      if (y + rect.height > 0 && y < view.height && x + rect.width > 0 && x < view.width) {
        text = JSON.stringify({
          x, y, width: rect.width, height: rect.height,
          viewWidth: view.width, viewHeight: view.height,
        });
      }
    }
    if (text !== fieldSaid) {
      fieldSaid = text;
      say('loginField', text);
    }
  };
  const followField = () => {
    frame ??= requestAnimationFrame(sayField);
  };
  const showField = (input) => {
    if (field !== input) {
      fieldObserver.disconnect();
      field = input;
      fieldObserver.observe(input, { attributes: true, attributeFilter: ['aria-expanded'] });
    }
    followField();
  };
  const hideField = () => {
    fieldObserver.disconnect();
    field = null;
    followField();
  };
  addEventListener('pointerdown', (event) => {
    const target = event.composedPath()[0];
    if (event.isTrusted && event.button === 0 && isLoginField(target)) {
      // Once the field has the focus.
      setTimeout(() => showField(target));
    } else if (field && target !== field) {
      hideField();
    }
  }, true);
  addEventListener('keydown', (event) => {
    const target = event.composedPath()[0];
    if (!event.isTrusted || event.isComposing) {
      return;
    }
    const key = field && target === field && listShown && {
      ArrowDown: 'down', ArrowUp: 'up', Escape: 'escape',
      Enter: selected ? 'enter' : undefined,
    }[event.key];
    if (key) {
      event.preventDefault();
      event.stopImmediatePropagation();
      selected = key === 'down' || key === 'up' || (key === 'enter' && selected);
      say('loginKey', key);
      if (key === 'escape' || key === 'enter') {
        hideField();
      }
    } else if (event.key === 'ArrowDown' && !field && isLoginField(target)) {
      event.preventDefault();
      showField(target);
    }
  }, true);
  addEventListener('input', (event) => {
    if (event.isTrusted && field && event.composedPath()[0] === field) {
      hideField();
    }
  }, true);
  addEventListener('focusout', (event) => {
    if (field && event.composedPath()[0] === field) {
      hideField();
    }
  }, true);
  addEventListener('scroll', () => field && followField(), { capture: true, passive: true });
  addEventListener('resize', () => field && followField());
  visualViewport.addEventListener('resize', () => field && followField());
  visualViewport.addEventListener('scroll', () => field && followField());
  addEventListener('pagehide', hideField);
  // The list closing (chosen, dismissed, or replaced by the tab's) forgets
  // the field: the next click shows it again.
  globalThis.setLoginList = (shown) => {
    if (listShown && !shown && field) {
      hideField();
    }
    listShown = shown;
    selected = false;
  };

  const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  const fill = (input, value) => {
    input.focus();
    setValue.call(input, value);
    input.dispatchEvent(new InputEvent(
      'input', { bubbles: true, composed: true, inputType: 'insertReplacementText' }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  };
  globalThis.fillLogin = (origin, userName, password) => {
    if (self.origin !== origin) {
      return false;
    }
    let filled = false;
    const first = login();
    if (first?.userName && userName) {
      fill(first.userName, userName);
      filled = true;
    }
    // The page may have drawn its fields again.
    const second = login();
    if (second?.password && password) {
      fill(second.password, password);
      filled = true;
    }
    return filled;
  };
  globalThis.fillCode = (origin, code) => {
    const field = self.origin === origin && login()?.code;
    if (field) {
      fill(field, code);
    }
    return !!field;
  };
}"#;

/// What the script says of the login field the user is in, each time it
/// shows, moves, or goes: its place in the page's view, empty once gone.
const FIELD_MESSAGE: &str = "loginField";

/// What the script says of the keys the user pressed in the login field while
/// the shell's list is shown below it.
const KEY_MESSAGE: &str = "loginKey";

/// The login a page shows: its site, empty while it shows none, and whether
/// it asks a one-time code rather than a user name and a password.
#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize)]
pub struct PageLogin {
    pub origin: String,
    #[serde(rename = "code")]
    pub is_code: bool,
}

/// What the script says, and the page it runs in: the pages a page opens share
/// its scripts, and what they say comes to each of them.
#[derive(Deserialize)]
struct Said {
    page: String,
    text: String,
}

/// What the script said in [value], if it is the one of [page].
fn said_by(page: &str, value: &str) -> Option<String> {
    serde_json::from_str::<Said>(value)
        .ok()
        .filter(|said| said.page == page)
        .map(|said| said.text)
}

/// The login a page shows, as the script last said it.
pub type LoginState = Rc<RefCell<PageLogin>>;

/// Adds the script to the pages of [manager].
pub fn add_script(manager: &webkit6::UserContentManager) {
    for message in [MESSAGE, FIELD_MESSAGE, KEY_MESSAGE] {
        manager.register_script_message_handler(message, Some(WORLD));
    }
    manager.add_script(&webkit6::UserScript::for_world(
        SCRIPT,
        webkit6::UserContentInjectedFrames::TopFrame,
        webkit6::UserScriptInjectionTime::Start,
        WORLD,
        &[],
        &[],
    ));
}

/// Keeps [login] to the site of the login [view], named [page], shows, and [report]s its
/// changes; tells [field] where the login field the user is in is, and
/// [key] what they pressed in it for the shell's list.
pub fn connect(
    manager: &webkit6::UserContentManager,
    page: &str,
    view: &webkit6::WebView,
    login: &LoginState,
    report: &(impl Fn() + Clone + 'static),
    field: impl Fn(Option<LoginField>) + Clone + 'static,
    key: impl Fn(LoginKey) + 'static,
) {
    manager.connect_script_message_received(Some(FIELD_MESSAGE), {
        let view = view.downgrade();
        let login = login.clone();
        let field = field.clone();
        let page = page.to_owned();
        move |_, value| {
            let (Some(view), Some(said)) = (view.upgrade(), said_by(&page, &value.to_str())) else {
                return;
            };
            // Only for a login the page is known to show, of WebKit's site.
            let place = Some(said)
                .filter(|_| !login.borrow().origin.is_empty())
                .and_then(|text| serde_json::from_str::<PageField>(&text).ok())
                .and_then(|place| place.in_view(view.width(), view.height()));
            field(place);
        }
    });
    manager.connect_script_message_received(Some(KEY_MESSAGE), {
        let login = login.clone();
        let page = page.to_owned();
        move |_, value| {
            let pressed = match said_by(&page, &value.to_str())
                .as_deref()
                .unwrap_or_default()
            {
                "down" => LoginKey::Down,
                "up" => LoginKey::Up,
                "enter" => LoginKey::Enter,
                "escape" => LoginKey::Escape,
                _ => return,
            };
            if !login.borrow().origin.is_empty() {
                key(pressed);
            }
        }
    });
    manager.connect_script_message_received(Some(MESSAGE), {
        let view = view.downgrade();
        let login = login.clone();
        let report = report.clone();
        let page = page.to_owned();
        move |_, value| {
            let (Some(view), Some(said)) = (view.upgrade(), said_by(&page, &value.to_str())) else {
                return;
            };
            // The site is WebKit's: what the script says only counts for it.
            let known = serde_json::from_str::<PageLogin>(&said)
                .ok()
                .filter(|said| is_target(&said.origin) && said.origin == asks::origin(&view))
                .unwrap_or_default();
            if login.replace(known.clone()) != known {
                report();
            }
        }
    });
    view.connect_load_changed({
        let login = login.clone();
        let report = report.clone();
        let name = serde_json::Value::from(page).to_string();
        move |view, event| {
            if event == webkit6::LoadEvent::Committed {
                view.evaluate_javascript(
                    &format!("globalThis.pageName = {name}; globalThis.pageNamed?.();"),
                    Some(WORLD),
                    None,
                    gtk4::gio::Cancellable::NONE,
                    |_| {},
                );
                field(None);
                if !login.take().origin.is_empty() {
                    report();
                }
            }
        }
    });
}

/// Where the script says the login field is: in the page's CSS pixels, in
/// what the view shows of the page, with its size in them.
#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PageField {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    view_width: f64,
    view_height: f64,
}

impl PageField {
    /// The field in the view's own pixels, those of its window, whatever the
    /// page's zoom or pinch: the view's [width] and [height] show the page's
    /// `view_width` and `view_height`. Nothing when the page says nonsense.
    fn in_view(&self, width: i32, height: i32) -> Option<LoginField> {
        let numbers = [
            self.x,
            self.y,
            self.width,
            self.height,
            self.view_width,
            self.view_height,
        ];
        let sound = numbers
            .iter()
            .all(|value| value.is_finite() && value.abs() < 1e6)
            && self.width >= 0.0
            && self.height >= 0.0
            && self.view_width > 0.0
            && self.view_height > 0.0
            && width > 0
            && height > 0;
        if !sound {
            return None;
        }
        let scale_x = f64::from(width) / self.view_width;
        let scale_y = f64::from(height) / self.view_height;
        Some(LoginField {
            x: self.x * scale_x,
            y: self.y * scale_y,
            width: self.width * scale_x,
            height: self.height * scale_y,
        })
    }
}

/// Tells [view]'s script whether the shell's list is [shown] below the login
/// field: only then does it take the keys the list needs.
pub fn set_list(view: &webkit6::WebView, shown: bool) {
    // WebKit takes no boolean argument: the source says it, being ours.
    let source = format!("globalThis.setLoginList?.({shown});");
    view.call_async_javascript_function(
        &source,
        None,
        Some(WORLD),
        None,
        None::<&gtk4::gio::Cancellable>,
        |_| {},
    );
}

/// Fills the login [view] shows, if it is on [origin]: [done] is told whether
/// anything was. The script is told the site too: another page may come
/// before it runs. The values are its arguments, never part of its source.
pub fn fill(
    view: &webkit6::WebView,
    origin: &str,
    user_name: &Secret,
    password: Option<&Secret>,
    done: impl FnOnce(bool) + 'static,
) {
    if !is_target(origin) || asks::origin(view) != origin {
        return done(false);
    }
    let arguments = glib::VariantDict::new(None);
    arguments.insert("origin", origin);
    arguments.insert("userName", user_name.expose());
    arguments.insert("password", password.map(Secret::expose).unwrap_or_default());
    // The page's own fields get the keyboard, Enter included.
    view.grab_focus();
    view.call_async_javascript_function(
        "return globalThis.fillLogin?.(origin, userName, password) ?? false;",
        Some(&arguments.end()),
        Some(WORLD),
        None,
        None::<&gtk4::gio::Cancellable>,
        move |result| done(result.is_ok_and(|filled| filled.to_boolean())),
    );
}

/// Fills the one-time code field [view] shows, if it is on [origin], as
/// [`fill`] does a login.
pub fn fill_code(
    view: &webkit6::WebView,
    origin: &str,
    code: &Secret,
    done: impl FnOnce(bool) + 'static,
) {
    if !is_target(origin) || asks::origin(view) != origin {
        return done(false);
    }
    let arguments = glib::VariantDict::new(None);
    arguments.insert("origin", origin);
    arguments.insert("code", code.expose());
    view.grab_focus();
    view.call_async_javascript_function(
        "return globalThis.fillCode?.(origin, code) ?? false;",
        Some(&arguments.end()),
        Some(WORLD),
        None,
        None::<&gtk4::gio::Cancellable>,
        move |result| done(result.is_ok_and(|filled| filled.to_boolean())),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page(x: f64, y: f64) -> PageField {
        PageField {
            x,
            y,
            width: 300.0,
            height: 32.0,
            view_width: 1000.0,
            view_height: 500.0,
        }
    }

    #[test]
    fn a_page_hears_only_its_own_script() {
        let said = r#"{"page":"a","text":"down"}"#;
        assert_eq!(said_by("a", said).as_deref(), Some("down"));
        assert_eq!(said_by("b", said), None);
        assert_eq!(said_by("a", "down"), None);
    }

    #[test]
    fn a_field_is_placed_in_the_views_pixels() {
        // The page as wide as the view.
        assert_eq!(
            page(40.0, 100.0).in_view(1000, 500),
            Some(LoginField {
                x: 40.0,
                y: 100.0,
                width: 300.0,
                height: 32.0
            })
        );
        // Zoomed or pinched in twice: the view shows half the page's pixels.
        let zoomed = PageField {
            view_width: 500.0,
            view_height: 250.0,
            ..page(40.0, 100.0)
        };
        assert_eq!(
            zoomed.in_view(1000, 500),
            Some(LoginField {
                x: 80.0,
                y: 200.0,
                width: 600.0,
                height: 64.0
            })
        );
    }

    #[test]
    fn nonsense_places_nothing() {
        assert_eq!(page(f64::NAN, 0.0).in_view(1000, 500), None);
        assert_eq!(page(1e9, 0.0).in_view(1000, 500), None);
        assert_eq!(
            PageField {
                width: -1.0,
                ..page(0.0, 0.0)
            }
            .in_view(1000, 500),
            None
        );
        assert_eq!(
            PageField {
                view_width: 0.0,
                ..page(0.0, 0.0)
            }
            .in_view(1000, 500),
            None
        );
        assert_eq!(page(0.0, 0.0).in_view(0, 500), None);
    }
}
