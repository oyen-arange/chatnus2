//! Values at a time: easing, keyframe lookup, animators, transform matrix (spec 02 §2-§5).
//! Formulas copy AM's float math, quirks included, so output can match AM pixel for pixel.

use super::keyable::{Animator, Easing, Keyable, Keyframe, Value};
use super::scene::{SceneElement, Transform};
use super::{Color, Vec2, Vec3, Vec4};

/// AM uses this literal instead of π in several easings.
#[allow(clippy::approx_constant)]
const PI_AM: f32 = 3.14159;

fn mix(a: f32, b: f32, p: f32) -> f32 {
    a * (1.0 - p) + b * p
}

fn smoothstep(e0: f32, e1: f32, x: f32) -> f32 {
    let c = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
    c * c * (3.0 - 2.0 * c)
}

impl Easing {
    /// Eased progress for segment progress `u`; may leave 0..1.
    pub fn interpolate(&self, u: f32) -> f32 {
        match *self {
            Easing::Linear => u,
            Easing::CubicBezier { p1, p2 } => cubic_bezier(p1, p2, u),
            Easing::Step { length: l, smoothing: s } => (u - u % l) + smoothstep(l - s * l, l, u % l) * l,
            Easing::Bounce { first_step, bounciness } => bounce(first_step, bounciness, u),
            Easing::Elastic { step, decay, magnitude, .. } => elastic(step, decay, magnitude, u),
            Easing::ElasticStep { step: l, magnitude: m } => {
                if u < l {
                    return 0.0;
                }
                let e = elastic(0.5 - 0.45 * m, 1.0 - 0.5 * m, (1.0 - m) * 0.5 + 0.5, (u % l) / l);
                (u - u % l) + l * (e - 1.0)
            }
            Easing::Cyclic { step, sharpness, skew, decay, .. } => cyclic(step, sharpness, skew, decay, u),
            Easing::Random { frequency, magnitude, seed, attenuation, warp, tilt } => {
                let mag = 1.0 - (1.0 - magnitude).abs();
                let w = 1.0 - (2.0 * u - 1.0).abs().powi(3);
                let s = (seed * 10.0) as f64;
                let noise = w * simplex2((frequency * 30.0 * u) as f64, s) as f32 * mag
                    + w * simplex2((frequency * 60.0 * u) as f64, s + 23453.234534) as f32 * mag * 0.5;
                let a = (attenuation - 0.5).abs() * 2.0;
                let att = if attenuation > 0.5 {
                    mix(1.0, 1.0 - u, a)
                } else if attenuation < 0.5 {
                    mix(1.0, u, a)
                } else {
                    1.0
                };
                let k = (warp - 0.5).abs() * 2.0;
                let uw = if warp < 0.5 {
                    u.powf(k * 5.0 + 1.0)
                } else if warp > 0.5 {
                    1.0 - (1.0 - u).powf(k * 5.0 + 1.0)
                } else {
                    u
                };
                mix(uw, 1.0 - uw, tilt) + noise * att * att
            }
            Easing::Reverse(ref base) => 1.0 - base.interpolate(1.0 - u),
        }
    }
}

fn cubic_bezier(p1: Vec2, p2: Vec2, u: f32) -> f32 {
    let bez = |s: f32, a1: f32, a2: f32| {
        let (a, b, c) = (1.0 - 3.0 * a2 + 3.0 * a1, 3.0 * a2 - 6.0 * a1, 3.0 * a1);
        ((a * s + b) * s + c) * s
    };
    let slope = |s: f32, a1: f32, a2: f32| {
        let (a, b, c) = (1.0 - 3.0 * a2 + 3.0 * a1, 3.0 * a2 - 6.0 * a1, 3.0 * a1);
        3.0 * a * s * s + 2.0 * b * s + c
    };
    let t_for_x = |x: f32| {
        let (x1, x2) = (p1[0].min(0.95), p2[0].max(0.05));
        let k: i32 = if (x as f64) < 0.05 || (x as f64) > 0.95 { 3 } else { 1 };
        let (mut s, mut prev, mut i) = (x, 1000.0f32, 0);
        loop {
            let m = slope(s, x1, x2);
            if m == 0.0 || (i > 2 && ((m - prev).abs() as f64) < 0.01 / k as f64) {
                return s;
            }
            s -= (bez(s, x1, x2) - x) / m;
            if i == 8 * k {
                return s;
            }
            i += 1;
            prev = m;
        }
    };
    if p1[0] == p1[1] && p2[0] == p2[1] {
        u
    } else if u >= 0.0 {
        bez(t_for_x(u), p1[1], p2[1])
    } else {
        u * (bez(t_for_x(0.01), p1[1], p2[1]) - bez(t_for_x(0.0), p1[1], p2[1])) / 0.01
    }
}

