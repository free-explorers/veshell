//! Matching an address to a vault's entries, for the providers that read a
//! vault themselves (see "Matching an address" in
//! `docs/specifications/password_managers.md`). Each manager's rules are
//! followed as its own clients state them, so that an entry matches the same
//! sites here as there:
//!
//! - [`bitwarden`]: Bitwarden's `LoginUriView.matchesUri` (its web clients),
//! - [`keepass`]: KeePassXC's `BrowserService::handleURL` and `sortPriority`.
//!
//! A target is an origin, never a page's path: the rules that compare whole
//! addresses see the origin's root page ([`Site::page`],
//! `https://example.org/`).

// Its providers (Bitwarden through its SDK, KeePass files) are the next steps.
#![allow(dead_code)]

use std::collections::HashSet;
use std::net::{Ipv4Addr, Ipv6Addr};

use super::contract::is_target;

/// What a page or an application is, as `find` names it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    Site(Site),
    /// `app://<application id>`, as given.
    App(String),
}

/// An origin: `https://example.org`, or `http://localhost:8080`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Site {
    pub scheme: String,
    /// In ASCII (punycode), lower case.
    pub host: String,
    /// Only when the origin names one that is not its scheme's default.
    pub port: Option<u16>,
}

impl Site {
    pub fn origin(&self) -> String {
        match self.port {
            Some(port) => format!("{}://{}:{port}", self.scheme, self.host),
            None => format!("{}://{}", self.scheme, self.host),
        }
    }

    /// The origin's root page, what the rules comparing whole addresses see.
    pub fn page(&self) -> String {
        format!("{}/", self.origin())
    }
}

/// The target `find` was given, or none if the contract refuses it.
pub fn target(text: &str) -> Option<Target> {
    if !is_target(text) {
        return None;
    }
    if text.starts_with("app://") {
        return Some(Target::App(text.to_owned()));
    }
    let url = url::Url::parse(text).ok()?;
    Some(Target::Site(Site {
        scheme: url.scheme().to_owned(),
        host: url.host_str()?.to_owned(),
        port: url.port(),
    }))
}

/// A host's registrable domain from the public suffix list (its private
/// part included): `gist.github.com` is of `github.com`, `user.github.io` of
/// itself. `localhost` and addresses are their own; a public suffix has none.
pub fn registrable_domain(host: &str) -> Option<String> {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if host == "localhost" || is_ip(&host) {
        return Some(host);
    }
    psl::domain_str(&host).map(str::to_owned)
}

fn is_ip(host: &str) -> bool {
    let bare = host
        .strip_prefix('[')
        .and_then(|h| h.strip_suffix(']'))
        .unwrap_or(host);
    bare.parse::<Ipv4Addr>().is_ok() || bare.parse::<Ipv6Addr>().is_ok()
}

/// A domain in ASCII (punycode), lower case: how URLs name it.
fn ascii_domain(domain: &str) -> Option<String> {
    match url::Host::parse(domain.trim()).ok()? {
        url::Host::Domain(domain) => Some(domain),
        url::Host::Ipv4(address) => Some(address.to_string()),
        url::Host::Ipv6(address) => Some(format!("[{address}]")),
    }
}

/// An application's address matches the same, ignoring the case.
fn same_app(address: &str, app: &str) -> bool {
    address.trim().eq_ignore_ascii_case(app)
}

/// Bitwarden's rules: each address of a login has a way to match (or the
/// account's default, by base domain), and the account names domains that
/// stand for one another.
pub mod bitwarden {
    use super::*;

