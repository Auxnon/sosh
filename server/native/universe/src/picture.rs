//! Pictures small enough to hang in the world: a shared picture (png, jpeg,
//! gif, webp) shrunk, in at most 64 colours, as text the game can paint into
//! a texture pixel by pixel (`client/scripts/paint.lua`). A moving one keeps
//! up to `FRAMES` moments of itself, evenly spread.
//!
//! The bytes are strangers': what a picture may cost to open is bounded in
//! size (`Limits`) and, for a moving one, in frames and pixels altogether.

use std::io::Cursor;
use std::time::Duration;

use image::codecs::{gif::GifDecoder, png::PngDecoder, webp::WebPDecoder};
use image::{imageops, AnimationDecoder, DynamicImage, Frame, ImageDecoder, ImageFormat, ImageReader, Limits, Rgb, RgbImage, RgbaImage};

pub const COLORS: usize = 64;
/// One letter a pixel: its place in the palette.
pub const LETTERS: &[u8; COLORS] = b"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_";
pub const FRAMES: usize = 12;
/// The canvas under anything see-through.
const CANVAS: [u8; 3] = [0xFF, 0xF4, 0xD6];

const MAX_SIDE: u32 = 8192;
const MAX_ALLOC: u64 = 200 * 1024 * 1024;
/// Of a moving picture, how much is opened at most.
const MAX_READ: usize = 240;
const MAX_PIXELS: u64 = 300_000_000;

pub struct Small {
    pub w: u32,
    pub h: u32,
    /// How long each frame shows, in milliseconds; 0 if it doesn't move.
    pub ms: u32,
    /// "rrggbb" each.
    pub colors: Vec<String>,
    /// Row by row, a letter a pixel.
    pub frames: Vec<String>,
}

fn limits() -> Limits {
    let mut l = Limits::default();
    l.max_image_width = Some(MAX_SIDE);
    l.max_image_height = Some(MAX_SIDE);
    l.max_alloc = Some(MAX_ALLOC);
    l
}

/// `data` no more than `side` across either way, or nil if it can't be read.
pub fn shrink(data: &[u8], side: u32) -> Option<Small> {
    let side = side.clamp(1, 128);
    let (shots, total) = moving(data, side)
        .filter(|(s, _)| s.len() > 1)
        .or_else(|| still(data, side).map(|s| (vec![s], Duration::ZERO)))?;
    let n = shots.len().min(FRAMES);
    let picked: Vec<&RgbImage> = (0..n).map(|i| &shots[i * shots.len() / n]).collect();
    let ms = if n > 1 {
        (total.as_millis() as u32 / n as u32).clamp(60, 2000)
    } else {
        0
    };
    let palette = palette(&picked);
    let frames = picked
        .iter()
        .map(|f| f.pixels().map(|p| LETTERS[nearest(&palette, p.0)] as char).collect())
        .collect();
    Some(Small {
        w: picked[0].width(),
        h: picked[0].height(),
        ms,
        colors: palette.iter().map(|c| format!("{:02x}{:02x}{:02x}", c[0], c[1], c[2])).collect(),
        frames,
    })
}

fn still(data: &[u8], side: u32) -> Option<RgbImage> {
    let mut r = ImageReader::new(Cursor::new(data)).with_guessed_format().ok()?;
    r.limits(limits());
    let mut d = r.into_decoder().ok()?;
    let turned = d.orientation().ok();
    let mut im = DynamicImage::from_decoder(d).ok()?;
    if let Some(o) = turned {
        im.apply_orientation(o);
    }
    Some(small(&im.to_rgba8(), side))
}

/// The frames of a moving picture, shrunk, and how long it runs.
fn moving(data: &[u8], side: u32) -> Option<(Vec<RgbImage>, Duration)> {
    let c = || Cursor::new(data);
    let (w, h, frames) = match image::guess_format(data).ok()? {
        ImageFormat::Gif => {
            let mut d = GifDecoder::new(c()).ok()?;
            d.set_limits(limits()).ok()?;
            let (w, h) = d.dimensions();
            (w, h, d.into_frames())
        }
        ImageFormat::WebP => {
            let mut d = WebPDecoder::new(c()).ok()?;
            d.set_limits(limits()).ok()?;
            if !d.has_animation() {
                return None;
            }
            let (w, h) = d.dimensions();
            (w, h, d.into_frames())
        }
        ImageFormat::Png => {
            let d = PngDecoder::with_limits(c(), limits()).ok()?;
            if !d.is_apng().ok()? {
                return None;
            }
            let (w, h) = d.dimensions();
            (w, h, d.apng().ok()?.into_frames())
        }
        _ => return None,
    };
    let each = (w as u64 * h as u64).max(1);
    let most = ((MAX_PIXELS / each) as usize).clamp(1, MAX_READ);
    let mut total = Duration::ZERO;
    let mut out = Vec::new();
    for f in frames.take(most) {
        // a broken tail still leaves what came before it
        let Ok(f) = f else { break };
        total += delay(&f);
        out.push(small(f.buffer(), side));
    }
    Some((out, total))
}

/// As browsers have it: a frame with next to no delay gets a tenth.
fn delay(f: &Frame) -> Duration {
    let d = Duration::from(f.delay());
    if d < Duration::from_millis(20) {
        Duration::from_millis(100)
    } else {
        d
    }
}

