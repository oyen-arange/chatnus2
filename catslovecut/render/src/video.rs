//! Video fill frames: decoded to YUV 4:2:0 by the platform (AVFoundation on a Mac, Media Foundation on
//! Windows, MediaCodec on Android), then turned into RGBA here, as Android's external
//! texture samples them.

use am_core::model::SceneElement;
use am_core::model::eval::frame_middle_ms;

#[cfg(target_os = "android")]
pub(crate) mod android;
#[cfg(not(target_os = "android"))]
mod desktop;
#[cfg(target_os = "android")]
pub use android::{Decoder, frame_times};
#[cfg(not(target_os = "android"))]
pub use desktop::{Decoder, frame_times, probe};

/// `SceneElementKt.sceneFrameToMediaTimeMillis(el, frame, fphs, 0)`: the media time of scene
/// frame `frame`, from the frame's middle, held at the trim's end or wrapped when looping. AM's
/// `audioVideoSpeedFactor` is always 1.
pub fn media_ms(e: &SceneElement, frame: i32, fphs: i32) -> i64 {
    let t = frame_middle_ms(frame, fphs) as i64;
    let (start, end) = (e.start_time as i64, e.end_time as i64);
    let base = start.max(0);
    let into = t.min(end - start + base) - base;
    let length = (e.out_time as i64 - e.in_time as i64).max(1);
    (if e.looped { into % length } else { into.min(length) }) + e.in_time as i64
}

/// `RenderEnvironmentImpl.textureForVideoTrack`: the last frame at or before `ms`, or the first.
pub fn pick(times: &[i64], ms: i64) -> i64 {
    let i = times.partition_point(|&t| t <= ms * 1000);
    times[i.saturating_sub(1)]
}

/// AM's timeline tile for media time `ms` (`E3Y.D`): the sync frame at or before the middle of
/// the second `ms` falls in, as straight RGBA fitted inside `max` px. One decoder per file, kept
/// apart from the preview's so tiles do not make it seek.
// shortcut: the decoders stay open until the app exits; close them with the editor if the
// phone runs out of codecs.
pub fn thumb(file: &std::path::Path, ms: i64, max: usize) -> Option<(usize, usize, Vec<u8>)> {
    static DECODERS: std::sync::Mutex<Option<std::collections::HashMap<std::path::PathBuf, Option<Decoder>>>> = std::sync::Mutex::new(None);
    let mut all = DECODERS.lock().unwrap_or_else(|e| e.into_inner());
    let d = all.get_or_insert_default().entry(file.to_owned()).or_insert_with(|| Decoder::open(file)).as_mut()?;
    let pts = d.key_at((ms.max(0) / 1000 * 1000 + 500) * 1000);
    Some(d.frame(pts)?.small_rgba(max))
}

/// One decoded 4:2:0 picture. Chroma samples of a row sit `chroma_step` bytes apart: 1 for planar
/// (I420), 2 for interleaved (NV12, with `v` one byte after `u`).
pub struct Yuv<'a> {
    pub width: usize,
    pub height: usize,
    pub y: &'a [u8],
    pub y_stride: usize,
    pub u: &'a [u8],
    pub v: &'a [u8],
    pub chroma_stride: usize,
    pub chroma_step: usize,
    /// BT.709 rather than BT.601 coefficients.
    pub bt709: bool,
    /// Full range (0-255) rather than limited (16-235 luma, 16-240 chroma).
    pub full_range: bool,
}

/// A decoded picture's planes packed tight (`width` × `height` luma, then the two half-size chroma
/// planes), for the GPU to turn into RGBA (`Renderer::yuv_texture`, the same sums as [to_rgba]).
pub struct Planes {
    pub width: usize,
    pub height: usize,
    pub y: Vec<u8>,
    pub u: Vec<u8>,
    pub v: Vec<u8>,
    pub bt709: bool,
    pub full_range: bool,
    /// Clockwise degrees to turn the picture for display.
    pub rotation: i32,
}