fn bounce(l: f32, b: f32, u: f32) -> f32 {
    if l == 0.0 {
        return 1.0;
    }
    let x = u + l / 2.0;
    let (mut start, mut amp, mut len) = (0.0f32, 1.0f32, l);
    loop {
        let end = start + len;
        if x <= end {
            if start + len / 3.0 > l / 2.0 + 1.0 || ((len as f64) < 0.1 && end > l / 2.0 + 1.0) {
                return 1.0;
            }
            let w = ((x - start) / len - 0.5) * 2.0;
            return w.abs().powi(2) * amp + (1.0 - amp);
        }
        len *= b;
        amp *= b;
        if amp < 0.005 {
            return 1.0;
        }
        start = end;
    }
}

fn elastic(l: f32, d: f32, m: f32, u: f32) -> f32 {
    let ls = l.max(0.01);
    let basic = |x: f32| {
        (PI_AM * x / ls).cos() * ((1.0 - x.max(0.005)) as f64).powf((d * d * 15.0 + 1.0) as f64).abs() as f32
    };
    if u >= l {
        1.0 - basic(u) * m
    } else {
        mix((1.0 - (PI_AM * u / ls).cos()) / 2.0 * (1.0 - basic(l) * m), 1.0 - basic(u) * m, (u / ls).powi(3))
    }
}

fn cyclic(l: f32, sharpness: f32, sk: f32, dc: f32, u: f32) -> f32 {
    let ls = l.max(0.001);
    let pct = |x: f32| (x % ls) / ls;
    let cos_i = |x: f32| 1.0 - ((x / ls * PI_AM * 2.0).cos() + 1.0) / 2.0;
    let saw = |x: f32| 1.0 - (pct(x) - 0.5).abs() * 2.0;
    let skew_i = |x: f32| {
        let q = pct(x);
        let r = if q < sk {
            0.5 * q / sk
        } else if q > sk {
            0.5 + ((q - sk) / (1.0 - sk)) / 2.0
        } else {
            0.5
        };
        (x - q * l) + l * r
    };
    let x = skew_i(u);
    let mut v = mix(cos_i(x), saw(x), sharpness);
    let base = u - u % ls;
    if base + l / 4.0 > 1.0 {
        v = 0.0;
    } else if base + l / 2.0 < 1.0 && base + 3.0 * l / 4.0 > 1.0 && pct(u) > sk {
        v = 1.0;
    }
    v * (1.0 - u * dc) + u * dc
}

/// Values that keyframes can blend (spec 02 §1.3). Colors blend per channel, unclamped.
pub trait Lerp: Value {
    fn lerp(a: &Self, b: &Self, p: f32) -> Self;
}

impl Lerp for f32 {
    fn lerp(a: &Self, b: &Self, p: f32) -> Self {
        a + (b - a) * p
    }
}

impl Lerp for f64 {
    fn lerp(a: &Self, b: &Self, p: f32) -> Self {
        a + (b - a) * p as f64
    }
}

impl<const N: usize> Lerp for [f32; N]
where
    [f32; N]: Value,
{
    fn lerp(a: &Self, b: &Self, p: f32) -> Self {
        std::array::from_fn(|i| a[i] + (b[i] - a[i]) * p)
    }
}

impl Lerp for Color {
    fn lerp(a: &Self, b: &Self, p: f32) -> Self {
        Color { r: a.r + (b.r - a.r) * p, g: a.g + (b.g - a.g) * p, b: a.b + (b.b - a.b) * p, a: a.a + (b.a - a.a) * p }
    }
}

/// Quaternion slerp for `quat` properties (x, y, z, w).
pub fn slerp(a: &Vec4, b: &Vec4, p: f32) -> Vec4 {
    let mut d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
    let mut b = *b;
    if d < 0.0 {
        b = b.map(|v| -v);
        d = -d;
    }
    if d > 1.0 - 1.1920929e-7 {
        return std::array::from_fn(|i| a[i] + (b[i] - a[i]) * p);
    }
    let th = d.acos();
    let (s0, s1, s) = (((1.0 - p) * th).sin(), (p * th).sin(), th.sin());
    std::array::from_fn(|i| (a[i] * s0 + b[i] * s1) / s)
}

impl<T: Clone> Keyable<T> {
    /// `KeyableKt.valueAtTime` without animators, with a custom blend (for slerp).
    pub fn value_at_with(&self, t: f32, interp: impl Fn(&T, &T, f32) -> T) -> T {
        let mut before: Option<&Keyframe<T>> = None;
        let mut after: Option<&Keyframe<T>> = None;
        for k in &self.keyframes {
            if k.t <= t && before.is_none_or(|b| t - k.t < t - b.t) {
                before = Some(k);
            }
            if k.t >= t && after.is_none_or(|a| (t - k.t).abs() < (t - a.t).abs()) {
                after = Some(k);
            }
        }
        match (before, after) {
            (Some(b), Some(a)) if std::ptr::eq(a, b) || a.t - b.t == 0.0 => b.value.clone(),
            (Some(b), Some(a)) => interp(&b.value, &a.value, a.easing.interpolate((t - b.t) / (a.t - b.t))),
            (Some(k), None) | (None, Some(k)) => k.value.clone(),
            (None, None) => panic!("keyable without keyframes"),
        }
    }
}

