//! Animated values: `value="..."` or `<kf>` children, plus `<animator>`s (spec 02 §1, §3, §5).
//! Evaluation at a time t is left to the renderer; this module only reads the data.

use super::{Color, Cx, Result, Vec2, Vec3, Vec4, within};
use crate::Element;

pub trait Value: Clone + PartialEq + std::fmt::Debug {
    /// AM's per-type value reader (spec 02 §1.4). `None` means unparsable.
    fn parse(s: &str) -> Option<Self>;
}

fn floats<const N: usize>(s: &str) -> Option<[f32; N]> {
    let mut out = [0.0; N];
    let mut parts = s.split(',');
    for v in &mut out {
        *v = parts.next()?.trim().parse().ok()?;
    }
    parts.next().is_none().then_some(out)
}

impl Value for f32 {
    fn parse(s: &str) -> Option<Self> {
        let v: f32 = s.parse().ok()?;
        Some(if v.is_finite() { v } else { 0.0 })
    }
}

impl Value for f64 {
    fn parse(s: &str) -> Option<Self> {
        s.parse().ok()
    }
}

impl Value for Vec2 {
    // shortcut: AM's locale fallback for `1,5,2,5` is not supported; AM never writes it.
    fn parse(s: &str) -> Option<Self> {
        floats(s)
    }
}

impl Value for Vec3 {
    fn parse(s: &str) -> Option<Self> {
        floats::<3>(s).or_else(|| floats::<2>(s).map(|[x, y]| [x, y, 0.0]))
    }
}

impl Value for Vec4 {
    fn parse(s: &str) -> Option<Self> {
        floats(s)
    }
}

