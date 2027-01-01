//! Live shapes: AM's bundled `shapes/*.xml`, whose `getPath(params)` scripts run in QuickJS
//! (spec 03 §3).

use am_core::Document;
use am_core::model::eval::Env;
use am_core::model::{Contour, ElementKind, Keyable, PropValue, Property, Scene, Vec2};
use rquickjs::{CatchResultExt, Context, Function, Object, Runtime, Value};
use std::cell::RefCell;
use std::collections::HashMap;
use std::path::Path;

/// One knot in absolute layer coordinates.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Knot {
    pub p: Vec2,
    pub handle_in: Option<Vec2>,
    pub handle_out: Option<Vec2>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Outline {
    pub knots: Vec<Knot>,
    pub closed: bool,
    /// A hole (path shapes only).
    pub exclude: bool,
}

#[derive(Debug, Clone, PartialEq)]
enum Param {
    Num(f64),
    Bool(bool),
    Vec2(Vec2),
}

struct ShapeDef {
    params: Vec<(String, Param)>,
    /// Every `<params>` entry, in file order, as a handle drag reads it.
    info: Vec<ParamInfo>,
    handles: Vec<HandleDef>,
    script: String,
    deprecated: bool,
}

/// A live shape's `<handle>` (LiveShapeParserKt): what dragging it on the preview edits.
#[derive(Debug, Clone, PartialEq)]
pub struct HandleDef {
    pub id: String,
    pub param: String,
    /// x, y, xy, axis, angle or radius.
    pub kind: String,
    pub invert_x: bool,
    pub invert_y: bool,
    pub lock_ratio: bool,
    /// round or square.
    pub style: String,
    /// none, dot, hollow-dot, grip, arrow or hollow-arrow.
    pub icon: String,
}

/// A live shape `<params>` entry as a handle drag reads it: its tag (`point`, `spinner`, ...)
/// and its `type`, `min` and `max` attributes.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct ParamInfo {
    pub id: String,
    pub tag: String,
    pub kind: Option<String>,
    pub min: Option<String>,
    pub max: Option<String>,
}

/// The dragged layer as `Renderer::handles` gives it: rotation in degrees, its own scale, and
/// the scale and location with parenting.
pub struct DragFrame {
    pub rotation: f32,
    pub own_scale: Vec2,
    pub scale: Vec2,
    pub location: Vec2,
}

/// `GeometryKt.rot`: `v` turned by `deg` degrees, clockwise on screen.
fn rot(v: [f64; 2], deg: f64) -> [f64; 2] {
    let (s, c) = deg.to_radians().sin_cos();
    [v[0] * c - v[1] * s, v[0] * s + v[1] * c]
}

