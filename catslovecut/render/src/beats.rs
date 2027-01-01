//! Beat finding for Motive's "Bookmark Beats" (not an AM feature): onsets from spectral flux,
//! kicks from the flux below 150 Hz, and a steady beat grid from the flux's autocorrelation.

/// Times in ms from the start of the sound.
#[derive(Debug, Default, PartialEq)]
pub struct Beats {
    pub bpm: f32,
    /// Every hit: drums, plucks, syllables.
    pub onsets: Vec<i64>,
    /// How hard each onset hits, 0 to 1 (1 the hardest in the song): its spectral jump, low end
    /// counted twice, times how loud the 100 ms after it are. JJ edits cut on the hardest.
    pub strength: Vec<f32>,
    /// The strong low hits.
    pub kicks: Vec<i64>,
    /// One per beat at `bpm`, lined up with the hits.
    pub beats: Vec<i64>,
}

/// `mono` samples at `rate` Hz.
pub fn analyze(mono: &[f32], rate: u32) -> Beats {
    let win = if rate > 32_000 { 2048 } else { 1024 };
    let hop = win / 4;
    if rate == 0 || mono.len() < win * 2 {
        return Beats::default();
    }
    let hop_ms = hop as f64 * 1000.0 / rate as f64;
    let low_bins = (150.0 * win as f64 / rate as f64).ceil() as usize + 1;
    let window: Vec<f32> = (0..win).map(|i| 0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / win as f32).cos()).collect();
    let n = (mono.len() - win) / hop;
    let (mut flux, mut low) = (vec![0.0f32; n], vec![0.0f32; n]);
    let mut prev = vec![0.0f32; win / 2];
    let (mut re, mut im) = (vec![0.0f32; win], vec![0.0f32; win]);
    for f in 0..n {
        for i in 0..win {
            re[i] = mono[f * hop + i] * window[i];
            im[i] = 0.0;
        }
        fft(&mut re, &mut im);
        for b in 1..win / 2 {
            let mag = (1.0 + 10.0 * (re[b] * re[b] + im[b] * im[b]).sqrt()).ln();
            let rise = (mag - prev[b]).max(0.0);
            if f > 0 {
                flux[f] += rise;
                if b < low_bins {
                    low[f] += rise;
                }
            }
            prev[b] = mag;
        }
    }
    let (flux, low) = (zscore(&flux), zscore(&low));
    // A hit shows in the flux once it is well inside the window, about 3/4 of the way along.
    let lead_ms = 0.75 * win as f64 * 1000.0 / rate as f64;
    let ms = |i: usize| (i as f64 * hop_ms + lead_ms).round() as i64;
    let peaks = |x: &[f32], over: f32| {
        let mut out: Vec<i64> = Vec::new();
        for i in 1..x.len().saturating_sub(1) {
            if x[i] > over && x[i] >= x[i - 1] && x[i] >= x[i + 1] && out.last().is_none_or(|&t| ms(i) - t > 80) {
                out.push(ms(i));
            }
        }
        out
    };
    let (onsets, kicks) = (peaks(&flux, 1.5), peaks(&low, 2.0));
    let frame_of = |t: i64| (((t as f64 - lead_ms) / hop_ms).round().max(0.0) as usize).min(n - 1);
    let loud = |t: i64| {
        let a = ((t.max(0) as f64 * rate as f64 / 1000.0) as usize).min(mono.len());
        let b = (a + rate as usize / 10).min(mono.len());
        (mono[a..b].iter().map(|v| v * v).sum::<f32>() / (b - a).max(1) as f32).sqrt()
    };
    let raw: Vec<f32> = onsets
        .iter()
        .map(|&t| {
            let f = frame_of(t);
            (flux[f].max(0.0) + 2.0 * low[f].max(0.0)) * loud(t)
        })
        .collect();
    let top = raw.iter().cloned().fold(0.0f32, f32::max);
    let strength: Vec<f32> = raw.iter().map(|v| if top > 0.0 { v / top } else { 0.0 }).collect();
    if onsets.len() < 4 {
        return Beats { onsets, strength, kicks, ..Beats::default() };
    }

    // Tempo: the strongest flux autocorrelation between 70 and 180 BPM.
    let lag = |bpm: f64| (60_000.0 / bpm / hop_ms).round() as usize;
    let (lo, hi) = (lag(180.0), lag(70.0).min(n / 2));
    let ac = |l: usize| (0..n - l).map(|i| flux[i] * flux[i + l]).sum::<f32>() / (n - l) as f32;
    let Some(best) = (lo.max(1)..=hi).max_by(|a, b| ac(*a).total_cmp(&ac(*b))) else {
        return Beats { onsets, strength, kicks, ..Beats::default() };
    };
    // Refine the period to a fraction of a hop with a parabola through the peak.
    let (a, b, c) = (ac(best - 1), ac(best), ac(best + 1));
    let shift = if a - 2.0 * b + c < 0.0 { 0.5 * (a - c) / (a - 2.0 * b + c) } else { 0.0 };
    let period = (best as f32 + shift) as f64; // in hops
    // Phase: the grid offset whose points land on the most flux.
    let hits = |phase: f64| {
        let mut sum = 0.0;
        let mut t = phase;
        while (t as usize) < n {
            sum += flux[t as usize].max(0.0);
            t += period;
        }
        sum
    };
    let steps = (period * 4.0) as usize;
    let phase = (0..steps).map(|s| s as f64 / 4.0).max_by(|a, b| hits(*a).total_cmp(&hits(*b))).unwrap_or(0.0);
    let mut beats = Vec::new();
    let mut t = phase;
    while (t as usize) < n {
        beats.push((t * hop_ms + lead_ms).round() as i64);
        t += period;
    }
    Beats { bpm: (60_000.0 / (period * hop_ms)) as f32, onsets, strength, kicks, beats }
}