impl<T: Lerp> Keyable<T> {
    pub fn value_at(&self, t: f32) -> T {
        self.value_at_with(t, T::lerp)
    }
}

/// Time inputs an element sees at one frame (`RenderEnvironmentForElement`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Env {
    /// Element-normalized time: 0 at `startTime`, 1 at `endTime`.
    pub time: f32,
    pub previous_time: f32,
    pub duration_s: f64,
}

/// Start time in ms of frame `f` (integer division, as AM).
pub fn frame_time_ms(frame: i64, fphs: i32) -> i64 {
    frame * 100_000 / fphs as i64
}

/// `TimeKt.frameNumberFromTime`.
pub fn frame_number(ms: i32, fphs: i32) -> i32 {
    (ms as i64 * fphs as i64 / 100_000) as i32
}

/// `TimeKt.timeFromFrameNumber`: the middle of frame `frame`.
pub fn frame_middle_ms(frame: i32, fphs: i32) -> i32 {
    ((frame as i64 * 100_000 + 50_000) / fphs.max(1) as i64) as i32
}

/// Kotlin `Double.roundToInt` (half up, clamped); AM would throw on NaN.
fn round_to_int(x: f64) -> i32 {
    if x.is_nan() { 0 } else { (x + 0.5).floor().clamp(i32::MIN as f64, i32::MAX as f64) as i32 }
}

/// What `NestedSceneElementKt.retimeNestedScene` gives: the group's scene renders frame `frame`
/// at `fphs`, when `render` holds.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Retimed {
    pub fphs: i32,
    pub frame: i32,
    pub render: bool,
}

/// `NestedSceneElementKt.retimeNestedScene` for group `e`, whose scene is `nested`, at `ms` on
/// the parent timeline (`fphs` frames per hundred seconds). Wrapping integer math is Java's.
pub fn retime_nested(e: &SceneElement, nested: &super::Scene, ms: i32, fphs: i32) -> Retimed {
    use super::scene::Retime;
    let total = nested.elements.iter().map(|c| c.end_time).max().unwrap_or(0);
    let end_dur = e.end_time - e.start_time;
    let local = (ms as f64 - e.start_time as f64)
        - (frame_middle_ms(frame_number(ms, fphs), fphs) - (frame_number(ms, fphs) as i64 * 100_000 / fphs.max(1) as i64) as i32) as f64;
    let el_frames = frame_number(e.end_time, fphs) - frame_number(e.start_time, fphs);
    let nested_frames = frame_number(e.start_time.wrapping_add(total), fphs) - frame_number(e.start_time, fphs);
    let matches = nested_frames == el_frames;
    let (d5, d6) = (end_dur as f64, total as f64);
    // `Iz.fL.wgr`: the next power of two.
    let pow2 = |n: i32| {
        let mut v = n.wrapping_sub(1);
        v |= v >> 1;
        v |= v >> 2;
        v |= v >> 4;
        v |= v >> 8;
        v |= v >> 16;
        v.wrapping_add(1)
    };
    let dur_factor = pow2(round_to_int((d5 / d6).max(1.0).ceil()));
    // AM throws when the speed is keyframed; the first value stands in.
    let speed = e.speed_map.keyframes.first().map_or(1.0, |k| k.value);
    let speed_factor = (if speed < 0.99999 { round_to_int((1.0 / speed.max(1e-6)) as f64) } else { 1 }).max(1);
    let new_fphs = fphs.wrapping_mul(dur_factor).wrapping_mul(speed_factor).wrapping_mul(16).min(192_000);
    if nested.retime == Retime::Off {
        let t = ((ms - e.start_time) as f32 * speed + e.in_time as f32 + 0.5).floor() as i32;
        let frame = frame_number(t.min(total - 1), new_fphs);
        return Retimed { fphs: new_fphs, frame, render: total > 0 };
    }
    let max_frac = frame_middle_ms(frame_number(total - 1, nested.fphs), nested.fphs) as f64 / d6;
    let in_mark = nested.retime_in.max(0);
    let out_mark = if nested.retime_out == 0 || nested.retime_out < in_mark { total } else { total.min(nested.retime_out) };
    let (d7, d10) = if in_mark > out_mark || (in_mark == 0 && out_mark == 0) {
        (max_frac, 0.0)
    } else {
        ((out_mark as f64 / d6).min(max_frac), in_mark as f64 / d6)
    };
    let (d8, sp) = (d7 - d10, speed as f64);
    let d9 = d8 * d6;
    let (mut start_margin, mut end_margin) = (d10 * d6 / sp, (d6 - d7 * d6) / sp);
    if d5 - start_margin - end_margin < 0.0 {
        // Both margins take the start's share, as in AM.
        let share = start_margin / (start_margin + end_margin);
        (start_margin, end_margin) = (d5 * share, d5 * share);
    }
    let local_end = d5 - end_margin;
    let mid = (local_end - start_margin).max(0.5);
    let middle = || match nested.retime {
        Retime::Stretch => d10 + (local - start_margin) / mid * d8,
        Retime::Freeze | Retime::Blank => (d10 + (local - start_margin) * sp / d6).min(d7),
        Retime::Loop => d10 + ((local - start_margin) * sp % d9) / d6,
        Retime::LoopStretch => {
            let k = mid / round_to_int(mid / (d9 + 1.0) * sp).max(1) as f64;
            d10 + ((local - start_margin) % k) / k * d9 / d6
        }
        Retime::Off => unreachable!(),
    };
    let frac = if !matches && nested.retime != Retime::Blank {
        if local > start_margin {
            if local >= local_end && end_margin > 0.0 { (local - local_end) / end_margin * (1.0 - d7) + d7 } else { middle() }
        } else if start_margin == 0.0 {
            0.0
        } else {
            local / start_margin * d10
        }
    } else {
        let f = local / d6;
        if f > 1.0 { -1.0 } else { f }
    };
    let t = if frac < 0.0 { total + 1_000_000 } else { round_to_int(frac.min(max_frac) * d6) };
    Retimed { fphs: new_fphs, frame: frame_number(t, new_fphs), render: frac >= 0.0 }
}

