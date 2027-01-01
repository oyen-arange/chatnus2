//! Windows' decoders and encoders, through Media Foundation: a source reader takes files apart and
//! decodes them, a sink writer encodes and writes the MP4. Its times are in 100 ns.

use crate::audio::{Pcm, RATE};
use crate::export::Settings;
use crate::video::{Planes, Yuv};
use std::path::Path;
use std::sync::OnceLock;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::CoIncrementMTAUsage;
use windows::Win32::System::Com::StructuredStorage::PROPVARIANT;
use windows::core::{GUID, HSTRING, Interface, Result};

const VIDEO: u32 = MF_SOURCE_READER_FIRST_VIDEO_STREAM.0 as u32;
const AUDIO: u32 = MF_SOURCE_READER_FIRST_AUDIO_STREAM.0 as u32;

/// Starts COM and Media Foundation once, for every thread, until the app exits.
fn start() -> Result<()> {
    static STARTED: OnceLock<Result<()>> = OnceLock::new();
    STARTED
        .get_or_init(|| unsafe {
            CoIncrementMTAUsage()?;
            MFStartup(MF_VERSION, MFSTARTUP_FULL)
        })
        .clone()
}

fn open(file: &Path) -> Result<IMFSourceReader> {
    start()?;
    unsafe { MFCreateSourceReaderFromURL(&HSTRING::from(file), None) }
}

/// Leaves only `stream` on, so the others are not read.
fn select(r: &IMFSourceReader, stream: u32) -> Result<()> {
    unsafe {
        r.SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS.0 as u32, false)?;
        r.SetStreamSelection(stream, true)
    }
}

/// The next sample of `stream` and its time in µs; none at the end.
fn read(r: &IMFSourceReader, stream: u32) -> Result<Option<(i64, IMFSample)>> {
    loop {
        let (mut flags, mut time, mut sample) = (0, 0, None);
        unsafe { r.ReadSample(stream, 0, None, Some(&mut flags), Some(&mut time), Some(&mut sample))? };
        if let Some(s) = sample {
            return Ok(Some(((time + 5).div_euclid(10), s)));
        }
        if flags as i32 & (MF_SOURCE_READERF_ENDOFSTREAM.0 | MF_SOURCE_READERF_ERROR.0) != 0 {
            return Ok(None);
        }
    }
}

fn media_type(major: GUID, sub: GUID) -> Result<IMFMediaType> {
    unsafe {
        let t = MFCreateMediaType()?;
        t.SetGUID(&MF_MT_MAJOR_TYPE, &major)?;
        t.SetGUID(&MF_MT_SUBTYPE, &sub)?;
        Ok(t)
    }
}

/// Two 32-bit values in one attribute, as frame sizes and rates are kept.
fn pair(a: u32, b: u32) -> u64 {
    (a as u64) << 32 | b as u64
}

/// The part of the coded picture that shows, as x, y, width and height, and the coded size.
fn picture(t: &IMFMediaType) -> Result<([usize; 4], [usize; 2])> {
    let size = unsafe { t.GetUINT64(&MF_MT_FRAME_SIZE)? };
    let (w, h) = ((size >> 32) as usize, size as u32 as usize);
    let mut bytes = [0u8; size_of::<MFVideoArea>()];
    let shown = if unsafe { t.GetBlob(&MF_MT_MINIMUM_DISPLAY_APERTURE, &mut bytes, None) }.is_ok() {
        // SAFETY: the attribute holds an MFVideoArea, plain integers.
        let a: MFVideoArea = unsafe { std::ptr::read_unaligned(bytes.as_ptr().cast()) };
        [a.OffsetX.value.max(0) as usize, a.OffsetY.value.max(0) as usize, a.Area.cx.max(0) as usize, a.Area.cy.max(0) as usize]
    } else {
        [0, 0, w, h]
    };
    let inside = shown[2] > 0 && shown[3] > 0 && shown[0] + shown[2] <= w && shown[1] + shown[3] <= h;
    Ok((if inside { shown } else { [0, 0, w, h] }, [w, h]))
}

/// Clockwise degrees to turn the video for display.
fn rotation(r: &IMFSourceReader) -> i32 {
    unsafe { r.GetNativeMediaType(VIDEO, 0).and_then(|t| t.GetUINT32(&MF_MT_VIDEO_ROTATION)) }.unwrap_or(0) as i32
}

