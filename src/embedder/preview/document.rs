//! Documents (office, OpenDocument, RTF, EPUB) as Markdown, through anydoc.

use std::fs;
use std::path::Path;

use super::Preview;

/// Markdown kept for a preview: the start of a long document.
const MARKDOWN_LIMIT: usize = 1024 * 1024;

pub fn preview(path: &Path, directory: &Path) -> Result<Preview, String> {
    let mut markdown = anydoc::to_markdown(path).map_err(|error| error.to_string())?;
    if markdown.trim().is_empty() {
        return Ok(Preview::Nothing);
    }
    let is_truncated = markdown.len() > MARKDOWN_LIMIT;
    if is_truncated {
        let mut end = MARKDOWN_LIMIT;
        while !markdown.is_char_boundary(end) {
            end -= 1;
        }
        markdown.truncate(end);
    }
    let file = "document.md";
    fs::write(directory.join(file), markdown).map_err(|error| error.to_string())?;
    Ok(Preview::Markdown {
        file: file.to_owned(),
        is_truncated,
    })
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use super::super::tests::temporary_directory;
    use super::*;

    /// A one-paragraph DOCX, built part by part.
    fn docx(path: &Path, text: &str) {
        let mut zip = zip::ZipWriter::new(fs::File::create(path).unwrap());
        let options = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        let parts = [
            (
                "[Content_Types].xml",
                r#"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>"#.to_owned(),
            ),
            (
                "_rels/.rels",
                r#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>"#.to_owned(),
            ),
            (
                "word/document.xml",
                format!(
                    r#"<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>{text}</w:t></w:r></w:p></w:body></w:document>"#
                ),
            ),
        ];
        for (name, content) in parts {
            zip.start_file(name, options).unwrap();
            zip.write_all(content.as_bytes()).unwrap();
        }
        zip.finish().unwrap();
    }

    #[test]
    fn a_document_becomes_markdown() {
        let directory = temporary_directory("docx");
        let path = directory.join("letter.docx");
        docx(&path, "Hello from a letter");
        let preview = preview(&path, &directory).unwrap();
        let Preview::Markdown { file, is_truncated } = preview else {
            panic!("expected Markdown, got {preview:?}");
        };
        assert!(!is_truncated);
        let markdown = fs::read_to_string(directory.join(file)).unwrap();
        assert!(markdown.contains("Hello from a letter"), "{markdown}");
    }

    #[test]
    fn a_document_without_text_shows_nothing() {
        let directory = temporary_directory("empty-docx");
        let path = directory.join("empty.docx");
        docx(&path, "");
        assert_eq!(preview(&path, &directory).unwrap(), Preview::Nothing);
    }
}
