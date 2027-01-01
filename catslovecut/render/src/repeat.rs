//! `SceneElementRenderingKt.renderWithRepeat`: the copies the repeat effects make of a layer, after
//! its scripts and before its parent and camera.

use crate::effects::{self, UValue};
use crate::shapes::Assets;
use am_core::model::eval::{Env, TransformValue, frame_middle_ms, frame_number, simplex3};
use am_core::model::{Color, Easing, SceneElement};

/// AM takes every effect whose id starts with this as a repeat (`needsSpecialCaseRender`).
pub const REPEAT: &str = "com.alightcreative.effects.repeat";

/// When a copy is drawn, as `RenderEnvironmentAdj` gives it: the layer's normalized time and
/// previous frame time, the scene time in ms and the frame number.
#[derive(Debug, Clone, Copy)]
pub struct Time {
    pub env: Env,
    pub ms: i64,
    pub frame: i32,
}

/// What the repeat effects changed on a copy, as `translatedBy`, `scaledBy`, `rotatedBy`,
/// `multOpacityBy` and the radial repeat's pivot, orientation and size change every keyframe. So a
/// copy drawn at another time takes the layer's values there, changed the same way.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Mods {
    pub moved: [f32; 2],
    pub scale: f32,
    pub turn: f32,
    pub opacity: f32,
    pub pivot_dy: f32,
    pub orientation: f32,
    pub size: f32,
}

impl Mods {
    const NONE: Mods = Mods { moved: [0.0; 2], scale: 1.0, turn: 0.0, opacity: 1.0, pivot_dy: 0.0, orientation: 0.0, size: 1.0 };

    pub fn apply(&self, mut tv: TransformValue) -> TransformValue {
        tv.location[0] += self.moved[0];
        tv.location[1] += self.moved[1];
        tv.scale = [tv.scale[0] * self.scale, tv.scale[1] * self.scale];
        tv.rotation += self.turn;
        tv.opacity *= self.opacity;
        tv.pivot[1] += self.pivot_dy;
        tv.orientation += self.orientation;
        tv.size *= self.size;
        tv
    }
}

/// One copy: what the repeats changed, the fill color they gave it (`None`: the layer's own), and
/// when it is drawn (`None`: now).
#[derive(Debug, Clone, Copy)]
pub struct Copy {
    pub mods: Mods,
    pub fill: Option<Color>,
    pub time: Option<Time>,
}

/// What the repeats need around the layer: the layer, its scene's frame rate, now, the layer's
/// transform and fill at a time (`None`: now, after its scripts), and for `repeat.path` the first
/// contour of the layer under it at a time, in scene pixels (`None` for the bottom layer, empty
/// when that layer has no outline).
pub struct Ctx<'a> {
    pub e: &'a SceneElement,
    pub assets: &'a Assets,
    pub fphs: i32,
    pub now: Time,
    pub base: &'a dyn Fn(Option<&Time>) -> (TransformValue, Color),
    pub below: &'a mut dyn FnMut(&Env) -> Option<Vec<[f32; 2]>>,
}

/// The copies of the layer in drawing order. Each repeat effect, in order, replaces every copy so
/// far by its own copies of it, with its parameters taken at that copy's time. An effect Motive
/// cannot repeat yet is reported and left out.
pub fn copies(cx: &mut Ctx, report: &mut dyn FnMut(String)) -> Vec<Copy> {
    let mut out = vec![Copy { mods: Mods::NONE, fill: None, time: None }];
    for fx in cx.e.effects.iter().filter(|f| f.id.starts_with(REPEAT) && !f.hidden) {
        let Some(def) = cx.assets.effects.get(&fx.id) else {
            report(format!("effect {} not in assets", fx.id));
            continue;
        };
        let mut next = Vec::new();
        for c in &out {
            let p = Params(effects::param_values(def, &fx.properties, &c.time.unwrap_or(cx.now).env));
            match expand(&fx.id, &p, c, cx) {
                Ok(cs) => next.extend(cs),
                Err(why) => {
                    report(why);
                    next = out.clone();
                    break;
                }
            }
        }
        out = next;
    }
    out
}

pub(crate) struct Params(pub(crate) Vec<(String, UValue)>);

