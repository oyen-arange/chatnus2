//! Android decoding with the NDK's MediaExtractor and MediaCodec, into byte buffers.
// shortcut: only planar (I420) and semi-planar (NV12) output is read; read vendor layouts if a
// device reports one.

use super::{Planes, Yuv};
use ndk_sys as n;
use std::ffi::{CStr, c_char};
use std::os::fd::AsRawFd;
use std::path::Path;
use std::collections::VecDeque;
use std::ptr::{null, null_mut};
use std::sync::{Arc, Condvar, Mutex};

// Key names as text: the AMEDIAFORMAT_KEY_* symbols only exist from API 28 on.
pub(crate) fn int(f: *mut n::AMediaFormat, key: &CStr) -> Option<i32> {
    let mut v = 0;
    unsafe { n::AMediaFormat_getInt32(f, key.as_ptr(), &mut v) }.then_some(v)
}

pub(crate) struct Format(pub(crate) *mut n::AMediaFormat);
impl Drop for Format {
    fn drop(&mut self) {
        unsafe { n::AMediaFormat_delete(self.0) };
    }
}

/// The file's extractor with its first track of one kind selected, and that track's format.
pub(crate) struct Track {
    pub(crate) ex: *mut n::AMediaExtractor,
    pub(crate) format: Format,
    _file: std::fs::File,
}
impl Drop for Track {
    fn drop(&mut self) {
        unsafe { n::AMediaExtractor_delete(self.ex) };
    }
}

/// `kind` is the MIME prefix: `video/` or `audio/`.
pub(crate) fn open(file: &Path, kind: &[u8]) -> Option<Track> {
    let f = std::fs::File::open(file).ok()?;
    let len = f.metadata().ok()?.len() as i64;
    let ex = unsafe { n::AMediaExtractor_new() };
    if ex.is_null() {
        return None;
    }
    let mut t = Track { ex, format: Format(null_mut()), _file: f };
    if unsafe { n::AMediaExtractor_setDataSourceFd(ex, t._file.as_raw_fd(), 0, len) } != n::media_status_t::AMEDIA_OK {
        return None;
    }
    for i in 0..unsafe { n::AMediaExtractor_getTrackCount(ex) } {
        let format = Format(unsafe { n::AMediaExtractor_getTrackFormat(ex, i) });
        let mut mime: *const c_char = null();
        if unsafe { n::AMediaFormat_getString(format.0, c"mime".as_ptr(), &mut mime) }
            && unsafe { CStr::from_ptr(mime) }.to_bytes().starts_with(kind)
        {
            unsafe { n::AMediaExtractor_selectTrack(ex, i) };
            t.format = format;
            return Some(t);
        }
    }
    None
}

/// The presentation time of every video sample in `file`, in µs, sorted.
pub fn frame_times(file: &Path) -> Option<Vec<i64>> {
    scan(file).map(|s| s.0.clone())
}

/// Every sample's time and the sync samples' times of `file`, sorted, read once per file: each
/// extractor call is a trip to the media process (200 ms for 900 samples on the phone), and the
/// preview, its decoder and the timeline's tiles all need them. The key holds the size and time,
/// since a `/proc/self/fd/N` path names another file once the app reopens the phone's media.
// shortcut: kept until the app exits; a few bytes a frame.
fn scan(file: &Path) -> Option<Arc<(Vec<i64>, Vec<i64>)>> {
    type Key = (std::path::PathBuf, u64, Option<std::time::SystemTime>);
    static CACHE: Mutex<Option<std::collections::HashMap<Key, Arc<(Vec<i64>, Vec<i64>)>>>> = Mutex::new(None);
    let meta = std::fs::metadata(file).ok()?;
    let key = (file.to_owned(), meta.len(), meta.modified().ok());
    if let Some(s) = CACHE.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_default().get(&key) {
        return Some(s.clone());
    }
    let t = open(file, b"video/")?;
    let (mut times, mut keys) = (Vec::new(), Vec::new());
    loop {
        let pts = unsafe { n::AMediaExtractor_getSampleTime(t.ex) };
        if pts < 0 {
            break;
        }
        times.push(pts);
        if unsafe { n::AMediaExtractor_getSampleFlags(t.ex) } & n::AMEDIAEXTRACTOR_SAMPLE_FLAG_SYNC as u32 != 0 {
            keys.push(pts);
        }
        if !unsafe { n::AMediaExtractor_advance(t.ex) } {
            break;
        }
    }
    if times.is_empty() {
        return None;
    }
    times.sort_unstable();
    keys.sort_unstable();
    let s = Arc::new((times, keys));
    CACHE.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_default().insert(key, s.clone());
    Some(s)
}

pub(crate) struct Codec(pub(crate) *mut n::AMediaCodec);
impl Drop for Codec {
    fn drop(&mut self) {
        unsafe {
            n::AMediaCodec_stop(self.0);
            n::AMediaCodec_delete(self.0);
        }
    }
}

