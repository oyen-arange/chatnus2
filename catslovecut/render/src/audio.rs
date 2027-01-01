//! The scene's sound, mixed as AM's Fellini engine mixes it for preview and export (exp-032):
//! 48 kHz stereo 16-bit. Each clip is decoded at its own rate, scaled by its gain in 50 ms
//! steps, resampled linearly, spread to two channels, and added with 16-bit clipping.

use am_core::model::eval::Env;
use am_core::model::{ElementKind, Scene, SceneElement};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI16, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

#[cfg(target_os = "android")]
#[path = "audio/android.rs"]
mod platform;
#[cfg(not(target_os = "android"))]
#[path = "audio/desktop.rs"]
mod platform;

/// AM's output rate (`RG/Tuh.java:22`); two channels.
pub const RATE: u32 = 48_000;

/// Decoded sound: interleaved 16-bit samples at the file's own rate and channel count.
/// Filled from the front by the decoder while others read it: decoding a 41 s song took 6 s on
/// the phone, and playback only needs the part it plays first.
pub struct Pcm {
    pub rate: u32,
    pub channels: usize,
    samples: Box<[AtomicI16]>,
    /// Samples decoded so far, all of them once `done`.
    decoded: AtomicUsize,
    done: AtomicBool,
    /// Frames the file says it has, for the length until decoding ends.
    expected: usize,
}

impl Pcm {
    /// Empty, for `push`: room for `frames` frames and a second more.
    // shortcut: samples past that room are dropped; files whose stated length is wrong by more
    // than a second lose their end. Grow the buffer in chunks if that turns up.
    pub fn new(rate: u32, channels: usize, frames: usize) -> Pcm {
        let room = (frames + rate as usize) * channels;
        Pcm { rate, channels, samples: (0..room).map(|_| AtomicI16::new(0)).collect(), decoded: 0.into(), done: false.into(), expected: frames }
    }

    /// Decoded already.
    pub fn whole(rate: u32, channels: usize, samples: Vec<i16>) -> Pcm {
        let frames = samples.len() / channels.max(1);
        let len = samples.len();
        Pcm { rate, channels, samples: samples.into_iter().map(AtomicI16::new).collect(), decoded: len.into(), done: true.into(), expected: frames }
    }

    /// Appends decoded samples; one thread only.
    pub fn push(&self, more: &[i16]) {
        let at = self.decoded.load(Ordering::Relaxed);
        let end = (at + more.len()).min(self.samples.len());
        self.samples[at..end].iter().zip(more).for_each(|(s, v)| s.store(*v, Ordering::Relaxed));
        self.decoded.store(end, Ordering::Release);
    }

    /// Decoding ended, whole or not.
    pub fn finish(&self) {
        self.done.store(true, Ordering::Release);
    }

    fn sample(&self, i: usize) -> Option<i16> {
        (i < self.decoded.load(Ordering::Acquire)).then(|| self.samples[i].load(Ordering::Relaxed))
    }

    fn frames(&self) -> usize {
        if self.done.load(Ordering::Acquire) { self.decoded.load(Ordering::Acquire) / self.channels.max(1) } else { self.expected }
    }

    /// Whether frame `frame` is decoded, or never will be.
    fn has(&self, frame: usize) -> bool {
        self.done.load(Ordering::Acquire) || self.decoded.load(Ordering::Acquire) > frame * self.channels
    }

