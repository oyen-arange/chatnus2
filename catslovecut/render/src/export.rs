//! A project as an MP4, GIF or ZIP of frames, with AM's export settings: H.264 or H.265 at the
//! bitrate AM picks for the quality, a key frame every 2 s, BT.709 limited range, and the mix as
//! 48 kHz stereo AAC.

use crate::Renderer;
use crate::audio::{Mixer, RATE};
use crate::shapes::Assets;
use am_core::model::Scene;
use am_core::model::eval::{frame_number, frame_time_ms};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};

#[cfg(target_os = "android")]
#[path = "export/android.rs"]
mod platform;
#[cfg(not(target_os = "android"))]
#[path = "export/desktop.rs"]
mod platform;

/// How far an export got, for another thread to show, and a way to stop it.
#[derive(Default)]
pub struct Progress {
    pub done: AtomicU32,
    pub total: AtomicU32,
    pub cancel: AtomicBool,
    /// The last frame written, small (see [`preview`]), refreshed every [`PREVIEW_EVERY`].
    pub frame: std::sync::Mutex<Option<Preview>>,
}

/// A straight RGBA picture, `width` x `height`.
pub struct Preview {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// The longer side of [`Progress::frame`].
pub const PREVIEW_MAX: u32 = 256;
const PREVIEW_EVERY: std::time::Duration = std::time::Duration::from_millis(200);

/// A BT.709 limited-range YUV 4:2:0 frame (the export's, see [`yuv420`]) shrunk by sampling to
/// at most [`PREVIEW_MAX`] on its longer side, as straight RGBA.
pub fn preview(yuv: &[u8], w: u32, h: u32, interleaved: bool) -> Preview {
    let step = w.max(h).div_ceil(PREVIEW_MAX).max(1);
    let (pw, ph) = (w / step, h / step);
    let (w, h, cw) = (w as usize, h as usize, w.div_ceil(2) as usize);
    let chroma = &yuv[w * h..];
    let plane = cw * h.div_ceil(2);
    let mut rgba = Vec::with_capacity((pw * ph * 4) as usize);
    for py in 0..ph as usize {
        for px in 0..pw as usize {
            let (x, y) = (px * step as usize, py * step as usize);
            let c = (y / 2) * cw + x / 2;
            let (u, v) = if interleaved { (chroma[2 * c], chroma[2 * c + 1]) } else { (chroma[c], chroma[plane + c]) };
            let l = (yuv[y * w + x] as f32 - 16.0) * 255.0 / 219.0;
            let (cb, cr) = ((u as f32 - 128.0) * 255.0 / 224.0, (v as f32 - 128.0) * 255.0 / 224.0);
            let px = [l + 1.5748 * cr, l - 0.1873 * cb - 0.4681 * cr, l + 1.8556 * cb];
            rgba.extend(px.map(|c| c.round().clamp(0.0, 255.0) as u8));
            rgba.push(255);
        }
    }
    Preview { width: pw, height: ph, rgba }
}

pub struct Settings {
    pub width: u32,
    pub height: u32,
    pub fphs: i32,
    pub video_bitrate: i32,
    pub audio_bitrate: i32,
    /// H.265 rather than H.264.
    pub hevc: bool,
}

/// What to export (AM's settings record `QR.cv` and the item it belongs to), from the app's JSON:
/// `kind` video, gif or images; `short` the shorter side; `rate` low, reduced or full; `hevc`;
/// `quality` 0 to 100; `jpeg` for images; and Motive's export preview, `start_ms` and `end_ms`.
#[derive(Clone, Debug, PartialEq)]
pub struct Options {
    pub kind: Kind,
    pub short: u32,
    pub rate: Rate,
    pub hevc: bool,
    pub quality: i32,
    pub jpeg: bool,
    pub start_ms: Option<i64>,
    pub end_ms: Option<i64>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    Video,
    Gif,
    Images,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Rate {
    Low,
    Reduced,
    Full,
}

impl Options {
    pub fn parse(json: &str) -> Result<Options, String> {
        let v: serde_json::Value = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let text = |k: &str| v[k].as_str().unwrap_or("");
        Ok(Options {
            kind: match text("kind") {
                "gif" => Kind::Gif,
                "images" => Kind::Images,
                _ => Kind::Video,
            },
            short: v["short"].as_u64().ok_or("no short side")? as u32,
            rate: match text("rate") {
                "low" => Rate::Low,
                "reduced" => Rate::Reduced,
                _ => Rate::Full,
            },
            hevc: v["hevc"].as_bool().unwrap_or(false),
            quality: v["quality"].as_i64().unwrap_or(50).clamp(0, 100) as i32,
            jpeg: v["jpeg"].as_bool().unwrap_or(false),
            start_ms: v["start_ms"].as_i64(),
            end_ms: v["end_ms"].as_i64(),
        })
    }
}

/// `QR.Lz.wgr`: the export frame rate, in frames per 100 s, for a scene at `fphs`.
pub fn rate_fphs(fphs: i32, rate: Rate) -> i32 {
    match (rate, fphs <= 1500) {
        (Rate::Full, _) => fphs,
        (Rate::Low, true) => fphs / 3,
        (Rate::Reduced, true) => fphs * 2 / 3,
        (Rate::Low, false) => fphs / 4,
        (Rate::Reduced, false) => fphs / 2,
    }
    .max(1)
}

/// `QR.Tuh.wgr`: the video bitrate for a frame of `pixels` at `fps` and AM's quality setting:
/// the first row of AM's table whose 16:9 frame, less 5%, `pixels` reaches, its Mbps between
/// the row's five points by quality, scaled by frame rate and halved for H.265, in 2^20 bit/s.
pub fn video_bitrate(pixels: i64, fps: i32, quality: i32, hevc: bool) -> i32 {
    #[rustfmt::skip]
    const ROWS: [(i64, [f64; 5]); 10] = [
        (2160, [8.0, 32.0, 40.0, 64.0, 80.0]), (1440, [4.0, 14.0, 16.0, 24.0, 32.0]),
        (1080, [1.0, 6.0, 8.0, 12.0, 25.0]), (720, [0.75, 4.0, 5.0, 8.0, 16.0]),
        (540, [0.5, 3.0, 3.5, 5.0, 8.0]), (480, [0.4, 2.0, 2.5, 3.0, 4.0]),
        (360, [0.3, 0.75, 1.0, 1.25, 2.5]), (270, [0.2, 0.6, 0.75, 1.0, 2.0]),
        (180, [0.1, 0.4, 0.5, 0.6, 1.5]), (0, [0.1, 0.4, 0.5, 0.6, 1.5]),
    ];
    let p = ROWS.iter().find(|&&(r, _)| pixels >= r * (r * 16 / 9) * 95 / 100).map_or(ROWS[9].1, |r| r.1);
    let q = quality as f64 / 100.0;
    let lerp = |a: f64, b: f64, from: f64, to: f64| a + (b - a) * (q - from) / (to - from);
    let mbps = if q < 0.2 {
        lerp(p[0], p[1], 0.0, 0.2)
    } else if q < 0.5 {
        lerp(p[1], p[2], 0.2, 0.5)
    } else if q < 0.8 {
        lerp(p[2], p[3], 0.5, 0.8)
    } else {
        lerp(p[3], p[4], 0.8, 1.0)
    };
    let per_fps = if fps >= 40 {
        1.5
    } else if fps < 10 {
        0.5
    } else if fps <= 15 {
        0.75
    } else {
        1.0
    };
    let codec = if hevc { 0.5 } else { 1.0 };
    (mbps * per_fps * codec * 1_048_576.0).round() as i32
}

/// `exportParamsVideo$default`: AM's AAC bitrate for the frame size.
pub fn audio_bitrate(pixels: i64) -> i32 {
    match pixels {
        p if p >= 840_000 => 196_608,
        p if p >= 144_000 => 131_072,
        _ => 24_576,
    }
}

/// `DU.Fh`: the export size for shorter side `short`, the longer side scaled to the scene's shape
/// (integer division). A video's height is rounded up to even, as AM does.
// shortcut: AM leaves a video's width odd; encoders refuse odd sizes, so it is rounded up too.
pub fn size(scene: &Scene, opts: &Options) -> (u32, u32) {
    let (w, h, s) = (scene.width.max(1) as u32, scene.height.max(1) as u32, opts.short.max(1));
    let (w, h) = if w > h { (w * s / h, s) } else { (s, h * s / w) };
    match opts.kind {
        Kind::Video => (w + w % 2, h + h % 2),
        _ => (w.max(1), h.max(1)),
    }
}

/// The span exported, in ms: the scene, or Motive's export preview within it.
fn span(scene: &Scene, opts: &Options) -> (i64, i64) {
    let total = scene.elements.iter().map(|e| e.end_time).max().unwrap_or(0).max(0) as i64;
    let start = opts.start_ms.unwrap_or(0).clamp(0, total);
    let end = opts.end_ms.unwrap_or(total).clamp(start, total);
    (start, end)
}

/// Frames `first..end` at `fphs` (`exportParams*`: up to frameNumberFromTime(end) - 1).
fn frames(scene: &Scene, opts: &Options) -> (i32, i64, i64) {
    let fphs = rate_fphs(scene.fphs.max(1), opts.rate);
    let (start, end) = span(scene, opts);
    let first = frame_number(start as i32, fphs) as i64;
    (fphs, first, (frame_number(end as i32, fphs) as i64).max(first + 1))
}

/// The video bitrate AM exports `scene` with (`EditActivity.Jk3`): the table above for the
/// scene scaled to the chosen shorter side, at the export frame rate.
pub fn scene_bitrate(scene: &Scene, opts: &Options) -> i32 {
    let short = scene.width.min(scene.height).max(1) as i64;
    let s = opts.short as i64;
    let pixels = (scene.width as i64 * s / short) * (scene.height as i64 * s / short);
    video_bitrate(pixels, rate_fphs(scene.fphs.max(1), opts.rate) / 100, opts.quality, opts.hevc)
}

/// `QR.wd`: AM's size estimate for the export, in bytes, over the exported span.
pub fn estimate(scene: &Scene, opts: &Options) -> u64 {
    let (w, h) = size(scene, opts);
    let (start, end) = span(scene, opts);
    let dur = (end - start) as f64 / 1000.0;
    let fps = (rate_fphs(scene.fphs.max(1), opts.rate) / 100) as f64;
    let area = w as f64 * h as f64;
    (match opts.kind {
        Kind::Video => (scene_bitrate(scene, opts) as f64 + audio_bitrate(w as i64 * h as i64) as f64) * dur / 8.0,
        Kind::Gif => area * fps * dur / 3.0,
        Kind::Images if opts.jpeg => area * fps * dur / (102 - opts.quality) as f64,
        Kind::Images => area * fps * dur,
    }) as u64
}

/// Writes `scene` to `path` as `opts` asks: MP4, GIF, or a ZIP of PNG or JPEG frames. `files`
/// maps the scene's media URIs to files, for its sound.
pub fn export(renderer: &Renderer, scene: &Scene, assets: &Assets, files: &HashMap<String, PathBuf>, path: &Path, opts: &Options, progress: &Progress) -> Result<(), String> {
    let (fphs, first, end) = frames(scene, opts);
    // AM renders a copy of the scene at the export frame rate.
    let scene = &Scene { fphs, ..scene.clone() };
    progress.total.store((end - first) as u32, Ordering::Relaxed);
    progress.done.store(0, Ordering::Relaxed);
    *progress.frame.lock().unwrap_or_else(|e| e.into_inner()) = None;
    match opts.kind {
        Kind::Video => video(renderer, scene, assets, files, path, opts, (first, end), progress),
        Kind::Gif | Kind::Images => pictures(renderer, scene, assets, path, opts, (first, end), progress),
    }
}

#[allow(clippy::too_many_arguments)]
fn video(renderer: &Renderer, scene: &Scene, assets: &Assets, files: &HashMap<String, PathBuf>, path: &Path, opts: &Options, (first, end): (i64, i64), progress: &Progress) -> Result<(), String> {
    let (width, height) = size(scene, opts);
    // `scene` is already at the export rate, so Full keeps `scene_bitrate` from reducing it again.
    let fphs = scene.fphs;
    let settings = Settings {
        width,
        height,
        fphs,
        video_bitrate: scene_bitrate(scene, &Options { rate: Rate::Full, ..opts.clone() }),
        audio_bitrate: audio_bitrate(width as i64 * height as i64),
        hevc: opts.hevc,
    };
    let mut shown: Option<std::time::Instant> = None;
    let mixer = Mixer::new(scene, |u| files.get(u).cloned());
    let mut enc = platform::Encoder::new(path, &settings)?;
    let interleaved = enc.interleaved();
    let sound_first = enc.sound_first();
    // The encoders run on a thread of their own, so the GPU draws the next frames while they
    // work. A few frames may wait between the two: 3 MB each at 1080p.
    let (jobs, queue) = std::sync::mpsc::sync_channel::<Job>(4);
    let encoder = std::thread::spawn(move || {
        for job in queue {
            match job {
                Job::Video(yuv, pts) => enc.video(&yuv, pts)?,
                Job::Audio(samples, pts) => enc.audio(&samples, pts)?,
            }
        }
        enc.finish()
    });
    // Premultiplied, so whatever is see-through shows black in the opaque export.
    let begin = |i| renderer.render_yuv_begin(scene, assets, frame_time_ms(i, fphs), width, height, interleaved);
    // Times in the file count from the first frame exported.
    let zero = frame_time_ms(first, fphs);
    let rendered = (|| {
        let mut sound_at = zero * RATE as i64 / 1000;
        let (mut pending, mut next) = (Some(begin(first)?), None);
        for i in first..end {
            if progress.cancel.load(Ordering::Relaxed) {
                return Err("cancelled".to_string());
            }
            let ms = frame_time_ms(i, fphs);
            // The next frame goes to the GPU before this one comes back, so the GPU stays busy
            // while this one is copied out and handed on.
            if i + 1 < end {
                next = Some(begin(i + 1)?);
            }
            let yuv = renderer.read_yuv(pending.take().ok_or("no frame")?)?;
            if shown.is_none_or(|t| t.elapsed() >= PREVIEW_EVERY) {
                shown = Some(std::time::Instant::now());
                *progress.frame.lock().unwrap_or_else(|e| e.into_inner()) = Some(preview(&yuv, width, height, interleaved));
            }
            pending = next.take();
            // The sound up to this frame's end, so the file interleaves the two; or all of it.
            // shortcut: all of it takes 12 MB a minute until it is encoded; hand it over in parts if hour-long exports turn up.
            let until = frame_time_ms(if sound_first { end } else { i + 1 }, fphs) * RATE as i64 / 1000;
            let sound = if until > sound_at { mixer.render(sound_at, (until - sound_at) as usize) } else { Vec::new() };
            let sound_pts = (sound_at - zero * RATE as i64 / 1000) * 1_000_000 / RATE as i64;
            // A failed send means the encoder thread stopped: its error is reported below.
            if jobs.send(Job::Video(yuv, (ms - zero) * 1000)).is_err() || !sound.is_empty() && jobs.send(Job::Audio(sound, sound_pts)).is_err() {
                return Ok(());
            }
            sound_at = until;
            progress.done.store((i - first) as u32 + 1, Ordering::Relaxed);
        }
        Ok(())
    })();
    drop(jobs);
    let encoded = encoder.join().map_err(|_| "the encoder failed".to_string())?;
    rendered.and(encoded)
}

/// GIF (`SkI.G4u`: loops forever, no dither) or a ZIP of frames (`SkI.a`: entries
/// `%04d_<delay>.png|jpeg`). Each frame's delay is the time since the one before in 1/100 s, the
/// rest carried, so the first is 0, as AM writes them.
// shortcut: AM's GIF palette is giflib's median cut; this is NeuQuant (the image crate's).
fn pictures(renderer: &Renderer, scene: &Scene, assets: &Assets, path: &Path, opts: &Options, (first, end): (i64, i64), progress: &Progress) -> Result<(), String> {
    let (w, h) = size(scene, opts);
    let file = std::io::BufWriter::new(std::fs::File::create(path).map_err(|e| format!("{}: {e}", path.display()))?);
    enum Out {
        Gif(image::codecs::gif::GifEncoder<std::io::BufWriter<std::fs::File>>),
        Zip(zip::Writer<std::io::BufWriter<std::fs::File>>),
    }
    let mut out = if opts.kind == Kind::Gif {
        let mut g = image::codecs::gif::GifEncoder::new_with_speed(file, 10);
        g.set_repeat(image::codecs::gif::Repeat::Infinite).map_err(|e| e.to_string())?;
        Out::Gif(g)
    } else {
        Out::Zip(zip::Writer::new(file))
    };
    let (mut last_us, mut carry) = (frame_time_ms(first, scene.fphs) * 1000, 0i64);
    let mut shown: Option<std::time::Instant> = None;
    for i in first..end {
        if progress.cancel.load(Ordering::Relaxed) {
            return Err("cancelled".to_string());
        }
        let t = frame_time_ms(i, scene.fphs);
        let mut frame = renderer.render_sized(scene, assets, t, w, h)?;
        unpremultiply(&mut frame.rgba);
        let us = t * 1000 + carry;
        let delay = (us - last_us) / 10_000;
        (carry, last_us) = ((us - last_us) % 10_000, t * 1000);
        if shown.is_none_or(|t| t.elapsed() >= PREVIEW_EVERY) {
            shown = Some(std::time::Instant::now());
            *progress.frame.lock().unwrap_or_else(|e| e.into_inner()) = Some(shrink(&frame.rgba, w, h));
        }
        let img = image::RgbaImage::from_raw(w, h, frame.rgba).ok_or("bad frame")?;
        match &mut out {
            Out::Gif(g) => {
                let d = image::Delay::from_numer_denom_ms(delay as u32 * 10, 1);
                g.encode_frame(image::Frame::from_parts(img, 0, 0, d)).map_err(|e| e.to_string())?;
            }
            Out::Zip(z) => {
                let mut bytes = Vec::new();
                let ext = if opts.jpeg {
                    // JPEG is opaque: what is see-through shows black, as AM's opaque export.
                    let rgb = image::DynamicImage::ImageRgba8(img).to_rgb8();
                    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut bytes, opts.quality.clamp(1, 100) as u8).encode_image(&rgb).map_err(|e| e.to_string())?;
                    "jpeg"
                } else {
                    img.write_to(&mut std::io::Cursor::new(&mut bytes), image::ImageFormat::Png).map_err(|e| e.to_string())?;
                    "png"
                };
                z.add(&format!("{:04}_{delay}.{ext}", i - first + 1), &bytes).map_err(|e| e.to_string())?;
            }
        }
        progress.done.store((i - first) as u32 + 1, Ordering::Relaxed);
    }
    match out {
        Out::Gif(g) => drop(g),
        Out::Zip(z) => z.finish().map_err(|e| e.to_string())?,
    }
    Ok(())
}

/// Straight alpha from premultiplied, in place.
fn unpremultiply(rgba: &mut [u8]) {
    for p in rgba.chunks_mut(4) {
        let a = p[3] as u32;
        if a != 0 && a != 255 {
            for c in &mut p[..3] {
                *c = ((*c as u32 * 255 + a / 2) / a).min(255) as u8;
            }
        }
    }
}

/// `rgba` sampled down to at most [`PREVIEW_MAX`] on its longer side.
fn shrink(rgba: &[u8], w: u32, h: u32) -> Preview {
    let k = (PREVIEW_MAX as f32 / w.max(h) as f32).min(1.0);
    let (pw, ph) = (((w as f32 * k) as u32).max(1), ((h as f32 * k) as u32).max(1));
    let mut out = Vec::with_capacity((pw * ph * 4) as usize);
    for y in 0..ph {
        for x in 0..pw {
            let i = ((y * h / ph) * w + x * w / pw) as usize * 4;
            out.extend_from_slice(&rgba[i..i + 4]);
        }
    }
    Preview { width: pw, height: ph, rgba: out }
}

/// A ZIP file written entry by entry, each deflated in memory first so its header carries the
/// sizes (no data descriptors).
mod zip {
    use std::io::Write;