impl Env {
    /// `scene_ms` on the element's parent timeline; `root_fphs` sets the previous-frame step.
    pub fn for_element(e: &SceneElement, scene_ms: i64, root_fphs: i32) -> Env {
        let len = (e.end_time - e.start_time) as f32;
        let prev_ms = scene_ms - 100_000 / root_fphs as i64;
        Env {
            time: (scene_ms - e.start_time as i64) as f32 / len,
            previous_time: (prev_ms - e.start_time as i64) as f32 / len,
            duration_s: (e.end_time - e.start_time) as f64 / 1000.0,
        }
    }
}

/// Values animators can change. Animators of another value type leave the value as is.
pub trait Animate: Sized {
    fn animate(self, _a: &Animator, _env: &Env) -> Self {
        self
    }
}

fn param(a: &Animator, i: usize) -> f32 {
    a.params[i]
}

/// `sin` input of the wave animators: `env.time * f * 2 * duration`, so the period is π/f s.
fn wave(env: &Env, f: f32) -> f64 {
    (env.time * f * 2.0) as f64 * env.duration_s
}

impl Animate for f32 {
    fn animate(self, a: &Animator, env: &Env) -> Self {
        match a.kind.as_str() {
            "float.sine" => {
                let x = env.time * param(a, 0) * 2.0 * env.duration_s as f32;
                self + param(a, 1) * x.sin()
            }
            "float.sine.mult" => {
                let x = env.time * param(a, 0) * 2.0 * env.duration_s as f32;
                let (low, high) = (param(a, 1), param(a, 2));
                self * (low + (high - low) * (x.sin() + 1.0) / 2.0)
            }
            _ => self,
        }
    }
}

fn animate_xy(x: f32, y: f32, a: &Animator, env: &Env) -> (f32, f32) {
    let tri = |v: f32| (((v + 0.75) % 1.0 - 0.5).abs() - 0.25) * 4.0;
    match a.kind.as_str() {
        "v2d.sine" => (
            x + param(a, 2) * wave(env, param(a, 0)).sin() as f32,
            y + param(a, 3) * wave(env, param(a, 1)).sin() as f32,
        ),
        "v2d.tri" => (
            x + param(a, 2) * tri(wave(env, param(a, 0)) as f32),
            y + param(a, 3) * tri(wave(env, param(a, 1)) as f32),
        ),
        "v2d.rnd" => {
            let z = (env.time * param(a, 0)) as f64 * env.duration_s;
            let (xd, yd) = (x as f64, y as f64);
            (
                x + param(a, 1) * simplex4(xd, yd, z, 123.0) as f32,
                y + param(a, 2) * simplex4(xd, yd, z, 456.0) as f32,
            )
        }
        _ => (x, y),
    }
}

impl Animate for Vec2 {
    fn animate(self, a: &Animator, env: &Env) -> Self {
        let (x, y) = animate_xy(self[0], self[1], a, env);
        [x, y]
    }
}

impl Animate for Vec3 {
    fn animate(self, a: &Animator, env: &Env) -> Self {
        let (x, y) = animate_xy(self[0], self[1], a, env);
        [x, y, self[2]]
    }
}

impl Animate for Vec4 {}
impl Animate for f64 {}

impl Animate for Color {
    fn animate(self, a: &Animator, env: &Env) -> Self {
        let Color { r, g, b, a: alpha } = self;
        match a.kind.as_str() {
            "color.sine" => Color {
                r: r + param(a, 3) * wave(env, param(a, 0)).sin() as f32,
                g: g + param(a, 4) * wave(env, param(a, 1)).sin() as f32,
                b: b + param(a, 5) * wave(env, param(a, 2)).sin() as f32,
                a: alpha,
            },
            "color.rnd" => {
                let z = (env.time * param(a, 0)) as f64 * env.duration_s;
                let (rd, gd, bd) = (r as f64, g as f64, b as f64);
                Color {
                    r: r + param(a, 1) * simplex4(rd, gd, z, 123.0) as f32,
                    g: g + param(a, 2) * simplex4(gd, bd, z, 456.0) as f32,
                    b: b + param(a, 3) * simplex4(bd, rd, z, 789.0) as f32,
                    a: alpha,
                }
            }
            _ => self,
        }
    }
}

