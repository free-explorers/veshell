//! A page's large icon, for its tile's placeholder and the launcher: the
//! favicon WebKit gives is made for a tab (16 or 32 pixels), while most sites
//! also name a scalable or a large one. An SVG icon comes first, then the
//! largest picture of at least [`MIN_SIZE`] pixels: `apple-touch-icon`, an
//! `icon` of a declared size, or one of the web app manifest's icons.

use std::cell::RefCell;
use std::collections::HashMap;

use gtk4::prelude::*;
use gtk4::{gdk, glib};
use serde::Deserialize;
use soup::prelude::*;

/// The smallest picture worth more than the favicon.
pub const MIN_SIZE: u32 = 96;

/// The size a favicon is best at.
const FAVICON_SIZE: u32 = 32;

/// The most bytes an icon or a manifest is read for.
const MAX_BYTES: usize = 2 * 1024 * 1024;

/// The size an `apple-touch-icon` has when it declares none.
const APPLE_TOUCH_SIZE: u32 = 180;

/// An icon a page or its manifest names.
#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct IconLink {
    /// Its absolute address.
    pub url: String,
    /// `sizes`, as written (`32x32 64x64`, `any`).
    pub sizes: String,
    /// Its MIME type, as declared.
    #[serde(rename = "type")]
    pub mime: String,
    /// `rel`, lowercase (`icon`, `apple-touch-icon`); empty in a manifest.
    pub rel: String,
}

impl IconLink {
    fn is_svg(&self) -> bool {
        self.mime.contains("svg") || path_of(&self.url).ends_with(".svg")
    }

    /// Its largest declared size; an `apple-touch-icon`'s is 180 without one.
    fn size(&self) -> Option<u32> {
        let declared = self
            .sizes
            .split_whitespace()
            .filter_map(|size| {
                let (width, height) = size
                    .to_ascii_lowercase()
                    .split_once('x')
                    .map(|(w, h)| (w.parse::<u32>().ok(), h.parse::<u32>().ok()))?;
                Some(width?.min(height?))
            })
            .max();
        declared.or_else(|| {
            self.rel
                .contains("apple-touch-icon")
                .then_some(APPLE_TOUCH_SIZE)
        })
    }
}

/// [url] without its query and fragment, lowercase.
fn path_of(url: &str) -> String {
    url.split(['?', '#'])
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase()
}

/// The icons worth trying, best first: the scalable ones, then the pictures
/// of at least [`MIN_SIZE`] pixels, largest first. Only `http`, `https` and
/// `data` addresses, each once.
pub fn candidates(links: &[IconLink]) -> Vec<String> {
    let usable = |link: &&IconLink| {
        let url = link.url.to_ascii_lowercase();
        url.starts_with("https:") || url.starts_with("http:") || url.starts_with("data:")
    };
    let mut scalable = Vec::new();
    let mut pictures = Vec::new();
    for link in links.iter().filter(usable) {
        if link.is_svg() {
            scalable.push(link.url.clone());
        } else if let Some(size) = link.size().filter(|size| *size >= MIN_SIZE) {
            pictures.push((size, link.url.clone()));
        }
    }
    // Stable: of two of the same size, the page's own order.
    pictures.sort_by_key(|(size, _)| std::cmp::Reverse(*size));
    let mut seen = std::collections::HashSet::new();
    scalable
        .into_iter()
        .chain(pictures.into_iter().map(|(_, url)| url))
        .filter(|url| seen.insert(url.clone()))
        .collect()
}

/// The addresses of the favicons [links] name, best first: the pictures, as
/// WebKit, which reads no SVG, takes them, from the smallest of at least
/// [`FAVICON_SIZE`] pixels (one of no declared size counts as that), then the
/// scalable ones. No `data` address: a page that draws its icon changes it
/// endlessly.
fn favicon_candidates(links: &[IconLink]) -> Vec<String> {
    let mut icons: Vec<_> = links
        .iter()
        .filter(|link| link.rel.split_whitespace().any(|rel| rel == "icon"))
        .filter(|link| {
            let url = link.url.to_ascii_lowercase();
            url.starts_with("https:") || url.starts_with("http:")
        })
        .collect();
    icons.sort_by_key(|link| {
        let size = link.size().unwrap_or(FAVICON_SIZE);
        (
            link.is_svg(),
            size < FAVICON_SIZE,
            size.abs_diff(FAVICON_SIZE),
        )
    });
    icons.into_iter().map(|link| link.url.clone()).collect()
}