/// The decoder of one video, running on its own thread ahead of playback: it keeps the next few
/// frames ready, so drawing a frame rarely waits on the codec. It seeks only when asked for an
/// earlier frame, or for one past a keyframe it is far from.
pub struct Decoder {
    shared: Arc<(Mutex<State>, Condvar)>,
    keys: Vec<i64>,
    thread: Option<std::thread::JoinHandle<()>>,
}

#[derive(Default)]
struct State {
    /// Decoded frames in order, all at or after `want`.
    ready: VecDeque<(i64, Planes)>,
    /// The earliest frame wanted; the thread does not keep frames before it.
    want: i64,
    /// Seek to `want` before decoding on.
    seek: bool,
    /// The time of the last frame the thread decoded, kept or not.
    pos: Option<i64>,
    /// The thread reached the end of the video, or the codec failed.
    done: bool,
    closed: bool,
}

/// Frames decoded ahead: enough to ride out a slow decode, few enough to hold (3 MB each at 1080p).
const AHEAD: usize = 4;

impl Decoder {
    pub fn open(file: &Path) -> Option<Decoder> {
        let keys = scan(file)?.1.clone();
        let mut codec = Running::open(file)?;
        let shared = Arc::new((Mutex::new(State { seek: true, ..Default::default() }), Condvar::new()));
        let s = shared.clone();
        let thread = std::thread::spawn(move || codec.run(&s));
        Some(Decoder { shared, keys, thread: Some(thread) })
    }

    /// The sync frame at or before `pts` µs, the first frame when there is none.
    pub fn key_at(&self, pts: i64) -> i64 {
        self.keys[..self.keys.partition_point(|&k| k <= pts)].last().or(self.keys.first()).copied().unwrap_or(0)
    }

