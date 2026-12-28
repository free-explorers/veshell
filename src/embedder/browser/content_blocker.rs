//! The Browser's content blocker (see `docs/specifications/browser.md`):
//! uBlock Origin Lite's network rules, kept up to date by the helper and
//! given to WebKit as content rules.
//!
//! uBlock Origin Lite publishes its filter lists (EasyList, EasyPrivacy,
//! uBlock's own) already parsed, as Chrome's declarativeNetRequest rules, one
//! JSON file per list. The helper downloads them, only when they changed,
//! turns them into one WebKit content rule list ([`convert`]), compiles it
//! once, and adds it to every page that blocks. The last good lists and their compiled
//! form stay in the user's cache, so pages are filtered at once and offline.
//!
//! It also keeps third-party cookies from the other pages while a tile's page
//! is allowed them, with a content rule of its own: WebKit's cookie policy is
//! the whole session's ([`ContentBlocker::guard_cookies`]).

use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::time::Duration;

use gtk4::{gio, glib};
use serde::Deserialize;
use serde_json::{json, Value};
use soup::prelude::*;

/// The lists the pages are filtered with: uBlock Origin Lite's default ones.
pub const LISTS: [&str; 4] = [
    "ublock-filters",
    "easylist",
    "easyprivacy",
    "ublock-badware",
];

/// Where uBlock Origin Lite publishes each list's rules.
const LIST_URL: &str =
    "https://raw.githubusercontent.com/uBlockOrigin/uBOL-home/main/chromium/rulesets/main";

/// The compiled lists' names in WebKit's store, followed by their index.
const FILTER_ID: &str = "veshell-content-blocker";

/// The compiled rule against third-party cookies' name in WebKit's store.
const COOKIE_FILTER_ID: &str = "veshell-third-party-cookies";

/// Neither sends nor keeps the cookies of the other sites a page loads from.
const COOKIE_RULES: &str = r#"[{
  "trigger": {"url-filter": ".*", "load-type": ["third-party"]},
  "action": {"type": "block-cookies"}
}]"#;

fn filter_id(index: usize) -> String {
    format!("{FILTER_ID}-{index}")
}

/// How often the lists are checked while the helper runs.
const UPDATE_INTERVAL: Duration = Duration::from_secs(24 * 60 * 60);

/// A page's content, filtered or not. A dialog shares its opener's.
pub struct PageBlocker {
    pub manager: webkit6::UserContentManager,
    /// Whether the page blocks, while the blocker is on.
    blocks: Cell<bool>,
    /// Whether the page takes third-party cookies, while the setting refuses
    /// them.
    allows_third_party_cookies: Cell<bool>,
}

impl PageBlocker {
    pub fn allows_third_party_cookies(&self) -> bool {
        self.allows_third_party_cookies.get()
    }
}

/// The blocker of the helper's pages.
pub struct ContentBlocker {
    /// The open pages', private or not.
    pages: RefCell<Vec<Weak<PageBlocker>>>,
    store: webkit6::UserContentFilterStore,
    /// The downloaded lists, with their `ETag`s.
    lists: PathBuf,
    /// How many lists are compiled in [store], in a file.
    count: PathBuf,
    filters: RefCell<Vec<webkit6::UserContentFilter>>,
    enabled: Cell<bool>,
    /// The rule against third-party cookies, once compiled.
    cookie_filter: RefCell<Option<webkit6::UserContentFilter>>,
    /// Whether that rule applies ([`Self::guard_cookies`]).
    guards_cookies: Cell<bool>,
    started: Cell<bool>,
    /// The pages' first loads, held while the lists compiled last time load
    /// and the rule against third-party cookies compiles.
    waiting: RefCell<Vec<Box<dyn FnOnce()>>>,
    /// How many of those are under way.
    loading: Cell<u32>,
}

impl ContentBlocker {
    pub fn new() -> Rc<Self> {
        let directory = crate::private_files::cache_directory()
            .unwrap_or_default()
            .join("browser")
            .join("content-blocker");
        let compiled = directory.join("compiled");
        let _ = std::fs::create_dir_all(&compiled);
        let blocker = Rc::new(Self {
            pages: RefCell::new(Vec::new()),
            store: webkit6::UserContentFilterStore::new(compiled.to_str().unwrap_or_default()),
            lists: directory.join("lists"),
            count: compiled.join("count"),
            filters: RefCell::new(Vec::new()),
            enabled: Cell::new(false),
            cookie_filter: RefCell::new(None),
            guards_cookies: Cell::new(false),
            started: Cell::new(false),
            waiting: RefCell::new(Vec::new()),
            loading: Cell::new(0),
        });
        blocker.compile_cookie_filter();
        blocker
    }

