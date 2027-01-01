//! Android encoding: MediaCodec's H.264 and AAC encoders fed from byte buffers, into MediaMuxer.

use super::Settings;
use crate::audio::RATE;
use crate::video::android::{Codec, Format};
use ndk_sys as n;
use std::os::fd::AsRawFd;
use std::path::Path;
use std::ptr::null_mut;

const OK: n::media_status_t = n::media_status_t::AMEDIA_OK;
const EOS: u32 = n::AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM;
const CODEC_CONFIG: u32 = n::AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG;
/// Waits on a codec: 10 ms at a time, 10 s in all, so a stuck encoder cannot hang the export.
const WAIT_US: i64 = 10_000;
const TRIES: u32 = 1000;

struct Track {
    codec: Codec,
    /// The muxer's track, once the encoder has said its output format.
    index: Option<usize>,
    done: bool,
}

pub struct Encoder {
    muxer: *mut n::AMediaMuxer,
    _file: std::fs::File,
    video: Track,
    audio: Track,
    /// NV12 (MediaCodec colour format 21) or I420 (19), whichever the encoder took.
    interleaved: bool,
    started: bool,
    /// Samples encoded before both tracks were known, when the muxer cannot take them yet.
    waiting: Vec<(bool, Vec<u8>, n::AMediaCodecBufferInfo)>,
    /// Bytes the last `queue` call took.
    last_taken: usize,
}

impl Drop for Encoder {
    fn drop(&mut self) {
        unsafe { n::AMediaMuxer_delete(self.muxer) };
    }
}

fn format(entries: &[(&std::ffi::CStr, i32)], mime: &std::ffi::CStr) -> Format {
    let f = Format(unsafe { n::AMediaFormat_new() });
    unsafe { n::AMediaFormat_setString(f.0, c"mime".as_ptr(), mime.as_ptr()) };
    for (k, v) in entries {
        unsafe { n::AMediaFormat_setInt32(f.0, k.as_ptr(), *v) };
    }
    f
}

fn encoder(mime: &std::ffi::CStr, f: &Format) -> Option<Codec> {
    let c = Codec(unsafe { n::AMediaCodec_createEncoderByType(mime.as_ptr()) });
    let flag = n::AMEDIACODEC_CONFIGURE_FLAG_ENCODE as u32;
    (!c.0.is_null()
        && unsafe { n::AMediaCodec_configure(c.0, f.0, null_mut(), null_mut(), flag) } == OK
        && unsafe { n::AMediaCodec_start(c.0) } == OK)
        .then_some(c)
}

// SAFETY: the codecs and the muxer are used by one thread at a time, which the NDK allows; the
// export hands the encoder to its own thread and never touches it again.
unsafe impl Send for Encoder {}

impl Encoder {
    pub fn new(path: &Path, s: &Settings) -> Result<Encoder, String> {
        let file = std::fs::File::create(path).map_err(|e| format!("{}: {e}", path.display()))?;
        let muxer = unsafe { n::AMediaMuxer_new(file.as_raw_fd(), n::OutputFormat::AMEDIAMUXER_OUTPUT_FORMAT_MPEG_4) };
        if muxer.is_null() {
            return Err("could not start the MP4 writer".into());
        }
        let mime = if s.hevc { c"video/hevc" } else { c"video/avc" };
        // MediaFormat keys: color-standard 1 BT.709, color-range 2 limited, color-transfer 3 SDR video.
        let video = |color| {
            let f = format(
                &[
                    (c"width", s.width as i32),
                    (c"height", s.height as i32),
                    (c"bitrate", s.video_bitrate),
                    (c"i-frame-interval", 2),
                    (c"color-format", color),
                    (c"color-standard", 1),
                    (c"color-range", 2),
                    (c"color-transfer", 3),
                ],
                mime,
            );
            unsafe { n::AMediaFormat_setFloat(f.0, c"frame-rate".as_ptr(), s.fphs as f32 / 100.0) };
            encoder(mime, &f)
        };
        let (video, interleaved) = match video(21) {
            Some(c) => (c, true),
            None => (video(19).ok_or(if s.hevc { "no H.265 encoder takes this frame size" } else { "no H.264 encoder takes this frame size" })?, false),
        };
        // aac-profile 2 is AAC-LC.
        let af = format(&[(c"sample-rate", RATE as i32), (c"channel-count", 2), (c"bitrate", s.audio_bitrate), (c"aac-profile", 2)], c"audio/mp4a-latm");
        let audio = encoder(c"audio/mp4a-latm", &af).ok_or("no AAC encoder")?;
        Ok(Encoder {
            muxer,
            _file: file,
            video: Track { codec: video, index: None, done: false },
            audio: Track { codec: audio, index: None, done: false },
            interleaved,
            started: false,
            waiting: Vec::new(),
            last_taken: 0,
        })
    }

    /// Whether `video` takes NV12 rather than I420.
    pub fn interleaved(&self) -> bool {
        self.interleaved
    }

    /// Whether `audio` takes all the sound in one call, not a stretch per frame.
    pub fn sound_first(&self) -> bool {
        false
    }