    /// The frame presented at `pts` µs, turned as the file says.
    pub fn frame(&mut self, pts: i64) -> Option<Planes> {
        let (lock, cv) = &*self.shared;
        let mut st = lock.lock().unwrap_or_else(|e| e.into_inner());
        let key = self.keys[..self.keys.partition_point(|&k| k <= pts)].last().copied().unwrap_or(i64::MIN);
        let at = st.ready.front().map(|f| f.0).or(st.pos);
        // Within a second, decoding on beats flushing the decoder, which holds frames back.
        let forward = !st.seek && matches!(at, Some(a) if a <= pts && (key <= a || pts - a < 1_000_000));
        if !forward {
            st.ready.clear();
            st.seek = true;
            st.done = false;
        }
        st.want = pts;
        cv.notify_all();
        // Bounded so a decoder that never answers cannot hang the render.
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        loop {
            while st.ready.front().is_some_and(|f| f.0 < pts) {
                st.ready.pop_front();
                cv.notify_all();
            }
            if let Some(f) = st.ready.pop_front() {
                cv.notify_all();
                return Some(f.1);
            }
            if st.done && !st.seek {
                return None;
            }
            let left = deadline.checked_duration_since(std::time::Instant::now())?;
            st = cv.wait_timeout(st, left).unwrap_or_else(|e| e.into_inner()).0;
        }
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        let (lock, cv) = &*self.shared;
        lock.lock().unwrap_or_else(|e| e.into_inner()).closed = true;
        cv.notify_all();
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// The extractor and codec, used only by the decoder's thread.
struct Running {
    codec: Codec,
    t: Track,
    width: usize,
    height: usize,
    rotation: i32,
    input_done: bool,
    /// The codec gave out its last frame.
    ended: bool,
}

// SAFETY: the extractor and codec move to the decoder's thread and are used only there; the NDK
// allows that.
unsafe impl Send for Running {}

enum Next {
    Frame(i64, Option<Planes>),
    End,
}

impl Running {
    fn open(file: &Path) -> Option<Running> {
        let t = open(file, b"video/")?;
        let (width, height) = (int(t.format.0, c"width")? as usize, int(t.format.0, c"height")? as usize);
        let rotation = int(t.format.0, c"rotation-degrees").unwrap_or(0);
        let mut mime: *const c_char = null();
        unsafe { n::AMediaFormat_getString(t.format.0, c"mime".as_ptr(), &mut mime) };
        let codec = Codec(unsafe { n::AMediaCodec_createDecoderByType(mime) });
        if codec.0.is_null()
            || unsafe { n::AMediaCodec_configure(codec.0, t.format.0, null_mut(), null_mut(), 0) } != n::media_status_t::AMEDIA_OK
            || unsafe { n::AMediaCodec_start(codec.0) } != n::media_status_t::AMEDIA_OK
        {
            return None;
        }
        Some(Running { codec, t, width, height, rotation, input_done: false, ended: false })
    }

    fn run(&mut self, shared: &(Mutex<State>, Condvar)) {
        let (lock, cv) = shared;
        let mut st = lock.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if st.closed {
                return;
            }
            if st.seek {
                st.seek = false;
                st.pos = None;
                unsafe {
                    n::AMediaCodec_flush(self.codec.0);
                    n::AMediaExtractor_seekTo(self.t.ex, st.want, n::SeekMode::AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC);
                }
                self.input_done = false;
                self.ended = false;
            }
            if st.done || st.ready.len() >= AHEAD {
                st = cv.wait(st).unwrap_or_else(|e| e.into_inner());
                continue;
            }
            let want = st.want;
            drop(st);
            let next = self.next(want);
            st = lock.lock().unwrap_or_else(|e| e.into_inner());
            if st.seek {
                // Asked for another place meanwhile: this frame is from the old one.
                continue;
            }
            match next {
                Some(Next::Frame(pts, planes)) => {
                    st.pos = Some(pts);
                    if let Some(p) = planes.filter(|_| pts >= st.want) {
                        st.ready.push_back((pts, p));
                    }
                }
                Some(Next::End) | None => st.done = true,
            }
            cv.notify_all();
        }
    }

    /// The next frame out of the codec; its pixels only if it is at or after `want`.
    fn next(&mut self, want: i64) -> Option<Next> {
        if self.ended {
            return Some(Next::End);
        }
        let (codec, ex) = (self.codec.0, self.t.ex);
        let eos = n::AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM as u32;
        // 10 ms waits, 5 s in all.
        for _ in 0..500 {
            if !self.input_done {
                let i = unsafe { n::AMediaCodec_dequeueInputBuffer(codec, 0) };
                if i >= 0 {
                    let mut cap = 0;
                    let buf = unsafe { n::AMediaCodec_getInputBuffer(codec, i as usize, &mut cap) };
                    let size = unsafe { n::AMediaExtractor_readSampleData(ex, buf, cap) };
                    let time = unsafe { n::AMediaExtractor_getSampleTime(ex) };
                    self.input_done = size < 0;
                    unsafe { n::AMediaCodec_queueInputBuffer(codec, i as usize, 0, size.max(0) as usize, time.max(0) as u64, if self.input_done { eos } else { 0 }) };
                    unsafe { n::AMediaExtractor_advance(ex) };
                    // Feed while the decoder takes input; wait on output only when it is full.
                    continue;
                }
            }
            let mut info = n::AMediaCodecBufferInfo { offset: 0, size: 0, presentationTimeUs: 0, flags: 0 };
            let o = unsafe { n::AMediaCodec_dequeueOutputBuffer(codec, &mut info, 10_000) };
            if o < 0 {
                continue;
            }
            let o = o as usize;
            let last = info.flags & eos != 0;
            let mut planes = None;
            if info.size > 0 && info.presentationTimeUs >= want {
                let mut cap = 0;
                let buf = unsafe { n::AMediaCodec_getOutputBuffer(codec, o, &mut cap) };
                let out = Format(unsafe { n::AMediaCodec_getOutputFormat(codec) });
                if !buf.is_null() {
                    let data = unsafe { std::slice::from_raw_parts(buf.add(info.offset as usize), info.size as usize) };
                    planes = picture(data, out.0, self.width, self.height).map(|p| p.planes(self.rotation));
                }
            }
            unsafe { n::AMediaCodec_releaseOutputBuffer(codec, o, false) };
            self.ended = last;
            if info.size > 0 {
                return Some(Next::Frame(info.presentationTimeUs, planes));
            }
            if last {
                return Some(Next::End);
            }
        }
        None
    }
}

/// `data` laid out as the decoder's output format says, if it is I420 or NV12 and big enough.
fn picture<'a>(data: &'a [u8], f: *mut n::AMediaFormat, width: usize, height: usize) -> Option<Yuv<'a>> {
    let stride = int(f, c"stride").map_or(width, |s| s as usize).max(width);
    let slice = int(f, c"slice-height").map_or(height, |s| s as usize).max(height);
    let (y, chroma) = data.split_at_checked(stride * slice)?;
    // MediaCodecInfo.CodecCapabilities: 19 COLOR_FormatYUV420Planar, 21 COLOR_FormatYUV420SemiPlanar.
    let (u, v, chroma_stride, chroma_step) = match int(f, c"color-format")? {
        19 => {
            let cs = stride.div_ceil(2);
            let (u, v) = chroma.split_at_checked(cs * slice.div_ceil(2))?;
            (u, v, cs, 1)
        }
        21 => (chroma, chroma.get(1..)?, stride, 2),
        _ => return None,
    };
    // The dataspace (HAL_DATASPACE_STANDARD_BT709 is 1 << 16, RANGE_FULL 1 << 27) is what the GPU
    // converts with; MediaTek decoders put 71 in color-standard, which is no MediaFormat value.
    // Untagged video is taken as BT.601 limited.
    let (bt709, full_range) = match int(f, c"android._dataspace") {
        Some(ds) if ds >> 16 & 0x3f != 0 => (ds >> 16 & 0x3f == 1, ds >> 27 & 7 == 1),
        _ => (int(f, c"color-standard") == Some(1), int(f, c"color-range") == Some(1)),
    };
    let (cw, ch) = (width.div_ceil(2), height.div_ceil(2));
    if v.len() < (ch - 1) * chroma_stride + (cw - 1) * chroma_step + 1 {
        return None;
    }
    Some(Yuv {
        width,
        height,
        y,
        y_stride: stride,
        u,
        v,
        chroma_stride,
        chroma_step,
        bt709,
        full_range,
    })
}