impl Params {
    fn get(&self, name: &str) -> Option<&UValue> {
        self.0.iter().find(|(n, _)| n == name).map(|(_, v)| v)
    }
    pub(crate) fn f(&self, name: &str, default: f32) -> f32 {
        match self.get(name) {
            Some(UValue::F(v)) => v[0],
            Some(UValue::Int(i)) => *i as f32,
            None => default,
        }
    }
    pub(crate) fn v2(&self, name: &str) -> [f32; 2] {
        match self.get(name) {
            Some(UValue::F(v)) if v.len() >= 2 => [v[0], v[1]],
            _ => [0.0; 2],
        }
    }
    pub(crate) fn on(&self, name: &str) -> bool {
        matches!(self.get(name), Some(UValue::Int(i)) if *i != 0)
    }
    pub(crate) fn int(&self, name: &str) -> i32 {
        match self.get(name) {
            Some(UValue::Int(i)) => *i,
            _ => 0,
        }
    }
    pub(crate) fn color(&self, name: &str) -> Color {
        match self.get(name) {
            Some(UValue::F(v)) if v.len() >= 4 => Color { r: v[0], g: v[1], b: v[2], a: v[3] },
            _ => Color { r: 1.0, g: 1.0, b: 1.0, a: 1.0 },
        }
    }
}

/// Kotlin `Float.roundToInt`.
fn round(x: f32) -> i32 {
    (x + 0.5).floor() as i32
}

fn mix(a: f32, b: f32, t: f32) -> f32 {
    a * (1.0 - t) + b * t
}

pub(crate) fn mix_color(a: Color, b: Color, t: f32) -> Color {
    Color { r: mix(a.r, b.r, t), g: mix(a.g, b.g, t), b: mix(a.b, b.b, t), a: mix(a.a, b.a, t) }
}

/// `RepeatEasingKt.computeRepeatBlend`: the colors of the first and last copy.
fn blend(amount: f32, base: Color, with: Color) -> (Color, Color) {
    if amount <= 0.0 {
        (base, base)
    } else if amount <= 1.0 {
        (base, mix_color(base, with, amount))
    } else {
        (mix_color(base, with, amount - 1.0), with)
    }
}

/// `c` moved by `d`, scaled by `s` about its origin, turned by `deg` and faded by `a`.
fn moved(c: &Copy, d: [f32; 2], s: f32, deg: f32, a: f32, fill: Option<Color>) -> Copy {
    let m = c.mods;
    let mods = Mods { moved: [m.moved[0] + d[0], m.moved[1] + d[1]], scale: m.scale * s, turn: m.turn + deg, opacity: m.opacity * a, ..m };
    Copy { mods, fill, ..*c }
}

/// The normalized time of scene time `ms` on `e`, as `SceneElementKt.fractionalTime`.
fn fractional(e: &SceneElement, ms: i64) -> f32 {
    (ms - e.start_time as i64) as f32 / (e.end_time - e.start_time) as f32
}