    /// Bitwarden's `UriMatchType`, numbered as its API sends it.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum UriMatch {
        Domain = 0,
        Host = 1,
        StartsWith = 2,
        Exact = 3,
        RegularExpression = 4,
        Never = 5,
    }

    /// Hosts that a domain match does not reach (Bitwarden's
    /// `DomainMatchBlacklist`): scripts of anyone at `script.google.com`.
    const DOMAIN_MATCH_BLACKLIST: &[(&str, &[&str])] = &[("google.com", &["script.google.com"])];

    /// The domains standing for the target's (its own included): every list
    /// of the account (its own and Bitwarden's global ones, not excluded)
    /// that holds it.
    pub fn equivalent_domains(target: &Site, lists: &[Vec<String>]) -> HashSet<String> {
        let mut domains = HashSet::new();
        let Some(domain) = registrable_domain(&target.host) else {
            return domains;
        };
        for list in lists {
            let list: Vec<String> = list.iter().filter_map(|d| ascii_domain(d)).collect();
            if list.contains(&domain) {
                domains.extend(list);
            }
        }
        domains.insert(domain);
        domains
    }

    /// Whether one address of a login matches the target. [domains] is
    /// [equivalent_domains] of that target.
    pub fn matches(
        uri: &str,
        uri_match: Option<UriMatch>,
        default: UriMatch,
        target: &Target,
        domains: &HashSet<String>,
    ) -> bool {
        match target {
            Target::App(app) => {
                uri_match.unwrap_or(default) != UriMatch::Never && same_app(uri, app)
            }
            Target::Site(site) => matches_uri(uri, uri_match, default, &site.page(), domains),
        }
    }

    /// `LoginUriView.matchesUri`: [uri], saved, against the page [target].
    pub fn matches_uri(
        uri: &str,
        uri_match: Option<UriMatch>,
        default: UriMatch,
        target: &str,
        domains: &HashSet<String>,
    ) -> bool {
        if uri.is_empty() || target.is_empty() {
            return false;
        }
        match uri_match.unwrap_or(default) {
            UriMatch::Domain => matches_domain(uri, target, domains),
            UriMatch::Host => host(target).is_some_and(|host_of| Some(host_of) == host(uri)),
            UriMatch::Exact => target == uri,
            UriMatch::StartsWith => target.starts_with(uri),
            UriMatch::RegularExpression => regex::RegexBuilder::new(uri)
                .case_insensitive(true)
                .size_limit(1 << 20)
                .build()
                .is_ok_and(|regex| regex.is_match(target)),
            UriMatch::Never => false,
        }
    }

    fn matches_domain(uri: &str, target: &str, domains: &HashSet<String>) -> bool {
        let Some(saved) = domain(uri) else {
            return false;
        };
        // Both sides are in ASCII: a unicode name and its punycode are one.
        let mut domains = domains.clone();
        domains.extend(domain(target));
        if !domains.contains(&saved) {
            return false;
        }
        match DOMAIN_MATCH_BLACKLIST.iter().find(|(d, _)| *d == saved) {
            Some((_, hosts)) => !host(target).is_some_and(|host| hosts.contains(&host.as_str())),
            None => true,
        }
    }

    /// `Utils.getUrl`: an address without a scheme is taken as `http`, if it
    /// looks like a host. Only a web address has a domain or a host here:
    /// another scheme's (`androidapp://com.example`) is not a site's.
    fn url(uri: &str) -> Option<url::Url> {
        let uri = uri.trim();
        if uri.is_empty() || uri.starts_with("data:") || uri.starts_with("about:") {
            return None;
        }
        let url = if uri.contains("://") {
            url::Url::parse(uri).ok()?
        } else if uri.contains('.') {
            url::Url::parse(&format!("http://{uri}")).ok()?
        } else {
            return None;
        };
        matches!(url.scheme(), "http" | "https").then_some(url)
    }

    /// `Utils.getHost`: the host, with its port unless it is the scheme's.
    fn host(uri: &str) -> Option<String> {
        let url = url(uri)?;
        let host = url.host_str()?;
        Some(match url.port() {
            Some(port) => format!("{host}:{port}"),
            None => host.to_owned(),
        })
    }

    /// `Utils.getDomain`: the registrable domain.
    fn domain(uri: &str) -> Option<String> {
        registrable_domain(url(uri)?.host_str()?)
    }
}

/// KeePass entries, read as KeePassXC's browser integration reads them: the
/// URL field, then the additional ones (`KP2A_URL…`, where `*` is a wildcard
/// and quotes ask for the exact address).
pub mod keepass {
    use super::*;