    fn compile_cookie_filter(self: &Rc<Self>) {
        self.loading.set(self.loading.get() + 1);
        let blocker = self.clone();
        glib::MainContext::default().spawn_local(async move {
            let rules = glib::Bytes::from_static(COOKIE_RULES.as_bytes());
            match blocker.store.save_future(COOKIE_FILTER_ID, &rules).await {
                Ok(filter) => *blocker.cookie_filter.borrow_mut() = Some(filter),
                // No page gets its exception then ([`Self::can_guard_cookies`]).
                Err(error) => eprintln!("veshell browser: third-party cookies: {error}"),
            }
            blocker.ready();
        });
    }

    /// Whether the pages can be kept from third-party cookies that their
    /// session accepts for another page's sake.
    pub fn can_guard_cookies(&self) -> bool {
        self.cookie_filter.borrow().is_some()
    }

    /// Keeps third-party cookies from the pages that do not allow them, or
    /// leaves them to the session's policy.
    ///
    /// WebKit's network process loads what a page visited before needs ahead
    /// of the page, without its content rules: cookies would come and go with
    /// those loads. It learns what to load from its cache, which is off
    /// meanwhile.
    pub fn guard_cookies(&self, guards: bool) {
        if self.guards_cookies.replace(guards) == guards {
            return;
        }
        if let Some(context) = webkit6::WebContext::default() {
            context.set_cache_model(if guards {
                webkit6::CacheModel::DocumentViewer
            } else {
                webkit6::CacheModel::WebBrowser
            });
        }
        self.apply();
    }

    /// Blocks or not (`browser.blockAds`). The lists are loaded, and checked
    /// for updates, from the first time it blocks: nothing is downloaded
    /// while it is off.
    pub fn set_enabled(self: &Rc<Self>, enabled: bool) {
        self.enabled.set(enabled);
        self.apply();
        if enabled && !self.started.replace(true) {
            self.start();
        }
    }

    /// The blocker of a new page, which [blocks] or not, and takes
    /// third-party cookies or not.
    pub fn page(&self, blocks: bool, allows_third_party_cookies: bool) -> Rc<PageBlocker> {
        let page = Rc::new(PageBlocker {
            manager: webkit6::UserContentManager::new(),
            blocks: Cell::new(blocks),
            allows_third_party_cookies: Cell::new(allows_third_party_cookies),
        });
        self.apply_to(&page);
        self.pages.borrow_mut().push(Rc::downgrade(&page));
        page
    }

    /// [page] blocks or not, from its next load.
    pub fn set_page_blocks(&self, page: &PageBlocker, blocks: bool) {
        page.blocks.set(blocks);
        self.apply_to(page);
    }

    /// [page] takes third-party cookies or not, from its next load.
    pub fn set_page_third_party_cookies(&self, page: &PageBlocker, allowed: bool) {
        page.allows_third_party_cookies.set(allowed);
        self.apply_to(page);
    }

    /// Runs [load], a page's first load, once the lists compiled last time
    /// filter the pages: a page opened as the helper starts is filtered too.
    /// Nothing waits for the lists' first download.
    pub fn when_ready(&self, load: impl FnOnce() + 'static) {
        if self.loading.get() > 0 {
            self.waiting.borrow_mut().push(Box::new(load));
        } else {
            load();
        }
    }

    fn ready(&self) {
        self.loading.set(self.loading.get().saturating_sub(1));
        if self.loading.get() > 0 {
            return;
        }
        let waiting: Vec<_> = self.waiting.borrow_mut().drain(..).collect();
        for load in waiting {
            load();
        }
    }

    fn apply(&self) {
        self.pages.borrow_mut().retain(|page| {
            let Some(page) = page.upgrade() else {
                return false;
            };
            self.apply_to(&page);
            true
        });
    }

    fn apply_to(&self, page: &PageBlocker) {
        page.manager.remove_all_filters();
        if self.enabled.get() && page.blocks.get() {
            for filter in self.filters.borrow().iter() {
                page.manager.add_filter(filter);
            }
        }
        if self.guards_cookies.get() && !page.allows_third_party_cookies.get() {
            if let Some(filter) = self.cookie_filter.borrow().as_ref() {
                page.manager.add_filter(filter);
            }
        }
    }