impl<T: Lerp + Animate> Keyable<T> {
    /// What the renderer uses: keyframes at `env.time`, then each animator in order.
    pub fn at(&self, env: &Env) -> T {
        self.animators.iter().fold(self.value_at(env.time), |v, a| v.animate(a, env))
    }

    /// `KeyableKt.reverseInterpolateFirstFrame` with `d` = one frame in normalized time:
    /// when the first keyframe sits within a frame of the start, prepend one extrapolated
    /// backward along the first segment (spec 02 §2.4).
    pub fn with_first_frame_extrapolated(&self, d: f32) -> Keyable<T> {
        let mut out = self.clone();
        if !self.keyed {
            return out;
        }
        let Some(k0) = self.keyframes.iter().reduce(|a, b| if b.t < a.t { b } else { a }) else {
            return out;
        };
        let next = self.keyframes.iter().filter(|k| k.t > k0.t).reduce(|a, b| if b.t < a.t { b } else { a });
        let Some(k1) = next else { return out };
        if !(-d <= k0.t && k0.t <= d) {
            return out;
        }
        let tn = k0.t - 2.0 * d;
        let p = match k1.easing {
            Easing::Linear | Easing::CubicBezier { .. } => k1.easing.interpolate(tn / (k1.t - k0.t)),
            _ => ((k1.easing.interpolate(0.02) - k1.easing.interpolate(0.01)) / 0.01) * tn,
        };
        out.keyframes.insert(
            0,
            Keyframe { t: tn, value: T::lerp(&k0.value, &k1.value, p), easing: Easing::Linear, smoothing_auto: false },
        );
        out
    }
}

/// 2D affine matrix in Android's convention: x' = a·x + c·y + tx, y' = b·x + d·y + ty.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Affine {
    pub a: f32,
    pub b: f32,
    pub c: f32,
    pub d: f32,
    pub tx: f32,
    pub ty: f32,
}

impl Affine {
    pub const IDENTITY: Affine = Affine { a: 1.0, b: 0.0, c: 0.0, d: 1.0, tx: 0.0, ty: 0.0 };

    pub fn translate(x: f32, y: f32) -> Affine {
        Affine { tx: x, ty: y, ..Self::IDENTITY }
    }
    pub fn scale(x: f32, y: f32) -> Affine {
        Affine { a: x, d: y, ..Self::IDENTITY }
    }
    /// Degrees, clockwise on screen (y down).
    pub fn rotate(deg: f32) -> Affine {
        let (s, c) = deg.to_radians().sin_cos();
        Affine { a: c, b: s, c: -s, d: c, ..Self::IDENTITY }
    }
    /// `Matrix.preSkew(kx, ky)`: raw shear factors.
    pub fn skew(kx: f32, ky: f32) -> Affine {
        Affine { c: kx, b: ky, ..Self::IDENTITY }
    }
    /// `self · o`: apply `o` first, then `self`.
    pub fn then_inner(&self, o: &Affine) -> Affine {
        Affine {
            a: self.a * o.a + self.c * o.b,
            b: self.b * o.a + self.d * o.b,
            c: self.a * o.c + self.c * o.d,
            d: self.b * o.c + self.d * o.d,
            tx: self.a * o.tx + self.c * o.ty + self.tx,
            ty: self.b * o.tx + self.d * o.ty + self.ty,
        }
    }
    pub fn apply(&self, p: Vec2) -> Vec2 {
        [self.a * p[0] + self.c * p[1] + self.tx, self.b * p[0] + self.d * p[1] + self.ty]
    }
}

/// A transform evaluated at one time.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TransformValue {
    pub location: Vec3,
    pub pivot: Vec2,
    pub scale: Vec2,
    pub skew: Vec2,
    pub rotation: f32,
    pub opacity: f32,
    pub orientation: f32,
    pub size: f32,
}

impl TransformValue {
    /// `Transform.getMatrix()` (spec 02 §4.3). `parentTransform` is ignored, as in AM.
    pub fn matrix(&self) -> Affine {
        [
            Affine::translate(self.location[0], self.location[1]),
            Affine::translate(self.pivot[0], self.pivot[1]),
            Affine::rotate(self.rotation),
            Affine::scale(self.scale[0], self.scale[1]),
            Affine::skew(self.skew[0], self.skew[1]),
            Affine::translate(-self.pivot[0], -self.pivot[1]),
            Affine::rotate(self.orientation),
            Affine::scale(self.size, self.size),
        ]
        .iter()
        .fold(Affine::IDENTITY, |m, x| m.then_inner(x))
    }
}