    /// KeePassXC's settings that change the matching.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct Options {
        /// The scheme must be the page's; an entry without one is `https`.
        /// KeePassXC's default.
        pub match_scheme: bool,
        /// A group's option: `www.` is left out of its entries' hosts.
        pub omit_www: bool,
    }

    impl Default for Options {
        fn default() -> Self {
            Self {
                match_scheme: true,
                omit_www: false,
            }
        }
    }

    /// The name of an additional URL's attribute (`KP2A_URL`, `KP2A_URL_1`…).
    pub fn is_additional_url(attribute: &str) -> bool {
        attribute.starts_with("KP2A_URL")
    }

    /// Whether an entry, by its URL field and its additional URLs, matches
    /// the target.
    pub fn matches(url: &str, additional: &[&str], target: &Target, options: Options) -> bool {
        match target {
            Target::App(app) => std::iter::once(url)
                .chain(additional.iter().copied())
                .any(|address| same_app(address, app)),
            Target::Site(site) => {
                let page = site.page();
                handle_url(url, &page, options, false)
                    || additional
                        .iter()
                        .any(|address| handle_url(address, &page, options, true))
            }
        }
    }

    /// How well an entry's addresses match the target, to list the best
    /// first: 100 the same address, 90 but its query, 85 a parent folder,
    /// 80 the same host, 60 a host it ends with, 0 none.
    pub fn priority(urls: &[&str], target: &Target) -> u8 {
        match target {
            Target::App(app) => {
                if urls.iter().any(|address| same_app(address, app)) {
                    100
                } else {
                    0
                }
            }
            Target::Site(site) => sort_priority(urls, &site.page()),
        }
    }

    /// An address as Qt's `QUrl::fromUserInput` reads it, leniently: a
    /// missing scheme is `https`, the port as written (none if not), the
    /// host in lower case. Wildcards (`*`) stay as they are.
    #[derive(Debug, Clone, PartialEq, Eq)]
    struct Loose {
        scheme: String,
        /// Whether the address had a scheme, rather than defaulting to one.
        explicit: bool,
        host: String,
        port: Option<u16>,
        path: String,
        query: Option<String>,
    }

    impl Loose {
        fn parse(text: &str) -> Option<Self> {
            let text = text.trim();
            let scheme_end = text.find("://").filter(|&end| {
                let scheme = &text[..end];
                scheme.starts_with(|c: char| c.is_ascii_alphabetic())
                    && scheme
                        .chars()
                        .all(|c| c.is_alphanumeric() || "_+.-".contains(c))
            });
            let (scheme, explicit, rest) = match scheme_end {
                Some(end) => (text[..end].to_ascii_lowercase(), true, &text[end + 3..]),
                None => ("https".to_owned(), false, text.trim_start_matches("//")),
            };
            let rest = rest.split('#').next().unwrap_or_default();
            let authority_end = rest.find(['/', '?']).unwrap_or(rest.len());
            let (authority, rest) = rest.split_at(authority_end);
            let (path, query) = match rest.split_once('?') {
                Some((path, query)) => (path, Some(query.to_owned())),
                None => (rest, None),
            };
            let authority = authority.rsplit('@').next().unwrap_or_default();
            let (host, port) = if authority.starts_with('[') {
                let end = authority.find(']')?;
                (&authority[..=end], &authority[end + 1..])
            } else {
                match authority.rfind(':') {
                    Some(colon) => authority.split_at(colon),
                    None => (authority, ""),
                }
            };
            let port = match port.strip_prefix(':').unwrap_or(port) {
                "" => None,
                digits => Some(digits.parse::<u16>().ok()?),
            };
            let host = if host.is_ascii() || host.contains('*') {
                host.to_ascii_lowercase()
            } else {
                ascii_domain(host)?
            };
            Some(Self {
                scheme,
                explicit,
                host,
                port: port.filter(|&port| port > 0),
                path: path.to_owned(),
                query,
            })
        }
    }

    /// `UrlTools::getBaseDomainFromUrl`: the registrable domain, or the host
    /// itself when it has none.
    fn base_domain(host: &str) -> String {
        registrable_domain(host).unwrap_or_else(|| host.to_owned())
    }

    /// `BrowserService::handleURL`, the entry's address [entry] against the
    /// page [site]. [allow_wildcards] for the additional URLs.
    pub fn handle_url(entry: &str, site: &str, options: Options, allow_wildcards: bool) -> bool {
        if entry.is_empty() || entry.contains(['<', '>', '^', '`', '{', '|', '}']) {
            return false;
        }
        // A local page needs its form's address, which a target has not.
        if site.starts_with("file://") {
            return false;
        }
        let mut wildcards = false;
        if allow_wildcards {
            if let Some(exact) = entry
                .strip_prefix('"')
                .and_then(|entry| entry.strip_suffix('"'))
            {
                return exact == site;
            }
            wildcards = entry.contains('*');
        }
        let Some(mut entry) = Loose::parse(entry) else {
            return false;
        };
        if options.omit_www {
            if let Some(host) = entry.host.strip_prefix("www.") {
                entry.host = host.to_owned();
            }
        }
        if entry.host.is_empty() {
            return false;
        }
        let Some(site) = Loose::parse(site) else {
            return false;
        };
        if entry.port.is_some() && entry.port != site.port {
            return false;
        }
        if options.match_scheme && entry.scheme != site.scheme {
            return false;
        }
        if wildcards {
            return handle_url_with_wildcards(&entry, &site);
        }
        if base_domain(&site.host) != base_domain(&entry.host) {
            return false;
        }
        site.host == entry.host || site.host.ends_with(&format!(".{}", entry.host))
    }

    /// `BrowserService::handleURLWithWildcards`: the host and the path, each
    /// whole, where `*` stands for anything.
    /// A host of wildcards alone (`https://********`) is refused: KeePassXC
    /// refuses it only by chance, its wildcards standing for 32 characters
    /// each, too long for a host's label.
    fn handle_url_with_wildcards(entry: &Loose, site: &Loose) -> bool {
        if entry.host.chars().all(|c| c == '*' || c == '.') {
            return false;
        }
        matches_with_wildcards(&entry.host, &site.host, true)
            && matches_with_wildcards(&entry.path, &site.path, false)
    }

    fn matches_with_wildcards(entry: &str, site: &str, host: bool) -> bool {
        if entry == site {
            return true;
        }
        let (entry, site) = if host {
            (entry, site)
        } else {
            (
                if entry == "/" { "" } else { entry },
                if site == "/" { "" } else { site },
            )
        };
        if !entry.contains('*') {
            return entry == site;
        }
        // Any path if the entry has none, and `/*` when the page has none.
        if !host && (entry.is_empty() || (entry == "/*" && site.is_empty())) {
            return true;
        }
        let pattern = entry
            .split('*')
            .map(regex::escape)
            .collect::<Vec<_>>()
            .join("(.*?)");
        regex::Regex::new(&format!("^{pattern}$")).is_ok_and(|regex| regex.is_match(site))
    }

    /// `BrowserService::sortPriority`, without a form's address.
    pub fn sort_priority(urls: &[&str], site: &str) -> u8 {
        let Some(site) = Loose::parse(site).map(with_root) else {
            return 0;
        };
        urls.iter()
            .map(|url| {
                let Some(url) = Loose::parse(url).map(with_root) else {
                    return 0;
                };
                if (!url.host.contains('.') && url.host != "localhost") || url.scheme != site.scheme
                {
                    return 0;
                }
                let same_authority = url.host == site.host && url.port == site.port;
                if same_authority && url.path == site.path && url.query == site.query {
                    100
                } else if same_authority && url.path == site.path {
                    90
                } else if same_authority && is_parent(&url.path, &site.path) {
                    85
                } else if url.host == site.host {
                    80
                } else if site.host.ends_with(&url.host) {
                    60
                } else {
                    0
                }
            })
            .max()
            .unwrap_or(0)
    }

    /// An address without a path has the root one.
    fn with_root(mut url: Loose) -> Loose {
        if url.path.is_empty() && url.query.is_none() {
            url.path = "/".to_owned();
        }
        url
    }

    /// `QUrl::isParentOf`, on paths.
    fn is_parent(parent: &str, child: &str) -> bool {
        child.len() > parent.len()
            && child.starts_with(parent)
            && (parent.ends_with('/') || child[parent.len()..].starts_with('/'))
    }
}