    /// How many lists were compiled last time.
    fn compiled_count(&self) -> usize {
        std::fs::read_to_string(&self.count)
            .ok()
            .and_then(|count| count.trim().parse().ok())
            .unwrap_or(0)
    }

    /// Loads the lists compiled last time, then checks the lists for updates,
    /// now and every [`UPDATE_INTERVAL`].
    fn start(self: &Rc<Self>) {
        self.loading.set(self.loading.get() + 1);
        let blocker = self.clone();
        glib::MainContext::default().spawn_local(async move {
            let mut filters = Vec::new();
            for index in 0..blocker.compiled_count() {
                match blocker.store.load_future(&filter_id(index)).await {
                    Ok(filter) => filters.push(filter),
                    Err(_) => {
                        filters.clear();
                        break;
                    }
                }
            }
            if !filters.is_empty() {
                *blocker.filters.borrow_mut() = filters;
                blocker.apply();
            }
            blocker.ready();
            blocker.update().await;
        });
        let blocker = Rc::downgrade(self);
        glib::timeout_add_local(UPDATE_INTERVAL, move || {
            let Some(blocker) = blocker.upgrade() else {
                return glib::ControlFlow::Break;
            };
            glib::MainContext::default().spawn_local(async move { blocker.update().await });
            glib::ControlFlow::Continue
        });
    }

    /// Downloads the lists that changed since last time, all at once, and
    /// converts them again if one did (or if nothing is compiled yet). Their
    /// tens of thousands of rules are parsed and converted off the main
    /// loop, which draws the pages and takes their input meanwhile.
    async fn update(self: Rc<Self>) {
        let session = soup::Session::new();
        let downloads =
            futures_util::future::join_all(LISTS.iter().map(|list| self.download(&session, list)))
                .await;
        let lists = self.lists.clone();
        let compiled = !self.filters.borrow().is_empty();
        let converted =
            gio::spawn_blocking(move || store_and_convert(&lists, downloads, compiled)).await;
        let Ok(Some((lists, stats))) = converted else {
            return;
        };
        let mut filters = Vec::new();
        for (index, list) in lists.into_iter().enumerate() {
            match self
                .store
                .save_future(
                    &filter_id(index),
                    &glib::Bytes::from_owned(list.into_bytes()),
                )
                .await
            {
                Ok(filter) => filters.push(filter),
                Err(error) => {
                    // The lists filtering the pages stay as they were.
                    eprintln!("veshell browser: content blocker: {error}");
                    return;
                }
            }
        }
        eprintln!(
            "veshell browser: content blocker: {} rules in {} lists ({} not expressible)",
            stats.rules,
            filters.len(),
            stats.skipped
        );
        for index in filters.len()..self.compiled_count() {
            let _ = self.store.remove_future(&filter_id(index)).await;
        }
        let _ = std::fs::write(&self.count, filters.len().to_string());
        *self.filters.borrow_mut() = filters;
        self.apply();
    }

    /// Fetches [list] unless it is unchanged (its `ETag`): what came, if it
    /// changed.
    async fn download(&self, session: &soup::Session, list: &'static str) -> Download {
        let fetched = async {
            let path = list_path(&self.lists, list);
            let message = soup::Message::new("GET", &format!("{LIST_URL}/{list}.json"))
                .map_err(|error| error.to_string())?;
            if let (Some(headers), Ok(etag), true) = (
                message.request_headers(),
                std::fs::read_to_string(path.with_extension("etag")),
                path.exists(),
            ) {
                headers.append("If-None-Match", etag.trim());
            }
            let body = session
                .send_and_read_future(&message, glib::Priority::LOW)
                .await
                .map_err(|error| error.to_string())?;
            match message.status_code() {
                304 => Ok(None),
                200 => Ok(Some(Fetched {
                    body,
                    etag: message
                        .response_headers()
                        .and_then(|headers| headers.one("ETag"))
                        .map(|etag| etag.to_string()),
                })),
                status => Err(format!("HTTP {status}")),
            }
        }
        .await;
        Download { list, fetched }
    }
}

/// A list's download.
struct Download {
    list: &'static str,
    /// What came, if it changed since last time.
    fetched: Result<Option<Fetched>, String>,
}

struct Fetched {
    body: glib::Bytes,
    etag: Option<String>,
}

fn list_path(lists: &Path, list: &str) -> PathBuf {
    lists.join(format!("{list}.json"))
}

