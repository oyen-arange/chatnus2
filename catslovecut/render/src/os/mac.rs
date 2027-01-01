//! The Mac's decoders and encoders, through mac.m.

use crate::audio::{Pcm, RATE};
use crate::export::Settings;
use crate::video::{Planes, Yuv};
use std::ffi::{CStr, CString, c_char, c_void};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

#[repr(C)]
struct Frame {
    y: *const u8,
    uv: *const u8,
    width: usize,
    height: usize,
    y_stride: usize,
    uv_stride: usize,
    rotation: i32,
    bt709: bool,
    full_range: bool,
}

unsafe extern "C" {
    fn am_mac_video_times(path: *const c_char, out: *mut *mut i64) -> usize;
    fn am_mac_probe(path: *const c_char, width: *mut i32, height: *mut i32, ms: *mut i64) -> bool;
    fn am_mac_video_open(path: *const c_char, from: i64) -> *mut c_void;
    fn am_mac_video_until(video: *mut c_void, pts: i64, out: *mut Frame) -> bool;
    fn am_mac_close(object: *mut c_void);
    fn am_mac_audio(path: *const c_char, rate: *mut u32, channels: *mut u32, whole: *mut bool, out: *mut *mut i16) -> usize;
    #[allow(clippy::too_many_arguments)]
    fn am_mac_export_open(path: *const c_char, width: i32, height: i32, fphs: i32, video_bitrate: i32, audio_bitrate: i32, hevc: bool, rate: i32, message: *mut c_char, size: usize) -> *mut c_void;
    fn am_mac_export_video(export: *mut c_void, nv12: *const u8, message: *mut c_char, size: usize) -> bool;
    fn am_mac_export_audio(export: *mut c_void, samples: *const i16, count: usize, message: *mut c_char, size: usize) -> bool;
    fn am_mac_export_finish(export: *mut c_void, message: *mut c_char, size: usize) -> bool;
    fn free(p: *mut c_void);
}

fn c_path(file: &Path) -> Option<CString> {
    CString::new(file.as_os_str().as_bytes()).ok()
}

/// Copies `n` values out of a buffer mac.m allocated, and frees it.
fn take<T: Copy>(p: *mut T, n: usize) -> Vec<T> {
    if p.is_null() {
        return Vec::new();
    }
    // SAFETY: mac.m allocated `p` with malloc and wrote `n` values to it.
    unsafe {
        let v = std::slice::from_raw_parts(p, n).to_vec();
        free(p.cast());
        v
    }
}

pub fn frame_times(file: &Path) -> Option<Vec<i64>> {
    let (path, mut out) = (c_path(file)?, std::ptr::null_mut());
    let n = unsafe { am_mac_video_times(path.as_ptr(), &mut out) };
    Some(take(out, n))
}

pub fn probe(file: &Path) -> Option<(usize, usize, Option<i64>)> {
    let (path, mut w, mut h, mut ms) = (c_path(file)?, 0, 0, 0);
    unsafe { am_mac_probe(path.as_ptr(), &mut w, &mut h, &mut ms) }.then_some((w as usize, h as usize, (ms >= 0).then_some(ms)))
}

/// An object of mac.m's, closed when dropped.
struct Object(*mut c_void);
// SAFETY: each is used by one thread at a time, which AVFoundation allows.
unsafe impl Send for Object {}
impl Drop for Object {
    fn drop(&mut self) {
        unsafe { am_mac_close(self.0) };
    }
}

pub struct Stream(Object);

impl Stream {
    pub fn open(file: &Path, from: i64) -> Option<Stream> {
        let video = unsafe { am_mac_video_open(c_path(file)?.as_ptr(), from) };
        (!video.is_null()).then_some(Stream(Object(video)))
    }

