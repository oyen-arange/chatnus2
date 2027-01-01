//! Android decoding with MediaCodec and output with AAudio.

use super::{Clock, Mixer, Pcm, RATE, Shared};
use crate::video::android::{Codec, Format, int, open};
use ndk_sys as n;
use std::ffi::c_char;
use std::path::Path;
use std::ptr::{null, null_mut};
use std::sync::Arc;
use std::sync::atomic::Ordering;

/// The first audio track at its own rate and channel count, as 16-bit samples. `publish` gets
/// it as soon as its format is known, and it fills while this decodes; never without one.
pub fn pcm(file: &Path, publish: &mut dyn FnMut(Arc<Pcm>)) {
    let mut out = None;
    decode(file, publish, &mut out);
    if let Some(p) = out {
        p.finish();
    }
}

fn decode(file: &Path, publish: &mut dyn FnMut(Arc<Pcm>), out: &mut Option<Arc<Pcm>>) -> Option<()> {
    let t = open(file, b"audio/")?;
    let mut duration_us = 0i64;
    let has_duration = unsafe { n::AMediaFormat_getInt64(t.format.0, c"durationUs".as_ptr(), &mut duration_us) } && duration_us > 0;
    let mut mime: *const c_char = null();
    unsafe { n::AMediaFormat_getString(t.format.0, c"mime".as_ptr(), &mut mime) };
    if mime.is_null() {
        return None;
    }
    let codec = Codec(unsafe { n::AMediaCodec_createDecoderByType(mime) });
    if codec.0.is_null()
        || unsafe { n::AMediaCodec_configure(codec.0, t.format.0, null_mut(), null_mut(), 0) } != n::media_status_t::AMEDIA_OK
        || unsafe { n::AMediaCodec_start(codec.0) } != n::media_status_t::AMEDIA_OK
    {
        return None;
    }
    let (mut rate, mut channels) = (int(t.format.0, c"sample-rate")?, int(t.format.0, c"channel-count")?);
    // AudioFormat.ENCODING_PCM_16BIT is 2, ENCODING_PCM_FLOAT 4.
    let mut float = false;
    let eos = n::AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM as u32;
    let (mut samples, mut input_done, mut idle) = (Vec::new(), false, 0);
    // Bounded so a decoder that stops answering cannot hang: 5 s of 10 ms waits in a row.
    while idle < 500 {
        if !input_done {
            let i = unsafe { n::AMediaCodec_dequeueInputBuffer(codec.0, 0) };
            if i >= 0 {
                let mut cap = 0;
                let buf = unsafe { n::AMediaCodec_getInputBuffer(codec.0, i as usize, &mut cap) };
                let size = unsafe { n::AMediaExtractor_readSampleData(t.ex, buf, cap) };
                let time = unsafe { n::AMediaExtractor_getSampleTime(t.ex) };
                input_done = size < 0;
                unsafe { n::AMediaCodec_queueInputBuffer(codec.0, i as usize, 0, size.max(0) as usize, time.max(0) as u64, if input_done { eos } else { 0 }) };
                unsafe { n::AMediaExtractor_advance(t.ex) };
            }
        }
        let mut info = n::AMediaCodecBufferInfo { offset: 0, size: 0, presentationTimeUs: 0, flags: 0 };
        let o = unsafe { n::AMediaCodec_dequeueOutputBuffer(codec.0, &mut info, 10_000) };
        if o == n::AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED as isize {
            let f = Format(unsafe { n::AMediaCodec_getOutputFormat(codec.0) });
            rate = int(f.0, c"sample-rate").unwrap_or(rate);
            channels = int(f.0, c"channel-count").unwrap_or(channels);
            float = int(f.0, c"pcm-encoding") == Some(4);
            continue;
        }
        if o < 0 {
            idle += 1;
            continue;
        }
        idle = 0;
        let mut cap = 0;
        let buf = unsafe { n::AMediaCodec_getOutputBuffer(codec.0, o as usize, &mut cap) };
        if !buf.is_null() && info.size > 0 {
            let data = unsafe { std::slice::from_raw_parts(buf.add(info.offset as usize), info.size as usize) };
            // Without a stated length the sound goes over whole at the end.
            if out.is_none() && has_duration && rate > 0 && channels > 0 {
                let p = Arc::new(Pcm::new(rate as u32, channels as usize, (duration_us as f64 / 1e6 * rate as f64).ceil() as usize));
                publish(p.clone());
                *out = Some(p);
            }
            if float {
                let f = |b: &[u8]| f32::from_le_bytes([b[0], b[1], b[2], b[3]]);
                samples.extend(data.chunks_exact(4).map(|b| (f(b) * 32767.0).clamp(-32768.0, 32767.0) as i16));
            } else {
                samples.extend(data.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]])));
            }
        }
        unsafe { n::AMediaCodec_releaseOutputBuffer(codec.0, o as usize, false) };
        if let Some(p) = out {
            p.push(&samples);
            samples.clear();
        }
        if info.flags & eos != 0 {
            if out.is_none() {
                publish(Arc::new(Pcm::whole(rate as u32, channels as usize, samples)));
            }
            return Some(());
        }
    }
    None
}

