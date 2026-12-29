//! The WebKit session of a tile that is allowed third-party cookies (see
//! `docs/specifications/browser.md`). WebKit's cookie policy is a session's:
//! in one of its own, the tile takes them and the others never see them.
//!
//! The user stays signed in there: the cookies of the session the other pages
//! share are copied to it, and both follow each other's changes ([`merge`]).
//! What the tile alone was given, third-party cookies mostly, stays in it.

use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Duration;

use gtk4::glib;

use crate::private_files;

/// How long changes are waited for before they are copied: a page sets its
/// cookies several at a time.
const SETTLE: Duration = Duration::from_millis(100);

/// How long a page that closed still counts as shown: its last cookies are
/// copied by then.
const LEFT: Duration = Duration::from_secs(1);

/// The file of what is [`Known`] of the cookies, in the tile's data.
const KNOWN: &str = "known-cookies.json";

/// Where tile [uuid] keeps its session's data and cache; none for anything
/// but a uuid.
pub fn directories(uuid: &str) -> Option<(PathBuf, PathBuf)> {
    uuid::Uuid::parse_str(uuid).ok()?;
    let [data, cache] = roots();
    Some((data.join(uuid), cache.join(uuid)))
}

/// The folders of the tiles' sessions.
pub fn roots() -> [PathBuf; 2] {
    [
        private_files::data_directory(),
        private_files::cache_directory(),
    ]
    .map(|root| root.unwrap_or_default().join("browser").join("tiles"))
}

/// Removes what tile [uuid]'s session kept.
pub fn forget(uuid: &str) {
    if let Some((data, cache)) = directories(uuid) {
        let _ = std::fs::remove_dir_all(data);
        let _ = std::fs::remove_dir_all(cache);
    }
}

/// A tile's session, and what keeps its cookies in step with the shared ones.
/// The copying ends with it.
pub struct TileSession {
    /// The tile it is kept for; the pages its page opened share it.
    owner: String,
    /// Dropped before the session [`Sync`] holds, as its cookies are there.
    handlers: Vec<(webkit6::CookieManager, glib::SignalHandlerId)>,
    sync: Rc<Sync>,
}

/// What is known of the cookies from one copy, and one opening, to the next.
#[derive(Debug, Default, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Known {
    /// What both sessions last had, by cookie ([`key`], [`digest`]): what
    /// differs from it has changed.
    agreed: BTreeMap<String, String>,
    /// The tile's cookies meant for other sites' pages (`SameSite=None`).
    /// WebKit saves them as such, but reads them again as `Lax`: a frame
    /// would no longer get its own.
    cross_site: BTreeSet<String>,
}

struct Sync {
    /// WebKit's cookie managers use their session as they go, without holding
    /// it: they come before it here, to be dropped first.
    tile: webkit6::CookieManager,
    shared: webkit6::CookieManager,
    /// Held until the last copy is done, as is the one shared.
    session: webkit6::NetworkSession,
    _shared_session: webkit6::NetworkSession,
    known: RefCell<Known>,
    /// Where that is kept for the tile's next opening; nowhere for a private
    /// page.
    file: Option<PathBuf>,
    /// The hosts of the pages shown in this session, by their tile.
    hosts: RefCell<BTreeMap<String, String>>,
    /// The tiles whose page closed, until their host goes ([`LEFT`]).
    leaving: RefCell<BTreeMap<String, glib::SourceId>>,
    scheduled: Cell<bool>,
    running: Cell<bool>,
    /// Something changed while a copy was running.
    again: Cell<bool>,
    /// Until a copy went through: see [`merge`].
    opening: Cell<bool>,
}

