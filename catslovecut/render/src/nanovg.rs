//! NanoVG's path expansion (`nanovg.c`), which AM's `libalight-nanovg.so` runs with
//! `NVG_ANTIALIAS | NVG_STENCIL_STROKES` at a pixel ratio of 1: curves flattened to within a
//! quarter pixel, fills pulled in half a pixel with a one-pixel fringe, strokes half a pixel wider
//! on each side. Every vertex carries NanoVG's `u` (0 and 1 on the two edges, 0.5 in the middle)
//! and `v` (0 where a butt end fades out); the fragment keeps
//! min(1, (1 - |2u - 1|) * strokeMult) * min(1, v) of its color.

use lyon_tessellation::path::{Path, PathEvent};

const CORNER: u8 = 1;
const LEFT: u8 = 2;
const BEVEL: u8 = 4;
const INNER_BEVEL: u8 = 8;
const TESS_TOL: f32 = 0.25;
const DIST_TOL: f32 = 0.01;
const PI: f32 = std::f32::consts::PI;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Cap {
    Butt,
    Round,
    Square,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Join {
    Miter,
    Round,
    Bevel,
}

#[derive(Clone, Copy, Debug, Default)]
struct Pt {
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    len: f32,
    dmx: f32,
    dmy: f32,
    flags: u8,
}

/// One flattened contour (`NVGpath`).
#[derive(Clone, Debug)]
pub struct Contour {
    pts: Vec<Pt>,
    pub closed: bool,
    convex: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct V {
    pub p: [f32; 2],
    pub u: f32,
    pub v: f32,
}

fn v(x: f32, y: f32, u: f32, v: f32) -> V {
    V { p: [x, y], u, v }
}

fn normalize(x: &mut f32, y: &mut f32) -> f32 {
    let d = (*x * *x + *y * *y).sqrt();
    if d > 1e-6 {
        *x /= d;
        *y /= d;
    }
    d
}

/// `nvg__polyArea`: positive when the contour turns counterclockwise as NanoVG counts it.
fn area(pts: &[Pt]) -> f32 {
    let a = pts[0];
    (2..pts.len())
        .map(|i| {
            let (b, c) = (pts[i - 1], pts[i]);
            (c.x - a.x) * (b.y - a.y) - (b.x - a.x) * (c.y - a.y)
        })
        .sum::<f32>()
        * 0.5
}

/// `nvgMoveTo` .. `nvgClosePath` and `nvg__flattenPaths` up to the winding: the path's contours
/// as points, curves cut until flat to within `TESS_TOL`, points closer than `DIST_TOL` merged.
pub fn flatten(path: &Path) -> Vec<Contour> {
    let mut out: Vec<Contour> = Vec::new();
    fn add(c: &mut Contour, x: f32, y: f32, flags: u8) {
        if let Some(last) = c.pts.last_mut()
            && (last.x - x).powi(2) + (last.y - y).powi(2) < DIST_TOL * DIST_TOL
        {
            last.flags |= flags;
            return;
        }
        c.pts.push(Pt { x, y, flags, ..Default::default() });
    }
    #[allow(clippy::too_many_arguments)]
    fn bezier(c: &mut Contour, x1: f32, y1: f32, x2: f32, y2: f32, x3: f32, y3: f32, x4: f32, y4: f32, level: u32, kind: u8) {
        if level > 10 {
            return;
        }
        let (x12, y12) = ((x1 + x2) * 0.5, (y1 + y2) * 0.5);
        let (x23, y23) = ((x2 + x3) * 0.5, (y2 + y3) * 0.5);
        let (x34, y34) = ((x3 + x4) * 0.5, (y3 + y4) * 0.5);
        let (x123, y123) = ((x12 + x23) * 0.5, (y12 + y23) * 0.5);
        let (dx, dy) = (x4 - x1, y4 - y1);
        let d2 = ((x2 - x4) * dy - (y2 - y4) * dx).abs();
        let d3 = ((x3 - x4) * dy - (y3 - y4) * dx).abs();
        if (d2 + d3) * (d2 + d3) < TESS_TOL * (dx * dx + dy * dy) {
            add(c, x4, y4, kind);
            return;
        }
        let (x234, y234) = ((x23 + x34) * 0.5, (y23 + y34) * 0.5);
        let (x1234, y1234) = ((x123 + x234) * 0.5, (y123 + y234) * 0.5);
        bezier(c, x1, y1, x12, y12, x123, y123, x1234, y1234, level + 1, 0);
        bezier(c, x1234, y1234, x234, y234, x34, y34, x4, y4, level + 1, kind);
    }
    for ev in path.iter() {
        match ev {
            PathEvent::Begin { at } => {
                out.push(Contour { pts: Vec::new(), closed: false, convex: false });
                add(out.last_mut().expect("just pushed"), at.x, at.y, CORNER);
            }
            PathEvent::Line { to, .. } => add(out.last_mut().expect("begin first"), to.x, to.y, CORNER),
            PathEvent::Quadratic { from, ctrl, to } => {
                // `nvgQuadTo` raises it to a cubic.
                let c = out.last_mut().expect("begin first");
                let (c1, c2) = (from + (ctrl - from) * (2.0 / 3.0), to + (ctrl - to) * (2.0 / 3.0));
                bezier(c, from.x, from.y, c1.x, c1.y, c2.x, c2.y, to.x, to.y, 0, CORNER);
            }
            PathEvent::Cubic { from, ctrl1, ctrl2, to } => {
                bezier(out.last_mut().expect("begin first"), from.x, from.y, ctrl1.x, ctrl1.y, ctrl2.x, ctrl2.y, to.x, to.y, 0, CORNER)
            }
            PathEvent::End { close, .. } => out.last_mut().expect("begin first").closed |= close,
        }
    }
    for c in &mut out {
        let n = c.pts.len();
        if n > 1 {
            let (a, b) = (c.pts[n - 1], c.pts[0]);
            if (a.x - b.x).powi(2) + (a.y - b.y).powi(2) < DIST_TOL * DIST_TOL {
                c.pts.pop();
                c.closed = true;
            }
        }
    }
    out.retain(|c| !c.pts.is_empty());
    out
}

/// `nvg__flattenPaths`, the rest: `solid` turns a contour of three or more points
/// counterclockwise (`NVG_CCW`), `Some(false)` clockwise, `None` leaves it. Then each point's
/// direction and length to the next.
pub fn wind(c: &mut Contour, solid: Option<bool>) {
    if c.pts.len() > 2
        && let Some(solid) = solid
    {
        let a = area(&c.pts);
        if (solid && a < 0.0) || (!solid && a > 0.0) {
            c.pts.reverse();
        }
    }
    let n = c.pts.len();
    for i in 0..n {
        let next = c.pts[(i + 1) % n];
        let p = &mut c.pts[i];
        p.dx = next.x - p.x;
        p.dy = next.y - p.y;
        p.len = normalize(&mut p.dx, &mut p.dy);
    }
}

/// The contour's area as given, positive when it turns counterclockwise as NanoVG counts it.
pub fn signed_area(c: &Contour) -> f32 {
    if c.pts.len() > 2 { area(&c.pts) } else { 0.0 }
}

pub fn reverse(c: &mut Contour) {
    c.pts.reverse();
}

/// `nvg__calculateJoins`.
fn joins(paths: &mut [Contour], w: f32, join: Join, miter_limit: f32) {
    let iw = if w > 0.0 { 1.0 / w } else { 0.0 };
    for path in paths {
        let n = path.pts.len();
        let mut left = 0;
        for j in 0..n {
            let p0 = path.pts[(j + n - 1) % n];
            let p1 = &mut path.pts[j];
            let (dlx0, dly0, dlx1, dly1) = (p0.dy, -p0.dx, p1.dy, -p1.dx);
            p1.dmx = (dlx0 + dlx1) * 0.5;
            p1.dmy = (dly0 + dly1) * 0.5;
            let dmr2 = p1.dmx * p1.dmx + p1.dmy * p1.dmy;
            if dmr2 > 0.000001 {
                let scale = (1.0 / dmr2).min(600.0);
                p1.dmx *= scale;
                p1.dmy *= scale;
            }
            p1.flags &= CORNER;
            if p1.dx * p0.dy - p0.dx * p1.dy > 0.0 {
                left += 1;
                p1.flags |= LEFT;
            }
            let limit = (p0.len.min(p1.len) * iw).max(1.01);
            if dmr2 * limit * limit < 1.0 {
                p1.flags |= INNER_BEVEL;
            }
            if p1.flags & CORNER != 0 && (dmr2 * miter_limit * miter_limit < 1.0 || join != Join::Miter) {
                p1.flags |= BEVEL;
            }
        }
        path.convex = left == n;
    }
}

fn choose_bevel(bevel: bool, p0: &Pt, p1: &Pt, w: f32) -> (f32, f32, f32, f32) {
    if bevel {
        (p1.x + p0.dy * w, p1.y - p0.dx * w, p1.x + p1.dy * w, p1.y - p1.dx * w)
    } else {
        (p1.x + p1.dmx * w, p1.y + p1.dmy * w, p1.x + p1.dmx * w, p1.y + p1.dmy * w)
    }
}

#[allow(clippy::too_many_arguments)]
fn round_join(dst: &mut Vec<V>, p0: &Pt, p1: &Pt, lw: f32, rw: f32, lu: f32, ru: f32, ncap: i32) {
    let (dlx0, dly0, dlx1, dly1) = (p0.dy, -p0.dx, p1.dy, -p1.dx);
    if p1.flags & LEFT != 0 {
        let (lx0, ly0, lx1, ly1) = choose_bevel(p1.flags & INNER_BEVEL != 0, p0, p1, lw);
        let a0 = (-dly0).atan2(-dlx0);
        let mut a1 = (-dly1).atan2(-dlx1);
        if a1 > a0 {
            a1 -= PI * 2.0;
        }
        dst.push(v(lx0, ly0, lu, 1.0));
        dst.push(v(p1.x - dlx0 * rw, p1.y - dly0 * rw, ru, 1.0));
        let n = (((a0 - a1) / PI * ncap as f32).ceil() as i32).clamp(2, ncap);
        for i in 0..n {
            let a = a0 + i as f32 / (n - 1) as f32 * (a1 - a0);
            dst.push(v(p1.x, p1.y, 0.5, 1.0));
            dst.push(v(p1.x + a.cos() * rw, p1.y + a.sin() * rw, ru, 1.0));
        }
        dst.push(v(lx1, ly1, lu, 1.0));
        dst.push(v(p1.x - dlx1 * rw, p1.y - dly1 * rw, ru, 1.0));
    } else {
        let (rx0, ry0, rx1, ry1) = choose_bevel(p1.flags & INNER_BEVEL != 0, p0, p1, -rw);
        let a0 = dly0.atan2(dlx0);
        let mut a1 = dly1.atan2(dlx1);
        if a1 < a0 {
            a1 += PI * 2.0;
        }
        dst.push(v(p1.x + dlx0 * rw, p1.y + dly0 * rw, lu, 1.0));
        dst.push(v(rx0, ry0, ru, 1.0));
        let n = (((a1 - a0) / PI * ncap as f32).ceil() as i32).clamp(2, ncap);
        for i in 0..n {
            let a = a0 + i as f32 / (n - 1) as f32 * (a1 - a0);
            dst.push(v(p1.x + a.cos() * lw, p1.y + a.sin() * lw, lu, 1.0));
            dst.push(v(p1.x, p1.y, 0.5, 1.0));
        }
        dst.push(v(p1.x + dlx1 * rw, p1.y + dly1 * rw, lu, 1.0));
        dst.push(v(rx1, ry1, ru, 1.0));
    }
}

#[allow(clippy::too_many_arguments)]
fn bevel_join(dst: &mut Vec<V>, p0: &Pt, p1: &Pt, lw: f32, rw: f32, lu: f32, ru: f32) {
    let (dlx0, dly0, dlx1, dly1) = (p0.dy, -p0.dx, p1.dy, -p1.dx);
    if p1.flags & LEFT != 0 {
        let (lx0, ly0, lx1, ly1) = choose_bevel(p1.flags & INNER_BEVEL != 0, p0, p1, lw);
        dst.push(v(lx0, ly0, lu, 1.0));
        dst.push(v(p1.x - dlx0 * rw, p1.y - dly0 * rw, ru, 1.0));
        if p1.flags & BEVEL != 0 {
            dst.push(v(lx0, ly0, lu, 1.0));
            dst.push(v(p1.x - dlx0 * rw, p1.y - dly0 * rw, ru, 1.0));
            dst.push(v(lx1, ly1, lu, 1.0));
            dst.push(v(p1.x - dlx1 * rw, p1.y - dly1 * rw, ru, 1.0));
        } else {
            let (rx0, ry0) = (p1.x - p1.dmx * rw, p1.y - p1.dmy * rw);
            dst.push(v(p1.x, p1.y, 0.5, 1.0));
            dst.push(v(p1.x - dlx0 * rw, p1.y - dly0 * rw, ru, 1.0));
            dst.push(v(rx0, ry0, ru, 1.0));
            dst.push(v(rx0, ry0, ru, 1.0));
            dst.push(v(p1.x, p1.y, 0.5, 1.0));
            dst.push(v(p1.x - dlx1 * rw, p1.y - dly1 * rw, ru, 1.0));
        }
        dst.push(v(lx1, ly1, lu, 1.0));
        dst.push(v(p1.x - dlx1 * rw, p1.y - dly1 * rw, ru, 1.0));
    } else {
        let (rx0, ry0, rx1, ry1) = choose_bevel(p1.flags & INNER_BEVEL != 0, p0, p1, -rw);
        dst.push(v(p1.x + dlx0 * lw, p1.y + dly0 * lw, lu, 1.0));
        dst.push(v(rx0, ry0, ru, 1.0));
        if p1.flags & BEVEL != 0 {
            dst.push(v(p1.x + dlx0 * lw, p1.y + dly0 * lw, lu, 1.0));
            dst.push(v(rx0, ry0, ru, 1.0));
            dst.push(v(p1.x + dlx1 * lw, p1.y + dly1 * lw, lu, 1.0));
            dst.push(v(rx1, ry1, ru, 1.0));
        } else {
            let (lx0, ly0) = (p1.x + p1.dmx * lw, p1.y + p1.dmy * lw);
            dst.push(v(p1.x + dlx0 * lw, p1.y + dly0 * lw, lu, 1.0));
            dst.push(v(p1.x, p1.y, 0.5, 1.0));
            dst.push(v(lx0, ly0, lu, 1.0));
            dst.push(v(lx0, ly0, lu, 1.0));
            dst.push(v(p1.x + dlx1 * lw, p1.y + dly1 * lw, lu, 1.0));
            dst.push(v(p1.x, p1.y, 0.5, 1.0));
        }
        dst.push(v(p1.x + dlx1 * lw, p1.y + dly1 * lw, lu, 1.0));
        dst.push(v(rx1, ry1, ru, 1.0));
    }
}

/// One contour's fill polygon and its fringe strip.
pub type Ring = (Vec<[f32; 2]>, Vec<V>);

/// `nvg__expandFill` with a one-pixel fringe, miter joins and miter limit 2.4: per contour, the
/// fill polygon pulled in half a pixel, and the fringe as a triangle strip. Whether the shape is a
/// lone contour that turns one way, which NanoVG fills as a fan without the stencil.
// shortcut: a shape of several contours gets NanoVG's half fringe of a convex one, drawn without
// the stencil that keeps it outside the fill. Only a fill with alpha shows where they overlap.
pub fn expand_fill(paths: &mut [Contour]) -> (Vec<Ring>, bool) {
    joins(paths, 1.0, Join::Miter, 2.4);
    let convex = paths.len() == 1 && paths[0].convex;
    let woff = 0.5;
    let out = paths
        .iter()
        .map(|path| {
            let n = path.pts.len();
            let mut fill = Vec::new();
            for j in 0..n {
                let (p0, p1) = (&path.pts[(j + n - 1) % n], &path.pts[j]);
                if p1.flags & BEVEL != 0 {
                    if p1.flags & LEFT != 0 {
                        fill.push([p1.x + p1.dmx * woff, p1.y + p1.dmy * woff]);
                    } else {
                        fill.push([p1.x + p0.dy * woff, p1.y - p0.dx * woff]);
                        fill.push([p1.x + p1.dy * woff, p1.y - p1.dx * woff]);
                    }
                } else {
                    fill.push([p1.x + p1.dmx * woff, p1.y + p1.dmy * woff]);
                }
            }
            let (lw, rw, lu, ru) = (woff, 1.0 - woff, 0.5, 1.0);
            let mut strip = Vec::new();
            for j in 0..n {
                let (p0, p1) = (&path.pts[(j + n - 1) % n], &path.pts[j]);
                if p1.flags & (BEVEL | INNER_BEVEL) != 0 {
                    bevel_join(&mut strip, p0, p1, lw, rw, lu, ru);
                } else {
                    strip.push(v(p1.x + p1.dmx * lw, p1.y + p1.dmy * lw, lu, 1.0));
                    strip.push(v(p1.x - p1.dmx * rw, p1.y - p1.dmy * rw, ru, 1.0));
                }
            }
            if strip.len() >= 2 {
                let (a, b) = (strip[0], strip[1]);
                strip.push(a);
                strip.push(b);
            }
            (fill, strip)
        })
        .collect();
    (out, convex)
}

/// `nvg__curveDivs`.
fn curve_divs(r: f32, arc: f32, tol: f32) -> i32 {
    let da = (r / (r + tol)).acos() * 2.0;
    ((arc / da).ceil() as i32).max(2)
}

fn butt_start(dst: &mut Vec<V>, p: &Pt, dx: f32, dy: f32, w: f32, d: f32, aa: f32) {
    let (px, py, dlx, dly) = (p.x - dx * d, p.y - dy * d, dy, -dx);
    dst.push(v(px + dlx * w - dx * aa, py + dly * w - dy * aa, 0.0, 0.0));
    dst.push(v(px - dlx * w - dx * aa, py - dly * w - dy * aa, 1.0, 0.0));
    dst.push(v(px + dlx * w, py + dly * w, 0.0, 1.0));
    dst.push(v(px - dlx * w, py - dly * w, 1.0, 1.0));
}

fn butt_end(dst: &mut Vec<V>, p: &Pt, dx: f32, dy: f32, w: f32, d: f32, aa: f32) {
    let (px, py, dlx, dly) = (p.x + dx * d, p.y + dy * d, dy, -dx);
    dst.push(v(px + dlx * w, py + dly * w, 0.0, 1.0));
    dst.push(v(px - dlx * w, py - dly * w, 1.0, 1.0));
    dst.push(v(px + dlx * w + dx * aa, py + dly * w + dy * aa, 0.0, 0.0));
    dst.push(v(px - dlx * w + dx * aa, py - dly * w + dy * aa, 1.0, 0.0));
}

fn round_start(dst: &mut Vec<V>, p: &Pt, dx: f32, dy: f32, w: f32, ncap: i32) {
    let (px, py, dlx, dly) = (p.x, p.y, dy, -dx);
    for i in 0..ncap {
        let a = i as f32 / (ncap - 1) as f32 * PI;
        let (ax, ay) = (a.cos() * w, a.sin() * w);
        dst.push(v(px - dlx * ax - dx * ay, py - dly * ax - dy * ay, 0.0, 1.0));
        dst.push(v(px, py, 0.5, 1.0));
    }
    dst.push(v(px + dlx * w, py + dly * w, 0.0, 1.0));
    dst.push(v(px - dlx * w, py - dly * w, 1.0, 1.0));
}

fn round_end(dst: &mut Vec<V>, p: &Pt, dx: f32, dy: f32, w: f32, ncap: i32) {
    let (px, py, dlx, dly) = (p.x, p.y, dy, -dx);
    dst.push(v(px + dlx * w, py + dly * w, 0.0, 1.0));
    dst.push(v(px - dlx * w, py - dly * w, 1.0, 1.0));
    for i in 0..ncap {
        let a = i as f32 / (ncap - 1) as f32 * PI;
        let (ax, ay) = (a.cos() * w, a.sin() * w);
        dst.push(v(px, py, 0.5, 1.0));
        dst.push(v(px - dlx * ax + dx * ay, py - dly * ax + dy * ay, 0.0, 1.0));
    }
}

/// `nvg__expandStroke` for a stroke `width` wide (at least one pixel; `nvgStroke` fades a thinner
/// one instead): each contour as a triangle strip.
pub fn expand_stroke(paths: &mut [Contour], width: f32, cap: Cap, join: Join, miter_limit: f32) -> Vec<Vec<V>> {
    let aa = 1.0;
    let ncap = curve_divs(width * 0.5, PI, TESS_TOL);
    let w = width * 0.5 + aa * 0.5;
    joins(paths, w, join, miter_limit);
    paths
        .iter()
        .filter(|p| p.pts.len() >= 2)
        .map(|path| {
            let (pts, n) = (&path.pts, path.pts.len());
            let mut dst = Vec::new();
            let (s, e, mut i0, mut i1) = if path.closed { (0, n, n - 1, 0) } else { (1, n - 1, 0, 1) };
            if !path.closed {
                let (p0, p1) = (&pts[i0], &pts[i1]);
                let (mut dx, mut dy) = (p1.x - p0.x, p1.y - p0.y);
                normalize(&mut dx, &mut dy);
                match cap {
                    Cap::Butt => butt_start(&mut dst, p0, dx, dy, w, -aa * 0.5, aa),
                    Cap::Square => butt_start(&mut dst, p0, dx, dy, w, w - aa, aa),
                    Cap::Round => round_start(&mut dst, p0, dx, dy, w, ncap),
                }
            }
            for _ in s..e {
                let (p0, p1) = (&pts[i0], &pts[i1]);
                if p1.flags & (BEVEL | INNER_BEVEL) != 0 {
                    if join == Join::Round {
                        round_join(&mut dst, p0, p1, w, w, 0.0, 1.0, ncap);
                    } else {
                        bevel_join(&mut dst, p0, p1, w, w, 0.0, 1.0);
                    }
                } else {
                    dst.push(v(p1.x + p1.dmx * w, p1.y + p1.dmy * w, 0.0, 1.0));
                    dst.push(v(p1.x - p1.dmx * w, p1.y - p1.dmy * w, 1.0, 1.0));
                }
                i0 = i1;
                i1 = (i1 + 1) % n;
            }
            if path.closed {
                let (a, b) = (dst[0], dst[1]);
                dst.push(V { u: 0.0, v: 1.0, ..a });
                dst.push(V { u: 1.0, v: 1.0, ..b });
            } else {
                let (p0, p1) = (&pts[i0], &pts[i1]);
                let (mut dx, mut dy) = (p1.x - p0.x, p1.y - p0.y);
                normalize(&mut dx, &mut dy);
                match cap {
                    Cap::Butt => butt_end(&mut dst, p1, dx, dy, w, -aa * 0.5, aa),
                    Cap::Square => butt_end(&mut dst, p1, dx, dy, w, w - aa, aa),
                    Cap::Round => round_end(&mut dst, p1, dx, dy, w, ncap),
                }
            }
            dst
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use lyon_tessellation::math::point;

    fn square(cw: bool) -> Path {
        let mut b = Path::builder();
        let pts = [[0.0, 0.0], [10.0, 0.0], [10.0, 10.0], [0.0, 10.0]];
        let order: Vec<_> = if cw { pts.to_vec() } else { pts.iter().rev().copied().collect() };
        b.begin(point(order[0][0], order[0][1]));
        for p in &order[1..] {
            b.line_to(point(p[0], p[1]));
        }
        b.end(true);
        b.build()
    }

    #[test]
    fn fill_pulls_in_half_a_pixel_either_way_round() {
        for cw in [true, false] {
            let mut c = flatten(&square(cw));
            wind(&mut c[0], Some(true));
            let (rings, convex) = expand_fill(&mut c);
            assert!(convex);
            let (fill, strip) = &rings[0];
            // The corners move half a pixel in on both axes; the strip reaches half a pixel out.
            let mut xs: Vec<_> = fill.iter().map(|p| (p[0], p[1])).collect();
            xs.sort_by(|a, b| a.partial_cmp(b).unwrap());
            assert_eq!(xs, [(0.5, 0.5), (0.5, 9.5), (9.5, 0.5), (9.5, 9.5)]);
            let outer: Vec<_> = strip.iter().filter(|v| v.u == 1.0).map(|v| v.p).collect();
            assert!(outer.iter().all(|p| p.iter().all(|&x| x == -0.5 || x == 10.5)), "{outer:?}");
        }
    }

    #[test]
    fn stroke_is_half_a_pixel_wider_with_round_caps_through_the_middle() {
        let mut b = Path::builder();
        b.begin(point(0.0, 0.0));
        b.line_to(point(20.0, 0.0));
        b.end(false);
        let mut c = flatten(&b.build());
        wind(&mut c[0], None);
        let strip = &expand_stroke(&mut c, 4.0, Cap::Round, Join::Miter, 10.0)[0];
        let ys: Vec<f32> = strip.iter().map(|v| v.p[1].abs()).collect();
        assert!(ys.iter().all(|&y| y <= 2.5 + 1e-5));
        assert!(ys.iter().any(|&y| (y - 2.5).abs() < 1e-5));
        // The caps fan out from the end points, which sit in the middle of the stroke.
        assert!(strip.iter().any(|v| v.u == 0.5 && v.p == [0.0, 0.0]));
        assert!(strip.iter().any(|v| v.u == 0.5 && v.p == [20.0, 0.0]));
    }
}
