//! Desktop video export with the system's own encoders (`crate::os`), which take NV12 frames.

use super::Settings;
use std::path::Path;

pub struct Encoder(crate::os::Encoder);

impl Encoder {
    pub fn new(path: &Path, s: &Settings) -> Result<Encoder, String> {
        crate::os::Encoder::new(path, s).map(Encoder)
    }

    /// Frames come as NV12.
    pub fn interleaved(&self) -> bool {
        true
    }

    /// Whether `audio` takes all the sound in one call, not a stretch per frame.
    pub fn sound_first(&self) -> bool {
        crate::os::SOUND_FIRST
    }

    // shortcut: frames are taken in order at the export rate; the pts is not passed on.
    pub fn video(&mut self, yuv: &[u8], _pts_us: i64) -> Result<(), String> {
        self.0.video(yuv)
    }

    pub fn audio(&mut self, samples: &[i16], _pts_us: i64) -> Result<(), String> {
        self.0.audio(samples)
    }

    pub fn finish(self) -> Result<(), String> {
        self.0.finish()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_an_mp4_with_video_and_sound() {
        let dir = std::env::temp_dir().join(format!("am-export-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // AM's sound bitrate for a small frame is lower than the system's AAC encoders go.
        for (hevc, audio_bitrate) in [(false, 24_576), (true, 196_608)] {
            let path = dir.join("t.mp4");
            let s = Settings { width: 640, height: 360, fphs: 1000, video_bitrate: 500_000, audio_bitrate, hevc };
            let made = crate::export::test_clip(&path, &s, 10, |_| 128);
            // Windows encodes H.265 only where the GPU or an installed extension does.
            if hevc && cfg!(windows) && made.is_err() {
                continue;
            }
            made.unwrap();
            assert_eq!(crate::video::probe(&path).map(|p| (p.0, p.1)), Some((640, 360)));
            assert_eq!(crate::video::frame_times(&path).unwrap(), (0..10).map(|i| i * 100_000).collect::<Vec<i64>>());
            let sound = crate::os::pcm(&path).unwrap();
            assert_eq!((sound.rate, sound.channels), (crate::audio::RATE, 2));
        }
        // Only the result is left.
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