#[cfg(test)]
mod tests {
    use super::bitwarden::UriMatch;
    use super::*;

    fn site(text: &str) -> Target {
        target(text).unwrap()
    }

    #[test]
    fn targets_are_origins_or_applications() {
        assert_eq!(
            target("https://Example.org"),
            Some(Target::Site(Site {
                scheme: "https".into(),
                host: "example.org".into(),
                port: None,
            }))
        );
        let Some(Target::Site(local)) = target("http://localhost:8080") else {
            panic!()
        };
        assert_eq!(local.page(), "http://localhost:8080/");
        let Some(Target::Site(idn)) = target("https://www.测试.com") else {
            panic!()
        };
        assert_eq!(idn.host, "www.xn--0zwm56d.com");
        assert_eq!(
            target("app://org.gnome.Fractal"),
            Some(Target::App("app://org.gnome.Fractal".into()))
        );
        for refused in [
            "http://example.org",
            "https://example.org/login",
            "file:///tmp",
        ] {
            assert_eq!(target(refused), None, "{refused}");
        }
    }

    #[test]
    fn registrable_domains_come_from_the_public_suffix_list() {
        for (host, domain) in [
            ("gist.github.com", Some("github.com")),
            ("www.example.co.uk", Some("example.co.uk")),
            ("co.uk", None),
            ("user.github.io", Some("user.github.io")),
            ("localhost", Some("localhost")),
            ("127.0.0.1", Some("127.0.0.1")),
            ("[::1]", Some("[::1]")),
        ] {
            assert_eq!(registrable_domain(host).as_deref(), domain, "{host}");
        }
    }

    // The cases of Bitwarden's `login-uri-view.spec.ts`.
    mod bitwarden_cases {
        use super::*;
        use crate::vault::matching::bitwarden::{equivalent_domains, matches, matches_uri};

        const STANDARD: &str = "https://www.exampleapp.com.au:4000/userauth/login.html";
        const STANDARD_REGEX: &str = "https://www.exampleapp.com.au:[0-9]*/[A-Za-z]+/login.html";
        const STANDARD_NOT_MATCHING: &str =
            "https://www.exampleapp.com.au:4000/userauth123/login.html";
        const SUBDOMAIN: &str = "https://www.auth.exampleapp.com.au";
        const DIFFERENT_DOMAIN: &str = "https://www.exampleapp.co.uk/subpage";

        fn none() -> HashSet<String> {
            HashSet::new()
        }

        fn equivalent() -> HashSet<String> {
            [
                "exampleapp.com.au",
                "exampleapp.com",
                "exampleapp.co.uk",
                "example.com",
            ]
            .map(String::from)
            .into()
        }

        fn check(uri: &str, how: UriMatch, target: &str, domains: HashSet<String>) -> bool {
            matches_uri(uri, Some(how), UriMatch::Domain, target, &domains)
        }

        #[test]
        fn domain() {
            assert!(check(STANDARD, UriMatch::Domain, SUBDOMAIN, none()));
            assert!(check(
                STANDARD,
                UriMatch::Domain,
                DIFFERENT_DOMAIN,
                equivalent()
            ));
            assert!(!check(STANDARD, UriMatch::Domain, DIFFERENT_DOMAIN, none()));
            // The blacklist, with google.com's equivalent domains.
            let google: HashSet<String> =
                ["google.com", "script.google.com"].map(String::from).into();
            assert!(!check(
                "google.com",
                UriMatch::Domain,
                "script.google.com",
                google
            ));
        }