    pub struct Writer<W: Write> {
        out: W,
        at: u32,
        entries: Vec<(String, u32, u32, u32, u32)>,
    }

    impl<W: Write> Writer<W> {
        pub fn new(out: W) -> Self {
            Writer { out, at: 0, entries: Vec::new() }
        }

        pub fn add(&mut self, name: &str, data: &[u8]) -> std::io::Result<()> {
            let mut crc = flate2::Crc::new();
            crc.update(data);
            let mut z = flate2::write::DeflateEncoder::new(Vec::new(), flate2::Compression::default());
            z.write_all(data)?;
            let packed = z.finish()?;
            let (crc, size, len) = (crc.sum(), packed.len() as u32, data.len() as u32);
            let mut h = Vec::with_capacity(30 + name.len());
            h.extend(0x04034b50u32.to_le_bytes());
            h.extend([20, 0, 0, 0, 8, 0, 0, 0, 0x21, 0]); // version, flags, deflate, 1980-01-01
            h.extend(crc.to_le_bytes());
            h.extend(size.to_le_bytes());
            h.extend(len.to_le_bytes());
            h.extend((name.len() as u16).to_le_bytes());
            h.extend([0, 0]);
            h.extend(name.as_bytes());
            self.out.write_all(&h)?;
            self.out.write_all(&packed)?;
            self.entries.push((name.to_owned(), crc, size, len, self.at));
            self.at += h.len() as u32 + size;
            Ok(())
        }