/// The icons of the web app manifest [body], read at [base]: their addresses
/// resolved against it. Only those for any use (`purpose` `any`, or none): a
/// maskable or monochrome icon is drawn for another frame.
pub fn manifest_icons(body: &[u8], base: &str) -> Vec<IconLink> {
    #[derive(Deserialize)]
    struct Manifest {
        #[serde(default)]
        icons: Vec<ManifestIcon>,
    }
    #[derive(Deserialize)]
    struct ManifestIcon {
        src: String,
        #[serde(default)]
        sizes: String,
        #[serde(default, rename = "type")]
        mime: String,
        #[serde(default)]
        purpose: String,
    }
    let Ok(manifest) = serde_json::from_slice::<Manifest>(body) else {
        return Vec::new();
    };
    manifest
        .icons
        .into_iter()
        .filter(|icon| {
            icon.purpose.is_empty() || icon.purpose.split_whitespace().any(|use_| use_ == "any")
        })
        .filter_map(|icon| {
            let url = glib::Uri::resolve_relative(Some(base), &icon.src, glib::UriFlags::NONE)
                .ok()?
                .to_string();
            Some(IconLink {
                url,
                sizes: icon.sizes,
                mime: icon.mime,
                rel: String::new(),
            })
        })
        .collect()
}

/// Whether [bytes] are an SVG document.
fn is_svg_document(bytes: &[u8]) -> bool {
    let head = &bytes[..bytes.len().min(4096)];
    String::from_utf8_lossy(head)
        .to_ascii_lowercase()
        .contains("<svg")
}

/// Fetches and keeps the pages' large icons, once per address while the
/// helper runs.
pub struct PageIcons {
    session: soup::Session,
    /// By icon address: the saved file, or `None` when it is no icon.
    icons: RefCell<HashMap<String, Option<String>>>,
    /// By favicon address, of any size: the same.
    favicons: RefCell<HashMap<String, Option<String>>>,
    /// By manifest address: its icons.
    manifests: RefCell<HashMap<String, Vec<IconLink>>>,
}

impl PageIcons {
    pub fn new() -> Self {
        Self {
            session: soup::Session::builder().timeout(15).build(),
            icons: RefCell::default(),
            favicons: RefCell::default(),
            manifests: RefCell::default(),
        }
    }

    /// The best of [links] and [manifest]'s icons, saved in the user's
    /// cache: its path, or `None` when none is better than the favicon.
    pub async fn icon(&self, links: Vec<IconLink>, manifest: &str) -> Option<String> {
        let mut links = links;
        if !manifest.is_empty() {
            links.extend(self.manifest(manifest).await);
        }
        self.first(&self.icons, candidates(&links), MIN_SIZE).await
    }

    /// The favicon [links] name, saved in the user's cache: its path.
    pub async fn favicon(&self, links: &[IconLink]) -> Option<String> {
        self.first(&self.favicons, favicon_candidates(links), 1)
            .await
    }

    /// The first of [urls] that is an icon of at least [min_size] pixels, each
    /// fetched once, as [known] keeps it.
    async fn first(
        &self,
        known: &RefCell<HashMap<String, Option<String>>>,
        urls: Vec<String>,
        min_size: u32,
    ) -> Option<String> {
        for url in urls {
            let fetched = known.borrow().get(&url).cloned();
            let saved = match fetched {
                Some(saved) => saved,
                None => {
                    let saved = self.fetch_icon(&url, min_size).await;
                    known.borrow_mut().insert(url, saved.clone());
                    saved
                }
            };
            if saved.is_some() {
                return saved;
            }
        }
        None
    }

    async fn manifest(&self, url: &str) -> Vec<IconLink> {
        if let Some(icons) = self.manifests.borrow().get(url) {
            return icons.clone();
        }
        let icons = match self.get(url).await {
            Some(body) => manifest_icons(&body, url),
            None => Vec::new(),
        };
        self.manifests
            .borrow_mut()
            .insert(url.to_owned(), icons.clone());
        icons
    }

    /// The icon at [url], checked and saved: an SVG document as it is, a
    /// picture of at least [min_size] pixels as a PNG.
    async fn fetch_icon(&self, url: &str, min_size: u32) -> Option<String> {
        let bytes = self.get(url).await?;
        if is_svg_document(&bytes) {
            return save(&bytes, "svg");
        }
        let texture = gdk::Texture::from_bytes(&glib::Bytes::from(&bytes[..])).ok()?;
        if (texture.width().min(texture.height()) as u32) < min_size {
            return None;
        }
        save(texture.save_to_png_bytes().as_ref(), "png")
    }

    /// The body at [url], if it answers 200 with no more than [`MAX_BYTES`].
    async fn get(&self, url: &str) -> Option<Vec<u8>> {
        if url.starts_with("data:") {
            return data_url(url).filter(|bytes| bytes.len() <= MAX_BYTES);
        }
        let message = soup::Message::new("GET", url).ok()?;
        let body = self
            .session
            .send_and_read_future(&message, glib::Priority::LOW)
            .await
            .ok()?;
        (message.status_code() == 200 && body.len() <= MAX_BYTES).then(|| body.to_vec())
    }
}