/// gLa.X.S on MOVE from `from` to `to` (scene pixels) with handle `h` (whose turned-back axis is
/// `axis`) on `param`: updates `values` (the dragged param's and every point param's, by id)
/// and returns how far the layer moves. `recenter` holds the point params kept centred on the
/// layer origin; `lock` and `from_center` are the top bar's preferences.
#[allow(clippy::too_many_arguments)]
pub fn handle_step(
    h: &HandleDef,
    axis: Vec2,
    param: &ParamInfo,
    values: &mut [(String, Vec<f32>)],
    recenter: &[String],
    from: Vec2,
    to: Vec2,
    f: &DragFrame,
    lock: bool,
    from_center: bool,
) -> Vec2 {
    let g = |v: Vec2| [v[0] as f64, v[1] as f64];
    let (from, to, loc, scale, own) = (g(from), g(to), g(f.location), g(f.scale), g(f.own_scale));
    let rotation = f.rotation as f64;
    // y.wgr: turned back by the layer's rotation, then times its average scale, as AM does.
    let k = (own[0] + own[1]) / 2.0;
    let v = rot([to[0] - from[0], to[1] - from[1]], -rotation).map(|x| x * k);
    let local = |p: [f64; 2]| [(p[0] - loc[0]) / scale[0], (p[1] - loc[1]) / scale[1]];
    let (c, pr) = (local(to), local(from));
    let mut angle = (c[0].atan2(c[1]) - pr[0].atan2(pr[1])).to_degrees();
    if angle > 180.0 {
        angle -= 360.0;
    } else if angle < -180.0 {
        angle += 360.0;
    }
    let length = c[0].hypot(c[1]) - pr[0].hypot(pr[1]);
    let one = [if h.invert_x { -1.0 } else { 1.0 }, if h.invert_y { -1.0 } else { 1.0 }];
    let get = |values: &[(String, Vec<f32>)], id: &str| values.iter().find(|x| x.0 == id).map(|x| x.1.iter().map(|&n| n as f64).collect::<Vec<_>>());
    let set = |values: &mut [(String, Vec<f32>)], id: &str, v: Vec<f64>| {
        if let Some(x) = values.iter_mut().find(|x| x.0 == id) {
            x.1 = v.into_iter().map(|n| n as f32).collect();
        }
    };
    let Some(cur) = get(values, &param.id) else { return [0.0, 0.0] };
    let mut moved = [0.0f64; 2];
    match param.tag.as_str() {
        "point" if cur.len() >= 2 => {
            let kind = h.kind.as_str();
            let half = param.kind.as_deref() == Some("size") && matches!(kind, "x" | "y" | "xy") && !from_center;
            let m = if half { 0.5 } else { 1.0 };
            let (mut nx, mut ny) = (cur[0], cur[1]);
            match kind {
                "x" => nx += v[0] * m * one[0],
                "y" => ny += v[1] * m * one[1],
                "xy" => {
                    nx += v[0] * m * one[0];
                    ny += v[1] * m * one[1];
                }
                // AM throws NotImplementedError; no shape has such a handle.
                _ => return [0.0, 0.0],
            }
            let pair = |s: &Option<String>, d: f64| {
                let v: Vec<Option<f64>> = s.as_deref().unwrap_or("").split(',').map(|x| x.trim().parse().ok()).collect();
                [v.first().copied().flatten().unwrap_or(d), v.get(1).copied().flatten().unwrap_or(d)]
            };
            let (lo, hi) = (pair(&param.min, -9999.0), pair(&param.max, 9999.0));
            nx = nx.clamp(lo[0], hi[0]);
            ny = ny.clamp(lo[1], hi[1]);
            if h.lock_ratio && lock {
                let (by_x, by_y) = (nx * cur[1] / cur[0], ny * cur[0] / cur[1]);
                match kind {
                    "x" => ny = by_x,
                    "y" => nx = by_y,
                    _ => (nx, ny) = ((by_y + nx) / 2.0, (ny + by_x) / 2.0),
                }
            }
            if !nx.is_finite() || !ny.is_finite() || (nx == cur[0] && ny == cur[1]) {
                return [0.0, 0.0];
            }
            set(values, &param.id, vec![nx, ny]);
            if half {
                // The opposite edge stays put.
                moved = [(nx - cur[0]) * one[0], (ny - cur[1]) * one[1]];
            } else if !recenter.is_empty() {
                let mut mid = [0.0, 0.0];
                for p in recenter {
                    let v = get(values, p).unwrap_or_default();
                    mid = [mid[0] + v.first().unwrap_or(&0.0), mid[1] + v.get(1).unwrap_or(&0.0)];
                }
                mid = mid.map(|x| x / recenter.len() as f64);
                if mid != [0.0, 0.0] {
                    moved = mid;
                    for p in recenter {
                        if let Some(v) = get(values, p) {
                            set(values, p, vec![v[0] - mid[0], v[1] - mid[1]]);
                        }
                    }
                }
            }
        }
        "spinner" if !cur.is_empty() => {
            let axis = rot(g(axis), rotation);
            let w = [v[0] * one[0], v[1] * one[1]];
            let next = match h.kind.as_str() {
                "x" => cur[0] + w[0],
                "y" => cur[0] + w[1],
                "xy" => cur[0] + w[0] + w[1],
                "axis" => cur[0] + w[0] * axis[0] + w[1] * axis[1],
                "angle" => cur[0] + angle,
                "radius" => cur[0] + length,
                _ => cur[0],
            };
            let num = |s: &Option<String>, d: f64| s.as_deref().and_then(|x| x.trim().parse().ok()).unwrap_or(d);
            set(values, &param.id, vec![next.clamp(num(&param.min, 0.0), num(&param.max, 1.0))]);
        }
        _ => {}
    }
    [moved[0] as f32, moved[1] as f32]
}