fn expand(id: &str, p: &Params, c: &Copy, cx: &mut Ctx) -> Result<Vec<Copy>, String> {
    let count = round(p.f("count", 1.0));
    let e = cx.e;
    let when = c.time.unwrap_or(cx.now);
    let mut out = Vec::new();
    if id == REPEAT {
        let (step, angle, scale, alpha, delay) = (p.v2("offset"), p.f("angle", 0.0), p.f("scale", 1.0), p.f("alpha", 1.0), p.f("time", 0.0));
        let (mut at, mut s, mut rot, mut a, mut late) = ([0.0f32; 2], 1.0, 0.0, 1.0, 0.0f32);
        for _ in 0..count {
            // `time` steps back whole frames, and its fraction of a frame times fps more ms.
            let time = if (late as f64) < 1.0e-5 {
                c.time
            } else {
                let frame = when.frame - round(late);
                let extra = round((late - late.trunc()) * cx.fphs as f32 / 100.0) as i64;
                let ms = frame_middle_ms(frame, cx.fphs) as i64 - extra;
                let prev = frame_middle_ms(frame - 1, cx.fphs) as i64 - extra;
                let env = Env { time: fractional(e, ms), previous_time: fractional(e, prev), ..when.env };
                Some(Time { env, ms, frame })
            };
            if a > 0.0 {
                out.push(Copy { time, ..moved(c, at, s, rot, a, c.fill) });
            }
            at = [at[0] + step[0], at[1] + step[1]];
            s *= scale;
            rot += angle;
            a -= 1.0 - alpha;
            late += delay;
        }
        return Ok(out);
    }
    if id == "com.alightcreative.effects.repeat.echokf" {
        let (seconds, alpha, mode) = (p.f("seconds", 0.5), p.f("alpha", 1.0), p.int("mode"));
        let len = e.end_time - e.start_time;
        let one_frame = 1.0 / ((len as f32 / 1000.0) * cx.fphs as f32 / 100.0);
        let now_s = (len as f32 * when.env.time + e.start_time as f32) as f64 / 1000.0;
        if mode == 0 {
            out.push(*c);
        }
        for k in 0..count {
            let f = (if mode == 0 { count - 1 - k } else { k }) as f32 / count as f32;
            let fade = mix(alpha, 1.0, f);
            let ms = ((now_s - ((1.0 - f) * seconds) as f64) * 1000.0) as i32 as i64;
            let t = fractional(e, ms);
            let time = Some(Time { env: Env { time: t, previous_time: t - one_frame, ..when.env }, ms, frame: frame_number(ms as i32, cx.fphs) });
            if fade <= 0.0 {
                continue;
            }
            let faded = if fade < 1.0 { moved(c, [0.0; 2], 1.0, 0.0, fade, c.fill) } else { *c };
            out.push(Copy { time, ..faded });
        }
        if mode == 1 {
            out.push(*c);
        }
        return Ok(out);
    }
    let (tv, own) = (cx.base)(c.time.as_ref());
    let (tv, color) = (c.mods.apply(tv), c.fill.unwrap_or(own));
    let (start, end) = blend(p.f("blend", 0.0), color, p.color("fillColor"));
    let alt = p.on("colorAltCopies");
    let offset = p.v2("offset");
    let (angle, scale, alpha) = (p.f("angle", 0.0), p.f("scale", 1.0), p.f("alpha", 1.0));
    let fill = |i: i32, v: f32| if alt && i % 2 == 1 { c.fill } else { Some(mix_color(start, end, v)) };
    match id {
        "com.alightcreative.effects.repeat.line" => {
            let pos = p.v2("position");
            with_easing(count, p, p.int("shape"), |i, frac, v| {
                let d = [pos[0] * frac + offset[0] * v, pos[1] * frac + offset[1] * v];
                out.push(moved(c, d, mix(1.0, scale, v), angle * v, mix(1.0, alpha, v), fill(i, v)));
            });
        }
        "com.alightcreative.effects.repeat.grid" => {
            let (pos, stagger) = (p.v2("position"), p.f("stagger", 0.0));
            let n = count;
            with_easing(n * n, p, p.int("shape"), |i, _, v| {
                let row = i / n.max(1);
                let col = (i - row * n) as f32 / n as f32;
                let d = [pos[0] * col + (row % 2) as f32 * stagger + offset[0] * v, pos[1] * (row as f32 / n as f32) + offset[1] * v];
                out.push(moved(c, d, mix(1.0, scale, v), angle * v, mix(1.0, alpha, v), fill(i, v)));
            });
        }
        "com.alightcreative.effects.repeat.radial" => {
            let (radius, base_scale) = (p.f("radius", 0.0), p.f("baseScale", 1.0));
            let (start_angle, sweep, orientation) = (p.f("startAngle", 0.0), p.f("sweep", 0.0), p.f("orientation", 0.0));
            with_easing(count, p, p.int("shape"), |i, frac, v| {
                // The pivot moves up by the radius and the layer down by it, so rotating turns the
                // copy around a circle about the layer's place.
                let mut around = *c;
                around.mods.pivot_dy -= radius;
                around.mods.orientation += orientation + angle * v;
                around.mods.size *= base_scale;
                let d = [offset[0] * v, offset[1] * v + radius];
                let turn = (start_angle - sweep / 2.0) + (sweep - sweep / count as f32) * frac;
                out.push(moved(&around, d, mix(1.0, scale, v), turn, mix(1.0, alpha, v), fill(i, v)));
            });
        }
        "com.alightcreative.effects.repeat.scatter" => {
            let (radius, evolution, seed) = (p.f("radius", 0.0), p.f("evolution", 0.0) as f64, p.f("scatterSeed", 0.0) as f64);
            with_easing(count, p, p.int("shape"), |i, _, v| {
                let k = i as f64;
                let dx = simplex3(evolution, 0.31 + 24791.93781 * seed, 231571.93341 * k) as f32 * radius;
                let dy = simplex3(evolution, 0.25 + seed * 30452.37729, k * 733243.74533) as f32 * radius;
                let d = [dx + offset[0] * v, dy + offset[1] * v];
                out.push(moved(c, d, mix(1.0, scale, v), angle * v, mix(1.0, alpha, v), fill(i, v)));
            });
        }
        "com.alightcreative.effects.repeat.path" => {
            // AM repeats along the layer right below; the bottom layer is drawn once.
            let Some(line) = (cx.below)(&when.env) else { return Ok(vec![*c]) };
            let length = path_length(&line);
            let (from, to, phase) = (p.f("startPos", 0.0) * length, p.f("endPos", 1.0) * length, p.f("pathPhase", 0.0));
            let tangent = p.on("tangent");
            with_easing(count, p, p.int("shape"), |i, frac, v| {
                let (at, tan) = pos_tan(&line, (from + (to - from) * frac + (phase + 1000.0) * length) % length);
                let d = [at[0] - tv.location[0] + offset[0] * v, at[1] - tv.location[1] + offset[1] * v];
                let turn = if tangent { -tan[0].atan2(tan[1]) * 57.2958 } else { 0.0 };
                out.push(moved(c, d, mix(1.0, scale, v), turn + angle * v, mix(1.0, alpha, v), fill(i, v)));
            });
        }
        other => return Err(format!("{other} not drawn yet")),
    }
    Ok(out)
}