pub fn frame_times(file: &Path) -> Option<Vec<i64>> {
    let r = open(file).ok()?;
    select(&r, VIDEO).ok()?;
    let mut times = Vec::new();
    // The samples come as the file has them, not decoded.
    while let Some((time, _)) = read(&r, VIDEO).ok()? {
        times.push(time);
    }
    Some(times)
}

pub fn probe(file: &Path) -> Option<(usize, usize, Option<i64>)> {
    let r = open(file).ok()?;
    let size = match unsafe { r.GetNativeMediaType(VIDEO, 0) } {
        Ok(t) => {
            let ([_, _, w, h], _) = picture(&t).ok()?;
            if rotation(&r) % 180 == 90 { (h, w) } else { (w, h) }
        }
        Err(_) => unsafe { r.GetNativeMediaType(AUDIO, 0) }.map(|_| (0, 0)).ok()?,
    };
    let length = unsafe { r.GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE.0 as u32, &MF_PD_DURATION) };
    let ms = length.ok().and_then(|v| u64::try_from(&v).ok()).map(|t| ((t + 5_000) / 10_000) as i64);
    Some((size.0, size.1, ms))
}

/// Decodes the first video track in order from the sync frame before where it was opened.
pub struct Stream {
    reader: IMFSourceReader,
    rotation: i32,
}
// SAFETY: used by one thread at a time, and Media Foundation's objects belong to no thread.
unsafe impl Send for Stream {}

impl Stream {
    pub fn open(file: &Path, from: i64) -> Option<Stream> {
        let open = || -> Result<Stream> {
            let r = open(file)?;
            select(&r, VIDEO)?;
            unsafe {
                // shortcut: 10-bit video decodes to P010 and is refused; read that too if a file needs it.
                r.SetCurrentMediaType(VIDEO, None, &media_type(MFMediaType_Video, MFVideoFormat_NV12)?)?;
                r.SetCurrentPosition(&GUID::zeroed(), &PROPVARIANT::from(from.max(0) * 10))?;
            }
            Ok(Stream { rotation: rotation(&r), reader: r })
        };
        open().ok()
    }

    /// Decodes on to the frame shown at `pts` µs.
    pub fn until(&mut self, pts: i64) -> Option<Planes> {
        loop {
            let (time, sample) = read(&self.reader, VIDEO).ok()??;
            // The file's times and the decoder's may be rounded differently.
            if time + 100 >= pts {
                return self.planes(&sample).ok().flatten();
            }
        }
    }

    fn planes(&self, sample: &IMFSample) -> Result<Option<Planes>> {
        // The size and colours are only sure once a frame is out.
        let t = unsafe { self.reader.GetCurrentMediaType(VIDEO)? };
        let ([x, y, width, height], [coded_w, coded_h]) = picture(&t)?;
        let native = unsafe { self.reader.GetNativeMediaType(VIDEO, 0)? };
        let tag = |key: &GUID| unsafe { t.GetUINT32(key).or_else(|_| native.GetUINT32(key)) }.unwrap_or(0) as i32;
        // shortcut: untagged video is taken as BT.601; Android may guess BT.709 for HD.
        let bt709 = tag(&MF_MT_YUV_MATRIX) == MFVideoTransferMatrix_BT709.0;
        let full_range = tag(&MF_MT_VIDEO_NOMINAL_RANGE) == MFNominalRange_0_255.0;
        let buffer = unsafe { sample.ConvertToContiguousBuffer()? };
        let convert = |data: &[u8], stride: usize| {
            let (luma, chroma) = data.split_at_checked(stride * coded_h)?;
            let y_plane = luma.get(y * stride + x..)?;
            let uv = chroma.get(y / 2 * stride + x / 2 * 2..)?;
            let row = width.div_ceil(2) * 2;
            if stride < x + row || uv.len() < (height.div_ceil(2) - 1) * stride + row {
                return None;
            }
            let p = Yuv { width, height, y: y_plane, y_stride: stride, u: uv, v: &uv[1..], chroma_stride: stride, chroma_step: 2, bt709, full_range };
            Some(p.planes(self.rotation))
        };
        unsafe {
            // A 2D buffer says how far apart its rows are; a plain one keeps to the media type.
            if let Ok(b) = buffer.cast::<IMF2DBuffer>() {
                let (mut at, mut pitch) = (std::ptr::null_mut(), 0);
                b.Lock2D(&mut at, &mut pitch)?;
                let stride = pitch.max(0) as usize;
                let planes = if at.is_null() { None } else { convert(std::slice::from_raw_parts(at, stride * (coded_h + coded_h.div_ceil(2))), stride) };
                b.Unlock2D()?;
                return Ok(planes);
            }
            let stride = t.GetUINT32(&MF_MT_DEFAULT_STRIDE).map_or(coded_w, |s| (s as i32).max(0) as usize);
            with_bytes(&buffer, |data| convert(data, stride))
        }
    }
}