    fn wait_done(&self) {
        while !self.done.load(Ordering::Acquire) {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }
}

/// The file's first audio track, decoded once per file. The key holds the size and time, since
/// a `/proc/self/fd/N` path names another file once the app reopens the phone's media.
// shortcut: decoded sound stays cached until the app exits; evict when long songs use too much memory.
/// A second caller for a file being decoded waits for that decode instead of starting another.
fn pcm(file: &Path) -> Option<Arc<Pcm>> {
    type Key = (PathBuf, u64, Option<std::time::SystemTime>);
    type Slot = Arc<OnceLock<Option<Arc<Pcm>>>>;
    static CACHE: Mutex<Option<HashMap<Key, Slot>>> = Mutex::new(None);
    let meta = std::fs::metadata(file).ok()?;
    let key = (file.to_owned(), meta.len(), meta.modified().ok());
    let slot = CACHE.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_default().entry(key).or_default().clone();
    slot.get_or_init(|| {
        // The decoder hands the sound over once it knows its format and goes on filling it.
        let (tx, rx) = std::sync::mpsc::channel();
        let file = file.to_owned();
        std::thread::spawn(move || platform::pcm(&file, &mut |p| drop(tx.send(p))));
        rx.recv().ok().filter(|p| p.channels > 0 && p.rate > 0)
    })
    .clone()
}

/// `AudioThumbnailView.CjH`'s waveform of `file`: per 1/960 s of the file (50 frames at 48 kHz)
/// the largest of max(left, right), signed, divided by 256. Covers what is decoded so far; the
/// flag says whether that is all of it.
pub fn peaks(file: &Path) -> Option<(Vec<i8>, bool)> {
    pcm(file).map(|p| peaks_of(&p))
}

fn peaks_of(p: &Pcm) -> (Vec<i8>, bool) {
    let done = p.done.load(Ordering::Acquire);
    let ch = p.channels;
    let frames = p.decoded.load(Ordering::Acquire) / ch;
    let n = (frames as u64 * 960 / p.rate as u64) as usize;
    let out = (0..n)
        .map(|i| {
            let (a, b) = (i * p.rate as usize / 960, (i + 1) * p.rate as usize / 960);
            let top = (a..b.min(frames)).map(|f| (0..ch.min(2)).filter_map(|c| p.sample(f * ch + c)).max().unwrap_or(0)).max().unwrap_or(0);
            (top / 256) as i8
        })
        .collect();
    (out, done)
}

/// The beats of `file`'s sound (`beats::analyze` on its first two channels mixed), once it is
/// all decoded.
pub fn beats(file: &Path) -> Option<crate::beats::Beats> {
    let p = pcm(file)?;
    p.wait_done();
    let ch = p.channels;
    let frames = p.decoded.load(Ordering::Acquire) / ch;
    let mono: Vec<f32> = (0..frames)
        .map(|f| (0..ch.min(2)).filter_map(|c| p.sample(f * ch + c)).map(f32::from).sum::<f32>() / (32768.0 * ch.min(2) as f32))
        .collect();
    Some(crate::beats::analyze(&mono, p.rate))
}

/// Starts decoding the sound of `files`, so pressing play does not wait for it.
pub fn warm(files: Vec<PathBuf>) {
    std::thread::spawn(move || files.iter().for_each(|f| drop(pcm(f))));
}

/// One element's sound on the timeline, as `kDk.h.j` places it.
struct Clip {
    pcm: Arc<Pcm>,
    element: SceneElement,
    /// Timeline ms where the sound starts and stops, and the source ms it starts from.
    start_ms: i64,
    end_ms: i64,
    in_ms: i64,
    /// Gain at each 50 ms step from `start_ms`, filled as the clip plays.
    gains: Mutex<HashMap<i64, f32>>,
}

/// AM steps the gain every 50 ms (`L9/Db.java:15`) and ramps it linearly between steps.
const GAIN_STEP_MS: i64 = 50;

impl Clip {
    /// `kDk/V4u`: the element's own gain at a whole timeline ms.
    fn gain_at(&self, step: i64) -> f32 {
        let mut gains = self.gains.lock().unwrap_or_else(|e| e.into_inner());
        *gains.entry(step).or_insert_with(|| {
            let ms = self.start_ms + step * GAIN_STEP_MS;
            self.element.gain.at(&Env::for_element(&self.element, ms, 3000))
        })
    }