    pub fn until(&mut self, pts: i64) -> Option<Planes> {
        let mut f = std::mem::MaybeUninit::uninit();
        if !unsafe { am_mac_video_until(self.0.0, pts, f.as_mut_ptr()) } {
            return None;
        }
        // SAFETY: filled in when the call answers true, its planes valid until the next one.
        let (f, y, uv) = unsafe {
            let f: Frame = f.assume_init();
            let y = std::slice::from_raw_parts(f.y, f.y_stride * f.height);
            let uv = std::slice::from_raw_parts(f.uv, f.uv_stride * f.height.div_ceil(2));
            (f, y, uv)
        };
        let p = Yuv { width: f.width, height: f.height, y, y_stride: f.y_stride, u: uv, v: &uv[1..], chroma_stride: f.uv_stride, chroma_step: 2, bt709: f.bt709, full_range: f.full_range };
        Some(p.planes(f.rotation))
    }
}

pub fn pcm(file: &Path) -> Option<Pcm> {
    let (path, mut rate, mut channels, mut whole, mut out) = (c_path(file)?, 0, 0, false, std::ptr::null_mut());
    let n = unsafe { am_mac_audio(path.as_ptr(), &mut rate, &mut channels, &mut whole, &mut out) };
    let mut samples = take(out, n);
    if n == 0 {
        return None;
    }
    if let Some((start, length)) = whole.then(|| edit(&moov(file)?)).flatten() {
        let at = |s: f64| ((s * rate as f64).round() as usize * channels as usize).min(samples.len());
        let (from, to) = (at(start), if length > 0.0 { at(start + length) } else { samples.len() });
        samples.truncate(to);
        samples.drain(..from);
    }
    Some(Pcm::whole(rate, channels as usize, samples))
}

/// An MP4's index box.
fn moov(file: &Path) -> Option<Vec<u8>> {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = std::fs::File::open(file).ok()?;
    loop {
        let mut head = [0; 16];
        f.read_exact(&mut head[..8]).ok()?;
        let (mut size, mut read) = (u32::from_be_bytes(head[..4].try_into().ok()?) as u64, 8);
        if size == 1 {
            f.read_exact(&mut head[8..]).ok()?;
            (size, read) = (u64::from_be_bytes(head[8..].try_into().ok()?), 16);
        }
        let rest = size.checked_sub(read)?;
        if &head[4..8] == b"moov" {
            let mut b = Vec::new();
            f.take(rest).read_to_end(&mut b).ok()?;
            return Some(b);
        }
        f.seek(SeekFrom::Current(rest.try_into().ok()?)).ok()?;
    }
}

/// The boxes named `name` directly inside `b`.
fn boxes<'a>(mut b: &'a [u8], name: &'a [u8; 4]) -> impl Iterator<Item = &'a [u8]> {
    std::iter::from_fn(move || {
        while let Some((head, _)) = b.split_at_checked(8) {
            let size = u32::from_be_bytes(head[..4].try_into().ok()?) as usize;
            let (this, rest) = b.split_at_checked(size.max(8))?;
            b = rest;
            if &head[4..] == name {
                return Some(&this[8..]);
            }
        }
        None
    })
}

/// Where the edit list of a `moov`'s first audio track starts in the sound, and for how long, in
/// seconds; none without an edit list. AVFoundation's segments cannot say: they include the delay
/// it assumes.
// shortcut: only the first cut is read, as on Android; sound edited in several cuts plays on past it.
fn edit(moov: &[u8]) -> Option<(f64, f64)> {
    let int = |b: &[u8], at: usize| Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?));
    // Times are 64 bits wide in version 1 of these boxes.
    let long = |b: &[u8], at: usize| Some(((int(b, at)? as u64) << 32 | int(b, at + 4)? as u64) as i64);
    let scale = |b: &[u8]| int(b, if *b.first()? == 1 { 20 } else { 12 }).filter(|&s| s > 0).map(f64::from);
    let trak = boxes(moov, b"trak").find(|t| boxes(t, b"mdia").flat_map(|m| boxes(m, b"hdlr")).any(|h| h.get(8..12) == Some(b"soun")))?;
    let media_scale = scale(boxes(boxes(trak, b"mdia").next()?, b"mdhd").next()?)?;
    let movie_scale = scale(boxes(moov, b"mvhd").next()?)?;
    let list = boxes(boxes(trak, b"edts").next()?, b"elst").next()?;
    let wide = *list.first()? == 1;
    (0..int(list, 4)? as usize).find_map(|i| {
        let (length, start) = if wide { (long(list, 8 + i * 20)?, long(list, 16 + i * 20)?) } else { (int(list, 8 + i * 12)? as i64, int(list, 12 + i * 12)? as i32 as i64) };
        // -1 is an empty stretch before the sound.
        (start >= 0).then_some((start as f64 / media_scale, length as f64 / movie_scale))
    })
}