/// `PositionedShapeHandle`: a handle where `getHandles` puts it, in layer coordinates, and the
/// unit axis its icon and square follow.
#[derive(Debug, Clone, PartialEq)]
pub struct PlacedHandle {
    pub def: HandleDef,
    pub pos: Vec2,
    pub axis: Vec2,
}

/// `LiveShapeKt.liveShapeSortOrder`: the add menu lists these first, in this order.
const MENU_ORDER: [&str; 16] = [
    "circle", "pie", "rect", "roundrect", "poly", "star", "plus", "multifoil", "line", "arc", "arrow",
    "wideline", "triangle", "quad", "penta", "callout.roundrect",
];

/// Definitions loaded from an extracted AM `assets` folder.
pub struct Assets {
    shapes: HashMap<String, ShapeDef>,
    pub effects: HashMap<String, crate::effects::EffectDef>,
    pub(crate) runtime: Runtime,
    contexts: RefCell<HashMap<String, Context>>,
    /// Effect script contexts by effect id.
    pub(crate) fx_contexts: RefCell<HashMap<String, Context>>,
    /// Font files from the `fonts` folder next to `shapes/`, by file name; the APK ships none.
    pub fonts: HashMap<String, Vec<u8>>,
}

impl Assets {
    /// `dir` is the APK's `assets` folder; `shapes/` and `effects/` are read.
    pub fn load(dir: &Path) -> Result<Assets, String> {
        let mut shapes = HashMap::new();
        let shape_dir = dir.join("shapes");
        let entries = std::fs::read_dir(&shape_dir).map_err(|e| format!("{}: {e}", shape_dir.display()))?;
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().is_none_or(|x| x != "xml") {
                continue;
            }
            let bytes = std::fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
            let doc = Document::parse(&bytes).map_err(|e| format!("{}: {e}", path.display()))?;
            let root = doc.root().ok_or_else(|| format!("{}: empty", path.display()))?;
            let Some(id) = root.attr("id") else { continue };
            let deprecated = root.attr("deprecated").as_deref() == Some("true");
            let mut params = Vec::new();
            let mut info = Vec::new();
            let mut handles = Vec::new();
            let mut script = String::new();
            for c in root.elements() {
                match c.name().as_str() {
                    "params" => {
                        for p in c.elements() {
                            if let Some(id) = p.attr("id") {
                                info.push(ParamInfo { id, tag: p.name(), kind: p.attr("type"), min: p.attr("min"), max: p.attr("max") });
                            }
                            let (Some(pid), Some(d)) = (p.attr("id"), p.attr("default")) else { continue };
                            let value = match p.name().as_str() {
                                "point" => {
                                    let v: Vec<f32> = d.split(',').filter_map(|x| x.trim().parse().ok()).collect();
                                    if v.len() != 2 {
                                        return Err(format!("{}: bad point default `{d}`", path.display()));
                                    }
                                    Param::Vec2([v[0], v[1]])
                                }
                                "switch" => Param::Bool(d == "true"),
                                _ => Param::Num(d.trim().parse().map_err(|_| {
                                    format!("{}: bad default `{d}` for `{pid}`", path.display())
                                })?),
                            };
                            params.push((pid, value));
                        }
                    }
                    "script" => script.push_str(&c.text()),
                    "handle" => {
                        let (Some(hid), Some(param)) = (c.attr("id"), c.attr("param")) else { continue };
                        let invert = c.attr("invert").unwrap_or_default();
                        handles.push(HandleDef {
                            id: hid,
                            param,
                            kind: c.attr("type").unwrap_or_default(),
                            invert_x: invert.contains('x'),
                            invert_y: invert.contains('y'),
                            lock_ratio: c.attr("lock-ratio").as_deref() == Some("true"),
                            style: c.attr("style").unwrap_or_else(|| "round".into()),
                            icon: c.attr("icon").unwrap_or_else(|| "none".into()),
                        });
                    }
                    _ => {}
                }
            }
            shapes.insert(id, ShapeDef { params, info, handles, script, deprecated });
        }
        let runtime = Runtime::new().map_err(|e| e.to_string())?;
        let effects = crate::effects::load(&dir.join("effects"))?;
        let fonts = std::fs::read_dir(dir.join("fonts"))
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|f| Some((f.file_name().into_string().ok()?, std::fs::read(f.path()).ok()?)))
            .collect();
        Ok(Assets { shapes, effects, runtime, contexts: Default::default(), fx_contexts: Default::default(), fonts })
    }

    /// The live shapes AM's add menu offers (`EditActivity.shapeList`): not deprecated, in
    /// `MENU_ORDER` and then the rest (AM leaves their order to a hash map; here it is by id),
    /// each with its short id (`rect` for `com.alightcreative.shapes.rect`) and its outline with
    /// default parameters.
    pub fn menu_shapes(&self) -> Result<Vec<(String, Outline)>, String> {
        let mut ids: Vec<&str> = self
            .shapes
            .iter()
            .filter(|(_, d)| !d.deprecated)
            .filter_map(|(id, _)| id.strip_prefix("com.alightcreative.shapes."))
            .collect();
        ids.sort_by_key(|id| (MENU_ORDER.iter().position(|o| o == id).unwrap_or(1000), *id));
        let env = Env { time: 0.0, previous_time: 0.0, duration_s: 1.0 };
        ids.into_iter()
            .map(|id| Ok((id.to_owned(), self.live_outline(&format!("com.alightcreative.shapes.{id}"), &[], &env)?)))
            .collect()
    }

    /// Gives every live shape in `scene` (groups included) the parameters it lacks, at their
    /// definition default, as AM does when it reads a shape (`ShapeElementTypeImpl` unserialize)
    /// or adds one. Shapes of an unknown id are left alone.
    pub fn fill_live_params(&self, scene: &mut Scene) {
        use crate::effects::ParamKind as K;
        for e in &mut scene.elements {
            // AM reads a missing effect param as its default (UserParameter); so does the panel.
            for fx in &mut e.effects {
                let Some(def) = self.effects.get(fx.id.as_str()) else { continue };
                for p in &def.params {
                    if fx.properties.iter().any(|q| q.name == p.id) {
                        continue;
                    }
                    let value = match p.kind {
                        K::Float(v, _) => PropValue::Float(Keyable::constant(v)),
                        K::Int(v) => PropValue::Int(v),
                        K::Bool(v) => PropValue::Bool(v),
                        K::Color(c) => PropValue::Color(Keyable::constant(c)),
                        K::Vec2(v) => PropValue::Vec2(Keyable::constant(v)),
                        K::Vec3(v) => PropValue::Vec3(Keyable::constant(v)),
                        K::Quat(v) => PropValue::Quat(Keyable::constant(v)),
                        _ => continue,
                    };
                    fx.properties.push(Property { name: p.id.clone(), value });
                }
            }
            match &mut e.kind {
                ElementKind::Shape { live: Some(id), properties, .. } => {
                    let Some(def) = self.shapes.get(id.as_str()) else { continue };
                    for (name, default) in &def.params {
                        if properties.iter().any(|p| &p.name == name) {
                            continue;
                        }
                        let value = match default {
                            Param::Num(n) => PropValue::Float(Keyable::constant(*n as f32)),
                            Param::Bool(b) => PropValue::Bool(*b),
                            Param::Vec2(v) => PropValue::Vec2(Keyable::constant(*v)),
                        };
                        properties.push(Property { name: name.clone(), value });
                    }
                }
                ElementKind::Nested { scene, .. } => self.fill_live_params(scene),
                _ => {}
            }
        }
    }

    pub fn has_shape(&self, id: &str) -> bool {
        self.shapes.contains_key(id)
    }

    /// Outline of live shape `id` with the element's parameter values at `env`; parameters the
    /// file lacks take the definition default.
    pub fn live_outline(&self, id: &str, props: &[Property], env: &Env) -> Result<Outline, String> {
        self.call(id, props, env, "getPath", |_, result| Ok(script_outline(result)))
    }

    /// Every `<params>` entry of live shape `id`, in file order; empty for an unknown shape.
    pub fn shape_params(&self, id: &str) -> &[ParamInfo] {
        self.shapes.get(id).map_or(&[], |d| &d.info)
    }

    /// `LiveShapeScriptKt.getShapeHandles`: every `<handle>` of shape `id`, in file order, where
    /// the script's `getHandles` puts it ((0, 0) when it gives none), with its axis by type.
    pub fn live_handles(&self, id: &str, props: &[Property], env: &Env) -> Result<Vec<PlacedHandle>, String> {
        let defs = &self.shapes.get(id).ok_or_else(|| format!("unknown live shape `{id}`"))?.handles;
        if defs.is_empty() {
            return Ok(Vec::new());
        }
        let found: Vec<Option<(Vec2, Vec2)>> = self.call(id, props, env, "getHandles", |_, result| {
            let Some(obj) = result.as_object() else { return Ok(vec![None; defs.len()]) };
            let f = |v: &Value| v.as_number().map(|n| n as f32);
            let two = |v: &Value| {
                let a = v.as_array()?;
                (a.len() == 2).then(|| Some([f(&a.get(0).ok()?)?, f(&a.get(1).ok()?)?])).flatten()
            };
            Ok(defs
                .iter()
                .map(|d| {
                    let v: Value = obj.get(d.id.as_str()).ok()?;
                    if v.is_array() {
                        return two(&v).map(|p| (p, [0.0, 0.0]));
                    }
                    let o = v.as_object()?;
                    let (x, y): (Value, Value) = (o.get("x").ok()?, o.get("y").ok()?);
                    let axis = o.get::<_, Value>("axis").ok().and_then(|a| two(&a)).unwrap_or([0.0, 0.0]);
                    Some(([f(&x)?, f(&y)?], axis))
                })
                .collect())
        })?;
        let unit = |v: Vec2| {
            let l = v[0].hypot(v[1]);
            if l == 0.0 { v } else { [v[0] / l, v[1] / l] }
        };
        Ok(defs
            .iter()
            .zip(found)
            .map(|(d, f)| {
                let (pos, given) = f.unwrap_or(([0.0, 0.0], [0.0, 0.0]));
                let axis = match d.kind.as_str() {
                    "x" => [1.0, 0.0],
                    "y" => [0.0, 1.0],
                    "xy" => [1.0, 1.0],
                    // perpCCw(normalize(pos)).
                    "angle" => {
                        let n = unit(pos);
                        [n[1], -n[0]]
                    }
                    "radius" => unit(pos),
                    _ => unit(given),
                };
                PlacedHandle { def: d.clone(), pos, axis }
            })
            .collect())
    }

    /// Calls `function(params)` in shape `id`'s script with the element's values at `env`.
    fn call<T>(
        &self,
        id: &str,
        props: &[Property],
        env: &Env,
        function: &str,
        read: impl for<'js> FnOnce(rquickjs::Ctx<'js>, Value<'js>) -> rquickjs::Result<T>,
    ) -> Result<T, String> {
        let def = self.shapes.get(id).ok_or_else(|| format!("unknown live shape `{id}`"))?;
        let mut contexts = self.contexts.borrow_mut();
        if !contexts.contains_key(id) {
            let ctx = Context::full(&self.runtime).map_err(|e| e.to_string())?;
            ctx.with(|ctx| {
                ctx.eval::<(), _>("var AM = { log: function () {} };").catch(&ctx).map_err(|e| e.to_string())?;
                ctx.eval::<(), _>(def.script.as_str()).catch(&ctx).map_err(|e| e.to_string())
            })
            .map_err(|e| format!("{id}: script failed: {e}"))?;
            contexts.insert(id.to_owned(), ctx);
        }
        contexts[id]
            .with(|ctx| {
                let params = Object::new(ctx.clone())?;
                for (name, default) in &def.params {
                    let given = props.iter().find(|p| &p.name == name).map(|p| &p.value);
                    let value = match (given, default) {
                        (Some(PropValue::Float(k)), _) => Param::Num(k.at(env) as f64),
                        (Some(PropValue::Int(i)), _) => Param::Num(*i as f64),
                        (Some(PropValue::Bool(b)), _) => Param::Bool(*b),
                        (Some(PropValue::Vec2(k)), _) => Param::Vec2(k.at(env)),
                        (_, d) => d.clone(),
                    };
                    match value {
                        Param::Num(n) => params.set(name.as_str(), n)?,
                        Param::Bool(b) => params.set(name.as_str(), b)?,
                        Param::Vec2([x, y]) => {
                            let o = Object::new(ctx.clone())?;
                            o.set("x", x)?;
                            o.set("y", y)?;
                            params.set(name.as_str(), o)?;
                        }
                    }
                }
                let f: Function = ctx.globals().get(function)?;
                let result: Value = f.call((params,))?;
                read(ctx, result)
            })
            .map_err(|e: rquickjs::Error| format!("{id}: {function} failed: {e}"))
    }
}

