//! Shape outlines, gradients, edge decorations and drawing strokes (spec 03).

use super::keyable::{self, Keyable};
use super::{Color, Cx, Result, Vec2, within};
use crate::Element;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum GradientType {
    Linear,
    Radial,
    Sweep,
}

/// Not keyable. `start`/`end` are normalized to the untransformed outline's bounds.
#[derive(Debug, Clone, PartialEq)]
pub struct Gradient {
    pub kind: GradientType,
    pub start_color: Color,
    pub end_color: Color,
    pub start: Vec2,
    pub end: Vec2,
}

impl Default for Gradient {
    fn default() -> Self {
        Gradient {
            kind: GradientType::Linear,
            start_color: Color::BLACK,
            end_color: Color::WHITE,
            start: [0.0, 0.0],
            end: [1.0, 1.0],
        }
    }
}

/// Bad color text fails the import in AM (`Long.parseLong` is not caught).
pub(crate) fn color_attr(cx: &Cx, el: &Element, name: &str, default: Color) -> Result<Color> {
    match cx.attr(el, name) {
        None => Ok(default),
        Some(s) => match Color::parse(&s) {
            Some(c) => Ok(c),
            None => cx.err(format!("bad color `{s}` in `{name}`")),
        },
    }
}

pub fn read_gradient(cx: &Cx, el: &Element) -> Result<Gradient> {
    within(el, (|| {
        cx.visit(el);
        let d = Gradient::default();
        let kind = match cx.attr(el, "type").map(|s| s.to_uppercase()).as_deref() {
            Some("RADIAL") => GradientType::Radial,
            Some("SWEEP") => GradientType::Sweep,
            _ => GradientType::Linear,
        };
        let vec = |name, default| {
            cx.attr(el, name).and_then(|s| <Vec2 as keyable::Value>::parse(&s)).unwrap_or(default)
        };
        Ok(Gradient {
            kind,
            start_color: color_attr(cx, el, "startColor", d.start_color)?,
            end_color: color_attr(cx, el, "endColor", d.end_color)?,
            start: vec("start", d.start),
            end: vec("end", d.end),
        })
    })())
}