/// Plays the mix from timeline frame `from` until `shared.stop`, keeping `shared.clock` on the
/// frames the speaker has played. False when no output stream opens.
pub fn output(mixer: &Mixer, from: i64, shared: &Shared) -> bool {
    let mut b = null_mut();
    if unsafe { n::AAudio_createStreamBuilder(&mut b) } != n::AAUDIO_OK as i32 {
        return false;
    }
    let mut s = null_mut();
    let opened = unsafe {
        n::AAudioStreamBuilder_setFormat(b, n::AAUDIO_FORMAT_PCM_I16 as i32);
        n::AAudioStreamBuilder_setChannelCount(b, 2);
        n::AAudioStreamBuilder_setSampleRate(b, RATE as i32);
        // A smaller buffer, so the playhead waits less after Play (Bluetooth adds its own delay).
        n::AAudioStreamBuilder_setPerformanceMode(b, n::AAUDIO_PERFORMANCE_MODE_LOW_LATENCY as i32);
        let r = n::AAudioStreamBuilder_openStream(b, &mut s);
        n::AAudioStreamBuilder_delete(b);
        r == n::AAUDIO_OK as i32
    };
    if !opened || unsafe { n::AAudioStream_requestStart(s) } != n::AAUDIO_OK as i32 {
        if opened {
            unsafe { n::AAudioStream_close(s) };
        }
        return false;
    }
    // 20 ms a write, waiting at most 200 ms for room.
    const CHUNK: usize = 960;
    let mut at = from;
    while !shared.stop.load(Ordering::Relaxed) {
        let chunk = mixer.render(at, CHUNK);
        let wrote = unsafe { n::AAudioStream_write(s, chunk.as_ptr().cast(), CHUNK as i32, 200_000_000) };
        if wrote < 0 {
            break;
        }
        at += wrote as i64;
        let (mut frame, mut ns) = (0, 0);
        if unsafe { n::AAudioStream_getTimestamp(s, n::CLOCK_MONOTONIC as i32, &mut frame, &mut ns) } == n::AAUDIO_OK as i32 {
            *shared.clock.lock().unwrap_or_else(|e| e.into_inner()) = Clock::Played { frame, ns };
        }
    }
    unsafe {
        n::AAudioStream_requestStop(s);
        n::AAudioStream_close(s);
    }
    true
}

/// CLOCK_MONOTONIC in ns, the clock AAudio's timestamps use.
pub fn now_ns() -> i64 {
    let mut t = n::timespec { tv_sec: 0, tv_nsec: 0 };
    unsafe { n::clock_gettime(n::CLOCK_MONOTONIC as i32, &mut t) };
    t.tv_sec as i64 * 1_000_000_000 + t.tv_nsec as i64
}