impl Transform {
    /// As the renderer evaluates it, including the first-frame extrapolation of
    /// location, scale and rotation.
    pub fn at(&self, env: &Env) -> TransformValue {
        let d = env.time - env.previous_time;
        TransformValue {
            location: self.location.with_first_frame_extrapolated(d).at(env),
            pivot: self.pivot.at(env),
            scale: self.scale.with_first_frame_extrapolated(d).at(env),
            skew: self.skew.at(env),
            rotation: self.rotation.with_first_frame_extrapolated(d).at(env),
            opacity: self.opacity.at(env),
            orientation: self.orientation,
            size: self.size,
        }
    }
}

// Simplex noise as in AM's SimplexNoiseKt, including the `p[i % 255]` table quirk.
const P: [u8; 256] = [
    151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225, 140, 36, 103, 30, 69, 142, 8, 99, 37,
    240, 21, 10, 23, 190, 6, 148, 247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32, 57, 177,
    33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175, 74, 165, 71, 134, 139, 48, 27, 166, 77, 146,
    158, 231, 83, 111, 229, 122, 60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143, 54, 65, 25,
    63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169, 200, 196, 135, 130, 116, 188, 159, 86, 164, 100,
    109, 198, 173, 186, 3, 64, 52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212, 207, 206,
    59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213, 119, 248, 152, 2, 44, 154, 163, 70, 221, 153,
    101, 155, 167, 43, 172, 9, 129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104, 218, 246,
    97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241, 81, 51, 145, 235, 249, 14, 239, 107, 49, 192,
    214, 31, 181, 199, 106, 157, 184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93, 222, 114,
    67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180,
];

fn perm(i: usize) -> usize {
    P[i % 255] as usize
}

const GRAD3: [[f64; 2]; 12] = [
    [1.0, 1.0], [-1.0, 1.0], [1.0, -1.0], [-1.0, -1.0], [1.0, 0.0], [-1.0, 0.0], [1.0, 0.0], [-1.0, 0.0],
    [0.0, 1.0], [0.0, -1.0], [0.0, 1.0], [0.0, -1.0],
];

fn fastfloor(x: f64) -> i32 {
    let i = x as i32;
    if x < i as f64 { i - 1 } else { i }
}

/// `simplexNoise(double, double)`.
pub fn simplex2(x: f64, y: f64) -> f64 {
    let f2 = (3f64.sqrt() - 1.0) * 0.5;
    let g2 = (3.0 - 3f64.sqrt()) / 6.0;
    let s = (x + y) * f2;
    let (i, j) = (fastfloor(x + s), fastfloor(y + s));
    let t = (i + j) as f64 * g2;
    let (x0, y0) = (x - (i as f64 - t), y - (j as f64 - t));
    let (i1, j1) = if x0 > y0 { (1, 0) } else { (0, 1) };
    let (x1, y1) = (x0 - i1 as f64 + g2, y0 - j1 as f64 + g2);
    let (x2, y2) = (x0 - 1.0 + 2.0 * g2, y0 - 1.0 + 2.0 * g2);
    let (ii, jj) = ((i & 255) as usize, (j & 255) as usize);
    let g = |n: usize| GRAD3[perm(n) % 12];
    let corner = |gi: [f64; 2], x: f64, y: f64| {
        let t = 0.5 - x * x - y * y;
        if t < 0.0 { 0.0 } else { t * t * t * t * (gi[0] * x + gi[1] * y) }
    };
    70.0 * (corner(g(ii + perm(jj)), x0, y0)
        + corner(g(ii + i1 + perm(jj + j1)), x1, y1)
        + corner(g(ii + 1 + perm(jj + 1)), x2, y2))
}

/// `simplexNoise(double, double, double)`. The branch order was checked in the bytecode (jadx
/// prints it scrambled); it is Gustavson's.
pub fn simplex3(x: f64, y: f64, z: f64) -> f64 {
    const G3: f64 = 1.0 / 6.0;
    const GRAD3_Z: [f64; 12] = [0.0, 0.0, 0.0, 0.0, 1.0, 1.0, -1.0, -1.0, 1.0, 1.0, -1.0, -1.0];
    let s = (x + y + z) * (1.0 / 3.0);
    let (i, j, k) = (fastfloor(x + s), fastfloor(y + s), fastfloor(z + s));
    let t = (i + j + k) as f64 * G3;
    let d0 = [x - (i as f64 - t), y - (j as f64 - t), z - (k as f64 - t)];
    let [x0, y0, z0] = d0;
    let (o1, o2) = if x0 >= y0 {
        if y0 >= z0 {
            ([1, 0, 0], [1, 1, 0])
        } else if x0 >= z0 {
            ([1, 0, 0], [1, 0, 1])
        } else {
            ([0, 0, 1], [1, 0, 1])
        }
    } else if y0 < z0 {
        ([0, 0, 1], [0, 1, 1])
    } else if x0 < z0 {
        ([0, 1, 0], [0, 1, 1])
    } else {
        ([0, 1, 0], [1, 1, 0])
    };
    let (ii, jj, kk) = ((i & 255) as usize, (j & 255) as usize, (k & 255) as usize);
    let corner = |o: [usize; 3], scale: f64| {
        let d = [d0[0] - o[0] as f64 + scale * G3, d0[1] - o[1] as f64 + scale * G3, d0[2] - o[2] as f64 + scale * G3];
        let gi = perm(ii + o[0] + perm(jj + o[1] + perm(kk + o[2]))) % 12;
        let t = 0.6 - d[0] * d[0] - d[1] * d[1] - d[2] * d[2];
        if t < 0.0 { 0.0 } else { t * t * t * t * (GRAD3[gi][0] * d[0] + GRAD3[gi][1] * d[1] + GRAD3_Z[gi] * d[2]) }
    };
    32.0 * (corner([0, 0, 0], 0.0) + corner(o1, 1.0) + corner(o2, 2.0) + corner([1, 1, 1], 3.0))
}