        pub fn finish(mut self) -> std::io::Result<()> {
            let start = self.at;
            let mut dir = Vec::new();
            for (name, crc, size, len, at) in &self.entries {
                dir.extend(0x02014b50u32.to_le_bytes());
                dir.extend([20, 0, 20, 0, 0, 0, 8, 0, 0, 0, 0x21, 0]);
                dir.extend(crc.to_le_bytes());
                dir.extend(size.to_le_bytes());
                dir.extend(len.to_le_bytes());
                dir.extend((name.len() as u16).to_le_bytes());
                dir.extend([0; 12]); // extra, comment, disk, attributes
                dir.extend(at.to_le_bytes());
                dir.extend(name.as_bytes());
            }
            let n = self.entries.len() as u16;
            let mut tail = Vec::new();
            tail.extend(0x06054b50u32.to_le_bytes());
            tail.extend([0, 0, 0, 0]);
            tail.extend(n.to_le_bytes());
            tail.extend(n.to_le_bytes());
            tail.extend((dir.len() as u32).to_le_bytes());
            tail.extend(start.to_le_bytes());
            tail.extend([0, 0]);
            self.out.write_all(&dir)?;
            self.out.write_all(&tail)?;
            self.out.flush()
        }
    }
}

/// Work for the encoder thread, in file order: a YUV frame or a stretch of sound, with its
/// time in µs.
enum Job {
    Video(Vec<u8>, i64),
    Audio(Vec<i16>, i64),
}

/// The reference for `Renderer::render_yuv`'s conversion: straight RGBA (black where see-through,
/// as premultiplied) to BT.709 limited-range YUV 4:2:0,
/// the colour AM's exports are tagged with: the Y plane, then U and V interleaved (NV12) or as two
/// planes (I420). Each chroma sample averages a 2x2 block.
#[cfg(test)]
pub fn yuv420(rgba: &[u8], w: usize, h: usize, interleaved: bool, out: &mut Vec<u8>) {
    out.clear();
    out.reserve(w * h * 3 / 2);
    let px = |x: usize, y: usize| {
        let i = (y * w + x) * 4;
        [rgba[i] as f32, rgba[i + 1] as f32, rgba[i + 2] as f32]
    };
    for y in 0..h {
        for x in 0..w {
            let [r, g, b] = px(x, y);
            out.push((16.0 + (0.2126 * r + 0.7152 * g + 0.0722 * b) * 219.0 / 255.0 + 0.5) as u8);
        }
    }
    let (cw, ch) = (w / 2, h / 2);
    let mut u = Vec::with_capacity(cw * ch);
    let mut v = Vec::with_capacity(cw * ch);
    for y in 0..ch {
        for x in 0..cw {
            let q = [px(2 * x, 2 * y), px(2 * x + 1, 2 * y), px(2 * x, 2 * y + 1), px(2 * x + 1, 2 * y + 1)];
            let [r, g, b] = [0, 1, 2].map(|c| q.iter().map(|p| p[c]).sum::<f32>() / 4.0);
            u.push((128.0 + (-0.1146 * r - 0.3854 * g + 0.5 * b) * 224.0 / 255.0 + 0.5) as u8);
            v.push((128.0 + (0.5 * r - 0.4542 * g - 0.0458 * b) * 224.0 / 255.0 + 0.5) as u8);
        }
    }
    if interleaved {
        out.extend(u.iter().zip(&v).flat_map(|(&a, &b)| [a, b]));
    } else {
        out.extend(u);
        out.extend(v);
    }
}

/// A silent clip as `s` asks, whose frame `n` is grey `luma(n)`.
#[cfg(all(test, not(target_os = "android")))]
pub(crate) fn test_clip(path: &Path, s: &Settings, frames: usize, luma: impl Fn(usize) -> u8) -> Result<(), String> {
    let mut e = platform::Encoder::new(path, s)?;
    let sound_to = |n: usize| n * 100 * RATE as usize / s.fphs as usize;
    let mut sent = 0;
    for n in 0..frames {
        let luma_size = (s.width * s.height) as usize;
        let mut yuv = vec![luma(n); luma_size];
        yuv.resize(luma_size * 3 / 2, 128);
        e.video(&yuv, 0)?;
        let to = sound_to(if e.sound_first() { frames } else { n + 1 });
        if to > sent {
            e.audio(&vec![0; (to - sent) * 2], 0)?;
        }
        sent = to;
    }
    e.finish()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn previews_turn_the_yuv_back_into_rgb() {
        // One colour fills each frame, so 4:2:0 loses nothing and the colour comes back.
        for c in [[255u8, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 255], [30, 140, 200]] {
            let rgba: Vec<u8> = (0..600 * 300).flat_map(|_| [c[0], c[1], c[2], 255]).collect();
            for interleaved in [true, false] {
                let mut yuv = Vec::new();
                yuv420(&rgba, 600, 300, interleaved, &mut yuv);
                let p = preview(&yuv, 600, 300, interleaved);
                assert_eq!((p.width, p.height), (200, 100));
                let last = &p.rgba[p.rgba.len() - 4..];
                assert!(last[..3].iter().zip(c).all(|(a, b)| a.abs_diff(b) <= 2), "{c:?} {last:?}");
                assert_eq!(last[3], 255);
            }
        }
    }

    #[test]
    fn yuv_is_bt709_limited_range() {
        // A 2x2 frame: white, black, pure red, pure blue.
        let rgba = [255, 255, 255, 255, 0, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255];
        let mut out = Vec::new();
        yuv420(&rgba, 2, 2, true, &mut out);
        assert_eq!(&out[..4], &[235, 16, 63, 32]);
        // Chroma of the average colour (127.5, 63.75, 127.5).
        assert_eq!(out.len(), 6);
        assert_eq!(&out[4..], &[150, 153]);
    }

    fn scene(xml: &str) -> Scene {
        am_core::model::read_project(&am_core::Document::parse(xml.as_bytes()).unwrap()).unwrap().0
    }

    fn opts(kind: Kind, short: u32) -> Options {
        Options { kind, short, rate: Rate::Full, hevc: false, quality: 50, jpeg: false, start_ms: None, end_ms: None }
    }

    #[test]
    fn estimates_follow_ams_formulas_over_the_range() {
        let s = scene(r#"<scene width="1080" height="1920" fps="30"><shape id="1" startTime="0" endTime="4000" s=".rect" /></scene>"#);
        // 1080x1920 at 30 fps, quality 50: 8 Mbps video, 192 kbps audio, 4 s.
        assert_eq!(estimate(&s, &opts(Kind::Video, 1080)), (8 * 1_048_576 + 196_608) * 4 / 8);
        let part = Options { start_ms: Some(1000), end_ms: Some(3000), ..opts(Kind::Video, 1080) };
        assert_eq!(estimate(&s, &part), (8 * 1_048_576 + 196_608) * 2 / 8);
        // A 30 fps scene's Reduced rate is 15 fps (QR.Lz: above 15 fps it halves).
        let gif = Options { rate: Rate::Reduced, ..opts(Kind::Gif, 180) };
        assert_eq!(size(&s, &gif), (180, 320));
        assert_eq!(estimate(&s, &gif), 180 * 320 * 15 * 4 / 3);
        let jpeg = Options { jpeg: true, quality: 80, ..opts(Kind::Images, 360) };
        assert_eq!(estimate(&s, &jpeg), 360 * 640 * 30 * 4 / 22);
        assert_eq!(frames(&s, &part), (3000, 30, 90));
    }

    #[test]
    fn bitrates_follow_ams_table() {
        // 1080x1080 is under 95% of 1920x1080, so it takes the 720 row: 5 Mbps at 30 fps.
        assert_eq!(video_bitrate(1080 * 1080, 30, 50, false), 5 * 1_048_576);
        assert_eq!(video_bitrate(1080 * 1920, 60, 50, false), 12 * 1_048_576);
        assert_eq!(video_bitrate(360 * 640, 12, 50, false), 786_432);
        // Quality 100 is the row's max; H.265 halves it; 90 is halfway from high to max.
        assert_eq!(video_bitrate(1080 * 1920, 60, 100, false), (25.0 * 1.5 * 1_048_576.0) as i32);
        assert_eq!(video_bitrate(1080 * 1920, 30, 90, true), (18.5 * 0.5 * 1_048_576.0) as i32);
        assert_eq!(audio_bitrate(1080 * 1080), 196_608);
        assert_eq!(audio_bitrate(320 * 180), 24_576);
        assert_eq!((rate_fphs(6000, Rate::Low), rate_fphs(1200, Rate::Reduced)), (1500, 800));
    }

    #[test]
    fn options_come_from_json() {
        let o = Options::parse(r#"{"kind":"images","short":360,"rate":"reduced","jpeg":true,"quality":80,"start_ms":2000,"end_ms":10000}"#).unwrap();
        assert_eq!(o, Options { rate: Rate::Reduced, jpeg: true, quality: 80, start_ms: Some(2000), end_ms: Some(10000), ..opts(Kind::Images, 360) });
    }

    #[test]
    fn zip_entries_read_back() {
        let mut out = Vec::new();
        let mut z = zip::Writer::new(&mut out);
        z.add("0001_0.png", b"hello hello hello").unwrap();
        z.add("0002_3.png", b"").unwrap();
        z.finish().unwrap();
        // The end record points at a central directory of two entries.
        let end = out.len() - 22;
        assert_eq!(&out[end..end + 4], &0x06054b50u32.to_le_bytes());
        assert_eq!(u16::from_le_bytes([out[end + 10], out[end + 11]]), 2);
        let dir = u32::from_le_bytes(out[end + 16..end + 20].try_into().unwrap()) as usize;
        assert_eq!(&out[dir..dir + 4], &0x02014b50u32.to_le_bytes());
        // The first entry inflates back to its data.
        let size = u32::from_le_bytes(out[18..22].try_into().unwrap()) as usize;
        let mut data = Vec::new();
        std::io::Read::read_to_end(&mut flate2::read::DeflateDecoder::new(&out[40..40 + size]), &mut data).unwrap();
        assert_eq!(data, b"hello hello hello");
    }
}
