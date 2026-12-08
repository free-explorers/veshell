//! Images Flutter cannot decode (TIFF, TGA), converted to PNG.

use std::path::Path;

use image::imageops::FilterType;

use super::{write_png, Preview, RENDERED_IMAGE_SIZE};

pub fn preview(path: &Path, directory: &Path) -> Result<Preview, String> {
    convert(path, directory, RENDERED_IMAGE_SIZE, "image.png")
}

/// The image, at most [size] pixels on its long side, as the PNG [file].
pub fn convert(path: &Path, directory: &Path, size: u32, file: &str) -> Result<Preview, String> {
    let image = image::ImageReader::open(path)
        .map_err(|error| error.to_string())?
        .with_guessed_format()
        .map_err(|error| error.to_string())?
        .decode()
        .map_err(|error| error.to_string())?;
    let image = if image.width().max(image.height()) > size {
        image.resize(size, size, FilterType::Triangle)
    } else {
        image
    };
    let rgba = image.to_rgba8();
    write_png(
        &directory.join(file),
        rgba.width(),
        rgba.height(),
        rgba.as_raw(),
    )?;
    Ok(Preview::Image {
        file: file.to_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::super::tests::temporary_directory;
    use super::*;

    #[test]
    fn a_large_tiff_becomes_a_smaller_png() {
        let directory = temporary_directory("tiff");
        let path = directory.join("scan.tiff");
        image::RgbImage::from_pixel(2400, 1200, image::Rgb([200, 10, 10]))
            .save(&path)
            .unwrap();
        assert_eq!(
            preview(&path, &directory).unwrap(),
            Preview::Image {
                file: "image.png".to_owned()
            }
        );
        let decoder = png::Decoder::new(std::io::BufReader::new(
            std::fs::File::open(directory.join("image.png")).unwrap(),
        ));
        let info = decoder.read_info().unwrap().info().clone();
        assert_eq!((info.width, info.height), (1200, 600));
    }
}