/// What `f` makes of a buffer's bytes.
fn with_bytes<T>(buffer: &IMFMediaBuffer, f: impl FnOnce(&[u8]) -> T) -> Result<T> {
    let (mut at, mut len) = (std::ptr::null_mut(), 0);
    unsafe {
        buffer.Lock(&mut at, None, Some(&mut len))?;
        let r = f(if at.is_null() { &[] } else { std::slice::from_raw_parts(at, len as usize) });
        buffer.Unlock()?;
        Ok(r)
    }
}

pub fn pcm(file: &Path) -> Option<Pcm> {
    let decode = || -> Result<Option<Pcm>> {
        let r = open(file)?;
        select(&r, AUDIO)?;
        let want = media_type(MFMediaType_Audio, MFAudioFormat_PCM)?;
        unsafe {
            want.SetUINT32(&MF_MT_AUDIO_BITS_PER_SAMPLE, 16)?;
            r.SetCurrentMediaType(AUDIO, None, &want)?;
        }
        let mut samples: Vec<i16> = Vec::new();
        while let Some((_, s)) = read(&r, AUDIO)? {
            let buffer = unsafe { s.ConvertToContiguousBuffer()? };
            with_bytes(&buffer, |data| samples.extend(data.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]))))?;
        }
        // Asked for last: HE-AAC only shows its real rate once decoded.
        let t = unsafe { r.GetCurrentMediaType(AUDIO)? };
        let (rate, channels) = unsafe { (t.GetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND)?, t.GetUINT32(&MF_MT_AUDIO_NUM_CHANNELS)?) };
        Ok((!samples.is_empty()).then(|| Pcm::whole(rate, channels as usize, samples)))
    };
    decode().ok().flatten()
}

pub struct Encoder {
    writer: IMFSinkWriter,
    video: u32,
    audio: u32,
    fphs: i64,
    video_frames: i64,
    audio_frames: i64,
}
// SAFETY: as for `Stream`.
unsafe impl Send for Encoder {}

/// The sink writer interleaves the two itself.
pub const SOUND_FIRST: bool = false;

/// 100 ns units in a second.
const SECOND: i64 = 10_000_000;