/// `simplexNoise(double, double, double, double)`.
pub fn simplex4(x: f64, y: f64, z: f64, w: f64) -> f64 {
    let f4 = (5f64.sqrt() - 1.0) / 4.0;
    let g4 = (5.0 - 5f64.sqrt()) / 20.0;
    let s = (x + y + z + w) * f4;
    let c = [fastfloor(x + s), fastfloor(y + s), fastfloor(z + s), fastfloor(w + s)];
    let t = (c[0] + c[1] + c[2] + c[3]) as f64 * g4;
    let d0 = [x - (c[0] as f64 - t), y - (c[1] as f64 - t), z - (c[2] as f64 - t), w - (c[3] as f64 - t)];
    // Rank each axis by how many others it exceeds (ties go to the later axis, as in AM).
    let mut rank = [0; 4];
    for a in 0..4 {
        for b in a + 1..4 {
            if d0[a] > d0[b] { rank[a] += 1 } else { rank[b] += 1 }
        }
    }
    let step = |level: i32| rank.map(|r| (r >= level) as i32);
    let offsets = [[0; 4], step(3), step(2), step(1), [1; 4]];
    let cc = c.map(|v| (v & 255) as usize);
    let mut sum = 0.0;
    for (n, off) in offsets.iter().enumerate() {
        let d: [f64; 4] = std::array::from_fn(|k| d0[k] - off[k] as f64 + n as f64 * g4);
        let idx = |k: usize| cc[k] + off[k] as usize;
        let gi = perm(idx(0) + perm(idx(1) + perm(idx(2) + perm(idx(3))))) % 32;
        let tt = 0.6 - d.iter().map(|v| v * v).sum::<f64>();
        if tt >= 0.0 {
            sum += tt * tt * tt * tt * dot4(GRAD4[gi], d);
        }
    }
    27.0 * sum
}

fn dot4(g: [i8; 4], d: [f64; 4]) -> f64 {
    (0..4).map(|k| g[k] as f64 * d[k]).sum()
}

const GRAD4: [[i8; 4]; 32] = [
    [0, 1, 1, 1], [0, 1, 1, -1], [0, 1, -1, 1], [0, 1, -1, -1], [0, -1, 1, 1], [0, -1, 1, -1], [0, -1, -1, 1],
    [0, -1, -1, -1], [1, 0, 1, 1], [1, 0, 1, -1], [1, 0, -1, 1], [1, 0, -1, -1], [-1, 0, 1, 1], [-1, 0, 1, -1],
    [-1, 0, -1, 1], [-1, 0, -1, -1], [1, 1, 0, 1], [1, 1, 0, -1], [1, -1, 0, 1], [1, -1, 0, -1], [-1, 1, 0, 1],
    [-1, 1, 0, -1], [-1, -1, 0, 1], [-1, -1, 0, -1], [1, 1, 1, 0], [1, 1, -1, 0], [1, -1, 1, 0], [1, -1, -1, 0],
    [-1, 1, 1, 0], [-1, 1, -1, 0], [-1, -1, 1, 0], [-1, -1, -1, 0],
];

#[cfg(test)]
mod tests {
    use super::*;

    fn kf(t: f32, v: f32, e: Easing) -> Keyframe<f32> {
        Keyframe { t, value: v, easing: e, smoothing_auto: false }
    }

    #[test]
    fn simplex2_matches_am() {
        // AM's decompiled `SimplexNoiseKt.simplexNoise(x, y)` run on OpenJDK 21.
        let cases = [
            ([0.0, 0.0], 0.0),
            ([0.4, 1.3], -0.27632896912247235),
            ([7.3921, 1.5], 0.30274370913872073),
            ([14.7842, 1.5], -0.36642151552056496),
            ([-3.3, 2.9], -0.23230543508357737),
            ([73.921, 0.25], 0.6122674135104179),
            ([2.0, 7.77], -0.5546594520939104),
        ];
        for (q, want) in cases {
            let got = simplex2(q[0], q[1]);
            assert!((got - want).abs() < 1e-12, "{q:?}: {got}, want {want}");
        }
    }