        #[test]
        fn internationalized_domains() {
            for (unicode, punycode) in [
                ("https://www.إختبار.com", "https://www.xn--kgbechtv.com"),
                (
                    "https://www.آزمایشی.com",
                    "https://www.xn--hgbk6aj7f53bba.com",
                ),
                ("https://www.测试.com", "https://www.xn--0zwm56d.com"),
                ("https://www.測試.com", "https://www.xn--g6w251d.com"),
                (
                    "https://www.испытание.com",
                    "https://www.xn--80akhbyknj4f.com",
                ),
                (
                    "https://www.परीक्षा.com",
                    "https://www.xn--11b5bs3a9aj6g.com",
                ),
                ("https://www.δοκιμή.com", "https://www.xn--jxalpdlp.com"),
                ("https://www.테스트.com", "https://www.xn--9t4b11yi5a.com"),
                ("https://www.טעסט.com", "https://www.xn--deba0ad.com"),
                ("https://www.テスト.com", "https://www.xn--zckzah.com"),
                (
                    "https://www.பரிட்சை.com",
                    "https://www.xn--hlcj6aya9esc7a.com",
                ),
            ] {
                for (saved, page) in [
                    (unicode, punycode),
                    (punycode, unicode),
                    (unicode, unicode),
                    (punycode, punycode),
                ] {
                    assert!(
                        check(saved, UriMatch::Domain, page, none()),
                        "{saved} {page}"
                    );
                }
            }
            assert!(check(
                "https://www.测试.com",
                UriMatch::Domain,
                "https://login.xn--0zwm56d.com",
                none()
            ));
            assert!(!check(
                "https://www.إختبار.com",
                UriMatch::Domain,
                "https://www.xn--0zwm56d.com",
                none()
            ));
        }

        #[test]
        fn host() {
            assert!(check(
                "www.exampleapp.com.au:4000",
                UriMatch::Host,
                STANDARD,
                none()
            ));
            assert!(!check(
                "www.exampleapp.co.uk",
                UriMatch::Host,
                STANDARD,
                none()
            ));
        }

        #[test]
        fn exact_start_expression_and_never() {
            assert!(check(STANDARD, UriMatch::Exact, STANDARD, none()));
            assert!(!check(
                STANDARD,
                UriMatch::Exact,
                &format!("{STANDARD}#"),
                none()
            ));
            assert!(check(
                STANDARD,
                UriMatch::StartsWith,
                &format!("{STANDARD}#bookmark"),
                none()
            ));
            assert!(!check(
                STANDARD,
                UriMatch::StartsWith,
                &STANDARD[1..],
                none()
            ));
            assert!(!check(
                STANDARD,
                UriMatch::RegularExpression,
                STANDARD_REGEX,
                none()
            ));
            assert!(!check(
                STANDARD_NOT_MATCHING,
                UriMatch::RegularExpression,
                STANDARD_REGEX,
                none()
            ));
            assert!(check(
                STANDARD_REGEX,
                UriMatch::RegularExpression,
                STANDARD,
                none()
            ));
            assert!(!check(STANDARD, UriMatch::Never, STANDARD, none()));
        }

        #[test]
        fn the_default_applies_without_a_way_of_its_own() {
            let page = "https://example.org/";
            assert!(matches_uri(
                "https://example.org",
                None,
                UriMatch::Domain,
                page,
                &none()
            ));
            assert!(!matches_uri(
                "https://example.org",
                None,
                UriMatch::Never,
                page,
                &none()
            ));
            assert!(matches_uri(
                "https://example.org",
                Some(UriMatch::Host),
                UriMatch::Never,
                page,
                &none()
            ));
        }

        #[test]
        fn on_targets() {
            let target = site("https://login.example.co.uk");
            let lists = vec![
                vec!["example.co.uk".to_owned(), "example.com".to_owned()],
                vec!["other.org".to_owned()],
            ];
            let Target::Site(origin) = &target else {
                panic!()
            };
            let domains = equivalent_domains(origin, &lists);
            assert_eq!(
                domains,
                ["example.co.uk", "example.com"].map(String::from).into()
            );
            let by = |uri, how| matches(uri, how, UriMatch::Domain, &target, &domains);
            assert!(by("https://www.example.com/login", None));
            assert!(by("example.co.uk", None));
            assert!(!by("https://other.org", None));
            // Whole addresses see the origin's root page.
            assert!(by("https://login.example.co.uk/", Some(UriMatch::Exact)));
            assert!(!by("https://login.example.co.uk", Some(UriMatch::Exact)));
            assert!(by(
                "https://login.example.co.uk",
                Some(UriMatch::StartsWith)
            ));
            assert!(!by(
                "https://login.example.co.uk/admin",
                Some(UriMatch::StartsWith)
            ));
            assert!(by(
                r"^https://[a-z]+\.example\.co\.uk/$",
                Some(UriMatch::RegularExpression)
            ));
            // Another scheme's address is not a site's.
            assert!(!by("androidapp://uk.co.example", None));
            assert!(!by("[invalid", Some(UriMatch::RegularExpression)));

            let app = site("app://org.gnome.Fractal");
            let none = none();
            assert!(matches(
                "APP://org.gnome.fractal",
                None,
                UriMatch::Domain,
                &app,
                &none
            ));
            assert!(!matches(
                "app://org.gnome.Fractal",
                Some(UriMatch::Never),
                UriMatch::Domain,
                &app,
                &none
            ));
            assert!(!matches(
                "org.gnome.Fractal",
                None,
                UriMatch::Domain,
                &app,
                &none
            ));
        }
    }