impl TileSession {
    /// Keeps [session], a tile's, in step with [shared]; what is
    /// known of their cookies is kept in [directory], if any. Nothing is
    /// copied before [`Self::start`].
    pub fn new(
        owner: &str,
        session: webkit6::NetworkSession,
        shared: &webkit6::NetworkSession,
        directory: Option<&Path>,
    ) -> Option<Self> {
        let file = directory.map(|directory| directory.join(KNOWN));
        let known = file
            .as_ref()
            .and_then(|file| std::fs::read(file).ok())
            .and_then(|known| serde_json::from_slice(&known).ok())
            .unwrap_or_default();
        let sync = Rc::new(Sync {
            tile: session.cookie_manager()?,
            shared: shared.cookie_manager()?,
            session,
            _shared_session: shared.clone(),
            known: RefCell::new(known),
            file,
            hosts: RefCell::default(),
            leaving: RefCell::default(),
            scheduled: Cell::new(false),
            running: Cell::new(false),
            again: Cell::new(false),
            opening: Cell::new(true),
        });
        let handlers = [&sync.tile, &sync.shared]
            .map(|cookies| {
                let weak = Rc::downgrade(&sync);
                let handler = cookies.connect_changed(move |_| {
                    if let Some(sync) = weak.upgrade() {
                        sync.schedule();
                    }
                });
                (cookies.clone(), handler)
            })
            .into();
        Some(Self {
            owner: owner.to_owned(),
            sync,
            handlers,
        })
    }

    pub fn session(&self) -> &webkit6::NetworkSession {
        &self.sync.session
    }

    /// Copies the shared cookies to the tile's session, then runs [ready].
    pub fn start(&self, ready: impl FnOnce() + 'static) {
        let sync = self.sync.clone();
        glib::MainContext::default().spawn_local(async move {
            sync.run().await;
            ready();
        });
    }

    pub fn owner(&self) -> &str {
        &self.owner
    }

    /// [tile] now shows a page of [host].
    pub fn set_host(&self, tile: &str, host: &str) {
        self.sync.stay(tile);
        let before = self
            .sync
            .hosts
            .borrow_mut()
            .insert(tile.to_owned(), host.to_owned());
        if before.as_deref() != Some(host) {
            self.sync.schedule();
        }
    }

    /// Copies what changed now: [tile] closes. Its site stays first-party
    /// until then: a sign-in's pop-up closes as it signs the user in.
    pub fn finish(&self, tile: &str) {
        let sync = self.sync.clone();
        glib::MainContext::default().spawn_local(async move { sync.run().await });
        self.sync.stay(tile);
        let left = glib::timeout_add_local_once(LEFT, {
            let weak = Rc::downgrade(&self.sync);
            let tile = tile.to_owned();
            move || {
                if let Some(sync) = weak.upgrade() {
                    sync.leaving.borrow_mut().remove(&tile);
                    sync.hosts.borrow_mut().remove(&tile);
                }
            }
        });
        self.sync.leaving.borrow_mut().insert(tile.to_owned(), left);
    }
}

impl Drop for TileSession {
    fn drop(&mut self) {
        for (cookies, handler) in self.handlers.drain(..) {
            glib::prelude::ObjectExt::disconnect(&cookies, handler);
        }
    }
}

impl Sync {
    /// [tile] shows a page again before its last one was forgotten.
    fn stay(&self, tile: &str) {
        if let Some(left) = self.leaving.borrow_mut().remove(tile) {
            left.remove();
        }
    }

    fn schedule(self: &Rc<Self>) {
        if self.scheduled.replace(true) {
            return;
        }
        let weak = Rc::downgrade(self);
        glib::timeout_add_local_once(SETTLE, move || {
            if let Some(sync) = weak.upgrade() {
                sync.scheduled.set(false);
                glib::MainContext::default().spawn_local(async move { sync.run().await });
            }
        });
    }

    /// Copies the changes both ways, one copy at a time.
    async fn run(&self) {
        if self.running.replace(true) {
            self.again.set(true);
            return;
        }
        loop {
            self.again.set(false);
            match self.copy(self.opening.get()).await {
                Ok(()) => self.opening.set(false),
                Err(error) => eprintln!("veshell browser: a tile's cookies: {error}"),
            }
            if !self.again.get() {
                break;
            }
        }
        self.running.set(false);
    }