    /// Source sample `j` frames after the in point, channel `c`, with the gain applied as
    /// `Kl2/Db.java` does: a linear ramp across the step, truncated to 16 bits.
    fn gained(&self, j: usize, c: usize) -> i16 {
        let p = &self.pcm;
        let first = (self.in_ms as f64 / 1000.0 * p.rate as f64).round() as usize;
        let Some(s) = p.sample((first + j) * p.channels + c) else { return 0 };
        let step_frames = (GAIN_STEP_MS as f64 / 1000.0 * p.rate as f64).round() as usize;
        let (step, i) = (j / step_frames, j % step_frames);
        let (g0, g1) = (self.gain_at(step as i64), self.gain_at(step as i64 + 1));
        if g0 == 1.0 && g1 == 1.0 {
            return s;
        }
        let t = i as f32 / step_frames as f32;
        let g = (1.0 - t) * g0 + t * g1;
        (s as f32 * g).clamp(-32768.0, 32767.0) as i16
    }

    /// Output frame `k` after the clip's start, channel `c` of the source, resampled linearly
    /// (`sf/S.java`, libsamplerate's SRC_LINEAR) as s/32767 floats and truncated back. SRC_LINEAR
    /// starts from a copy of the first sample, so everything lags one source sample; a source
    /// already at 48 kHz is not resampled (exp-032 measured both).
    fn resampled(&self, k: usize, c: usize) -> i16 {
        if self.pcm.rate == RATE {
            return self.gained(k, c);
        }
        let pos = (k as f64 * self.pcm.rate as f64 / RATE as f64 - 1.0).max(0.0);
        let (j, frac) = (pos as usize, (pos.fract()) as f32);
        let a = self.gained(j, c) as f32 / 32767.0;
        let b = if frac > 0.0 { self.gained(j + 1, c) as f32 / 32767.0 } else { a };
        ((a + frac * (b - a)) * 32767.0).clamp(-32768.0, 32767.0) as i16
    }

    /// Frame `k` as stereo: `mCs/Db.java` copies mono to both sides and averages more than two.
    fn stereo(&self, k: usize) -> [i16; 2] {
        match self.pcm.channels {
            1 => [self.resampled(k, 0); 2],
            2 => [self.resampled(k, 0), self.resampled(k, 1)],
            n => {
                let sum: i32 = (0..n).map(|c| self.resampled(k, c) as i32).sum();
                [(sum / n as i32) as i16; 2]
            }
        }
    }
}

/// The sound of a scene, ready to render any stretch of it. It owns what it needs, so a
/// playback thread can keep it while the scene is edited; rebuild it after an edit.
pub struct Mixer {
    clips: Vec<Clip>,
}

impl Mixer {
    /// `file` finds the file of a media URI, as the renderer does. Waits until every sound is
    /// decoded.
    pub fn new(scene: &Scene, file: impl Fn(&str) -> Option<PathBuf>) -> Mixer {
        Mixer::streaming(scene, |u| {
            let f = file(u);
            if let Some(p) = f.as_deref().and_then(pcm) {
                p.wait_done();
            }
            f
        })
    }

    /// `new` without waiting: sound not yet decoded renders as silence (see `ready`).
    pub fn streaming(scene: &Scene, file: impl Fn(&str) -> Option<PathBuf>) -> Mixer {
        // shortcut: only top-level elements sound; nested scenes need their timing mapped
        // through the parent (`withAbsoluteTimingAndSpeedInScene`), add that with a fixture.
        let clips = scene.elements.iter().filter_map(|e| clip(e, &file)).collect();
        Mixer { clips }
    }

    /// Whether `ms` of sound from timeline frame `from` is decoded in every clip.
    pub fn ready(&self, from: i64, ms: i64) -> bool {
        self.clips.iter().all(|clip| {
            let s0 = (clip.start_ms as f64 / 1000.0 * RATE as f64).round() as i64;
            let e0 = (clip.end_ms as f64 / 1000.0 * RATE as f64).round() as i64;
            let until = (from + ms * RATE as i64 / 1000).min(e0) - s0;
            let p = &clip.pcm;
            let first = (clip.in_ms as f64 / 1000.0 * p.rate as f64).round() as usize;
            until <= 0 || p.has(first + (until as f64 * p.rate as f64 / RATE as f64) as usize)
        })
    }