fn zscore(x: &[f32]) -> Vec<f32> {
    let mean = x.iter().sum::<f32>() / x.len().max(1) as f32;
    let sd = (x.iter().map(|v| (v - mean) * (v - mean)).sum::<f32>() / x.len().max(1) as f32).sqrt();
    x.iter().map(|v| if sd > 0.0 { (v - mean) / sd } else { 0.0 }).collect()
}

/// In-place radix-2 FFT; the length must be a power of two.
fn fft(re: &mut [f32], im: &mut [f32]) {
    let n = re.len();
    let mut j = 0;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j |= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let mut len = 2;
    while len <= n {
        let ang = -std::f32::consts::TAU / len as f32;
        for start in (0..n).step_by(len) {
            for k in 0..len / 2 {
                let (wr, wi) = ((ang * k as f32).cos(), (ang * k as f32).sin());
                let (a, b) = (start + k, start + k + len / 2);
                let (xr, xi) = (re[b] * wr - im[b] * wi, re[b] * wi + im[b] * wr);
                (re[b], im[b]) = (re[a] - xr, im[a] - xi);
                re[a] += xr;
                im[a] += xi;
            }
        }
        len <<= 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A low thump (60 Hz, decaying) every beat, starting at `first_ms`, at 48 kHz; beat `k`
    /// at `amp(k)`.
    fn kicks(bpm: f64, first_ms: f64, secs: f64) -> Vec<f32> {
        kicks_at(bpm, first_ms, secs, |_| 0.8)
    }

    fn kicks_at(bpm: f64, first_ms: f64, secs: f64, amp: impl Fn(usize) -> f64) -> Vec<f32> {
        let rate = 48_000.0;
        let beat = 60_000.0 / bpm;
        (0..(secs * rate) as usize)
            .map(|i| {
                let t_ms = i as f64 * 1000.0 / rate - first_ms;
                if t_ms < 0.0 {
                    return 0.0;
                }
                let since = t_ms % beat / 1000.0;
                let k = (t_ms / beat) as usize;
                ((std::f64::consts::TAU * 60.0 * since).sin() * (-since * 30.0).exp() * amp(k)) as f32
            })
            .collect()
    }

    #[test]
    fn finds_the_tempo_and_the_hits_of_a_kick_track() {
        let b = analyze(&kicks(120.0, 250.0, 8.0), 48_000);
        assert!((b.bpm - 120.0).abs() < 1.5, "bpm {}", b.bpm);
        // Hits every 500 ms from 250 ms, within one hop (11 ms) or so.
        let near = |list: &[i64], t: i64| list.iter().any(|x| (x - t).abs() <= 25);
        for k in 0..15 {
            let t = 250 + k * 500;
            assert!(near(&b.kicks, t), "kick at {t}: {:?}", b.kicks);
            assert!(near(&b.onsets, t), "onset at {t}: {:?}", b.onsets);
        }
        assert!(b.beats.windows(2).all(|w| (w[1] - w[0] - 500).abs() <= 10), "{:?}", b.beats);
        assert!(near(&b.beats, 750), "grid lines up with the hits: {:?}", b.beats);
    }

    #[test]
    fn hard_hits_score_above_soft_ones() {
        // Loud on even beats, soft on odd ones, as a JJ song's accents.
        let b = analyze(&kicks_at(120.0, 250.0, 8.0, |k| if k % 2 == 0 { 0.9 } else { 0.2 }), 48_000);
        assert_eq!(b.strength.len(), b.onsets.len());
        let at = |t: i64| b.onsets.iter().position(|x| (x - t).abs() <= 25).map(|i| b.strength[i]);
        for k in 1..7 {
            let (hard, soft) = (at(250 + 1000 * k).unwrap(), at(750 + 1000 * k).unwrap_or(0.0));
            assert!(hard > 2.0 * soft, "beat {k}: hard {hard}, soft {soft}");
        }
        assert!(b.strength.iter().all(|s| (0.0..=1.0).contains(s)));
    }

    #[test]
    fn silence_and_short_sound_give_nothing() {
        assert_eq!(analyze(&[0.0; 100], 48_000), Beats::default());
        assert_eq!(analyze(&vec![0.0; 48_000 * 2], 48_000), Beats::default(), "no hits, no grid");
    }

    #[test]
    fn fft_of_a_cosine_peaks_at_its_bin() {
        let (mut re, mut im): (Vec<f32>, Vec<f32>) =
            ((0..64).map(|i| (std::f32::consts::TAU * 4.0 * i as f32 / 64.0).cos()).collect(), vec![0.0; 64]);
        fft(&mut re, &mut im);
        assert!((re[4] - 32.0).abs() < 1e-3 && re[5].abs() < 1e-3);
    }
}