/// `RepeatEasingKt.repeatWithEasing`: for each of `n` copies, its index, its place from 0 to 1 in
/// order, and how far the range and easing take it, from 0 to 1. `shape` counts as repeat's does:
/// 0 ramp, 1 square, 2 smooth, 3 triangle.
pub(crate) fn with_easing(n: i32, p: &Params, shape: i32, mut each: impl FnMut(i32, f32, f32)) {
    let (start, end, phase) = (p.f("start", 0.0), p.f("end", 1.0), p.f("phase", 0.0));
    let (ease_in, ease_out) = (p.f("easeIn", 0.0), p.f("easeOut", 0.0));
    let overlap = p.f("overlap", 0.0) + 1.0;
    let span = 2.0 * overlap + n as f32 - 1.0;
    let order: Vec<i32> = match p.on("randomOrder") {
        true => shuffled(n, (15_234_322.0f32 + 35_432_882_176.0f32 * p.f("seed", 0.0)) as i64),
        false => (0..n).collect(),
    };
    for i in 0..n {
        let pos = (order[i as usize] as f32 + overlap) / span + phase;
        let width = overlap / span;
        let mid = pos + width / 2.0;
        let inside = mid >= start && mid <= end;
        let mut v = match shape {
            // Square
            1 => {
                let a = ((pos - start) / width).clamp(0.0, 1.0);
                let b = ((end - pos) / width).clamp(0.0, 1.0);
                if start < end { a.min(b) } else { 1.0 - a.max(b) }
            }
            // Smooth: a bell over the range. AM writes e as 2.71828.
            #[allow(clippy::approx_constant)]
            2 if inside => {
                let d = ((mid - start) / (end - start)) as f64 - 0.5;
                2.71828f64.powf(-(d * 2.0 * std::f64::consts::PI).powi(2) / 2.0) as f32
            }
            // Triangle
            3 if inside => {
                let t = (mid - start) / (end - start);
                if t < 0.5 { t * 2.0 } else { (1.0 - t) * 2.0 }
            }
            // Ramp
            0 => (mid - start) / (end - start).clamp(0.0, 1.0),
            _ => 0.0,
        };
        let frac = if n <= 1 { 0.0 } else { i as f32 / (n as f32 - 1.0) };
        if ease_in != 0.0 || ease_out != 0.0 {
            let p1 = [(ease_in / 2.0).max(0.0), (-ease_in / 2.0).max(0.0)];
            let p2 = [1.0 - (ease_out / 2.0).max(0.0), 1.0 - (-ease_out / 2.0).max(0.0)];
            v = Easing::CubicBezier { p1, p2 }.interpolate(v);
        }
        if p.on("invert") {
            v = 1.0 - v;
        }
        each(i, frac, v.clamp(0.0, 1.0));
    }
}

pub(crate) fn path_length(line: &[[f32; 2]]) -> f32 {
    line.windows(2).map(|w| (w[1][0] - w[0][0]).hypot(w[1][1] - w[0][1])).sum()
}

/// `PathMeasure.getPosTan` on a flattened contour: the point `distance` along it, clamped to the
/// contour, and the unit direction there. Both stay zero on an empty contour, as Android leaves
/// them when it has nothing to measure.
// shortcut: walks a polyline flattened finely; Skia's measure flattens coarser and evaluates the
// curve, which can differ by a fraction of a pixel on curves.
pub(crate) fn pos_tan(line: &[[f32; 2]], distance: f32) -> ([f32; 2], [f32; 2]) {
    let mut left = distance.max(0.0);
    let mut last = ([0.0; 2], [0.0; 2]);
    for w in line.windows(2) {
        let (dx, dy) = (w[1][0] - w[0][0], w[1][1] - w[0][1]);
        let len = dx.hypot(dy);
        if len == 0.0 {
            continue;
        }
        let tan = [dx / len, dy / len];
        if left <= len {
            return ([w[0][0] + tan[0] * left, w[0][1] + tan[1] * left], tan);
        }
        left -= len;
        last = (w[1], tan);
    }
    last
}