/// Keeps the lists [downloads] brought that parse, in [lists], and converts
/// every list if one changed or none is [compiled] yet. Each list is parsed
/// once: a downloaded one as it is checked, the others from [lists].
fn store_and_convert(
    lists: &Path,
    downloads: Vec<Download>,
    compiled: bool,
) -> Option<(Vec<String>, Stats)> {
    let _ = crate::private_files::create_private_directory(lists);
    let mut changed = false;
    let mut parsed: Vec<(&str, Option<Vec<Rule>>)> = Vec::new();
    for Download { list, fetched } in downloads {
        let stored = fetched.and_then(|fetched| {
            fetched
                .map(|fetched| store(lists, list, &fetched))
                .transpose()
        });
        let rules = stored.unwrap_or_else(|error| {
            eprintln!("veshell browser: content blocker: {list}: {error}");
            None
        });
        changed |= rules.is_some();
        parsed.push((list, rules));
    }
    if !changed && compiled {
        return None;
    }
    let rules: Vec<Rule> = parsed
        .into_iter()
        .filter_map(|(list, rules)| {
            rules.or_else(|| {
                let source = std::fs::read(list_path(lists, list)).ok()?;
                serde_json::from_slice(&source).ok()
            })
        })
        .flatten()
        .collect();
    if rules.is_empty() {
        return None;
    }
    Some(convert(&rules))
}

/// Writes [list]'s [fetched] rules in [lists] if they parse, in place of the
/// last good ones: the rules.
fn store(lists: &Path, list: &str, fetched: &Fetched) -> Result<Vec<Rule>, String> {
    let rules =
        serde_json::from_slice::<Vec<Rule>>(&fetched.body).map_err(|error| error.to_string())?;
    let path = list_path(lists, list);
    // Left by a version that wrote the lists aside under another name.
    let _ = std::fs::remove_file(path.with_extension("json.partial"));
    crate::private_files::write_private(&path, &fetched.body).map_err(|error| error.to_string())?;
    let etag_path = path.with_extension("etag");
    match &fetched.etag {
        Some(etag) => crate::private_files::write_private(&etag_path, etag.as_bytes()),
        None => std::fs::remove_file(&etag_path),
    }
    .ok();
    Ok(rules)
}

/// What [`convert`] made of the lists.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Stats {
    /// The WebKit rules written.
    pub rules: usize,
    /// The rules WebKit cannot express, left out.
    pub skipped: usize,
}

/// A declarativeNetRequest rule, as uBlock Origin Lite writes them.
#[derive(Deserialize)]
struct Rule {
    #[serde(default = "default_priority")]
    priority: i64,
    action: Action,
    #[serde(default)]
    condition: Condition,
}

fn default_priority() -> i64 {
    1
}

#[derive(Deserialize)]
struct Action {
    #[serde(rename = "type")]
    kind: String,
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
struct Condition {
    url_filter: Option<String>,
    is_url_filter_case_sensitive: Option<bool>,
    initiator_domains: Vec<String>,
    excluded_initiator_domains: Vec<String>,
    request_domains: Vec<String>,
    excluded_request_domains: Vec<String>,
    resource_types: Vec<String>,
    excluded_resource_types: Vec<String>,
    domain_type: Option<String>,
    /// Any other condition (a regex, methods, headers…): the rule is left
    /// out rather than applied more widely than it says.
    #[serde(flatten)]
    other: HashMap<String, Value>,
}

/// Every declarativeNetRequest resource type; a rule without types applies
/// to all but `main_frame`.
const RESOURCE_TYPES: [&str; 14] = [
    "main_frame",
    "sub_frame",
    "stylesheet",
    "script",
    "image",
    "font",
    "object",
    "xmlhttprequest",
    "ping",
    "csp_report",
    "media",
    "websocket",
    "webtransport",
    "other",
];

/// WebKit's resource type for a declarativeNetRequest one.
fn webkit_resource_type(kind: &str) -> &'static str {
    match kind {
        "main_frame" | "sub_frame" => "document",
        "stylesheet" => "style-sheet",
        "script" => "script",
        "image" => "image",
        "font" => "font",
        "media" => "media",
        "ping" | "csp_report" => "ping",
        _ => "raw",
    }
}

/// The start of a URL up to a host ending in what follows (`||`).
const HOST_ANCHOR: &str = r"^[^:]+://+([^/:]+\.)?";

/// A separator (`^`): anything but a letter, a digit or `_-.%`.
const SEPARATOR: &str = "[^a-zA-Z0-9_.%-]";

/// The most rules WebKit takes in one list.
const MAX_RULES: usize = 150_000;