    // The cases of KeePassXC's `TestBrowser.cpp`, those without a form's
    // address.
    mod keepass_cases {
        use super::*;
        use crate::vault::matching::keepass::{
            handle_url, matches, priority, sort_priority, Options,
        };

        const SCHEME: Options = Options {
            match_scheme: true,
            omit_www: false,
        };
        const ANY_SCHEME: Options = Options {
            match_scheme: false,
            omit_www: false,
        };

        fn search<'a>(
            urls: &[&'a str],
            site: &str,
            options: Options,
            wildcards: bool,
        ) -> Vec<&'a str> {
            urls.iter()
                .copied()
                .filter(|url| handle_url(url, site, options, wildcards))
                .collect()
        }

        #[test]
        fn handle_url_cases() {
            let www = Options {
                match_scheme: true,
                omit_www: true,
            };
            let site = "https://example.com/";
            for (entry, site, options, wildcards, expected) in [
                ("", site, ANY_SCHEME, false, false),
                (
                    "https://example.com/<login>",
                    site,
                    ANY_SCHEME,
                    false,
                    false,
                ),
                // Without wildcards, the path is ignored.
                (
                    "https://example.com",
                    "https://example.com",
                    www,
                    false,
                    true,
                ),
                (
                    "https://example.com",
                    "https://example.com/",
                    www,
                    false,
                    true,
                ),
                (
                    "https://example.com",
                    "https://example.com/foobar",
                    www,
                    false,
                    true,
                ),
                (
                    "https://example.com",
                    "https://example.com/*",
                    www,
                    false,
                    true,
                ),
                ("https://www.example.com/", site, www, false, true),
                ("https://www.example.com/", site, SCHEME, false, false),
                // Every subdomain, not a parent or a lookalike.
                (
                    "https://example.com/",
                    "https://www.example.com/",
                    SCHEME,
                    false,
                    true,
                ),
                (
                    "https://example.com/",
                    "https://abc.example.com/",
                    SCHEME,
                    false,
                    true,
                ),
                ("https://login.example.com/", site, SCHEME, false, false),
                (
                    "https://example.com/",
                    "https://notexample.com/",
                    SCHEME,
                    false,
                    false,
                ),
                (
                    "https://example.com/",
                    "https://example.com.evil.org/",
                    SCHEME,
                    false,
                    false,
                ),
                // A port named must be the page's.
                (
                    "https://example.com:8443/",
                    "https://example.com:8443/",
                    SCHEME,
                    false,
                    true,
                ),
                (
                    "https://example.com:9443/",
                    "https://example.com:8443/",
                    SCHEME,
                    false,
                    false,
                ),
                // Wildcards: strict host and path.
                (
                    "https://example.com/*",
                    "https://abc.example.com/",
                    SCHEME,
                    true,
                    false,
                ),
                (
                    "https://*.example.com/*",
                    "https://abc.example.com/",
                    SCHEME,
                    true,
                    true,
                ),
                (
                    "https://*.example.com/",
                    "https://abc.example.com/abc",
                    SCHEME,
                    true,
                    false,
                ),
                (
                    "\"https://example.com/login\"",
                    "https://example.com/login",
                    SCHEME,
                    true,
                    true,
                ),
                (
                    "\"https://example.com/login\"",
                    "https://example.com/other",
                    SCHEME,
                    true,
                    false,
                ),
                (
                    "https://example.com/",
                    "https://other.example.com/",
                    SCHEME,
                    false,
                    true,
                ),
                (
                    "https://example.com/",
                    "https://other.example.org/",
                    SCHEME,
                    false,
                    false,
                ),
                (
                    "https://example.com/",
                    "file:///tmp/login.html",
                    SCHEME,
                    false,
                    false,
                ),
            ] {
                assert_eq!(
                    handle_url(entry, site, options, wildcards),
                    expected,
                    "{entry} {site}"
                );
            }
        }