fn pair(v: &Value) -> Option<Vec2> {
    let a = v.as_array()?;
    Some([a.get::<f64>(0).ok()? as f32, a.get::<f64>(1).ok()? as f32])
}

/// `cubicBSplineFromScriptResult`: `[x,y]` corners, `{p,in,out}` knots, `{closed}`.
fn script_outline(result: Value) -> Outline {
    let mut out = Outline { knots: Vec::new(), closed: true, exclude: false };
    let Some(items) = result.as_array().cloned() else { return out };
    for item in items.iter::<Value>().flatten() {
        if let Some(p) = pair(&item) {
            out.knots.push(Knot { p, handle_in: None, handle_out: None });
        } else if let Some(o) = item.as_object() {
            let get = |k: &str| o.get::<_, Value>(k).ok().and_then(|v| pair(&v));
            if let Some(p) = get("p") {
                out.knots.push(Knot { p, handle_in: get("in"), handle_out: get("out") });
            } else if let Ok(c) = o.get::<_, bool>("closed") {
                out.closed = c;
            }
        }
    }
    out
}

/// Outline of a path shape's contours at `env`; handles become absolute.
pub fn path_outline(contours: &[Contour], env: &Env) -> Vec<Outline> {
    contours
        .iter()
        .map(|c| Outline {
            knots: c
                .knots
                .iter()
                .map(|k| {
                    let p = k.p.at(env);
                    let abs = |h: &Option<am_core::model::Keyable<Vec2>>| {
                        h.as_ref().map(|h| {
                            let o = h.at(env);
                            [p[0] + o[0], p[1] + o[1]]
                        })
                    };
                    Knot { p, handle_in: abs(&k.handle_in), handle_out: abs(&k.handle_out) }
                })
                .collect(),
            closed: c.closed,
            exclude: c.exclude,
        })
        .collect()
}