/// A blocking rule with at least this many request domains is a bulk one:
/// it goes in lists of its own ([`convert`]).
const BULK_DOMAINS: usize = 100;

/// Turns uBlock Origin Lite's lists' declarativeNetRequest [rules], in the
/// order of the lists, into WebKit content rule lists.
///
/// An allowing rule of a list overrides the blocking rules of the others, as
/// in Chrome, but WebKit's `ignore-previous-rules` only cancels the rules
/// before it in its own list. So the rules go in one list in the order of
/// their priority, blocking before allowing at the same priority; except the
/// bulk ones (tens of thousands of ad and tracker domains, one WebKit rule
/// each), which go in lists of their own under [`MAX_RULES`], each followed
/// by the allowing rules that override them.
fn convert(rules: &[Rule]) -> (Vec<String>, Stats) {
    let mut stats = Stats::default();
    let mut ordered: Vec<(i64, u8, Value)> = Vec::new();
    // By priority.
    let mut bulk: BTreeMap<i64, Vec<Value>> = BTreeMap::new();
    for rule in rules {
        let Some(converted) = convert_rule(rule) else {
            stats.skipped += 1;
            continue;
        };
        let is_allowing = rule.action.kind == "allow";
        if !is_allowing && rule.condition.request_domains.len() >= BULK_DOMAINS {
            bulk.entry(rule.priority).or_default().extend(converted);
        } else {
            let rank = u8::from(is_allowing);
            ordered.extend(
                converted
                    .into_iter()
                    .map(|webkit| (rule.priority, rank, webkit)),
            );
        }
    }
    ordered.sort_by_key(|(priority, rank, _)| (*priority, *rank));
    let mut lists = Vec::new();
    for (priority, rules) in &bulk {
        // The allowing rules that override these: at their priority or above.
        let allowing: Vec<&Value> = ordered
            .iter()
            .filter(|(allowing, rank, _)| *rank == 1 && allowing >= priority)
            .map(|(_, _, rule)| rule)
            .collect();
        let chunk = MAX_RULES.saturating_sub(allowing.len()).max(1);
        for rules in rules.chunks(chunk) {
            let list: Vec<&Value> = rules.iter().chain(allowing.iter().copied()).collect();
            stats.rules += list.len();
            lists.push(serde_json::to_string(&list).unwrap_or_default());
        }
    }
    stats.rules += ordered.len();
    let main: Vec<Value> = ordered.into_iter().map(|(_, _, rule)| rule).collect();
    lists.insert(0, Value::Array(main).to_string());
    (lists, stats)
}

/// [domains] in lowercase ASCII, without those under another of them (the
/// host anchor matches subdomains); `None` if one is not ASCII.
fn request_domains(domains: &[String]) -> Option<Vec<String>> {
    let domains: BTreeSet<String> = domains
        .iter()
        .map(|domain| ascii_domain(domain))
        .collect::<Option<_>>()?;
    Some(
        domains
            .iter()
            .filter(|domain| {
                !domain
                    .match_indices('.')
                    .any(|(dot, _)| domains.contains(&domain[dot + 1..]))
            })
            .cloned()
            .collect(),
    )
}