    /// `frames` stereo frames from frame `from` of the timeline (at 48 kHz), interleaved.
    pub fn render(&self, from: i64, frames: usize) -> Vec<i16> {
        let mut out = vec![0i16; frames * 2];
        for clip in &self.clips {
            let s0 = (clip.start_ms as f64 / 1000.0 * RATE as f64).round() as i64;
            let e0 = (clip.end_ms as f64 / 1000.0 * RATE as f64).round() as i64;
            let (lo, hi) = (from.max(s0), (from + frames as i64).min(e0));
            for f in lo..hi {
                let [l, r] = clip.stereo((f - s0) as usize);
                let o = (f - from) as usize * 2;
                // `be5/h.java`: each track is added with 16-bit clipping, in element order.
                out[o] = (out[o] as i32 + l as i32).clamp(-32768, 32767) as i16;
                out[o + 1] = (out[o + 1] as i32 + r as i32).clamp(-32768, 32767) as i16;
            }
        }
        out
    }
}

/// Sound playing on the device's output, and the clock the preview follows while it plays.
/// Dropping it stops the sound.
pub struct Playback {
    shared: Arc<Shared>,
    from_ms: i64,
    /// When Play was pressed, on the platform's `now_ns` clock.
    started_ns: i64,
}

struct Shared {
    stop: AtomicBool,
    clock: Mutex<Clock>,
    /// What plays, for the level meter.
    mixer: OnceLock<Arc<Mixer>>,
}

#[derive(Clone, Copy)]
enum Clock {
    /// Decoding and opening the output: time stands at the start.
    Starting,
    /// The output had played `frame` frames at `ns` on the platform's `now_ns` clock.
    Played { frame: i64, ns: i64 },
    /// Nothing sounds or no output opened: the preview keeps its own clock.
    Off,
}

impl Playback {
    /// Plays from `from_ms` on a thread of its own. `files` maps the scene's media URIs to files.
    // shortcut: the sound is the scene as it was at the start; edits made while playing are heard
    // from the next start.
    pub fn start(scene: Scene, files: HashMap<String, PathBuf>, from_ms: i64) -> Playback {
        let shared = Arc::new(Shared { stop: AtomicBool::new(false), clock: Mutex::new(Clock::Starting), mixer: OnceLock::new() });
        let s = shared.clone();
        std::thread::spawn(move || {
            let mixer = s.mixer.get_or_init(|| Arc::new(Mixer::streaming(&scene, |u| files.get(u).cloned())));
            let from = (from_ms as f64 / 1000.0 * RATE as f64).round() as i64;
            // Starts once the first half second is decoded; the decoder runs ahead of the sound.
            while !mixer.ready(from, 500) && !s.stop.load(Ordering::Relaxed) {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            if mixer.clips.is_empty() || s.stop.load(Ordering::Relaxed) || !platform::output(mixer, from, &s) {
                *s.clock.lock().unwrap_or_else(|e| e.into_inner()) = Clock::Off;
            }
        });
        Playback { shared, from_ms, started_ns: platform::now_ns() }
    }

    /// Where the sound is on the timeline, in ms; None when the preview must keep its own clock.
    pub fn ms(&self) -> Option<i64> {
        match *self.shared.clock.lock().unwrap_or_else(|e| e.into_inner()) {
            Clock::Starting => Some(self.from_ms),
            Clock::Played { frame, ns } => {
                let now = platform::now_ns();
                let frames = frame as f64 + (now - ns) as f64 * RATE as f64 / 1e9;
                let ms = self.from_ms + (frames * 1000.0 / RATE as f64) as i64;
                // The speaker cannot be ahead of the time since Play. Some phones' first AAudio
                // timestamps are off by seconds, which put the playhead past the end and stopped play.
                Some(ms.clamp(self.from_ms, self.from_ms + (now - self.started_ns) / 1_000_000))
            }
            Clock::Off => None,
        }
    }
}

impl Playback {
    /// `QG.h`: the level of the sound heard now, 0 to 1 and over when it clips: the largest
    /// sample of every 8th frame of the 250-frame block playing, over 32767. 0 before it sounds.
    pub fn level(&self) -> f32 {
        let (Some(mixer), Some(ms)) = (self.shared.mixer.get(), self.ms()) else { return 0.0 };
        if !matches!(*self.shared.clock.lock().unwrap_or_else(|e| e.into_inner()), Clock::Played { .. }) {
            return 0.0;
        }
        let at = ms * RATE as i64 / 1000;
        let block = mixer.render(at - at % 250, 250);
        block.chunks(2).step_by(8).flatten().map(|s| s.unsigned_abs()).max().unwrap_or(0) as f32 / 32767.0
    }
}

impl Drop for Playback {
    fn drop(&mut self) {
        self.shared.stop.store(true, Ordering::Relaxed);
    }
}

/// `kDk.h.j`: an audio element's `src`, or a video fill's own sound, hidden or not.
fn clip(e: &SceneElement, file: &impl Fn(&str) -> Option<PathBuf>) -> Option<Clip> {
    let uri = if matches!(e.kind, ElementKind::Audio) { e.src.as_deref() } else { e.fill_video.as_deref() }?;
    // `k2h`: any speed other than 1 drops the element's sound.
    if e.speed_map.keyframes.iter().any(|k| (k.value - 1.0).abs() > 1e-4) {
        return None;
    }
    let pcm = pcm(&file(uri)?)?;
    let duration = (pcm.frames() as f64 * 1000.0 / pcm.rate as f64) as i64;
    let in_ms = (e.in_time as i64).clamp(0, duration);
    let out_ms = (e.out_time as i64).clamp(in_ms, duration);
    let start_ms = e.start_time as i64 - (e.in_time as i64).min(0);
    let end_ms = (e.end_time as i64).min(start_ms + out_ms - in_ms);
    (start_ms < e.end_time as i64).then(|| Clip { pcm, element: e.clone(), start_ms, end_ms, in_ms, gains: Mutex::default() })
}

/// `samples` (48 kHz stereo) as a 16-bit WAV file.
pub fn wav(samples: &[i16]) -> Vec<u8> {
    let data = samples.len() as u32 * 2;
    let mut w = Vec::with_capacity(44 + data as usize);
    w.extend(b"RIFF");
    w.extend((36 + data).to_le_bytes());
    w.extend(b"WAVEfmt ");
    w.extend(16u32.to_le_bytes());
    w.extend(1u16.to_le_bytes());
    w.extend(2u16.to_le_bytes());
    w.extend(RATE.to_le_bytes());
    w.extend((RATE * 4).to_le_bytes());
    w.extend(4u16.to_le_bytes());
    w.extend(16u16.to_le_bytes());
    w.extend(b"data");
    w.extend(data.to_le_bytes());
    for s in samples {
        w.extend(s.to_le_bytes());
    }
    w
}

#[cfg(test)]
mod tests {
    #[test]
    fn play_clock_never_runs_ahead_of_the_time_since_play() {
        let shared = Arc::new(Shared { stop: AtomicBool::new(false), clock: Mutex::new(Clock::Starting), mixer: OnceLock::new() });
        let now = platform::now_ns();
        let p = Playback { shared: shared.clone(), from_ms: 1000, started_ns: now };
        // A bad timestamp claiming 10 s already played, just after Play.
        *shared.clock.lock().unwrap() = Clock::Played { frame: 10 * RATE as i64, ns: now };
        let ms = p.ms().unwrap();
        assert!((1000..1100).contains(&ms), "{ms}");
        // A timestamp after the start frame keeps the playhead at the start, not before it.
        *shared.clock.lock().unwrap() = Clock::Played { frame: -(RATE as i64), ns: now };
        assert_eq!(p.ms(), Some(1000));
    }