pub struct Encoder(Object);

/// AVAssetWriter now and then holds a frame back until it has sound from after it, forever if none
/// comes, so it gets all the sound at once.
pub const SOUND_FIRST: bool = true;

/// Runs `call` with a buffer for mac.m's error message.
fn check<T>(call: impl FnOnce(*mut c_char, usize) -> T, ok: impl FnOnce(&T) -> bool) -> Result<T, String> {
    let mut message = [0 as c_char; 512];
    let r = call(message.as_mut_ptr(), message.len());
    if ok(&r) { Ok(r) } else { Err(unsafe { CStr::from_ptr(message.as_ptr()) }.to_string_lossy().into_owned()) }
}

impl Encoder {
    pub fn new(path: &Path, s: &Settings) -> Result<Encoder, String> {
        let path = c_path(path).ok_or("bad path")?;
        let open = |m, n| unsafe { am_mac_export_open(path.as_ptr(), s.width as i32, s.height as i32, s.fphs, s.video_bitrate, s.audio_bitrate, s.hevc, RATE as i32, m, n) };
        check(open, |e| !e.is_null()).map(|e| Encoder(Object(e)))
    }

    pub fn video(&mut self, nv12: &[u8]) -> Result<(), String> {
        check(|m, n| unsafe { am_mac_export_video(self.0.0, nv12.as_ptr(), m, n) }, |ok| *ok).map(drop)
    }

    pub fn audio(&mut self, samples: &[i16]) -> Result<(), String> {
        check(|m, n| unsafe { am_mac_export_audio(self.0.0, samples.as_ptr(), samples.len() / 2, m, n) }, |ok| *ok).map(drop)
    }

    pub fn finish(self) -> Result<(), String> {
        check(|m, n| unsafe { am_mac_export_finish(self.0.0, m, n) }, |ok| *ok).map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn boxed(name: &[u8; 4], body: &[u8]) -> Vec<u8> {
        [&(body.len() as u32 + 8).to_be_bytes()[..], name, body].concat()
    }

    fn ints(v: &[i32]) -> Vec<u8> {
        v.iter().flat_map(|i| i.to_be_bytes()).collect()
    }

    #[test]
    fn reads_the_sound_tracks_edit() {
        let trak = |kind: &[u8; 4], list: &[i32]| {
            let mdia = [boxed(b"mdhd", &ints(&[0, 0, 0, 48_000, 0])), boxed(b"hdlr", &[&[0; 8][..], kind].concat())].concat();
            boxed(b"trak", &[boxed(b"edts", &boxed(b"elst", &ints(list))), boxed(b"mdia", &mdia)].concat())
        };
        let moov = |sound: &[i32]| [boxed(b"mvhd", &ints(&[0, 0, 0, 1000, 0])), trak(b"vide", &[0, 1, 9000, 7, 65536]), trak(b"soun", sound)].concat();
        // An empty stretch, then 2.5 s of the media from sample 1024.
        assert_eq!(edit(&moov(&[0, 2, 40, -1, 65536, 2500, 1024, 65536])), Some((1024.0 / 48_000.0, 2.5)));
        assert_eq!(edit(&moov(&[0, 0])), None);
        // Cut short, it is none.
        assert_eq!(edit(&moov(&[0, 1, 2500])), None);
    }
}