impl Encoder {
    // shortcut: the index comes after the frames; players that stream the file want it first.
    pub fn new(path: &Path, s: &Settings) -> std::result::Result<Encoder, String> {
        let open = |gpu: u32| -> Result<Encoder> {
            start()?;
            unsafe {
                let mut attributes = None;
                MFCreateAttributes(&mut attributes, 2)?;
                let attributes = attributes.ok_or_else(windows::core::Error::empty)?;
                attributes.SetUINT32(&MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, gpu)?;
                attributes.SetGUID(&MF_TRANSCODE_CONTAINERTYPE, &MFTranscodeContainerType_MPEG4)?;
                let writer = MFCreateSinkWriterFromURL(&HSTRING::from(path), None, &attributes)?;

                // BT.709 limited range, as the frames are.
                let picture = |sub| -> Result<IMFMediaType> {
                    let t = media_type(MFMediaType_Video, sub)?;
                    t.SetUINT64(&MF_MT_FRAME_SIZE, pair(s.width, s.height))?;
                    t.SetUINT64(&MF_MT_FRAME_RATE, pair(s.fphs as u32, 100))?;
                    t.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pair(1, 1))?;
                    t.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
                    t.SetUINT32(&MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709.0 as u32)?;
                    t.SetUINT32(&MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709.0 as u32)?;
                    t.SetUINT32(&MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709.0 as u32)?;
                    t.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235.0 as u32)?;
                    Ok(t)
                };
                let coded = picture(if s.hevc { MFVideoFormat_HEVC } else { MFVideoFormat_H264 })?;
                coded.SetUINT32(&MF_MT_AVG_BITRATE, s.video_bitrate as u32)?;
                coded.SetUINT32(&MF_MT_MAX_KEYFRAME_SPACING, (s.fphs / 50).max(1) as u32)?;
                if !s.hevc {
                    coded.SetUINT32(&MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_High.0 as u32)?;
                }
                let video = writer.AddStream(&coded)?;
                let frames = picture(MFVideoFormat_NV12)?;
                frames.SetUINT32(&MF_MT_DEFAULT_STRIDE, s.width)?;
                writer.SetInputMediaType(video, &frames, None)?;

                let sound = |sub, bytes: u32| -> Result<IMFMediaType> {
                    let t = media_type(MFMediaType_Audio, sub)?;
                    t.SetUINT32(&MF_MT_AUDIO_BITS_PER_SAMPLE, 16)?;
                    t.SetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND, RATE)?;
                    t.SetUINT32(&MF_MT_AUDIO_NUM_CHANNELS, 2)?;
                    t.SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, bytes)?;
                    Ok(t)
                };
                // The bytes per second Microsoft's AAC encoder takes, the nearest to the wanted.
                let bytes = [12_000u32, 16_000, 20_000, 24_000].into_iter().min_by_key(|b| b.abs_diff(s.audio_bitrate as u32 / 8)).unwrap_or(24_000);
                let audio = writer.AddStream(&sound(MFAudioFormat_AAC, bytes)?)?;
                let pcm = sound(MFAudioFormat_PCM, RATE * 4)?;
                pcm.SetUINT32(&MF_MT_AUDIO_BLOCK_ALIGNMENT, 4)?;
                writer.SetInputMediaType(audio, &pcm, None)?;
                writer.BeginWriting()?;
                Ok(Encoder { writer, video, audio, fphs: s.fphs as i64, video_frames: 0, audio_frames: 0 })
            }
        };
        // An old GPU or driver may refuse a size or profile that Windows' own encoder takes.
        open(1).or_else(|_| open(0)).map_err(|e| format!("Windows could not start its {} encoder: {e}", if s.hevc { "H.265" } else { "H.264" }))
    }

    /// Writes `data` to `stream`, shown from `from` to `to` (100 ns).
    fn write(&self, stream: u32, data: &[u8], from: i64, to: i64) -> std::result::Result<(), String> {
        let write = || -> Result<()> {
            unsafe {
                let buffer = MFCreateMemoryBuffer(data.len() as u32)?;
                let mut at = std::ptr::null_mut();
                buffer.Lock(&mut at, None, None)?;
                std::ptr::copy_nonoverlapping(data.as_ptr(), at, data.len());
                buffer.Unlock()?;
                buffer.SetCurrentLength(data.len() as u32)?;
                let sample = MFCreateSample()?;
                sample.AddBuffer(&buffer)?;
                sample.SetSampleTime(from)?;
                sample.SetSampleDuration(to - from)?;
                self.writer.WriteSample(stream, &sample)
            }
        };
        write().map_err(|e| format!("the encoder stopped: {e}"))
    }

    pub fn video(&mut self, nv12: &[u8]) -> std::result::Result<(), String> {
        let at = |n: i64| n * 100 * SECOND / self.fphs;
        self.write(self.video, nv12, at(self.video_frames), at(self.video_frames + 1))?;
        self.video_frames += 1;
        Ok(())
    }

    pub fn audio(&mut self, samples: &[i16]) -> std::result::Result<(), String> {
        if samples.is_empty() {
            return Ok(());
        }
        let at = |n: i64| n * SECOND / RATE as i64;
        let end = self.audio_frames + samples.len() as i64 / 2;
        self.write(self.audio, bytemuck::cast_slice(samples), at(self.audio_frames), at(end))?;
        self.audio_frames = end;
        Ok(())
    }

    pub fn finish(self) -> std::result::Result<(), String> {
        unsafe { self.writer.Finalize() }.map_err(|e| format!("could not finish the video: {e}"))
    }
}