fn small(im: &RgbaImage, side: u32) -> RgbImage {
    let (w, h) = im.dimensions();
    let k = side as f64 / w.max(h) as f64;
    let (nw, nh) = (((w as f64 * k).round() as u32).max(1), ((h as f64 * k).round() as u32).max(1));
    let s = if k < 1.0 {
        imageops::thumbnail(im, nw, nh)
    } else {
        imageops::resize(im, nw, nh, imageops::FilterType::Nearest)
    };
    RgbImage::from_fn(nw, nh, |x, y| {
        let p = s.get_pixel(x, y).0;
        let a = p[3] as u32;
        Rgb([0, 1, 2].map(|i| ((p[i] as u32 * a + CANVAS[i] as u32 * (255 - a)) / 255) as u8))
    })
}

/// Median cut: the box of colours with the widest side is halved till there
/// are enough.
fn palette(shots: &[&RgbImage]) -> Vec<[u8; 3]> {
    let mut boxes: Vec<Vec<[u8; 3]>> = vec![shots.iter().flat_map(|s| s.pixels().map(|p| p.0)).collect()];
    while boxes.len() < COLORS {
        let widest = boxes
            .iter()
            .enumerate()
            .map(|(i, b)| {
                let (axis, width) = spread(b);
                (width as u64 * (b.len() as f64).sqrt() as u64, i, axis, width)
            })
            .filter(|w| w.3 > 0)
            .max();
        let Some((_, i, axis, _)) = widest else { break };
        let mut b = boxes.swap_remove(i);
        b.sort_unstable_by_key(|c| c[axis]);
        // between two different values, so both halves have something
        let mid = b[b.len() / 2][axis];
        let mut at = b.partition_point(|c| c[axis] < mid);
        if at == 0 {
            at = b.partition_point(|c| c[axis] <= mid);
        }
        let high = b.split_off(at);
        boxes.push(b);
        boxes.push(high);
    }
    boxes
        .iter()
        .map(|b| [0, 1, 2].map(|i| (b.iter().map(|c| c[i] as u64).sum::<u64>() / b.len().max(1) as u64) as u8))
        .collect()
}

fn spread(b: &[[u8; 3]]) -> (usize, u8) {
    (0..3)
        .map(|i| {
            let lo = b.iter().map(|c| c[i]).min().unwrap_or(0);
            let hi = b.iter().map(|c| c[i]).max().unwrap_or(0);
            (i, hi - lo)
        })
        .max_by_key(|s| s.1)
        .unwrap_or((0, 0))
}

fn nearest(palette: &[[u8; 3]], c: [u8; 3]) -> usize {
    palette
        .iter()
        .enumerate()
        .min_by_key(|(_, p)| (0..3).map(|i| (p[i] as i32 - c[i] as i32).pow(2)).sum::<i32>())
        .map_or(0, |(i, _)| i)
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::codecs::gif::GifEncoder;
    use image::Delay;

    fn png(im: &RgbaImage) -> Vec<u8> {
        let mut out = Vec::new();
        im.write_to(&mut Cursor::new(&mut out), ImageFormat::Png).unwrap();
        out
    }

    #[test]
    fn a_picture_keeps_its_shape_and_colours() {
        let im = RgbaImage::from_fn(300, 150, |x, _| if x < 150 { [255, 0, 0, 255].into() } else { [0, 0, 255, 255].into() });
        let s = shrink(&png(&im), 60).unwrap();
        assert_eq!((s.w, s.h, s.ms, s.frames.len()), (60, 30, 0, 1));
        assert_eq!(s.frames[0].len(), 60 * 30);
        let color = |i: usize| {
            let l = s.frames[0].as_bytes()[i];
            s.colors[LETTERS.iter().position(|&c| c == l).unwrap()].as_str()
        };
        assert_eq!((color(0), color(59)), ("ff0000", "0000ff"));
    }

    #[test]
    fn many_colours_become_sixty_four() {
        let im = RgbaImage::from_fn(128, 128, |x, y| [x as u8 * 2, y as u8 * 2, (x ^ y) as u8, 255].into());
        let s = shrink(&png(&im), 60).unwrap();
        assert_eq!(s.colors.len(), COLORS);
    }

    #[test]
    fn nothing_there_shows_the_canvas() {
        let s = shrink(&png(&RgbaImage::new(10, 10)), 60).unwrap();
        assert_eq!(s.colors, ["fff4d6"]);
        assert_eq!((s.w, s.h), (60, 60), "a little one's drawn up to size");
    }

    #[test]
    fn a_gif_keeps_moving() {
        let mut out = Vec::new();
        {
            let mut e = GifEncoder::new(&mut out);
            for i in 0..30u8 {
                let im = RgbaImage::from_pixel(40, 20, [i * 8, 0, 0, 255].into());
                e.encode_frame(Frame::from_parts(im, 0, 0, Delay::from_numer_denom_ms(100, 1))).unwrap();
            }
        }
        let s = shrink(&out, 60).unwrap();
        assert_eq!(s.frames.len(), FRAMES);
        assert_eq!(s.ms, 250, "three seconds over twelve");
        assert_ne!(s.frames[0], s.frames[11]);
    }

    #[test]
    fn junk_is_refused() {
        assert!(shrink(b"not a picture", 60).is_none());
        assert!(shrink(b"GIF89a", 60).is_none());
    }
}