        #[test]
        fn wildcard_cases() {
            // `handleURLWithWildcards`'s cases (no entry names another port).
            for (entry, site, expected) in [
                (
                    "https://test.domain.com/*",
                    "https://test.domain.com/other_page/third",
                    true,
                ),
                ("https://test.domain.com/*", "https://test.domain.com", true),
                (
                    "https://test.domain.com/*",
                    "https://test.domain.com/",
                    true,
                ),
                (
                    "https://second.domain.com/foo/*",
                    "https://second.domain.com/foo/third/",
                    true,
                ),
                (
                    "https://second.domain.com/foo/*",
                    "https://second.domain.com/foo",
                    false,
                ),
                (
                    "https://second.domain.com/foo/*",
                    "https://second.domain.com/foo/",
                    true,
                ),
                (
                    "https://third.domain.com/foo*",
                    "https://third.domain.com/foo/third",
                    true,
                ),
                (
                    "https://third.domain.com/foo*",
                    "https://third.domain.com/foo",
                    true,
                ),
                (
                    "https://third.domain.com/foo*",
                    "https://third.domain.com/foo/",
                    true,
                ),
                (
                    "https://example.com:8448/*",
                    "https://example.com:8448/login/page",
                    true,
                ),
                (
                    "https://example.com/*/*",
                    "https://example.com:8448/login/page",
                    true,
                ),
                (
                    "https://example.com/*/*",
                    "https://example.com:8449/login/page",
                    true,
                ),
                (
                    "https://example.com/*/*",
                    "https://example.com/$/login_page",
                    true,
                ),
                (
                    "https://example.com/$/*",
                    "https://example.com/$/login_page",
                    true,
                ),
                (
                    "https://127.128.129.*:8448/",
                    "https://127.128.129.130:8448/",
                    true,
                ),
                ("https://127.128.*/", "https://127.128.129.130:8448/", true),
                ("https://127.128.*/", "https://127.128.129.130/", true),
                ("https://127.128.*/", "https://127.1.129.130/", false),
                (
                    "https://127.160.*.2/login",
                    "https://127.160.8.2/login",
                    true,
                ),
                (" https://*.good.test", "https://very.good.test/", true),
                (
                    " https://*.good.test",
                    "https://www.good.test.evil.test/",
                    false,
                ),
                (
                    "https://login.*.example.com",
                    "https://notlogin.foo.example.com",
                    false,
                ),
                ("https://10.1.*.3", "https://110.1.2.32", false),
                (
                    "https://*.newexample.com/login",
                    "https://app.newexample.com/login",
                    true,
                ),
                (
                    "https://www.anotherexample.com/xyz",
                    "https://*.example.com/",
                    false,
                ),
                (
                    "https://*.anotherexample.com",
                    "https://www.anotherexample.com/",
                    true,
                ),
                (
                    "https://www.anotherexample.com",
                    "https://www.anotherexample.com",
                    true,
                ),
            ] {
                assert_eq!(
                    handle_url(entry, site, ANY_SCHEME, true),
                    expected,
                    "{entry} {site}"
                );
            }
        }

        #[test]
        fn search_entries() {
            let urls = [
                "https://github.com/login_page",
                "https://github.com/login",
                "https://github.com/",
                "github.com/login",
                "http://github.com",
                "http://github.com/login",
                "github.com",
                "github.com/login",
                "https://github",
                "github.com",
            ];
            assert_eq!(
                search(&urls, "https://github.com", ANY_SCHEME, false).len(),
                9
            );
            assert_eq!(search(&urls, "https://github.com", SCHEME, false).len(), 7);
            assert_eq!(
                search(
                    &["http://127.0.0.1:443", "http://127.0.0.1:80"],
                    "http://127.0.0.1:443",
                    SCHEME,
                    false
                ),
                ["http://127.0.0.1:443"]
            );
        }

        #[test]
        fn search_entries_with_wildcards() {
            let urls = [
                "https://github.com/login_page/*",
                "https://github.com/*/second",
                "https://github.com/*",
                "http://github.com/*",
                "github.com/*",
                "https://*.github.com/*",
                "https://subdomain.*.github.com/*/second",
                "https://*.sub.github.com/*",
                "https://********",
                "https://*.thub.com/",
                "https://subdomain.yes.github.com/*",
                "https://example.com:8448/*",
                "https://example.com/*/*",
                "https://example.com/$/*",
                "https://127.128.129.*:8448/",
                "https://127.128.*/",
                "https://127.160.*.2/login",
                "http://[2001:db8:85a3:8d3:1319:8a2e:370:*]/",
                "https://[2001:db8:85a3:8d3:*]:443/",
                "fe80::1ff:fe23:4567:890a",
                "2001-db8-85a3-8d3-1319-8a2e-370-7348.ipv6-literal.net",
                "\"https://thisisatest.com/login.php\"",
                "https://*.good.test",
                "https://login.*.example.com",
                "https://10.1.*.3",
                "https://test.domain.com/*",
                "https://second.domain.com/foo/*",
                "https://third.domain.com/foo*",
                "https://*.newexample.com/login",
                "https://*.anotherexample.com",
                "https://*.anotherexample.com/",
            ];
            let page = "https://github.com/login_page/second";
            assert_eq!(
                search(&urls, page, ANY_SCHEME, true),
                [
                    "https://github.com/login_page/*",
                    "https://github.com/*/second",
                    "https://github.com/*",
                    "http://github.com/*",
                    "github.com/*",
                ]
            );
            assert_eq!(
                search(
                    &urls,
                    "https://subdomain.sub.github.com/login_page/second",
                    ANY_SCHEME,
                    true
                ),
                [
                    "https://*.github.com/*",
                    "https://subdomain.*.github.com/*/second",
                    "https://*.sub.github.com/*",
                ]
            );
            assert_eq!(
                search(
                    &urls,
                    "https://subdomain.sub.github.com/other_page",
                    ANY_SCHEME,
                    true
                ),
                ["https://*.github.com/*", "https://*.sub.github.com/*"]
            );
            assert_eq!(
                search(
                    &urls,
                    "https://subdomain.yes.github.com/other_page/second",
                    ANY_SCHEME,
                    true
                ),
                [
                    "https://*.github.com/*",
                    "https://subdomain.*.github.com/*/second",
                    "https://subdomain.yes.github.com/*",
                ]
            );
            assert_eq!(
                search(&urls, "https://thisisatest.com/login.php", ANY_SCHEME, true),
                ["\"https://thisisatest.com/login.php\""]
            );
            assert_eq!(
                search(&urls, page, SCHEME, true),
                [
                    "https://github.com/login_page/*",
                    "https://github.com/*/second",
                    "https://github.com/*",
                    "github.com/*",
                ]
            );
        }