    /// One frame, as YUV 4:2:0 at the export size (`Renderer::render_yuv`), presented at `pts_us`.
    pub fn video(&mut self, yuv: &[u8], pts_us: i64) -> Result<(), String> {
        self.queue(true, yuv, pts_us, false)
    }

    /// 48 kHz stereo samples starting at `pts_us`, in pieces as large as the encoder takes.
    pub fn audio(&mut self, samples: &[i16], pts_us: i64) -> Result<(), String> {
        let bytes: Vec<u8> = samples.iter().flat_map(|s| s.to_le_bytes()).collect();
        let mut at = 0;
        while at < bytes.len() {
            let pts = pts_us + (at / 4) as i64 * 1_000_000 / RATE as i64;
            at += self.queue(false, &bytes[at..], pts, false).map(|_| self.last_taken)?;
        }
        Ok(())
    }

    pub fn finish(mut self) -> Result<(), String> {
        self.queue(true, &[], 0, true)?;
        self.queue(false, &[], 0, true)?;
        for _ in 0..TRIES {
            if self.video.done && self.audio.done {
                break;
            }
            self.drain(true)?;
            self.drain(false)?;
        }
        if !(self.video.done && self.audio.done) {
            return Err("the encoder did not finish".into());
        }
        if unsafe { n::AMediaMuxer_stop(self.muxer) } != OK {
            return Err("could not finish the MP4 file".into());
        }
        Ok(())
    }
}

impl Encoder {
    /// Puts `data` (as much as one input buffer holds; `last_taken` says how much) into the video
    /// or audio encoder, draining finished output while it waits for room.
    fn queue(&mut self, video: bool, data: &[u8], pts_us: i64, end: bool) -> Result<(), String> {
        for _ in 0..TRIES {
            let codec = if video { self.video.codec.0 } else { self.audio.codec.0 };
            let i = unsafe { n::AMediaCodec_dequeueInputBuffer(codec, WAIT_US) };
            if i >= 0 {
                let mut cap = 0;
                let buf = unsafe { n::AMediaCodec_getInputBuffer(codec, i as usize, &mut cap) };
                let take = data.len().min(cap);
                if video && take < data.len() {
                    return Err(format!("the encoder's buffer ({cap} bytes) cannot hold a frame"));
                }
                unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), buf, take) };
                let flags = if end { EOS } else { 0 };
                unsafe { n::AMediaCodec_queueInputBuffer(codec, i as usize, 0, take, pts_us.max(0) as u64, flags) };
                self.last_taken = take;
                return self.drain(video);
            }
            self.drain(true)?;
            self.drain(false)?;
        }
        Err("the encoder stopped taking input".into())
    }

    /// Moves whatever one encoder has finished into the file.
    fn drain(&mut self, video: bool) -> Result<(), String> {
        loop {
            let track = if video { &mut self.video } else { &mut self.audio };
            if track.done {
                return Ok(());
            }
            let mut info = n::AMediaCodecBufferInfo { offset: 0, size: 0, presentationTimeUs: 0, flags: 0 };
            let o = unsafe { n::AMediaCodec_dequeueOutputBuffer(track.codec.0, &mut info, 0) };
            if o == n::AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED as isize {
                let f = Format(unsafe { n::AMediaCodec_getOutputFormat(track.codec.0) });
                let index = unsafe { n::AMediaMuxer_addTrack(self.muxer, f.0) };
                if index < 0 {
                    return Err("the MP4 writer refused a track".into());
                }
                track.index = Some(index as usize);
                self.start()?;
                continue;
            }
            if o < 0 {
                return Ok(());
            }
            let flags = info.flags;
            track.done = flags & EOS != 0;
            if info.size > 0 && flags & CODEC_CONFIG == 0 {
                let mut cap = 0;
                let buf = unsafe { n::AMediaCodec_getOutputBuffer(track.codec.0, o as usize, &mut cap) };
                let data = unsafe { std::slice::from_raw_parts(buf.add(info.offset as usize), info.size as usize) }.to_vec();
                info.offset = 0;
                self.write(video, data, info)?;
            }
            let track = if video { &self.video } else { &self.audio };
            unsafe { n::AMediaCodec_releaseOutputBuffer(track.codec.0, o as usize, false) };
        }
    }

    fn start(&mut self) -> Result<(), String> {
        if self.started || self.video.index.is_none() || self.audio.index.is_none() {
            return Ok(());
        }
        if unsafe { n::AMediaMuxer_start(self.muxer) } != OK {
            return Err("could not start the MP4 file".into());
        }
        self.started = true;
        for (video, data, info) in std::mem::take(&mut self.waiting) {
            self.write(video, data, info)?;
        }
        Ok(())
    }

    fn write(&mut self, video: bool, data: Vec<u8>, mut info: n::AMediaCodecBufferInfo) -> Result<(), String> {
        if !self.started {
            self.waiting.push((video, data, info));
            return Ok(());
        }
        let index = if video { self.video.index } else { self.audio.index }.unwrap_or(0);
        info.flags &= !EOS;
        if unsafe { n::AMediaMuxer_writeSampleData(self.muxer, index, data.as_ptr(), &info) } != OK {
            return Err("could not write to the MP4 file".into());
        }
        Ok(())
    }
}