#[cfg(test)]
mod drag_tests {
    use super::*;

    // A layer at (100, 50), not turned or scaled; every drag starts at (200, 50).
    const F: DragFrame = DragFrame { rotation: 0.0, own_scale: [1.0, 1.0], scale: [1.0, 1.0], location: [100.0, 50.0] };

    fn handle(kind: &str, invert_x: bool, lock_ratio: bool) -> HandleDef {
        HandleDef { id: String::new(), param: String::new(), kind: kind.into(), invert_x, invert_y: false, lock_ratio, style: String::new(), icon: String::new() }
    }

    fn param(id: &str, tag: &str, kind: Option<&str>, min: Option<&str>, max: Option<&str>) -> ParamInfo {
        let s = |x: Option<&str>| x.map(str::to_owned);
        ParamInfo { id: id.into(), tag: tag.into(), kind: s(kind), min: s(min), max: s(max) }
    }

    fn values(v: &[(&str, &[f32])]) -> Vec<(String, Vec<f32>)> {
        v.iter().map(|(k, x)| (k.to_string(), x.to_vec())).collect()
    }

    #[test]
    fn an_edge_handle_sizes_from_the_center_or_from_the_far_edge() {
        let size = param("size", "point", Some("size"), None, None);
        let mut v = values(&[("size", &[100.0, 100.0])]);
        let moved = handle_step(&handle("x", false, false), [1.0, 0.0], &size, &mut v, &[], [200.0, 50.0], [210.0, 50.0], &F, false, true);
        assert_eq!((v[0].1.clone(), moved), (vec![110.0, 100.0], [0.0, 0.0]));
        // From the edge: half the move, and the layer follows so the far edge stays.
        let mut v = values(&[("size", &[100.0, 100.0])]);
        let moved = handle_step(&handle("x", true, false), [1.0, 0.0], &size, &mut v, &[], [200.0, 50.0], [190.0, 50.0], &F, false, false);
        assert_eq!((v[0].1.clone(), moved), (vec![105.0, 100.0], [-5.0, 0.0]));
    }