impl Value for Color {
    fn parse(s: &str) -> Option<Self> {
        Color::parse(s)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Keyable<T> {
    /// Document order, which is not time order (spec 02 §1.2).
    pub keyframes: Vec<Keyframe<T>>,
    /// False for the static form: one keyframe at t=0.
    pub keyed: bool,
    pub animators: Vec<Animator>,
}

impl<T> Keyable<T> {
    pub fn constant(value: T) -> Self {
        Keyable {
            keyframes: vec![Keyframe { t: 0.0, value, easing: Easing::Linear, smoothing_auto: false }],
            keyed: false,
            animators: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Keyframe<T> {
    /// Fraction of the element's duration; not clamped.
    pub t: f32,
    pub value: T,
    /// Easing of the segment that ends at this keyframe.
    pub easing: Easing,
    /// `s="auto"`. Stored by AM but never used in rendering.
    pub smoothing_auto: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Easing {
    Linear,
    CubicBezier { p1: Vec2, p2: Vec2 },
    Step { length: f32, smoothing: f32 },
    Bounce { first_step: f32, bounciness: f32 },
    Elastic { step: f32, attack: f32, decay: f32, magnitude: f32 },
    ElasticStep { step: f32, magnitude: f32 },
    Cyclic { step: f32, sharpness: f32, skew: f32, decay: f32, reserved: f32 },
    Random { frequency: f32, magnitude: f32, seed: f32, attenuation: f32, warp: f32, tilt: f32 },
    Reverse(Box<Easing>),
}

impl Easing {
    /// `EasingUtilsKt.easingFromSerializedString`. `Ok(None)` is an unknown name, which AM reads
    /// as linear. A known name with missing or bad numbers is an error, as in AM.
    pub fn parse(s: &str) -> std::result::Result<Option<Easing>, String> {
        let mut tok: Vec<&str> = s.trim().split(' ').collect();
        if tok.len() > 1 && tok[0].trim() == "local" {
            tok.remove(0);
        }
        let n = |i: usize| -> std::result::Result<f32, String> {
            let t = tok.get(i).ok_or_else(|| format!("easing `{s}` needs more numbers"))?;
            t.trim().parse().map_err(|_| format!("easing `{s}`: `{t}` is not a number"))
        };
        let rest = || tok[1..].join(" ");
        Ok(Some(match tok[0].trim() {
            "linear" => Easing::Linear,
            "cubicBezier" => Easing::CubicBezier { p1: [n(1)?, n(2)?], p2: [n(3)?, n(4)?] },
            "step" => Easing::Step { length: n(1)?, smoothing: n(2)? },
            "bounce" => Easing::Bounce { first_step: n(1)?, bounciness: n(2)? },
            "elastic" => Easing::Elastic { step: n(1)?, attack: n(2)?, decay: n(3)?, magnitude: n(4)? },
            "elasticStep" => Easing::ElasticStep { step: n(1)?, magnitude: n(2)? },
            "cyclic" => Easing::Cyclic {
                step: n(1)?,
                sharpness: n(2)?,
                skew: n(3)?,
                decay: n(4)?,
                reserved: n(5)?,
            },
            "random" => {
                let (attenuation, warp, tilt) =
                    if tok.len() < 7 { (0.5, 0.5, 0.0) } else { (n(4)?, n(5)?, n(6)?) };
                Easing::Random { frequency: n(1)?, magnitude: n(2)?, seed: n(3)?, attenuation, warp, tilt }
            }
            "local" => return Easing::parse(&rest()),
            "reverse" => match Easing::parse(&rest())? {
                Some(e) => Easing::Reverse(Box::new(e)),
                None => return Ok(None),
            },
            _ => return Ok(None),
        }))
    }
}

/// Procedural motion added on top of the keyframed value (spec 02 §5).
#[derive(Debug, Clone, PartialEq)]
pub struct Animator {
    pub kind: String,
    /// Parameter values in the order of [`ANIMATORS`].
    pub params: Vec<f32>,
}

/// Every animator type and its required parameters.
pub const ANIMATORS: &[(&str, &[&str])] = &[
    ("float.sine", &["frequency", "magnitude"]),
    ("float.sine.mult", &["frequency", "low", "high"]),
    ("v2d.sine", &["frequencyX", "frequencyY", "magnitudeX", "magnitudeY"]),
    ("v2d.tri", &["frequencyX", "frequencyY", "magnitudeX", "magnitudeY"]),
    ("v2d.rnd", &["frequency", "magnitudeX", "magnitudeY"]),
    ("color.sine", &["frequencyR", "frequencyG", "frequencyB", "magnitudeR", "magnitudeG", "magnitudeB"]),
    ("color.rnd", &["frequency", "magnitudeR", "magnitudeG", "magnitudeB"]),
];

fn read_animator(cx: &Cx, el: &Element) -> Result<Animator> {
    cx.visit(el);
    let Some(kind) = cx.attr(el, "type") else { return cx.err("Animator missing type") };
    let Some((_, names)) = ANIMATORS.iter().find(|(k, _)| *k == kind) else {
        return cx.err(format!("unknown animator type `{kind}`"));
    };
    let mut params = Vec::new();
    for name in *names {
        match cx.attr(el, name).and_then(|v| v.trim().parse().ok()) {
            Some(v) => params.push(v),
            None => return cx.err(format!("Animator '{kind}' is missing required parameters")),
        }
    }
    Ok(Animator { kind, params })
}

/// Reads any keyable element (`KeyableSerializerKt.unserializeKeyable`).
pub fn read<T: Value>(cx: &Cx, el: &Element, default: T) -> Result<Keyable<T>> {
    within(el, read_inner(cx, el, default))
}

pub(crate) fn read_inner<T: Value>(cx: &Cx, el: &Element, default: T) -> Result<Keyable<T>> {
    cx.visit(el);
    let mut keyframes = Vec::new();
    let mut animators = Vec::new();
    for c in el.elements() {
        match c.name().as_str() {
            "kf" => keyframes.push(within(c, read_kf(cx, c))?),
            "animator" => animators.push(within(c, read_animator(cx, c))?),
            _ => {}
        }
    }
    match cx.attr(el, "value") {
        Some(_) if !keyframes.is_empty() => cx.err("both `value` and <kf> children"),
        Some(v) => match T::parse(&v) {
            Some(value) => Ok(Keyable { animators, ..Keyable::constant(value) }),
            None => cx.err(format!("bad value `{v}`")),
        },
        None if keyframes.is_empty() => Ok(Keyable { animators, ..Keyable::constant(default) }),
        None => Ok(Keyable { keyframes, keyed: true, animators }),
    }
}

fn read_kf<T: Value>(cx: &Cx, el: &Element) -> Result<Keyframe<T>> {
    cx.visit(el);
    let t = match cx.attr(el, "t") {
        None => 0.0,
        Some(s) => match s.trim().parse::<f32>() {
            Ok(t) if t.is_finite() => t,
            Ok(_) => 0.0,
            Err(_) => return cx.err(format!("bad keyframe time `{s}`")),
        },
    };
    let Some(v) = cx.attr(el, "v") else { return cx.err("keyframe without `v`") };
    let Some(value) = T::parse(&v) else { return cx.err(format!("bad keyframe value `{v}`")) };
    let easing = match cx.attr(el, "e") {
        None => Easing::Linear,
        Some(e) => match Easing::parse(&e) {
            Ok(e) => e.unwrap_or(Easing::Linear),
            Err(m) => return cx.err(m),
        },
    };
    let smoothing_auto = cx.attr(el, "s").is_some_and(|s| s.trim().eq_ignore_ascii_case("auto"));
    Ok(Keyframe { t, value, easing, smoothing_auto })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn easing_strings() {
        assert_eq!(
            Easing::parse("cubicBezier 0.42 0.0 0.58 1.0"),
            Ok(Some(Easing::CubicBezier { p1: [0.42, 0.0], p2: [0.58, 1.0] }))
        );
        assert_eq!(
            Easing::parse("reverse step 1.0 0.0"),
            Ok(Some(Easing::Reverse(Box::new(Easing::Step { length: 1.0, smoothing: 0.0 }))))
        );
        assert_eq!(Easing::parse("local linear"), Ok(Some(Easing::Linear)));
        assert_eq!(Easing::parse("wobble 1"), Ok(None));
        assert_eq!(Easing::parse("reverse wobble"), Ok(None));
        assert!(Easing::parse("bounce 0.3").is_err());
        assert!(matches!(
            Easing::parse("random 0.5 0.5 0.5"),
            Ok(Some(Easing::Random { attenuation: 0.5, warp: 0.5, tilt: 0.0, .. }))
        ));
    }

    #[test]
    fn values() {
        assert_eq!(<Vec3 as Value>::parse("1.0,2.0"), Some([1.0, 2.0, 0.0]));
        assert_eq!(<Vec2 as Value>::parse("1.0,2.0,3.0"), None);
        assert_eq!(<f32 as Value>::parse("NaN"), Some(0.0));
        let c = Color::parse("#80ff0000").unwrap();
        assert_eq!((c.r, c.g, c.a), (1.0, 0.0, 128.0 / 255.0));
        assert_eq!(Color::parse("ff0000").unwrap().a, 0.0);
    }
}