    async fn copy(&self, opening: bool) -> Result<(), glib::Error> {
        let shared = by_key(self.shared.all_cookies_future().await?);
        let mut tile = by_key(self.tile.all_cookies_future().await?);
        let before = self.known.borrow().clone();
        if opening {
            for (key, (cookie, _)) in &mut tile {
                if before.cross_site.contains(key)
                    && cookie.same_site_policy() != soup::SameSitePolicy::None
                {
                    cookie.set_same_site_policy(soup::SameSitePolicy::None);
                    // It still is its page's own, if not its frames'.
                    if self.tile.add_cookie_future(cookie).await.is_err() {
                        eprintln!("veshell browser: a cookie could not be given back");
                    }
                }
            }
        }
        let keys: BTreeSet<&String> = shared
            .keys()
            .chain(tile.keys())
            .chain(before.agreed.keys())
            .collect();
        let mut agreed = before.agreed.clone();
        for key in keys {
            let (in_shared, in_tile) = (shared.get(key), tile.get(key));
            let step = merge(
                in_shared.map(|(_, digest)| digest.as_str()),
                in_tile.map(|(_, digest)| digest.as_str()),
                before.agreed.get(key).map(String::as_str),
                in_tile.is_some_and(|(cookie, _)| {
                    let mut cookie = cookie.clone();
                    self.hosts
                        .borrow()
                        .values()
                        .any(|host| cookie.domain_matches(host))
                }),
                opening,
            );
            // One that cannot be copied does not hold the others back. It is
            // agreed on only once both have it, or a copy that failed would
            // read as a removal.
            let copied = match (step, in_shared, in_tile) {
                (Step::Agree, Some((_, digest)), _) => {
                    agreed.insert(key.clone(), digest.clone());
                    Ok(())
                }
                (Step::Agree, None, _) => {
                    agreed.remove(key);
                    Ok(())
                }
                (Step::ToTile, Some((cookie, _)), _) => self.tile.add_cookie_future(cookie).await,
                (Step::ToTile, None, Some((cookie, _))) => {
                    self.tile.delete_cookie_future(cookie).await
                }
                (Step::ToShared, _, Some((cookie, _))) => {
                    self.shared.add_cookie_future(cookie).await
                }
                (Step::ToShared, Some((cookie, _)), None) => {
                    self.shared.delete_cookie_future(cookie).await
                }
                _ => Ok(()),
            };
            if copied.is_err() {
                if step == Step::ToTile && in_tile.is_none() {
                    // Not removed by the tile, which never had it.
                    agreed.remove(key);
                }
                // Without its name: it may tell the sites visited.
                eprintln!("veshell browser: a cookie could not be copied");
            }
        }
        let cross_site = tile
            .iter()
            .filter(|(_, (cookie, _))| {
                cookie.clone().same_site_policy() == soup::SameSitePolicy::None
            })
            .map(|(key, _)| key.clone())
            .collect();
        let known = Known { agreed, cross_site };
        if known != before {
            self.keep(&known);
            *self.known.borrow_mut() = known;
        }
        Ok(())
    }

    /// Not once the tile's data is gone: it was forgotten.
    fn keep(&self, known: &Known) {
        let Some(file) = &self.file else {
            return;
        };
        if !file.parent().is_some_and(Path::exists) {
            return;
        }
        if let Ok(known) = serde_json::to_vec(known) {
            if let Err(error) = private_files::write_private(file, &known) {
                eprintln!("veshell browser: a tile's cookies: {error}");
            }
        }
    }
}

/// What to do of a cookie.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Step {
    /// Both have it as it is, or neither has it.
    Agree,
    /// The tile's session follows the shared one, a removal included.
    ToTile,
    /// The shared session follows the tile's, a removal included.
    ToShared,
    /// The tile's alone.
    Leave,
}

