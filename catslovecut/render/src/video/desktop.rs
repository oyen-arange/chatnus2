//! Desktop decoding with the system's own decoders (`crate::os`).

use super::Planes;
use crate::os;
use std::path::{Path, PathBuf};

/// The presentation time of every video frame in `file`, in µs, sorted.
pub fn frame_times(file: &Path) -> Option<Vec<i64>> {
    let mut times = os::frame_times(file)?;
    times.sort_unstable();
    (!times.is_empty()).then_some(times)
}

/// A media file's display size (turned as it shows; 0×0 for a sound) and length in ms, for the
/// add menu where no player reads them (Windows has no video_player).
pub use os::probe;

/// One decoder per file that keeps decoding frames in order from its last seek, so playback and
/// export read the next frame instead of seeking for each one. A jump back, or one further ahead
/// than [`SKIP_MAX`] frames, seeks to the frame wanted.
pub struct Decoder {
    file: PathBuf,
    /// Every frame's presentation time in µs, sorted: the order the decoder hands frames out in.
    times: Vec<i64>,
    /// The decoder, and the index in `times` of the next frame it gives.
    stream: Option<(os::Stream, usize)>,
}

/// Frames decoded and dropped to reach a later one; that beats a seek up to about this many.
const SKIP_MAX: usize = 90;

impl Decoder {
    pub fn open(file: &Path) -> Option<Decoder> {
        Some(Decoder { file: file.to_owned(), times: frame_times(file)?, stream: None })
    }

    /// The first frame at or after `pts` µs, the last one past the end, turned as the file says.
    pub fn frame(&mut self, pts: i64) -> Option<Planes> {
        let index = self.times.partition_point(|&t| t < pts).min(self.times.len() - 1);
        let pts = self.times[index];
        if let Some((mut s, next)) = self.stream.take()
            && next <= index
            && index - next <= SKIP_MAX
            && let Some(p) = s.until(pts)
        {
            self.stream = Some((s, index + 1));
            return Some(p);
        }
        let mut s = os::Stream::open(&self.file, pts)?;
        let p = s.until(pts)?;
        self.stream = Some((s, index + 1));
        Some(p)
    }

    /// `pts` itself: seeking lands on any frame, not only sync frames.
    pub fn key_at(&self, pts: i64) -> i64 {
        pts
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::audio::RATE;
    use crate::export::{Settings, test_clip};

    const CLIP: Settings = Settings { width: 320, height: 240, fphs: 3000, video_bitrate: 4_000_000, audio_bitrate: 131_072, hevc: false };

    #[test]
    fn streams_frames_in_order_and_seeks_back() {
        let dir = std::env::temp_dir().join(format!("am-video-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("ramp.mp4");
        // Frame n is grey 16 + n * 7, 30 frames at 30 fps.
        test_clip(&file, &CLIP, 30, |n| 16 + n as u8 * 7).unwrap();
        let mut d = Decoder::open(&file).unwrap();
        let times = d.times.clone();
        assert_eq!(times.len(), 30);
        assert!(times.iter().enumerate().all(|(n, t)| (t - n as i64 * 1_000_000 / 30).abs() < 1000), "{times:?}");
        let grey = |d: &mut Decoder, t: i64| d.frame(t).unwrap().y[0] as i32;
        // In order, then a skip ahead on the same decoder, then back, which seeks.
        for n in [0, 1, 2, 3, 10, 29, 5, 6] {
            let g = grey(&mut d, times[n]);
            assert!((g - (16 + n as i32 * 7)).abs() <= 3, "frame {n}: {g}");
        }
        // Past the end the last frame stays.
        assert!((grey(&mut d, 5_000_000) - 219).abs() <= 3);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn probes_size_and_length() {
        let dir = std::env::temp_dir().join(format!("am-probe-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (video, sound) = (dir.join("v.mp4"), dir.join("s.wav"));
        test_clip(&video, &CLIP, 60, |_| 128).unwrap();
        std::fs::write(&sound, crate::audio::wav(&vec![0; 3 * RATE as usize])).unwrap();
        let (w, h, ms) = probe(&video).unwrap();
        assert_eq!((w, h), (320, 240));
        assert!((ms.unwrap() - 2000).abs() < 100, "{ms:?}");
        let (w, h, ms) = probe(&sound).unwrap();
        assert_eq!((w, h), (0, 0));
        assert!((ms.unwrap() - 1500).abs() < 100, "{ms:?}");
        assert!(probe(&dir.join("missing.mp4")).is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
