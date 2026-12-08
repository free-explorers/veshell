//! An archive's first entries: zip, 7z, and tar plain or compressed.

use std::fs::File;
use std::io::{BufReader, Read};
use std::path::Path;

use super::Preview;

/// Entries listed in a preview.
pub const ENTRY_LIMIT: usize = 1000;

pub fn preview(path: &Path) -> Result<Preview, String> {
    let name = path
        .file_name()
        .map(|name| name.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    let mut entries = Vec::new();
    let complete = if ends_with_any(&name, &[".zip", ".jar", ".apk"]) {
        list_zip(path, &mut entries)?
    } else if name.ends_with(".7z") {
        list_7z(path, &mut entries)?
    } else {
        let file = BufReader::new(File::open(path).map_err(|error| error.to_string())?);
        let reader: Box<dyn Read> = if ends_with_any(&name, &[".tar.gz", ".tgz"]) {
            Box::new(flate2::read::MultiGzDecoder::new(file))
        } else if ends_with_any(&name, &[".tar.bz2", ".tbz", ".tbz2"]) {
            Box::new(bzip2::read::MultiBzDecoder::new(file))
        } else if ends_with_any(&name, &[".tar.xz", ".txz"]) {
            Box::new(lzma_rust2::XzReader::new(file, true))
        } else if ends_with_any(&name, &[".tar.zst", ".tzst"]) {
            Box::new(
                ruzstd::decoding::StreamingDecoder::new(file).map_err(|error| error.to_string())?,
            )
        } else {
            Box::new(file)
        };
        list_tar(reader, &mut entries)?
    };
    Ok(Preview::Archive {
        entries,
        is_truncated: !complete,
    })
}

fn ends_with_any(name: &str, suffixes: &[&str]) -> bool {
    suffixes.iter().any(|suffix| name.ends_with(suffix))
}

/// Adds [entry] to [entries], answering false once the limit is reached.
fn push(entries: &mut Vec<String>, entry: String) -> bool {
    if entries.len() == ENTRY_LIMIT {
        return false;
    }
    entries.push(entry);
    true
}

/// Lists the central directory only: no entry is decompressed.
fn list_zip(path: &Path, entries: &mut Vec<String>) -> Result<bool, String> {
    let file = File::open(path).map_err(|error| error.to_string())?;
    let archive = zip::ZipArchive::new(BufReader::new(file)).map_err(|error| error.to_string())?;
    for name in archive.file_names() {
        let name = name.map_err(|error| error.to_string())?;
        if !push(entries, name.into_owned()) {
            return Ok(false);
        }
    }
    // The central directory's order is the archive's, not sorted.
    Ok(true)
}

fn list_7z(path: &Path, entries: &mut Vec<String>) -> Result<bool, String> {
    let mut file = File::open(path).map_err(|error| error.to_string())?;
    let archive = sevenz_rust2::Archive::read(&mut file, &sevenz_rust2::Password::empty())
        .map_err(|error| error.to_string())?;
    for entry in &archive.files {
        let name = if entry.is_directory {
            format!("{}/", entry.name)
        } else {
            entry.name.clone()
        };
        if !push(entries, name) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Reads the tar headers in order, skipping the entries' data.
fn list_tar(reader: Box<dyn Read>, entries: &mut Vec<String>) -> Result<bool, String> {
    let mut archive = tar::Archive::new(reader);
    for entry in archive.entries().map_err(|error| error.to_string())? {
        let entry = entry.map_err(|error| error.to_string())?;
        let path = entry.path().map_err(|error| error.to_string())?;
        let mut name = path.to_string_lossy().into_owned();
        if entry.header().entry_type().is_dir() && !name.ends_with('/') {
            name.push('/');
        }
        if !push(entries, name) {
            return Ok(false);
        }
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use super::super::tests::temporary_directory;
    use super::*;

    fn tarball(directory: &Path) -> Vec<u8> {
        let mut builder = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_entry_type(tar::EntryType::Directory);
        header.set_size(0);
        header.set_mode(0o755);
        builder
            .append_data(&mut header, "docs/", std::io::empty())
            .unwrap();
        let mut header = tar::Header::new_gnu();
        header.set_size(5);
        header.set_mode(0o644);
        builder
            .append_data(&mut header, "docs/a.txt", &b"hello"[..])
            .unwrap();
        let _ = directory;
        builder.into_inner().unwrap()
    }

    #[test]
    fn lists_a_compressed_tarball() {
        let directory = temporary_directory("tarball");
        let path = directory.join("bundle.tar.gz");
        let mut encoder =
            flate2::write::GzEncoder::new(File::create(&path).unwrap(), Default::default());
        encoder.write_all(&tarball(&directory)).unwrap();
        encoder.finish().unwrap();
        assert_eq!(
            preview(&path).unwrap(),
            Preview::Archive {
                entries: vec!["docs/".to_owned(), "docs/a.txt".to_owned()],
                is_truncated: false,
            }
        );
    }

    #[test]
    fn lists_a_zip_without_decompressing() {
        let directory = temporary_directory("zip");
        let path = directory.join("bundle.zip");
        let mut writer = zip::ZipWriter::new(File::create(&path).unwrap());
        let options = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        writer.add_directory("docs/", options).unwrap();
        writer.start_file("docs/a.txt", options).unwrap();
        writer.write_all(b"hello").unwrap();
        writer.finish().unwrap();
        assert_eq!(
            preview(&path).unwrap(),
            Preview::Archive {
                entries: vec!["docs/".to_owned(), "docs/a.txt".to_owned()],
                is_truncated: false,
            }
        );
    }

    #[test]
    fn a_damaged_archive_is_an_error() {
        let directory = temporary_directory("damaged");
        let path = directory.join("broken.zip");
        std::fs::write(&path, b"not a zip").unwrap();
        assert!(preview(&path).is_err());
    }
}