    #[test]
    fn a_lock_ratio_corner_keeps_the_ratio() {
        let size = param("size", "point", Some("size"), None, None);
        let mut v = values(&[("size", &[100.0, 50.0])]);
        handle_step(&handle("xy", false, true), [1.0, 0.0], &size, &mut v, &[], [200.0, 50.0], [220.0, 50.0], &F, true, true);
        // x gives 120 (y 60), y stays 50 (x 100): the two are averaged.
        assert_eq!(v[0].1, [110.0, 55.0]);
    }

    #[test]
    fn a_line_point_is_kept_centred_on_the_layer() {
        let p2 = param("p2", "point", Some("layer"), None, None);
        let mut v = values(&[("p1", &[-100.0, 100.0]), ("p2", &[100.0, -100.0])]);
        let both = ["p1".to_owned(), "p2".to_owned()];
        let moved = handle_step(&handle("xy", false, false), [1.0, 0.0], &p2, &mut v, &both, [200.0, 50.0], [220.0, 70.0], &F, false, true);
        // p2 moved by (20, 20); the centre (10, 10) went to the layer.
        assert_eq!((v[0].1.clone(), v[1].1.clone(), moved), (vec![-110.0, 90.0], vec![110.0, -90.0], [10.0, 10.0]));
    }

    #[test]
    fn spinner_handles_follow_their_axis_angle_and_radius() {
        let r = param("radius", "spinner", None, Some("0"), Some("2000"));
        let mut v = values(&[("radius", &[100.0])]);
        handle_step(&handle("radius", false, false), [1.0, 0.0], &r, &mut v, &[], [200.0, 50.0], [230.0, 50.0], &F, false, true);
        assert!((v[0].1[0] - 130.0).abs() < 1e-4);
        let a = param("a", "spinner", None, Some("-3600"), Some("3600"));
        let mut v = values(&[("a", &[0.0])]);
        handle_step(&handle("angle", false, false), [0.0, -1.0], &a, &mut v, &[], [200.0, 50.0], [100.0, -50.0], &F, false, true);
        // atan2(x, y) from (100, 0) to (0, -100): 180 - 90 = 90º.
        assert!((v[0].1[0] - 90.0).abs() < 1e-4);
        let c = param("c", "spinner", None, Some("0"), Some("20"));
        let mut v = values(&[("c", &[15.0])]);
        handle_step(&handle("x", false, false), [1.0, 0.0], &c, &mut v, &[], [200.0, 50.0], [220.0, 50.0], &F, false, true);
        assert_eq!(v[0].1, [20.0]);
    }
}