impl Yuv<'_> {
    pub fn planes(&self, rotation: i32) -> Planes {
        let (w, h) = (self.width, self.height);
        let (cw, ch) = (w.div_ceil(2), h.div_ceil(2));
        let mut y = Vec::with_capacity(w * h);
        for row in self.y.chunks(self.y_stride).take(h) {
            y.extend_from_slice(&row[..w]);
        }
        let chroma = |plane: &[u8]| {
            let mut out = Vec::with_capacity(cw * ch);
            for r in 0..ch {
                let row = &plane[r * self.chroma_stride..];
                if self.chroma_step == 1 {
                    out.extend_from_slice(&row[..cw]);
                } else {
                    out.extend((0..cw).map(|x| row[x * self.chroma_step]));
                }
            }
            out
        };
        Planes { width: w, height: h, y, u: chroma(self.u), v: chroma(self.v), bt709: self.bt709, full_range: self.full_range, rotation }
    }
}

impl Planes {
    /// Straight RGBA fitted inside `max` px and turned for display, one source pixel per output
    /// pixel (nearest), with [to_rgba]'s sums.
    pub fn small_rgba(&self, max: usize) -> (usize, usize, Vec<u8>) {
        let (w, h) = (self.width, self.height);
        let turn = self.rotation.rem_euclid(360);
        let (dw, dh) = if turn % 180 == 90 { (h, w) } else { (w, h) };
        let k = (max as f32 / dw.max(dh).max(1) as f32).min(1.0);
        let (tw, th) = (((dw as f32 * k).round() as usize).max(1), ((dh as f32 * k).round() as usize).max(1));
        let (kr, kb) = if self.bt709 { (0.2126, 0.0722) } else { (0.299, 0.114) };
        let kg = 1.0 - kr - kb;
        let (ys, cs, y0) = if self.full_range { (1.0 / 255.0, 1.0 / 255.0, 0.0) } else { (1.0 / 219.0, 1.0 / 224.0, 16.0) };
        let (cw, ch) = (w.div_ceil(2), h.div_ceil(2));
        let mut out = Vec::with_capacity(tw * th * 4);
        for oy in 0..th {
            for ox in 0..tw {
                let (u, v) = ((ox as f32 + 0.5) / tw as f32, (oy as f32 + 0.5) / th as f32);
                // Display point back to the source: a clockwise turn by `turn`.
                let (sx, sy) = match turn {
                    90 => (v, 1.0 - u),
                    180 => (1.0 - u, 1.0 - v),
                    270 => (1.0 - v, u),
                    _ => (u, v),
                };
                let (x, y) = (((sx * w as f32) as usize).min(w - 1), ((sy * h as f32) as usize).min(h - 1));
                let c = (y / 2).min(ch - 1) * cw + (x / 2).min(cw - 1);
                let l = (self.y[y * w + x] as f32 - y0) * ys;
                let (cb, cr) = ((self.u[c] as f32 - 128.0) * cs, (self.v[c] as f32 - 128.0) * cs);
                let r = l + 2.0 * (1.0 - kr) * cr;
                let b = l + 2.0 * (1.0 - kb) * cb;
                let g = (l - kr * r - kb * b) / kg;
                let px = |v: f32| (v * 255.0).round().clamp(0.0, 255.0) as u8;
                out.extend([px(r), px(g), px(b), 255]);
            }
        }
        (tw, th, out)
    }
}