        #[test]
        fn invalid_entries() {
            let site = "https://github.com";
            for (entry, expected) in [
                ("https://github.com/login", true),
                ("https:///github.com/", false),
                ("http://github.com/**//*", false),
                ("http://*.github.com/login", false),
                ("//github.com", true),
                ("github.com/{}<>", false),
                ("http:/example.com", false),
            ] {
                assert_eq!(handle_url(entry, site, SCHEME, false), expected, "{entry}");
            }
        }

        #[test]
        fn subdomains_and_paths() {
            let urls = [
                "https://www.github.com/login/page.xml",
                "https://login.github.com/",
                "https://github.com",
                "http://www.github.com",
                "http://login.github.com/pathtonowhere",
                ".github.com",
                "www.github.com/",
                "https://github",
                "https://hub.com",
                "https://login.example.com",
            ];
            assert_eq!(
                search(&urls, "https://github.com", ANY_SCHEME, false),
                ["https://github.com"]
            );
            let found = [
                "https://www.github.com/login/page.xml",
                "https://github.com",
                "http://www.github.com",
                "www.github.com/",
            ];
            assert_eq!(
                search(&urls, "https://www.github.com", ANY_SCHEME, false),
                found
            );
            let omit_www = Options {
                match_scheme: false,
                omit_www: true,
            };
            assert_eq!(search(&urls, "https://github.com", omit_www, false), found);
            assert_eq!(
                search(&urls, "https://login.example.com", ANY_SCHEME, false).len(),
                1
            );
            assert_eq!(
                search(
                    &urls,
                    "https://another.login.example.com",
                    ANY_SCHEME,
                    false
                )
                .len(),
                1
            );
            assert_eq!(
                search(&urls, "https://notlogin.example.com", ANY_SCHEME, false).len(),
                0
            );
            assert_eq!(
                search(&urls, "https://github.com", SCHEME, false),
                ["https://github.com"]
            );

            let urls = [
                "https://accounts.example.com",
                "https://accounts.example.com/path",
                "https://subdomain.example.com/",
                "https://another.accounts.example.com/",
                "https://another.subdomain.example.com/",
                "https://example.com/",
                "https://example",
            ];
            assert_eq!(
                search(&urls, "https://accounts.example.com/", SCHEME, false),
                [
                    "https://accounts.example.com",
                    "https://accounts.example.com/path",
                    "https://example.com/",
                ]
            );
            assert_eq!(
                search(
                    &urls,
                    "https://another.accounts.example.com/",
                    SCHEME,
                    false
                ),
                [
                    "https://accounts.example.com",
                    "https://accounts.example.com/path",
                    "https://another.accounts.example.com/",
                    "https://example.com/",
                ]
            );
        }

        #[test]
        fn sort_priorities() {
            let site = "https://github.com/login";
            for (entry, site, expected) in [
                (site, site, 100),
                ("https://github.com", "https://github.com/", 100),
                ("github.com/login", site, 100),
                (
                    "https://github.com/login?test=test#fragment",
                    "https://github.com/login?test=test",
                    100,
                ),
                (site, "https://github.com/login?test=test", 90),
                ("https://github.com/", site, 85),
                ("github.com", site, 85),
                ("https://github.com/keepassxreboot", site, 80),
                (site, "https://sub.github.com/", 60),
                ("http://github.com", site, 0),
                ("http://github.com/login", site, 0),
                ("http://github", site, 0),
            ] {
                assert_eq!(sort_priority(&[entry], site), expected, "{entry} {site}");
            }
        }

        #[test]
        fn on_targets() {
            let target = site("https://www.github.com");
            assert!(matches("https://github.com", &[], &target, SCHEME));
            assert!(matches("", &["https://*.github.com/*"], &target, SCHEME));
            assert!(matches(
                "",
                &["\"https://www.github.com/\""],
                &target,
                SCHEME
            ));
            assert!(!matches(
                "",
                &["\"https://www.github.com/login\""],
                &target,
                SCHEME
            ));
            // An additional URL with a path pattern matches only the root page.
            assert!(!matches(
                "",
                &["https://www.github.com/login/*"],
                &target,
                SCHEME
            ));
            assert!(!matches("http://www.github.com", &[], &target, SCHEME));
            assert_eq!(priority(&["https://www.github.com"], &target), 100);
            assert_eq!(priority(&["https://github.com/login"], &target), 60);

            let app = site("app://org.gnome.Fractal");
            assert!(matches("", &["app://org.gnome.Fractal"], &app, SCHEME));
            assert!(!matches("https://org.gnome.Fractal", &[], &app, SCHEME));
            assert_eq!(priority(&["app://org.gnome.fractal"], &app), 100);
        }
    }
}
