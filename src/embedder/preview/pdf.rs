//! A PDF's first pages, rendered by hayro.

use std::fs;
use std::io::Write;
use std::path::Path;

use hayro::hayro_interpret::InterpreterSettings;
use hayro::hayro_syntax::Pdf;
use hayro::vello_cpu::color::palette::css::WHITE;
use hayro::{render, PixmapSettings, RenderCache, RenderSettings};

use super::{Preview, RENDERED_IMAGE_SIZE};

/// Pages rendered for a preview.
pub const PAGE_LIMIT: usize = 8;

/// Prints a line naming a page just written, out of [page_count].
fn announce_page(file: &str, page_count: usize) {
    let line = serde_json::json!({ "page": file, "pageCount": page_count });
    let mut stdout = std::io::stdout().lock();
    let _ = writeln!(stdout, "{line}");
    let _ = stdout.flush();
}

pub fn preview(path: &Path, directory: &Path) -> Result<Preview, String> {
    let (pages, page_count) = render_pages(
        path,
        PAGE_LIMIT,
        RENDERED_IMAGE_SIZE,
        |index| {
            // Zero-padded, so the names sort in page order.
            let file = format!("page-{:02}.png", index + 1);
            let png = directory.join(&file);
            (file, png)
        },
        Some(announce_page),
    )?;
    Ok(Preview::Pages { pages, page_count })
}

/// The first page, [size] pixels on its long side, as `thumbnail.png`.
pub fn thumbnail(path: &Path, directory: &Path, size: u32) -> Result<Preview, String> {
    let (mut pages, _) = render_pages(
        path,
        1,
        size,
        |_| ("thumbnail.png".to_owned(), directory.join("thumbnail.png")),
        None,
    )?;
    Ok(match pages.pop() {
        Some(file) => Preview::Image { file },
        None => Preview::Nothing,
    })
}

/// Renders the first [limit] pages, [size] pixels on their long side, each to
/// the file [named] gives (its name, its path), announcing each to [announce]
/// with the page count. Answers the names and the page count.
fn render_pages(
    path: &Path,
    limit: usize,
    size: u32,
    named: impl Fn(usize) -> (String, std::path::PathBuf),
    announce: Option<fn(&str, usize)>,
) -> Result<(Vec<String>, usize), String> {
    let bytes = fs::read(path).map_err(|error| error.to_string())?;
    let pdf = Pdf::new(bytes).map_err(|error| format!("unreadable PDF: {error:?}"))?;
    let pages = pdf.pages();
    let cache = RenderCache::new();
    let settings = InterpreterSettings::default();
    let mut rendered = Vec::new();
    for (index, page) in pages.iter().take(limit).enumerate() {
        let (width, height) = page.render_dimensions();
        let scale = size as f32 / width.max(height).max(1.0);
        let pixmap = render(
            page,
            &cache,
            &settings,
            &RenderSettings::default(),
            &PixmapSettings {
                x_scale: scale,
                y_scale: scale,
                bg_color: WHITE,
            },
        );
        let png = pixmap
            .into_png()
            .map_err(|error| format!("unable to encode page {}: {error:?}", index + 1))?;
        let (file, destination) = named(index);
        fs::write(destination, png).map_err(|error| error.to_string())?;
        // Each page as soon as it is written: the shell shows the first one
        // while the next render.
        if let Some(announce) = announce {
            announce(&file, pages.len());
        }
        rendered.push(file);
    }
    Ok((rendered, pages.len()))
}

#[cfg(test)]
mod tests {
    use super::super::tests::temporary_directory;
    use super::*;

    /// A PDF of [pages] blank pages, its cross-reference table left for the
    /// reader to rebuild.
    fn pdf(pages: usize) -> String {
        let kids: Vec<String> = (0..pages)
            .map(|index| format!("{} 0 R", index + 3))
            .collect();
        let mut pdf = format!(
            "%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n\
             2 0 obj << /Type /Pages /Kids [{}] /Count {pages} >> endobj\n",
            kids.join(" ")
        );
        for index in 0..pages {
            pdf.push_str(&format!(
                "{} 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] >> endobj\n",
                index + 3
            ));
        }
        pdf.push_str("trailer << /Root 1 0 R >>\n%%EOF\n");
        pdf
    }

    #[test]
    fn renders_the_first_pages() {
        let directory = temporary_directory("pdf");
        let path = directory.join("paper.pdf");
        fs::write(&path, pdf(PAGE_LIMIT + 2)).unwrap();
        let Preview::Pages { pages, page_count } = preview(&path, &directory).unwrap() else {
            panic!("expected pages");
        };
        assert_eq!(page_count, PAGE_LIMIT + 2);
        assert_eq!(pages.len(), PAGE_LIMIT);
        assert_eq!(pages[0], "page-01.png");
        let image = fs::read(directory.join(&pages[0])).unwrap();
        // A 200 by 100 page, its long side rendered at the image size.
        let decoder = png::Decoder::new(std::io::Cursor::new(image));
        let info = decoder.read_info().unwrap().info().clone();
        assert_eq!(
            (info.width, info.height),
            (RENDERED_IMAGE_SIZE, RENDERED_IMAGE_SIZE / 2)
        );
    }

    #[test]
    fn the_thumbnail_is_the_first_page_small() {
        let directory = temporary_directory("pdf-thumbnail");
        let path = directory.join("paper.pdf");
        fs::write(&path, pdf(3)).unwrap();
        assert_eq!(
            thumbnail(&path, &directory, 256).unwrap(),
            Preview::Image {
                file: "thumbnail.png".to_owned()
            }
        );
        let image = fs::read(directory.join("thumbnail.png")).unwrap();
        let decoder = png::Decoder::new(std::io::Cursor::new(image));
        let info = decoder.read_info().unwrap().info().clone();
        assert_eq!((info.width, info.height), (256, 128));
        // Only it: no page is announced or written besides.
        assert!(!directory.join("page-01.png").exists());
    }

    #[test]
    fn a_damaged_pdf_is_an_error() {
        let directory = temporary_directory("damaged-pdf");
        let path = directory.join("broken.pdf");
        fs::write(&path, "not a pdf").unwrap();
        assert!(preview(&path, &directory).is_err());
    }
}