    use super::*;

    fn clip(rate: u32, channels: usize, samples: Vec<i16>, start_ms: i64, in_ms: i64, gain: f32) -> Clip {
        let xml = format!(
            r#"<scene width="8" height="8" fps="30" totalTime="10000"><audio id="1" startTime="{start_ms}" endTime="10000" src="am:x.wav" outTime="10000"><gain value="{gain}" /></audio></scene>"#
        );
        let doc = am_core::Document::parse(xml.as_bytes()).unwrap();
        let element = am_core::model::read_project(&doc).unwrap().0.elements.remove(0);
        let pcm = Arc::new(Pcm::whole(rate, channels, samples));
        Clip { pcm, element, start_ms, end_ms: 10_000, in_ms, gains: Mutex::default() }
    }

    #[test]
    fn peaks_take_the_signed_top_of_each_window() {
        // Stereo at 48 kHz: 50 frames a value. The first window peaks at 1000 on the right, the
        // second stays below zero, and only half the third is decoded.
        let mut s = vec![0i16; 100 * 2];
        s[2 * 10 + 1] = 1000;
        s[100..200].fill(-512);
        let p = Pcm::new(48_000, 2, 150);
        p.push(&s);
        p.push(&[300; 50]);
        assert_eq!(peaks_of(&p), (vec![3, -2], false));
        p.push(&[300; 50]);
        p.finish();
        assert_eq!(peaks_of(&p), (vec![3, -2, 1], true));
    }