/// The bytes of the `data:` address [url] (base64 or percent-encoded).
fn data_url(url: &str) -> Option<Vec<u8>> {
    let (header, data) = url.strip_prefix("data:")?.split_once(',')?;
    if header.ends_with(";base64") {
        glib::base64_decode(data).into()
    } else {
        Some(glib::Uri::unescape_bytes(data, None).ok()?.to_vec())
    }
}

/// Saves [bytes] in the user's cache, next to the favicons, named after their
/// content with [extension]; answers the path.
pub(super) fn save(bytes: &[u8], extension: &str) -> Option<String> {
    use std::hash::{Hash, Hasher};

    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    bytes.hash(&mut hasher);
    let directory = crate::private_files::cache_directory()?.join("favicons");
    let path = directory.join(format!("{:016x}.{extension}", hasher.finish()));
    if !path.exists() {
        std::fs::create_dir_all(&directory).ok()?;
        // Written aside, then moved: the shell never reads half a file.
        let partial = path.with_extension(format!("{extension}.partial"));
        std::fs::write(&partial, bytes).ok()?;
        std::fs::rename(&partial, &path).ok()?;
    }
    path.to_str().map(str::to_owned)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn link(url: &str, rel: &str, sizes: &str, mime: &str) -> IconLink {
        IconLink {
            url: url.into(),
            rel: rel.into(),
            sizes: sizes.into(),
            mime: mime.into(),
        }
    }

    #[test]
    fn svg_comes_first_then_the_largest_picture() {
        let links = [
            link("https://a.org/favicon.ico", "icon", "", ""),
            link("https://a.org/32.png", "icon", "32x32", "image/png"),
            link("https://a.org/touch.png", "apple-touch-icon", "", ""),
            link("https://a.org/512.png", "", "512x512", "image/png"),
            link("https://a.org/logo.svg?v=2", "icon", "", ""),
        ];
        assert_eq!(
            candidates(&links),
            [
                "https://a.org/logo.svg?v=2",
                "https://a.org/512.png",
                "https://a.org/touch.png",
            ]
        );
    }

    #[test]
    fn a_svg_is_known_by_its_type_too() {
        let links = [link("https://a.org/icon", "icon", "any", "image/svg+xml")];
        assert_eq!(candidates(&links), ["https://a.org/icon"]);
    }

    #[test]
    fn small_or_unsized_pictures_are_no_better_than_the_favicon() {
        let links = [
            link("https://a.org/64.png", "icon", "16x16 64x64", ""),
            link("https://a.org/favicon.png", "icon", "", ""),
            link("javascript:x", "icon", "512x512", ""),
        ];
        assert!(candidates(&links).is_empty());
    }

    #[test]
    fn a_favicon_is_a_picture_near_its_size_first() {
        let links = [
            link("https://a.org/icon.svg", "icon", "any", "image/svg+xml"),
            link("https://a.org/16.png", "icon", "16x16", ""),
            link("https://a.org/192.png", "icon", "192x192", ""),
            link("https://a.org/favicon.png", "alternate icon", "", ""),
            link("https://a.org/touch.png", "apple-touch-icon", "", ""),
            link("data:image/png;base64,aGk=", "icon", "", ""),
        ];
        assert_eq!(
            favicon_candidates(&links),
            [
                "https://a.org/favicon.png",
                "https://a.org/192.png",
                "https://a.org/16.png",
                "https://a.org/icon.svg",
            ]
        );
    }

    #[test]
    fn manifest_icons_resolve_and_skip_maskable_ones() {
        let body = br#"{"icons":[
            {"src":"/i/192.png","sizes":"192x192","type":"image/png"},
            {"src":"512.png","sizes":"512x512","purpose":"maskable"},
            {"src":"https://cdn.org/256.png","sizes":"256x256","purpose":"any maskable"}
        ]}"#;
        let icons = manifest_icons(body, "https://a.org/app/manifest.json");
        let urls: Vec<_> = icons.iter().map(|icon| icon.url.as_str()).collect();
        assert_eq!(urls, ["https://a.org/i/192.png", "https://cdn.org/256.png"]);
        assert_eq!(
            candidates(&icons),
            ["https://cdn.org/256.png", "https://a.org/i/192.png"]
        );
    }

    #[test]
    fn a_svg_document_is_known_by_its_content() {
        assert!(is_svg_document(
            b"<?xml version=\"1.0\"?>\n<!-- x -->\n<SVG xmlns=\"\"></SVG>"
        ));
        assert!(!is_svg_document(b"\x89PNG\r\n\x1a\n"));
    }

    #[test]
    fn data_urls_are_decoded() {
        assert_eq!(data_url("data:image/svg+xml,%3Csvg%3E").unwrap(), b"<svg>");
        assert_eq!(data_url("data:image/png;base64,aGk=").unwrap(), b"hi");
    }
}