    #[test]
    fn easing_values() {
        let near = |a: f32, b: f32| (a - b).abs() < 1e-4;
        let ease = Easing::CubicBezier { p1: [0.42, 0.0], p2: [0.58, 1.0] };
        assert!(near(ease.interpolate(0.5), 0.5));
        assert!(ease.interpolate(0.25) < 0.25 && ease.interpolate(0.75) > 0.75);
        assert_eq!(Easing::CubicBezier { p1: [0.3, 0.3], p2: [0.6, 0.6] }.interpolate(0.37), 0.37);
        let step = Easing::Step { length: 0.25, smoothing: 0.0 };
        assert_eq!([0.1, 0.3, 0.99].map(|u| step.interpolate(u)), [0.0, 0.25, 0.75]);
        assert_eq!(Easing::Step { length: 1.0, smoothing: 0.0 }.interpolate(0.9), 0.0);
        let rev = Easing::Reverse(Box::new(Easing::Linear));
        assert_eq!(rev.interpolate(0.3), 0.3);
        let b = Easing::Bounce { first_step: 0.3, bounciness: 0.8 };
        assert_eq!(b.interpolate(-0.15), 1.0, "starts at the top of the first arc (w=1)");
        assert_eq!(b.interpolate(0.0), 0.0);
        assert!(near(b.interpolate(1.0), 1.0));
        let e = Easing::Elastic { step: 0.25, attack: 1.0, decay: 0.5, magnitude: 1.0 };
        assert!(near(e.interpolate(0.0), 0.0) && near(e.interpolate(1.0), 1.0));
        let r = Easing::Random { frequency: 0.5, magnitude: 0.5, seed: 0.5, attenuation: 0.5, warp: 0.5, tilt: 0.0 };
        assert!(near(r.interpolate(0.0), 0.0) && near(r.interpolate(1.0), 1.0));
    }

    #[test]
    fn keyframe_lookup() {
        // Document order is not time order; easing lives on the END keyframe.
        let k = Keyable {
            keyframes: vec![
                kf(1.0, 10.0, Easing::Step { length: 1.0, smoothing: 0.0 }),
                kf(0.0, 0.0, Easing::Linear),
                kf(0.5, 4.0, Easing::Linear),
            ],
            keyed: true,
            animators: vec![],
        };
        assert_eq!(k.value_at(0.25), 2.0);
        assert_eq!(k.value_at(0.75), 4.0, "step 1.0 holds the start value");
        assert_eq!((k.value_at(-1.0), k.value_at(2.0), k.value_at(1.0)), (0.0, 10.0, 10.0));
    }

    #[test]
    fn first_frame_extrapolation() {
        let k = Keyable {
            keyframes: vec![kf(0.01, 0.0, Easing::Linear), kf(0.51, 100.0, Easing::Linear)],
            keyed: true,
            animators: vec![],
        };
        let x = k.with_first_frame_extrapolated(0.02);
        assert_eq!(x.keyframes[0].t, 0.01 - 0.04);
        assert!((x.keyframes[0].value - (-6.0)).abs() < 1e-4, "{}", x.keyframes[0].value);
        assert_eq!(k.with_first_frame_extrapolated(0.005).keyframes.len(), 2, "first key too late");
    }

    #[test]
    fn animators() {
        let env = Env { time: 0.5, previous_time: 0.49, duration_s: 2.0 };
        let sine = Animator { kind: "float.sine".into(), params: vec![1.0, 10.0] };
        assert!((10.0f32.animate(&sine, &env) - (10.0 + 10.0 * 2.0f32.sin())).abs() < 1e-5);
        let n = simplex4(1.5, 2.5, 3.5, 123.0);
        assert!(n.abs() <= 1.0 && n != 0.0);
        assert!(simplex2(0.3, 0.7).abs() <= 1.0);
        let n3 = simplex3(0.3, 0.7, 1.1);
        assert!(n3.abs() <= 1.0 && n3 != 0.0);
        assert!((simplex3(0.3, 0.7, 1.1001) - n3).abs() < 1e-3, "continuous");
    }

    #[test]
    fn matrix_order() {
        let t = TransformValue {
            location: [100.0, 50.0, 0.0],
            pivot: [10.0, 0.0],
            scale: [2.0, 2.0],
            skew: [0.0, 0.0],
            rotation: 90.0,
            opacity: 1.0,
            orientation: 0.0,
            size: 1.0,
        };
        let m = t.matrix();
        let near = |p: Vec2, q: Vec2| (p[0] - q[0]).abs() < 1e-4 && (p[1] - q[1]).abs() < 1e-4;
        assert!(near(m.apply([10.0, 0.0]), [110.0, 50.0]), "pivot point lands on location + pivot");
        assert!(near(m.apply([11.0, 0.0]), [110.0, 52.0]), "+x turns to +y (clockwise), scaled by 2");
        let sk = TransformValue { skew: [0.5, 0.0], rotation: 0.0, scale: [1.0, 1.0], pivot: [0.0, 0.0], ..t };
        assert!(near(sk.matrix().apply([0.0, 2.0]), [101.0, 52.0]), "raw shear factor");
    }
}