/// [rule] as WebKit rules (more than one when WebKit needs it split), or
/// `None` if WebKit cannot express it.
fn convert_rule(rule: &Rule) -> Option<Vec<Value>> {
    let condition = &rule.condition;
    let action = match rule.action.kind.as_str() {
        // A redirection to a harmless stand-in: blocked instead.
        "block" | "redirect" => "block",
        "allow" => "ignore-previous-rules",
        "upgradeScheme" => "make-https",
        _ => return None,
    };
    if !condition.other.is_empty()
        || !condition.excluded_request_domains.is_empty()
        || (!condition.initiator_domains.is_empty()
            && !condition.excluded_initiator_domains.is_empty())
    {
        return None;
    }

    let mut url_filters = Vec::new();
    let filter = match &condition.url_filter {
        Some(filter) => Some(url_filter(filter)?),
        None => None,
    };
    if condition.request_domains.is_empty() {
        url_filters.push(filter.unwrap_or_else(|| ".*".to_owned()));
    } else {
        // A domain anchor can only begin the filter.
        if filter
            .as_deref()
            .is_some_and(|filter| filter.starts_with('^'))
        {
            return None;
        }
        for domain in request_domains(&condition.request_domains)? {
            let mut url_filter = format!("{HOST_ANCHOR}{}[:/?#]", escape(&domain));
            if let Some(filter) = &filter {
                url_filter.push_str(".*");
                url_filter.push_str(filter);
            }
            url_filters.push(url_filter);
        }
    }

    let mut types: BTreeSet<&str> = if condition.resource_types.is_empty() {
        RESOURCE_TYPES[1..].iter().copied().collect()
    } else {
        condition
            .resource_types
            .iter()
            .map(String::as_str)
            .collect()
    };
    for excluded in &condition.excluded_resource_types {
        types.remove(excluded.as_str());
    }
    let top_frame = types.remove("main_frame");
    let child_frame = types.remove("sub_frame");
    // The types other than documents, then documents, in the frames they
    // load in when not in both.
    let mut groups: Vec<(BTreeSet<&str>, Option<&str>)> = Vec::new();
    let others: BTreeSet<&str> = types
        .iter()
        .map(|kind| webkit_resource_type(kind))
        .collect();
    match (top_frame, child_frame) {
        (true, true) => {
            let mut all = others;
            all.insert("document");
            groups.push((all, None));
        }
        (top, child) => {
            if !others.is_empty() {
                groups.push((others, None));
            }
            if top {
                groups.push((["document"].into(), Some("top-frame")));
            }
            if child {
                groups.push((["document"].into(), Some("child-frame")));
            }
        }
    }
    if groups.is_empty() {
        return None;
    }

    let if_domain: Vec<String> = condition
        .initiator_domains
        .iter()
        .filter_map(|domain| ascii_domain(domain).map(|domain| format!("*{domain}")))
        .collect();
    let unless_domain: Vec<String> = condition
        .excluded_initiator_domains
        .iter()
        .filter_map(|domain| ascii_domain(domain).map(|domain| format!("*{domain}")))
        .collect();
    if !condition.initiator_domains.is_empty() && if_domain.is_empty() {
        return None;
    }

    let mut rules = Vec::new();
    for url_filter in &url_filters {
        for (types, context) in &groups {
            let mut trigger = json!({
                "url-filter": url_filter,
                "resource-type": types.iter().collect::<Vec<_>>(),
            });
            if condition.is_url_filter_case_sensitive == Some(true) {
                trigger["url-filter-is-case-sensitive"] = json!(true);
            }
            if let Some(context) = context {
                trigger["load-context"] = json!([context]);
            }
            match condition.domain_type.as_deref() {
                Some("firstParty") => trigger["load-type"] = json!(["first-party"]),
                Some("thirdParty") => trigger["load-type"] = json!(["third-party"]),
                _ => {}
            }
            if !if_domain.is_empty() {
                trigger["if-domain"] = json!(if_domain);
            } else if !unless_domain.is_empty() {
                trigger["unless-domain"] = json!(unless_domain);
            }
            rules.push(json!({ "trigger": trigger, "action": { "type": action } }));
        }
    }
    Some(rules)
}

/// A declarativeNetRequest URL filter as a WebKit regular expression: `||`
/// anchors to a host, `|` to the start or the end, `*` is anything and `^`
/// a separator. WebKit's expressions have no alternation, so a separator
/// does not match the end of the URL. `None` past ASCII.
fn url_filter(filter: &str) -> Option<String> {
    if !filter.is_ascii() {
        return None;
    }
    let (start, rest) = if let Some(rest) = filter.strip_prefix("||") {
        (HOST_ANCHOR, rest)
    } else if let Some(rest) = filter.strip_prefix('|') {
        ("^", rest)
    } else {
        ("", filter)
    };
    let (rest, end) = match rest.strip_suffix('|') {
        Some(rest) => (rest, "$"),
        None => (rest, ""),
    };
    let mut regex = String::from(start);
    for character in rest.chars() {
        match character {
            '*' => regex.push_str(".*"),
            '^' => regex.push_str(SEPARATOR),
            _ => push_escaped(&mut regex, character),
        }
    }
    regex.push_str(end);
    if regex.is_empty() {
        regex.push_str(".*");
    }
    Some(regex)
}

fn escape(text: &str) -> String {
    let mut escaped = String::new();
    for character in text.chars() {
        push_escaped(&mut escaped, character);
    }
    escaped
}

fn push_escaped(regex: &mut String, character: char) {
    if ".+?$(){}[]\\|^*".contains(character) {
        regex.push('\\');
    }
    regex.push(character);
}