    #[test]
    fn plays_what_is_decoded_and_waits_for_the_rest() {
        let pcm = Arc::new(Pcm::new(48_000, 1, 48_000));
        let mut c = clip(48_000, 1, vec![], 0, 0, 1.0);
        c.pcm = pcm.clone();
        let mixer = Mixer { clips: vec![c] };
        // Until decoded, the length is the stated one and the sound is silence.
        assert_eq!(pcm.frames(), 48_000);
        assert!(!mixer.ready(0, 500));
        pcm.push(&vec![7; 24_001]);
        assert!(mixer.ready(0, 500) && !mixer.ready(0, 600));
        assert_eq!(mixer.render(24_000, 2), [7, 7, 0, 0]);
        // Ended short: the decoded part is the sound, and nothing more is waited for.
        pcm.finish();
        assert_eq!(pcm.frames(), 24_001);
        assert!(mixer.ready(0, 10_000));
    }

    #[test]
    fn places_scales_spreads_and_clips() {
        // Mono at 48 kHz from 1 ms in, half gain, starting 10 ms (480 frames) into the timeline.
        let ramp: Vec<i16> = (0..2000).map(|i| i as i16 * 10).collect();
        let quiet = clip(48_000, 1, ramp, 10, 1, 0.5);
        // Stereo at full scale that clips once added.
        let loud = clip(48_000, 2, vec![30_000; 4000], 0, 0, 1.0);
        let out = Mixer { clips: vec![quiet] }.render(470, 20);
        assert_eq!(&out[..4], &[0, 0, 0, 0]);
        // Frame 480 is source frame 48 (1 ms in) at half gain, on both sides.
        assert_eq!(&out[20..22], &[240, 240]);
        let both = Mixer { clips: vec![loud, clip(48_000, 1, vec![30_000; 4000], 0, 0, 1.0)] }.render(0, 2);
        assert_eq!(both, vec![32_767; 4]);
    }

    #[test]
    fn resamples_with_libsamplerates_one_sample_lag() {
        // 24 kHz to 48 kHz: frame k reads source position k/2 - 1, from a copy of the first sample.
        let c = clip(24_000, 1, vec![0, 1000, 2000, 3000], 0, 0, 1.0);
        let got: Vec<i16> = (0..6).map(|k| c.stereo(k)[0]).collect();
        assert_eq!(got, vec![0, 0, 0, 500, 1000, 1500]);
    }
}
