//! Desktop decoding with the system's own decoders (`crate::os`) and output with cpal.

use super::Pcm;
use std::path::Path;
use std::sync::Arc;

/// The first audio track at its own rate and channel count, handed to `publish` whole; never
/// without one.
pub fn pcm(file: &Path, publish: &mut dyn FnMut(Arc<Pcm>)) {
    if let Some(p) = crate::os::pcm(file) {
        publish(Arc::new(p));
    }
}

/// Plays the mix from frame `from` on the default output (CoreAudio on a Mac) until `stop`,
/// keeping `shared.clock` on what is heard; false when no output opens.
pub fn output(_mixer: &super::Mixer, from: i64, shared: &super::Shared) -> bool {
    use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
    use std::sync::atomic::Ordering;
    let Some(mixer) = shared.mixer.get().cloned() else { return false };
    let Some(device) = cpal::default_host().default_output_device() else { return false };
    let config = cpal::StreamConfig { channels: 2, sample_rate: super::RATE, buffer_size: cpal::BufferSize::Default };
    // (frames played before the last buffer, when that buffer is heard), for the loop below.
    let heard = Arc::new(std::sync::Mutex::new(None::<(i64, i64)>));
    let h = heard.clone();
    let mut at = from;
    let stream = device.build_output_stream::<f32, _, _>(
        config,
        move |data, info| {
            let frames = data.len() / 2;
            for (d, s) in data.iter_mut().zip(mixer.render(at, frames)) {
                *d = s as f32 / 32768.0;
            }
            let t = info.timestamp();
            let ns = now_ns() + t.playback.duration_since(t.callback).as_nanos() as i64;
            *h.lock().unwrap_or_else(|e| e.into_inner()) = Some((at - from, ns));
            at += frames as i64;
        },
        |_| {},
        None,
    );
    let Ok(stream) = stream else { return false };
    if stream.play().is_err() {
        return false;
    }
    while !shared.stop.load(Ordering::Relaxed) {
        if let Some((frame, ns)) = *heard.lock().unwrap_or_else(|e| e.into_inner()) {
            *shared.clock.lock().unwrap_or_else(|e| e.into_inner()) = super::Clock::Played { frame, ns };
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    true
}

/// ns on one monotonic clock since the first call; only differences are used.
pub fn now_ns() -> i64 {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    START.get_or_init(std::time::Instant::now).elapsed().as_nanos() as i64
}