/// [domain] in lowercase, or `None` if it is not ASCII (WebKit takes only
/// ASCII domains; uBlock writes them in punycode as well).
fn ascii_domain(domain: &str) -> Option<String> {
    domain.is_ascii().then(|| domain.to_ascii_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Converts the lists [sources], each a JSON array of rules.
    fn convert(sources: &[String]) -> (Vec<String>, Stats) {
        let rules: Vec<Rule> = sources
            .iter()
            .filter_map(|source| serde_json::from_str::<Vec<Rule>>(source).ok())
            .flatten()
            .collect();
        super::convert(&rules)
    }

    fn rules(source: &str) -> Vec<Value> {
        let (lists, _) = convert(&[source.to_owned()]);
        assert_eq!(lists.len(), 1);
        serde_json::from_str(&lists[0]).unwrap()
    }

    #[test]
    fn a_host_anchored_filter_matches_the_host_and_its_subdomains() {
        assert_eq!(
            url_filter("||ads.example.com^").unwrap(),
            r"^[^:]+://+([^/:]+\.)?ads\.example\.com[^a-zA-Z0-9_.%-]"
        );
    }

    #[test]
    fn wildcards_anchors_and_special_characters() {
        assert_eq!(
            url_filter("|https://a.b/*?x=").unwrap(),
            r"^https://a\.b/.*\?x="
        );
        assert_eq!(
            url_filter("/ad(s)/banner.js|").unwrap(),
            r"/ad\(s\)/banner\.js$"
        );
        assert_eq!(url_filter("").unwrap(), ".*");
        assert!(url_filter("/réclame/").is_none());
    }

    #[test]
    fn a_rule_without_types_spares_the_page_itself() {
        let rules =
            rules(r#"[{"id":1,"action":{"type":"block"},"condition":{"urlFilter":"/ads/"}}]"#);
        // Everything else, and documents only in frames.
        assert_eq!(rules.len(), 2);
        let types = rules[0]["trigger"]["resource-type"].as_array().unwrap();
        assert!(types.contains(&json!("script")));
        assert!(!types.contains(&json!("document")));
        assert_eq!(rules[1]["trigger"]["resource-type"], json!(["document"]));
        assert_eq!(rules[1]["trigger"]["load-context"], json!(["child-frame"]));
    }

    #[test]
    fn documents_keep_the_frames_they_load_in() {
        let rules = rules(
            r#"[{"id":1,"action":{"type":"block"},"condition":{"urlFilter":"||a.com^","resourceTypes":["sub_frame","script"]}}]"#,
        );
        assert_eq!(rules.len(), 2);
        assert_eq!(rules[0]["trigger"]["resource-type"], json!(["script"]));
        assert_eq!(rules[1]["trigger"]["resource-type"], json!(["document"]));
        assert_eq!(rules[1]["trigger"]["load-context"], json!(["child-frame"]));
    }

    #[test]
    fn allowing_comes_after_blocking_at_the_same_priority_and_before_important() {
        let rules = rules(
            r#"[
              {"id":1,"priority":40,"action":{"type":"block"},"condition":{"urlFilter":"important","resourceTypes":["script"]}},
              {"id":2,"priority":30,"action":{"type":"allow"},"condition":{"urlFilter":"allowed","resourceTypes":["script"]}},
              {"id":3,"priority":10,"action":{"type":"block"},"condition":{"urlFilter":"blocked","resourceTypes":["script"]}}
            ]"#,
        );
        let filters: Vec<_> = rules
            .iter()
            .map(|rule| rule["trigger"]["url-filter"].as_str().unwrap())
            .collect();
        assert_eq!(filters, ["blocked", "allowed", "important"]);
        assert_eq!(rules[1]["action"]["type"], "ignore-previous-rules");
    }

    #[test]
    fn domains_and_parties() {
        let rules = rules(
            r#"[{"id":1,"action":{"type":"block"},"condition":{"requestDomains":["Tracker.net"],"initiatorDomains":["news.org"],"domainType":"thirdParty","resourceTypes":["image"]}}]"#,
        );
        let trigger = &rules[0]["trigger"];
        assert_eq!(
            trigger["url-filter"],
            r"^[^:]+://+([^/:]+\.)?tracker\.net[:/?#]"
        );
        assert_eq!(trigger["if-domain"], json!(["*news.org"]));
        assert_eq!(trigger["load-type"], json!(["third-party"]));
    }

    #[test]
    fn subdomains_of_a_listed_domain_are_left_out() {
        assert_eq!(
            request_domains(&["ads.a.com".into(), "a.com".into(), "b.org".into()]).unwrap(),
            ["a.com", "b.org"]
        );
    }

    #[test]
    fn bulk_domains_go_in_lists_of_their_own_followed_by_every_allowing_rule() {
        let domains: Vec<String> = (0..BULK_DOMAINS).map(|n| format!("d{n}.com")).collect();
        let source = json!([
            {"id": 1, "priority": 10, "action": {"type": "block"},
             "condition": {"requestDomains": domains, "resourceTypes": ["script"]}},
            {"id": 2, "priority": 30, "action": {"type": "allow"},
             "condition": {"urlFilter": "||d1.com/ok", "resourceTypes": ["script"]}},
            // Below the blocks' priority: it overrides none of them.
            {"id": 3, "priority": 1, "action": {"type": "allow"},
             "condition": {"urlFilter": "||d2.com/no", "resourceTypes": ["script"]}},
        ]);
        let (lists, stats) = convert(&[source.to_string()]);
        assert_eq!(lists.len(), 2);
        let main: Vec<Value> = serde_json::from_str(&lists[0]).unwrap();
        let bulk: Vec<Value> = serde_json::from_str(&lists[1]).unwrap();
        assert_eq!(main.len(), 2);
        assert_eq!(bulk.len(), BULK_DOMAINS + 1);
        assert_eq!(bulk.last(), main.last());
        assert_eq!(stats.rules, BULK_DOMAINS + 3);
    }

    #[test]
    fn what_webkit_cannot_express_is_left_out() {
        let (_, stats) = convert(&[r#"[
          {"id":1,"action":{"type":"block"},"condition":{"regexFilter":"^https?://"}},
          {"id":2,"action":{"type":"block"},"condition":{"urlFilter":"x","excludedRequestDomains":["a.com"]}},
          {"id":3,"action":{"type":"modifyHeaders"},"condition":{"urlFilter":"x"}},
          {"id":4,"action":{"type":"block"},"condition":{"urlFilter":"kept"}}
        ]"#
        .to_owned()]);
        assert_eq!(stats.skipped, 3);
        assert!(stats.rules >= 1);
    }

    fn fetched(body: &str, etag: Option<&str>) -> Result<Option<Fetched>, String> {
        Ok(Some(Fetched {
            body: glib::Bytes::from_owned(body.as_bytes().to_vec()),
            etag: etag.map(str::to_owned),
        }))
    }

    const RULE: &str =
        r#"[{"id":1,"action":{"type":"block"},"condition":{"urlFilter":"||a.com^"}}]"#;
    const NEW_RULE: &str =
        r#"[{"id":2,"action":{"type":"block"},"condition":{"urlFilter":"||b.com^"}}]"#;

    #[test]
    fn a_changed_list_is_kept_and_converted_with_the_unchanged_ones() {
        let lists = tempfile::tempdir().unwrap();
        std::fs::write(list_path(lists.path(), "easylist"), RULE).unwrap();
        let downloads = vec![
            Download {
                list: "ublock-filters",
                fetched: fetched(NEW_RULE, Some("\"v2\"")),
            },
            Download {
                list: "easylist",
                fetched: Ok(None),
            },
        ];

        let converted = store_and_convert(lists.path(), downloads, true).unwrap();

        assert_eq!(converted, convert(&[NEW_RULE.to_owned(), RULE.to_owned()]));
        let path = list_path(lists.path(), "ublock-filters");
        assert!(std::fs::read_to_string(&path).unwrap().contains("b.com"));
        assert_eq!(
            std::fs::read_to_string(path.with_extension("etag")).unwrap(),
            "\"v2\""
        );
    }

    #[test]
    fn a_list_that_does_not_parse_keeps_the_last_good_one() {
        let lists = tempfile::tempdir().unwrap();
        let path = list_path(lists.path(), "easylist");
        std::fs::write(&path, RULE).unwrap();
        let broken = || {
            vec![Download {
                list: "easylist",
                fetched: fetched("<html>", None),
            }]
        };

        // Nothing changed: what is compiled stays.
        assert!(store_and_convert(lists.path(), broken(), true).is_none());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), RULE);
        // Nothing compiled yet: the last good list is.
        assert_eq!(
            store_and_convert(lists.path(), broken(), false),
            Some(convert(&[RULE.to_owned()]))
        );
    }

    #[test]
    fn nothing_to_convert_without_any_list() {
        let lists = tempfile::tempdir().unwrap();
        let downloads = vec![Download {
            list: "easylist",
            fetched: Err("offline".to_owned()),
        }];
        assert!(store_and_convert(lists.path(), downloads, false).is_none());
    }
}
