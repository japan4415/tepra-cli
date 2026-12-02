use crate::{
    error::{AppError, Result},
    sr_mk2::PNG_PPM_360DPI,
};
use clap::ValueEnum;
use image::{DynamicImage, ImageReader, Rgb, RgbImage, imageops};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{Cursor, Read},
    path::Path,
};

pub const DPI: u32 = 360;
pub const HEAD_DOTS: u32 = 256;
pub const MAX_FILE_BYTES: u64 = 20 * 1024 * 1024;
pub const MAX_PIXELS: u64 = 40_000_000;
pub const MAX_WORK_BYTES: u64 = 256 * 1024 * 1024;

#[derive(Clone, Copy, Debug, Serialize, Deserialize, ValueEnum, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum Fit {
    Contain,
    Cover,
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, ValueEnum, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum Dither {
    Threshold,
    FloydSteinberg,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RenderOptions {
    pub content_length_mm: f64,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub padding_right_mm: f64,
    pub fit: Fit,
    pub dither: Dither,
    pub threshold: u8,
}
fn is_zero(value: &f64) -> bool {
    *value == 0.0
}
#[derive(Debug)]
pub struct Rendered {
    pub png_bytes: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub source_sha256: String,
    pub options: RenderOptions,
}
pub fn sha256(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    let digest = Sha256::digest(bytes);
    let mut out = String::with_capacity(digest.len() * 2);
    for b in digest {
        let _ = write!(out, "{b:02x}");
    }
    out
}
const MAX_LENGTH_NM: u64 = 1_000_000_000;
const NM_PER_INCH: u64 = 25_400_000;

/// Convert a non-negative length of at most 1000 mm to whole nanometres. Decimal input with
/// up to six fractional digits converts exactly, so the dot rounding below is exact.
fn nanometres(mm: f64) -> u64 {
    debug_assert!((0.0..=1000.0).contains(&mm));
    (mm * 1_000_000.0).round() as u64
}

/// Round to the nearest dot, an exact half rounding up. Floating point `mm * 360 / 25.4`
/// rounded some exact half-dot lengths down and others up (16.1925 mm gave 229, 0.3175 mm
/// gave 5). Proved equal to the Lean specification in `mmToDots_eq_nanometres`.
fn dots_from_nanometres(nm: u64) -> u64 {
    (nm * 2 * u64::from(DPI) + NM_PER_INCH) / (2 * NM_PER_INCH)
}

pub fn width_for_length(mm: f64) -> Result<u32> {
    if !mm.is_finite() || mm <= 0.0 || mm > 1000.0 || nanometres(mm) > MAX_LENGTH_NM {
        return Err(AppError::invalid(
            "content length must be greater than 0 and at most 1000 mm",
        ));
    }
    let dots = dots_from_nanometres(nanometres(mm));
    if dots < 1 {
        return Err(AppError::invalid("content length rounds to zero dots"));
    }
    Ok(dots as u32)
}
fn widths(options: &RenderOptions) -> Result<(u32, u32)> {
    let content_width = width_for_length(options.content_length_mm)?;
    if !options.padding_right_mm.is_finite() || options.padding_right_mm < 0.0 {
        return Err(AppError::invalid(
            "right padding must be finite and non-negative",
        ));
    }
    // Compare the sum in whole nanometres: summing floats can cross 1000 mm by rounding.
    if options.padding_right_mm > 1000.0
        || nanometres(options.content_length_mm) + nanometres(options.padding_right_mm)
            > MAX_LENGTH_NM
    {
        return Err(AppError::invalid(
            "content length plus right padding must be at most 1000 mm",
        ));
    }
    let output_width =
        content_width + dots_from_nanometres(nanometres(options.padding_right_mm)) as u32;
    Ok((content_width, output_width))
}
pub fn width_with_padding(options: &RenderOptions) -> Result<u32> {
    widths(options).map(|(_, output_width)| output_width)
}
pub fn render(input: &Path, options: &RenderOptions) -> Result<Rendered> {
    let (width, output_width) = widths(options)?;
    let file = fs::File::open(input)
        .map_err(|e| AppError::invalid(format!("cannot read input PNG: {e}")))?;
    let capacity = file
        .metadata()
        .map(|m| m.len().min(MAX_FILE_BYTES) as usize)
        .unwrap_or(0);
    let mut data = Vec::with_capacity(capacity);
    file.take(MAX_FILE_BYTES + 1)
        .read_to_end(&mut data)
        .map_err(|e| AppError::invalid(format!("cannot read input PNG: {e}")))?;
    if data.len() as u64 > MAX_FILE_BYTES {
        return Err(AppError::invalid("input exceeds 20 MiB"));
    }
    if !data.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Err(AppError::invalid("input must be PNG"));
    }
    let reader = ImageReader::with_format(Cursor::new(&data), image::ImageFormat::Png);
    let (iw, ih) = reader
        .into_dimensions()
        .map_err(|e| AppError::invalid(format!("invalid PNG: {e}")))?;
    let pixels = u64::from(iw) * u64::from(ih);
    if iw == 0 || ih == 0 || pixels > MAX_PIXELS {
        return Err(AppError::invalid("PNG dimensions exceed limit"));
    }
    let out_pixels = u64::from(output_width) * u64::from(HEAD_DOTS);
    let scale = match options.fit {
        Fit::Contain => {
            (f64::from(width) / f64::from(iw)).min(f64::from(HEAD_DOTS) / f64::from(ih))
        }
        Fit::Cover => (f64::from(width) / f64::from(iw)).max(f64::from(HEAD_DOTS) / f64::from(ih)),
    };
    let scaled = |dimension: u32| -> u64 {
        let value = f64::from(dimension) * scale;
        match options.fit {
            Fit::Contain => value.round().max(1.0) as u64,
            Fit::Cover => value.ceil().max(1.0) as u64,
        }
    };
    let (resize_width, resize_height) = (scaled(iw), scaled(ih));
    // image's Lanczos resizer creates an RGBA f32 intermediate of input width
    // by output height; include it even when the final output is much smaller.
    if pixels
        .saturating_mul(16)
        .saturating_add(out_pixels.saturating_mul(20))
        .saturating_add(resize_width.saturating_mul(resize_height).saturating_mul(3))
        .saturating_add(
            u64::from(iw)
                .saturating_mul(resize_height)
                .saturating_mul(16),
        )
        .saturating_add(data.len() as u64)
        > MAX_WORK_BYTES
        || resize_width > u64::from(u32::MAX)
        || resize_height > u64::from(u32::MAX)
    {
        return Err(AppError::invalid(
            "PNG conversion exceeds 256 MiB work limit",
        ));
    }
    let mut reader = ImageReader::with_format(Cursor::new(&data), image::ImageFormat::Png);
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(MAX_WORK_BYTES);
    reader.limits(limits);
    let decoded = reader
        .decode()
        .map_err(|e| AppError::invalid(format!("cannot decode PNG: {e}")))?;
    let rgb = match decoded {
        DynamicImage::ImageRgb8(img) => img,
        DynamicImage::ImageLuma8(_)
        | DynamicImage::ImageRgb16(_)
        | DynamicImage::ImageLuma16(_) => decoded.to_rgb8(),
        other => {
            let rgba = other.into_rgba8();
            let mut out = vec![0u8; (iw as usize) * (ih as usize) * 3];
            for (src, dst) in rgba
                .as_raw()
                .as_chunks::<4>()
                .0
                .iter()
                .zip(out.as_chunks_mut::<3>().0.iter_mut())
            {
                let a = u32::from(src[3]);
                if a == 255 {
                    dst.copy_from_slice(&src[..3]);
                } else if a == 0 {
                    *dst = [255, 255, 255];
                } else {
                    let inv = 255 * (255 - a) + 127;
                    dst[0] = ((u32::from(src[0]) * a + inv) / 255) as u8;
                    dst[1] = ((u32::from(src[1]) * a + inv) / 255) as u8;
                    dst[2] = ((u32::from(src[2]) * a + inv) / 255) as u8;
                }
            }
            RgbImage::from_raw(iw, ih, out).expect("RGB buffer matches decoded dimensions")
        }
    };
    let canvas = match options.fit {
        Fit::Contain => {
            let mut canvas = RgbImage::from_pixel(width, HEAD_DOTS, Rgb([255, 255, 255]));
            let w = (resize_width as u32).min(width);
            let h = (resize_height as u32).min(HEAD_DOTS);
            let resized = imageops::resize(&rgb, w, h, imageops::FilterType::Lanczos3);
            imageops::replace(
                &mut canvas,
                &resized,
                i64::from((width - w) / 2),
                i64::from((HEAD_DOTS - h) / 2),
            );
            canvas
        }
        Fit::Cover => {
            let w = (resize_width as u32).max(width);
            let h = (resize_height as u32).max(HEAD_DOTS);
            let resized = imageops::resize(&rgb, w, h, imageops::FilterType::Lanczos3);
            imageops::crop_imm(
                &resized,
                (w - width) / 2,
                (h - HEAD_DOTS) / 2,
                width,
                HEAD_DOTS,
            )
            .to_image()
        }
    };
    // Pre-allocate with white padding on the right; dithering only writes 0..width
    // so neither resampling nor error diffusion affects the padded region.
    let mut mono = vec![255u8; out_pixels as usize];
    let w = width as usize;
    let out_w = output_width as usize;
    let threshold = f32::from(options.threshold);
    match options.dither {
        Dither::Threshold => {
            for (src_row, dst_row) in canvas
                .as_raw()
                .chunks_exact(w * 3)
                .zip(mono.chunks_exact_mut(out_w))
            {
                for (px, dst) in src_row.as_chunks::<3>().0.iter().zip(&mut dst_row[..w]) {
                    let luma = (0.2126 * f32::from(px[0])
                        + 0.7152 * f32::from(px[1])
                        + 0.0722 * f32::from(px[2]))
                    .clamp(0.0, 255.0);
                    *dst = if luma < threshold { 0 } else { 255 };
                }
            }
        }
        Dither::FloydSteinberg => {
            let mut gray: Vec<f32> = canvas
                .as_raw()
                .as_chunks::<3>()
                .0
                .iter()
                .map(|p| {
                    0.2126 * f32::from(p[0]) + 0.7152 * f32::from(p[1]) + 0.0722 * f32::from(p[2])
                })
                .collect();
            for y in 0..HEAD_DOTS as usize {
                let dst_row = &mut mono[y * out_w..y * out_w + w];
                for (x, dst) in dst_row.iter_mut().enumerate() {
                    let i = y * w + x;
                    let old = gray[i].clamp(0.0, 255.0);
                    let value = if old < threshold { 0 } else { 255 };
                    *dst = value;
                    let e = old - f32::from(value);
                    if x + 1 < w {
                        gray[i + 1] += e * 7.0 / 16.0;
                    }
                    if y + 1 < HEAD_DOTS as usize {
                        if x > 0 {
                            gray[i + w - 1] += e * 3.0 / 16.0;
                        }
                        gray[i + w] += e * 5.0 / 16.0;
                        if x + 1 < w {
                            gray[i + w + 1] += e / 16.0;
                        }
                    }
                }
            }
        }
    }
    let mut png_bytes = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut png_bytes, output_width, HEAD_DOTS);
        encoder.set_color(png::ColorType::Grayscale);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_pixel_dims(Some(png::PixelDimensions {
            xppu: PNG_PPM_360DPI,
            yppu: PNG_PPM_360DPI,
            unit: png::Unit::Meter,
        }));
        let mut writer = encoder
            .write_header()
            .map_err(|e| AppError::invalid(format!("PNG encoding failed: {e}")))?;
        writer
            .write_image_data(&mono)
            .map_err(|e| AppError::invalid(format!("PNG encoding failed: {e}")))?;
    }
    Ok(Rendered {
        png_bytes,
        width: output_width,
        height: HEAD_DOTS,
        source_sha256: sha256(&data),
        options: options.clone(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_formats_lowercase_hex() {
        assert_eq!(
            sha256(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    // Found by the Lean differential test: odd multiples of 0.3175 mm are exact half dots,
    // and floating point rounded some of them down (16.1925 mm = 229.5 dots gave 229).
    #[test]
    fn exact_half_dots_round_up_consistently() {
        assert_eq!(width_for_length(0.3175).unwrap(), 5);
        assert_eq!(width_for_length(16.1925).unwrap(), 230);
        assert_eq!(width_for_length(17.4625).unwrap(), 248);
        assert_eq!(width_for_length(33.9725).unwrap(), 482);
        let options = RenderOptions {
            content_length_mm: 10.0,
            padding_right_mm: 16.1925,
            fit: Fit::Contain,
            dither: Dither::Threshold,
            threshold: 128,
        };
        assert_eq!(widths(&options).unwrap(), (142, 372));
    }

    #[test]
    fn total_length_limit_is_exact_for_decimal_input() {
        let options = |content: f64, padding: f64| RenderOptions {
            content_length_mm: content,
            padding_right_mm: padding,
            fit: Fit::Contain,
            dither: Dither::Threshold,
            threshold: 128,
        };
        assert!(widths(&options(999.9, 0.1)).is_ok());
        assert!(widths(&options(999.99, 0.01)).is_ok());
        assert!(widths(&options(999.99, 0.0101)).is_err());
        assert!(widths(&options(1.0, f64::MAX)).is_err());
    }
}

#[cfg(test)]
mod differential;