/// How the [shared] cookie and the [tile]'s follow each other, given what
/// both last had ([agreed]). The shared one wins when both changed: signing
/// out in another tile does here too.
///
/// A cookie only the tile has goes to the other tiles if it is
/// [first_party], one of the page shown: the user signed in there. Any other
/// is a third party's.
///
/// While [opening], one the tile's session lacks was lost with its data, or
/// lasted as long as its page: it is given back, not removed everywhere.
fn merge(
    shared: Option<&str>,
    tile: Option<&str>,
    agreed: Option<&str>,
    first_party: bool,
    opening: bool,
) -> Step {
    if shared == tile {
        Step::Agree
    } else if shared != agreed || (opening && tile.is_none()) {
        Step::ToTile
    } else if shared.is_some() || first_party {
        Step::ToShared
    } else {
        Step::Leave
    }
}

/// [cookies] with their digests, by what names each.
fn by_key(cookies: Vec<soup::Cookie>) -> BTreeMap<String, (soup::Cookie, String)> {
    cookies
        .into_iter()
        .map(|mut cookie| (key(&mut cookie), (digest(&mut cookie), cookie)))
        .map(|(key, (digest, cookie))| (key, (cookie, digest)))
        .collect()
}

fn key(cookie: &mut soup::Cookie) -> String {
    [cookie.domain(), cookie.path(), cookie.name()]
        .map(|part| part.map(String::from).unwrap_or_default())
        .join("\t")
}

/// What a cookie says, hashed: its value signs the user in, and is kept in
/// the sessions' own files only. Without its `SameSite`, which WebKit does not
/// read as it was saved ([`Known::cross_site`]).
fn digest(cookie: &mut soup::Cookie) -> String {
    let said = format!(
        "{}\t{}\t{}\t{}",
        cookie.value().unwrap_or_default(),
        cookie.expires().map_or(0, |expires| expires.to_unix()),
        cookie.is_secure(),
        cookie.is_http_only(),
    );
    glib::compute_checksum_for_string(glib::ChecksumType::Sha256, &said)
        .map(String::from)
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    const OLD: Option<&str> = Some("old");
    const NEW: Option<&str> = Some("new");

    #[test]
    fn only_a_uuid_names_a_folder() {
        assert_eq!(directories("../sessions"), None);
        assert!(directories("8c5d0f4e-8c0e-4f0c-9a53-0d0f1b0a7a11").is_some());
    }

    #[test]
    fn sign_ins_follow_both_ways() {
        // Signed in, renewed, then signed out in another tile.
        assert_eq!(merge(NEW, None, None, false, false), Step::ToTile);
        assert_eq!(merge(NEW, OLD, OLD, false, false), Step::ToTile);
        assert_eq!(merge(None, OLD, OLD, true, false), Step::ToTile);
        // Renewed, then signed out in this one.
        assert_eq!(merge(OLD, NEW, OLD, false, false), Step::ToShared);
        assert_eq!(merge(OLD, None, OLD, false, false), Step::ToShared);
        assert_eq!(merge(OLD, OLD, None, false, false), Step::Agree);
        assert_eq!(merge(None, None, OLD, false, false), Step::Agree);
    }

    #[test]
    fn the_shared_cookie_wins_when_both_changed() {
        assert_eq!(merge(NEW, Some("other"), OLD, true, false), Step::ToTile);
        assert_eq!(merge(NEW, Some("other"), None, true, false), Step::ToTile);
    }

    #[test]
    fn a_third_party_cookie_stays_in_the_tile() {
        assert_eq!(merge(None, NEW, None, false, false), Step::Leave);
        assert_eq!(merge(None, NEW, None, false, true), Step::Leave);
        // The page shown set it: the user signed in.
        assert_eq!(merge(None, NEW, None, true, false), Step::ToShared);
    }

    #[test]
    fn a_tile_that_lost_its_data_signs_out_nowhere() {
        assert_eq!(merge(OLD, None, OLD, false, true), Step::ToTile);
        // Nor once open, one that could not be given back: agreed on no more.
        assert_eq!(merge(OLD, None, None, false, false), Step::ToTile);
    }
}
