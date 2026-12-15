//! The logins of the pages (see `docs/specifications/password_managers.md`):
//! a script finds the one a page shows, and fills it with what the user chose.
//!
//! It runs in a script world of its own, in the page's main frame. The page
//! sees neither the script nor what it says, and can ask it nothing: no
//! message of it wants a login, it only receives one.

use std::cell::RefCell;
use std::rc::Rc;

use gtk4::glib;
use webkit6::prelude::*;

use super::asks;
use crate::vault::contract::{is_target, Secret};

/// The logins' script world, apart from the Browser's other one
/// ([`asks::WORLD`]).
const WORLD: &str = "veshell-logins";

/// What the script says the login's site on, each time the page starts or
/// stops showing one.
const MESSAGE: &str = "login";

/// The fields are searched again as the page changes, at most this often (in
/// milliseconds, in the script). What shows or hides them without adding any
/// is followed only once the page has some.
///
/// A login is a visible password field which is not one to choose a new
/// password in, with the text field before it; or, for the sites asking for
/// the user name first, the field the page says it is.
const SCRIPT: &str = r#"{
  const DELAY = 300;
  const SHADOW_ROOTS = new Set();

  const tokens = (input) =>
    (input.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
  const isUsable = (input) =>
    !input.disabled && !input.readOnly && input.getClientRects().length > 0 &&
    getComputedStyle(input).visibility === 'visible';
  const isText = (input) => ['text', 'email', 'tel'].includes(input.type);

  const loginIn = (root) => {
    const inputs = [...root.querySelectorAll('input')].filter(
      (input) => (input.type === 'password' || isText(input)) && isUsable(input));
    const siblings = (input) => inputs.filter((other) => other.form === input.form);
    const passwords = inputs.filter((input) => {
      if (input.type !== 'password' || /new-password|one-time-code/.test(tokens(input).join(' '))) {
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
      const userName = inputs.find(
        (input) => isText(input) && tokens(input).includes('username'));
      return userName && { userName };
    }
    const near = siblings(password);
    const before = near.slice(0, near.indexOf(password)).filter(
      (input) => isText(input) && !tokens(input).includes('one-time-code'));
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
          document.querySelector('input[type=password], input[autocomplete~=username i]')) {
        followsAttributes = true;
        observe();
      }
      const origin = login() ? self.origin : '';
      if (origin !== said) {
        said = origin;
        webkit.messageHandlers.login.postMessage(origin);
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
}"#;

/// The site of the login a page shows; empty while it shows none.
pub type LoginOrigin = Rc<RefCell<String>>;

/// Adds the script to the pages of [manager].
pub fn add_script(manager: &webkit6::UserContentManager) {
    manager.register_script_message_handler(MESSAGE, Some(WORLD));
    manager.add_script(&webkit6::UserScript::for_world(
        SCRIPT,
        webkit6::UserContentInjectedFrames::TopFrame,
        webkit6::UserScriptInjectionTime::Start,
        WORLD,
        &[],
        &[],
    ));
}

/// Keeps [login] to the site of the login [view] shows, and [report]s its
/// changes.
pub fn connect(
    manager: &webkit6::UserContentManager,
    view: &webkit6::WebView,
    login: &LoginOrigin,
    report: &(impl Fn() + Clone + 'static),
) {
    manager.connect_script_message_received(Some(MESSAGE), {
        let view = view.downgrade();
        let login = login.clone();
        let report = report.clone();
        move |_, value| {
            let Some(view) = view.upgrade() else {
                return;
            };
            // The site is WebKit's: what the script says only counts for it.
            let origin = value.to_str().to_string();
            let known = if is_target(&origin) && origin == asks::origin(&view) {
                origin
            } else {
                String::new()
            };
            if login.replace(known.clone()) != known {
                report();
            }
        }
    });
    view.connect_load_changed({
        let login = login.clone();
        let report = report.clone();
        move |_, event| {
            if event == webkit6::LoadEvent::Committed && !login.take().is_empty() {
                report();
            }
        }
    });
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