/// Kotlin `(0 until n).shuffled(java.util.Random(seed))`, which is `Collections.shuffle`.
fn shuffled(n: i32, seed: i64) -> Vec<i32> {
    const MUL: i64 = 0x5DEECE66D;
    const MASK: i64 = (1 << 48) - 1;
    let mut s = (seed ^ MUL) & MASK;
    let mut next = |bits: u32| -> i32 {
        s = (s.wrapping_mul(MUL).wrapping_add(0xB)) & MASK;
        (s >> (48 - bits)) as i32
    };
    let mut next_int = |bound: i32| -> i32 {
        if bound & -bound == bound {
            return ((bound as i64 * next(31) as i64) >> 31) as i32;
        }
        loop {
            let bits = next(31);
            let v = bits % bound;
            if bits.wrapping_sub(v).wrapping_add(bound - 1) >= 0 {
                return v;
            }
        }
    };
    let mut list: Vec<i32> = (0..n).collect();
    for i in (2..=n as usize).rev() {
        let j = next_int(i as i32) as usize;
        list.swap(i - 1, j);
    }
    list
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shuffles_as_java() {
        // From `Collections.shuffle(list, new Random(seed))` on OpenJDK 21.
        assert_eq!(shuffled(10, 42), [4, 6, 2, 1, 7, 9, 8, 5, 3, 0]);
        assert_eq!(shuffled(7, 42), [2, 6, 4, 0, 5, 3, 1]);
        // AM's seed for `seed` 1.37, which Java computes in float.
        let seed = (15_234_322.0f32 + 35_432_882_176.0f32 * 1.37) as i64;
        assert_eq!(seed, 48_558_280_704);
        assert_eq!(shuffled(10, seed), [9, 2, 6, 1, 5, 3, 8, 7, 0, 4]);
    }

    #[test]
    fn simplex_noise_matches_am() {
        // Core's port, against AM's decompiled `SimplexNoiseKt.simplexNoise(x, y, z)` run on OpenJDK 21, with the
        // y > x >= z branch taken from smali: jadx's Java sets its third corner's z to 1 there.
        let cases = [
            ([0.0, 0.0, 0.0], 0.0),
            ([0.5, 0.5, 0.5], 0.0),
            ([3.0, -2.0, 7.0], -0.652221399176953),
            ([0.1, 0.31, 0.0], 0.7693854725512959),
            ([12.7, 0.31 + 24791.93781 * 1.37, 231571.93341 * 3.0], -0.21888500228064353),
            ([57.3, 0.25 + 1.37 * 30452.37729, 5.0 * 733243.74533], -0.4174748993524208),
            ([-4.2, 8.8, -0.6], -0.745687155358024),
        ];
        for (q, want) in cases {
            let got = simplex3(q[0], q[1], q[2]);
            assert!((got - want).abs() < 1e-12, "{q:?}: {got}, want {want}");
        }
    }

    #[test]
    fn pos_tan_walks_the_contour() {
        let square = [[0.0, 0.0], [10.0, 0.0], [10.0, 10.0], [0.0, 10.0], [0.0, 0.0]];
        assert_eq!(path_length(&square), 40.0);
        assert_eq!(pos_tan(&square, 15.0), ([10.0, 5.0], [0.0, 1.0]));
        assert_eq!(pos_tan(&square, -3.0), ([0.0, 0.0], [1.0, 0.0]));
        assert_eq!(pos_tan(&square, 99.0), ([0.0, 0.0], [0.0, -1.0]));
        assert_eq!(pos_tan(&[], 5.0), ([0.0; 2], [0.0; 2]));
    }

    #[test]
    fn ramp_spreads_copies_over_the_range() {
        let p = Params(Vec::new());
        let mut got = Vec::new();
        with_easing(3, &p, p.int("shape"), |i, frac, v| got.push((i, frac, v)));
        // overlap 1: span 4, so the copies' middles sit at 3/8, 5/8 and 7/8.
        assert_eq!(got, [(0, 0.0, 0.375), (1, 0.5, 0.625), (2, 1.0, 0.875)]);
    }
}