/// One anchor of an outline. Handles are offsets from `p`; `None` means no handle on that side.
#[derive(Debug, Clone, PartialEq)]
pub struct Knot {
    pub p: Keyable<Vec2>,
    pub handle_in: Option<Keyable<Vec2>>,
    pub handle_out: Option<Keyable<Vec2>>,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Contour {
    pub knots: Vec<Knot>,
    pub closed: bool,
    /// A hole cut out of the fill.
    pub exclude: bool,
}

/// `<path>` of a shape without a live shape id: layer-local coordinates, y down.
pub fn read_path(cx: &Cx, el: &Element) -> Result<Vec<Contour>> {
    within(el, (|| {
        cx.visit(el);
        let d = cx.attr(el, "d").unwrap_or_default();
        let closed = cx.flag(el, "closed").unwrap_or(false);
        if !d.trim().is_empty() {
            return svg_path(&d).or_else(|m| cx.err(m));
        }
        let knots: Vec<&Element> = el.elements().filter(|c| c.name() == "knot").collect();
        let contours: Vec<&Element> = el.elements().filter(|c| c.name() == "contour").collect();
        match (knots.is_empty(), contours.is_empty()) {
            (false, false) => cx.err("Cannot mix <contour> and <knot> at same level within <path>"),
            (false, true) => Ok(vec![Contour { knots: read_knots(cx, &knots)?, closed, exclude: false }]),
            (true, false) => contours.iter().map(|c| read_contour(cx, c)).collect(),
            (true, true) => Ok(vec![Contour::default()]),
        }
    })())
}

fn read_contour(cx: &Cx, el: &Element) -> Result<Contour> {
    within(el, (|| {
        cx.visit(el);
        let exclude = cx.flag(el, "exclude").unwrap_or(false);
        let closed = cx.flag(el, "closed").unwrap_or(false);
        let d = cx.attr(el, "d").unwrap_or_default();
        if !d.trim().is_empty() {
            // shortcut: AM's single-contour reader also rejects `Z` before the end; we only check the count.
            let mut all = svg_path(&d).or_else(|m| cx.err(m))?;
            if all.len() != 1 {
                return cx.err("<contour d> holds more than one contour");
            }
            return Ok(Contour { exclude, ..all.remove(0) });
        }
        let knots: Vec<&Element> = el.elements().filter(|c| c.name() == "knot").collect();
        Ok(Contour { knots: read_knots(cx, &knots)?, closed, exclude })
    })())
}

fn read_knots(cx: &Cx, knots: &[&Element]) -> Result<Vec<Knot>> {
    knots
        .iter()
        .map(|k| {
            within(k, (|| {
                cx.visit(k);
                let mut knot = Knot { p: Keyable::constant([0.0, 0.0]), handle_in: None, handle_out: None };
                for c in k.elements() {
                    match c.name().as_str() {
                        "p" => knot.p = keyable::read(cx, c, [0.0, 0.0])?,
                        "in" => knot.handle_in = Some(keyable::read(cx, c, [0.0, 0.0])?),
                        "out" => knot.handle_out = Some(keyable::read(cx, c, [0.0, 0.0])?),
                        _ => {}
                    }
                }
                Ok(knot)
            })())
        })
        .collect()
}

/// AM's path string: absolute `M`, `L`, `C`, `Z` and `ZM` only (spec 03 §2.3).
pub fn svg_path(d: &str) -> std::result::Result<Vec<Contour>, String> {
    #[derive(Clone, Copy, PartialEq)]
    struct K {
        p: Vec2,
        i: Option<Vec2>,
        o: Option<Vec2>,
    }
    fn class(c: char) -> u8 {
        if c.is_whitespace() {
            0
        } else if c.is_ascii_digit() || matches!(c, '.' | '-' | 'E' | 'e') {
            1
        } else if c.is_alphabetic() {
            2
        } else {
            3
        }
    }
    let mut tokens: Vec<&str> = Vec::new();
    let mut start = 0;
    let chars: Vec<(usize, char)> = d.char_indices().collect();
    for w in chars.windows(2) {
        if class(w[0].1) != class(w[1].1) {
            tokens.push(&d[start..w[1].0]);
            start = w[1].0;
        }
    }
    tokens.push(&d[start..]);
    tokens.retain(|t| !t.trim().is_empty());

    let mut pos = 0;
    let num = |pos: &mut usize| -> std::result::Result<f32, String> {
        while tokens.get(*pos) == Some(&",") {
            *pos += 1;
        }
        let t = tokens.get(*pos).ok_or("path ends early")?;
        *pos += 1;
        t.parse().map_err(|_| format!("Unexpected token `{t}` in path"))
    };
    let mut done: Vec<Contour> = Vec::new();
    let mut cur: Option<Vec<K>> = None;
    let finish = |knots: Vec<K>, closed: bool, done: &mut Vec<Contour>| {
        let mut k = knots;
        if k.len() > 2 && k[k.len() - 1].p == k[0].p {
            let (first, last) = (k[0], k[k.len() - 1]);
            if last.i.is_some() && last.o.is_none() && first.i.is_none() {
                k[0].i = last.i;
                k.pop();
            } else if last.i == first.i && last.o == first.o {
                k.pop();
            }
        }
        let rel = |h: Option<Vec2>, p: Vec2| h.map(|h| Keyable::constant([h[0] - p[0], h[1] - p[1]]));
        let knots = k
            .iter()
            .map(|k| Knot { p: Keyable::constant(k.p), handle_in: rel(k.i, k.p), handle_out: rel(k.o, k.p) })
            .collect();
        done.push(Contour { knots, closed, exclude: false });
    };
    while pos < tokens.len() {
        let t = tokens[pos];
        pos += 1;
        match t {
            "M" | "ZM" => {
                if let Some(k) = cur.take() {
                    if t == "ZM" || !k.is_empty() {
                        // AM's parser takes `ZM` as one token and ends the contour open, though its
                        // own writer puts `ZM` after every closed contour but the last.
                        finish(k, false, &mut done);
                    }
                } else if t == "ZM" {
                    return Err("`ZM` without a contour".into());
                }
                let p = [num(&mut pos)?, num(&mut pos)?];
                cur = Some(vec![K { p, i: None, o: None }]);
            }
            "L" => {
                let p = [num(&mut pos)?, num(&mut pos)?];
                cur.as_mut().ok_or("`L` before `M`")?.push(K { p, i: None, o: None });
            }
            "C" => {
                let a = [num(&mut pos)?, num(&mut pos)?];
                let b = [num(&mut pos)?, num(&mut pos)?];
                let p = [num(&mut pos)?, num(&mut pos)?];
                let k = cur.as_mut().ok_or("`C` before `M`")?;
                let prev = k.last_mut().ok_or("`C` before `M`")?;
                if a != prev.p {
                    prev.o = Some(a);
                }
                k.push(K { p, i: (b != p).then_some(b), o: None });
            }
            "Z" | "z" => {
                let k = cur.take().ok_or("`Z` before `M`")?;
                finish(k, true, &mut done);
            }
            _ => return Err(format!("Unexpected token `{t}` in path")),
        }
    }
    if let Some(k) = cur {
        finish(k, false, &mut done);
    }
    Ok(done)
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum EdgeKind {
    Border,
    Shadow,
    PathStroke,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Direction {
    Inside,
    Outside,
    Centered,
}

/// `<border>`, `<path-stroke>` or `<shadow>` (spec 03 §1.8).
#[derive(Debug, Clone, PartialEq)]
pub struct EdgeDecoration {
    pub kind: EdgeKind,
    pub direction: Direction,
    pub enabled: bool,
    pub id: i32,
    /// `butt`, `round` or `square`.
    pub cap: String,
    /// `miter`, `round` or `bevel`.
    pub join: String,
    /// StrokeEnd ids such as `none`, `arrow`, `circle-filled`.
    pub start: String,
    pub end: String,
    pub end_size: f32,
    pub color: Keyable<Color>,
    pub opacity: Keyable<f32>,
    pub size: Keyable<f32>,
    pub hardness: Keyable<f32>,
    pub offset: Keyable<Vec2>,
}

pub(crate) const CAPS: &[&str] = &["butt", "round", "square"];
pub(crate) const JOINS: &[&str] = &["miter", "round", "bevel"];
pub(crate) const STROKE_ENDS: &[&str] = &[
    "none", "arrow", "t-line", "square", "square-filled", "diamond", "diamond-filled", "arrow-hollow",
    "arrow-filled", "circle-hollow", "circle-filled", "teardrop-hollow", "teardrop-filled",
];

impl EdgeDecoration {
    /// The "not set" decorations from `KeyableEdgeDecoration` (spec 03 §1.8 table).
    pub fn default_for(kind: EdgeKind, direction: Direction) -> Self {
        let (color, size, hardness, offset) = match (kind, direction) {
            (EdgeKind::Border, Direction::Centered) => (Color::WHITE, 4.0, 1.0, [0.0, 0.0]),
            (EdgeKind::Border, _) => (Color::WHITE, 6.0, 1.0, [0.0, 0.0]),
            (EdgeKind::PathStroke, _) => (Color::BLACK, 4.0, 1.0, [0.0, 0.0]),
            (EdgeKind::Shadow, _) => (Color::BLACK, 4.0, 0.0, [3.0, 3.0]),
        };
        EdgeDecoration {
            kind,
            direction,
            enabled: false,
            id: 0,
            cap: "round".into(),
            join: "bevel".into(),
            start: "none".into(),
            end: "none".into(),
            end_size: 1.5,
            color: Keyable::constant(color),
            opacity: Keyable::constant(1.0),
            size: Keyable::constant(size),
            hardness: Keyable::constant(hardness),
            offset: Keyable::constant(offset),
        }
    }
}

/// Fails where AM 5.0.273 fails: `glow`, a non-centered stroke, a non-outside shadow.
pub fn read_edge(cx: &Cx, el: &Element) -> Result<EdgeDecoration> {
    within(el, (|| {
        cx.visit(el);
        let direction = match cx.attr(el, "direction").as_deref() {
            Some("outside") => Direction::Outside,
            Some("centered") => Direction::Centered,
            _ => Direction::Inside,
        };
        let kind = match el.name().as_str() {
            "border" => EdgeKind::Border,
            "path-stroke" if direction == Direction::Centered => EdgeKind::PathStroke,
            "shadow" if direction == Direction::Outside => EdgeKind::Shadow,
            "glow" => return cx.err("Implement glow support (AM cannot load glow)"),
            other => return cx.err(format!("AM cannot load a {direction:?} {other}")),
        };
        let mut e = EdgeDecoration::default_for(kind, direction);
        e.enabled = cx.flag(el, "enabled").unwrap_or(true);
        e.id = cx.parse(el, "id").unwrap_or(0);
        let pick = |name: &str, allowed: &[&str], current: &mut String| {
            if let Some(v) = cx.attr(el, name).filter(|v| allowed.contains(&v.as_str())) {
                *current = v;
            }
        };
        pick("cap", CAPS, &mut e.cap);
        pick("join", JOINS, &mut e.join);
        pick("start", STROKE_ENDS, &mut e.start);
        pick("end", STROKE_ENDS, &mut e.end);
        e.end_size = cx.parse(el, "end-size").unwrap_or(1.5);
        for c in el.elements() {
            match c.name().as_str() {
                "color" => e.color = keyable::read(cx, c, e.color.keyframes[0].value)?,
                "opacity" => e.opacity = keyable::read(cx, c, e.opacity.keyframes[0].value)?,
                "size" => e.size = keyable::read(cx, c, e.size.keyframes[0].value)?,
                "hardness" => e.hardness = keyable::read(cx, c, e.hardness.keyframes[0].value)?,
                "offset" => e.offset = keyable::read(cx, c, e.offset.keyframes[0].value)?,
                _ => {}
            }
        }
        Ok(e)
    })())
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum DrawingTool {
    Pen,
    Brush,
    Fill,
    Eraser,
}

/// One freehand stroke of a `<drawing>` layer.
#[derive(Debug, Clone, PartialEq)]
pub struct Stroke {
    pub color: Color,
    pub width: f32,
    pub tool: DrawingTool,
    /// `[x, y, pressure]` samples.
    pub points: Vec<[f32; 3]>,
}

pub fn read_stroke(cx: &Cx, el: &Element) -> Result<Stroke> {
    within(el, (|| {
        cx.visit(el);
        let tool = match cx.attr(el, "type").map(|s| s.to_uppercase()).as_deref() {
            Some("BRUSH") => DrawingTool::Brush,
            Some("FILL") => DrawingTool::Fill,
            Some("ERASER") => DrawingTool::Eraser,
            _ => DrawingTool::Pen,
        };
        let points = cx
            .attr(el, "points")
            .unwrap_or_default()
            .split(';')
            .filter_map(|entry| {
                let n: Vec<f32> = entry.split(',').filter_map(|v| v.trim().parse().ok()).collect();
                (n.len() >= 3).then(|| [n[0], n[1], n[2]])
            })
            .collect();
        Ok(Stroke {
            color: color_attr(cx, el, "color", Color::BLUE)?,
            width: cx.parse(el, "width").unwrap_or(5.0),
            tool,
            points,
        })
    })())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn abs(c: &Contour) -> Vec<(Vec2, Option<Vec2>, Option<Vec2>)> {
        c.knots
            .iter()
            .map(|k| {
                let p = k.p.keyframes[0].value;
                let h = |o: &Option<Keyable<Vec2>>| {
                    o.as_ref().map(|o| [p[0] + o.keyframes[0].value[0], p[1] + o.keyframes[0].value[1]])
                };
                (p, h(&k.handle_in), h(&k.handle_out))
            })
            .collect()
    }

    #[test]
    fn fixture_rectangle_becomes_four_closed_knots() {
        let c = svg_path("M -100.0 -100.0L 100.0 -100.0L 100.0 100.0L -100.0 100.0L -100.0 -100.0Z").unwrap();
        assert_eq!(c.len(), 1);
        assert!(c[0].closed);
        assert_eq!(c[0].knots.len(), 4);
        assert_eq!(abs(&c[0])[2], ([100.0, 100.0], None, None));
    }

    #[test]
    fn curve_wrap_moves_in_handle_to_first_knot() {
        let c = svg_path("M 0.0 0.0C 10.0 0.0, 20.0 10.0, 20.0 20.0L 0.0 20.0C 0.0 20.0, -5.0 5.0, 0.0 0.0ZM 1.0 1.0L 2.0 2.0").unwrap();
        assert_eq!(c.len(), 2);
        let k = abs(&c[0]);
        assert_eq!(k.len(), 3);
        assert_eq!(k[0], ([0.0, 0.0], Some([-5.0, 5.0]), Some([10.0, 0.0])));
        assert_eq!(k[1], ([20.0, 20.0], Some([20.0, 10.0]), None));
        assert!(!c[0].closed);
        assert!(!c[1].closed);
        assert!(svg_path("M 0 0 Q 1 1").is_err());
        assert!(svg_path("L 0 0").is_err());
    }
}