/// RGBA of `p`, turned `rotation` degrees clockwise: the reference for the GPU's conversion.
/// Chroma is interpolated bilinearly between sample centres, as a GPU samples a half-size chroma
/// plane; repeating each chroma sample left 3 px wider steps at colour edges (exp-019).
#[cfg(test)]
pub fn to_rgba(p: &Yuv, rotation: i32) -> image::RgbaImage {
    let (w, h) = (p.width, p.height);
    let (cw, ch) = (w.div_ceil(2), h.div_ceil(2));
    let chroma = |plane: &[u8], x: usize, y: usize| plane[y.min(ch - 1) * p.chroma_stride + x.min(cw - 1) * p.chroma_step] as f32;
    // A luma pixel's centre in chroma samples: (x + 0.5) / 2 - 0.5.
    let at = |i: usize, n: usize| {
        let c = ((i as f32 + 0.5) / 2.0 - 0.5).max(0.0);
        let i0 = (c as usize).min(n - 1);
        (i0, (i0 + 1).min(n - 1), c - i0 as f32)
    };
    let (kr, kb) = if p.bt709 { (0.2126, 0.0722) } else { (0.299, 0.114) };
    let kg = 1.0 - kr - kb;
    let (ys, cs, y0) = if p.full_range { (1.0 / 255.0, 1.0 / 255.0, 0.0) } else { (1.0 / 219.0, 1.0 / 224.0, 16.0) };
    let mut out = image::RgbaImage::new(w as u32, h as u32);
    for y in 0..h {
        let (cy0, cy1, fy) = at(y, ch);
        for x in 0..w {
            let (cx0, cx1, fx) = at(x, cw);
            let bilerp = |plane: &[u8]| {
                let top = chroma(plane, cx0, cy0) * (1.0 - fx) + chroma(plane, cx1, cy0) * fx;
                let bottom = chroma(plane, cx0, cy1) * (1.0 - fx) + chroma(plane, cx1, cy1) * fx;
                top * (1.0 - fy) + bottom * fy
            };
            let l = (p.y[y * p.y_stride + x] as f32 - y0) * ys;
            let (cb, cr) = ((bilerp(p.u) - 128.0) * cs, (bilerp(p.v) - 128.0) * cs);
            let r = l + 2.0 * (1.0 - kr) * cr;
            let b = l + 2.0 * (1.0 - kb) * cb;
            let g = (l - kr * r - kb * b) / kg;
            let px = |v: f32| (v * 255.0).round().clamp(0.0, 255.0) as u8;
            out.put_pixel(x as u32, y as u32, image::Rgba([px(r), px(g), px(b), 255]));
        }
    }
    match rotation.rem_euclid(360) {
        90 => image::imageops::rotate90(&out),
        180 => image::imageops::rotate180(&out),
        270 => image::imageops::rotate270(&out),
        _ => out,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn small_rgba_fits_and_turns() {
        // 4x2 luma: left half black, right half white; neutral chroma.
        let p = Planes { width: 4, height: 2, y: vec![16, 16, 235, 235, 16, 16, 235, 235], u: vec![128; 2], v: vec![128; 2], bt709: true, full_range: false, rotation: 90 };
        let (w, h, px) = p.small_rgba(2);
        // Turned a quarter clockwise: 2 wide by 4, fitted to 1x2; left of the source goes up.
        assert_eq!((w, h), (1, 2));
        assert_eq!((px[0], px[4]), (0, 255));
    }

    #[test]
    fn picks_the_frame_at_or_before() {
        let times = [0, 33_333, 66_667, 100_000];
        assert_eq!(pick(&times, 0), 0);
        assert_eq!(pick(&times, 66), 33_333);
        assert_eq!(pick(&times, 67), 66_667);
        assert_eq!(pick(&times, 5000), 100_000);
    }

    #[test]
    fn converts_limited_bt709_and_interleaved_chroma() {
        // 2x2 luma, one chroma sample: limited-range white, then pure red (BT.709: Y 63, Cb 102, Cr 240).
        let white = Yuv { width: 2, height: 2, y: &[235; 4], y_stride: 2, u: &[128], v: &[128], chroma_stride: 1, chroma_step: 1, bt709: true, full_range: false };
        assert_eq!(to_rgba(&white, 0).get_pixel(1, 1).0, [255, 255, 255, 255]);
        let uv = [102, 240];
        let red = Yuv { width: 2, height: 2, y: &[63; 4], y_stride: 2, u: &uv[..1], v: &uv[1..], chroma_stride: 2, chroma_step: 2, bt709: true, full_range: false };
        let [r, g, b, _] = to_rgba(&red, 0).get_pixel(0, 0).0;
        assert!(r >= 253 && g <= 2 && b <= 2, "{r} {g} {b}");
        // 90 degrees clockwise: a 2x1 picture becomes 1x2, its left pixel on top.
        let wide = Yuv { width: 2, height: 1, y: &[16, 235], y_stride: 2, u: &[128], v: &[128], chroma_stride: 1, chroma_step: 1, bt709: false, full_range: false };
        let turned = to_rgba(&wide, 90);
        assert_eq!((turned.width(), turned.height()), (1, 2));
        assert_eq!(turned.get_pixel(0, 0).0[0], 0);
    }
}
