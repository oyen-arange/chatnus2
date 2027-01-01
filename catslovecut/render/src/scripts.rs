//! Effect scripts (spec 04 Part C): each effect's JavaScript `animate(env, el, p, pPrev)` runs in
//! QuickJS and may move the layer, change its opacity or fill, and turn shader groups off.

use crate::effects::{self, EffectDef, ParamKind, UValue};
use crate::shapes::Assets;
use am_core::model::eval::{Env, TransformValue, simplex2, simplex3, simplex4};
use am_core::model::{Color, Effect, Scene, SceneElement};
use rquickjs::function::Rest;
use rquickjs::{Array, Context, Ctx, Function, Object, Value};
use std::collections::HashMap;

/// `ScriptGroup`: which effects a run covers (spec 04 §C.3).
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Group {
    /// Effects without shaders, up to the repeat effect.
    BeforeRepeat,
    /// Effects with shaders.
    ShaderCoop,
    /// Every scripted effect, in order.
    All,
}

/// What scripts may change, carried from one effect to the next.
#[derive(Debug, Clone)]
pub struct ElState {
    pub tv: TransformValue,
    pub fill: Color,
    /// Shader groups a script turned off, by index in the element's effect list.
    pub disabled: HashMap<usize, Vec<i32>>,
    /// A text layer's text, which scripts may replace (empty for other layers).
    pub text: String,
}

/// One run's clock. `time` and `prev_time` are element fractions (0 at start, 1 at end).
pub struct Clock {
    pub time: f32,
    pub prev_time: f32,
    pub frame: i64,
    pub fphs: i32,
}

const PRELUDE: &str = "var AM = { log: function () {}, \
    triangle: function (x) { return Math.abs(((x + 0.75) % 1) - 0.5) * 4 - 1; } };";

impl Assets {
    /// `runScriptsInternal` for one group. A script that throws leaves the state as it was and is
    /// passed to `report`.
    #[allow(clippy::too_many_arguments)]
    pub fn run_scripts(
        &self,
        scene: &Scene,
        e: &SceneElement,
        group: Group,
        clock: &Clock,
        prev_tf: &TransformValue,
        size: [f32; 2],
        state: &mut ElState,
        report: &mut dyn FnMut(String),
    ) {
        for (idx, fx) in e.effects.iter().enumerate() {
            if group == Group::BeforeRepeat && fx.id == "com.alightcreative.effects.repeat" {
                return;
            }
            let Some(def) = self.effects.get(&fx.id) else { continue };
            let wrong_group = match group {
                Group::BeforeRepeat => !def.groups.is_empty(),
                Group::ShaderCoop => def.groups.is_empty(),
                Group::All => false,
            };
            if fx.hidden || (def.scripts.is_empty() && def.external.is_empty()) || wrong_group {
                continue;
            }
            // AM's built-in scripts run in their place among the others.
            if let Some(x) = def.external.first() {
                if crate::MOVE_ALONG_PATH.contains(&x.as_str()) {
                    crate::move_along_path(scene, e, self, x, def, fx, clock, state);
                }
                continue;
            }
            if let Err(err) = self.animate(idx, def, fx, e, clock, prev_tf, size, state) {
                report(format!("effect {}: script failed: {err}", fx.id));
            }
        }
    }

    fn context(&self, def: &EffectDef) -> Result<Context, String> {
        if let Some(c) = self.fx_contexts.borrow().get(&def.id) {
            return Ok(c.clone());
        }
        let ctx = Context::full(&self.runtime).map_err(|e| e.to_string())?;
        ctx.with(|ctx| -> rquickjs::Result<()> {
            ctx.eval::<(), _>(PRELUDE)?;
            let noise = Function::new(ctx.clone(), |a: Rest<f64>| match a.0[..] {
                [x] => simplex2(x, 0.0),
                [x, y] => simplex2(x, y),
                [x, y, z] => simplex3(x, y, z),
                [x, y, z, w] => simplex4(x, y, z, w),
                _ => 0.0,
            })?;
            ctx.globals().get::<_, Object>("AM")?.set("simplexNoise", noise)?;
            for src in &def.scripts {
                ctx.eval::<(), _>(src.as_str())?;
            }
            Ok(())
        })
        .map_err(|e| e.to_string())?;
        self.fx_contexts.borrow_mut().insert(def.id.clone(), ctx.clone());
        Ok(ctx)
    }

    #[allow(clippy::too_many_arguments)]
    fn animate(
        &self,
        idx: usize,
        def: &EffectDef,
        fx: &Effect,
        e: &SceneElement,
        clock: &Clock,
        prev_tf: &TransformValue,
        size: [f32; 2],
        st: &mut ElState,
    ) -> Result<(), String> {
        let duration = (e.end_time - e.start_time) as f64 / 1000.0;
        let now = Env { time: clock.time, previous_time: clock.prev_time, duration_s: duration };
        let before = Env { time: clock.prev_time, ..now };
        let p_now = effects::param_values(def, &fx.properties, &now);
        let p_prev = effects::param_values(def, &fx.properties, &before);
        let all: Vec<i32> = def.groups.keys().copied().collect();
        let enabled: Vec<i32> = all.iter().copied().filter(|g| !st.disabled.get(&idx).is_some_and(|d| d.contains(g))).collect();
        let ctx = self.context(def)?;
        ctx.with(|ctx| -> rquickjs::Result<()> {
            let tv = &st.tv;
            let vec = |keys: &[&str], v: &[f32]| -> rquickjs::Result<Object> {
                let o = Object::new(ctx.clone())?;
                for (k, x) in keys.iter().zip(v) {
                    o.set(*k, *x as f64)?;
                }
                Ok(o)
            };
            let transform = Object::new(ctx.clone())?;
            transform.set("location", vec(&["x", "y", "z"], &tv.location)?)?;
            transform.set("scale", vec(&["x", "y"], &tv.scale)?)?;
            transform.set("angle", tv.rotation as f64)?;
            let el = Object::new(ctx.clone())?;
            el.set("transform", transform)?;
            el.set("alpha", tv.opacity as f64)?;
            el.set("fillColor", vec(&["r", "g", "b", "a"], &[st.fill.r, st.fill.g, st.fill.b, st.fill.a])?)?;
            el.set("text", st.text.clone())?;
            let groups = Array::new(ctx.clone())?;
            for (i, g) in enabled.iter().enumerate() {
                groups.set(i, *g)?;
            }
            el.set("shaderGroups", groups)?;

            let len = |s: [f32; 2]| (size[0] * s[0]).hypot(size[1] * s[1]) as f64;
            let env = Object::new(ctx.clone())?;
            env.set("time", clock.time as f64)?;
            env.set("prevFrameTime", clock.prev_time as f64)?;
            env.set("duration", duration)?;
            env.set("startTime", e.start_time as f64 / 1000.0)?;
            env.set("inTime", e.in_time as f64 / 1000.0)?;
            env.set("frame", clock.frame as f64)?;
            env.set("fps", clock.fphs as f64 / 100.0)?;
            env.set("endTime", e.end_time as f64 / 1000.0)?;
            env.set("absTime", e.start_time as f64 / 1000.0 + duration * clock.time as f64)?;
            env.set("velocity", vec(&["x", "y"], &[tv.location[0] - prev_tf.location[0], tv.location[1] - prev_tf.location[1]])?)?;
            env.set("angularVelocity", (tv.rotation - prev_tf.rotation) as f64)?;
            env.set("editMode", "none")?;
            env.set("selected", false)?;
            env.set("renderMode", "export")?;
            env.set("scaleVelocity", len(tv.scale) - len(prev_tf.scale))?;

            let p = params(&ctx, def, &p_now)?;
            let pp = params(&ctx, def, &p_prev)?;
            let animate: Function = ctx.globals().get("animate")?;
            let out: Value = animate.call((env, el, p, pp))?;
            let Some(o) = out.as_object() else { return Ok(()) };
            read_back(o, &all, idx, st)
        })
        .map_err(|e| match e {
            rquickjs::Error::Exception => "exception".into(),
            e => e.to_string(),
        })
    }
}

fn num(o: &Object, k: &str) -> Option<f32> {
    o.get::<_, Value>(k).ok()?.as_number().map(|n| n as f32)
}

fn obj<'js>(o: &Object<'js>, k: &str) -> Option<Object<'js>> {
    o.get::<_, Value>(k).ok()?.into_object()
}

/// The fields AM reads back from `animate`'s result (spec 04 §C.2).
fn read_back(o: &Object, all: &[i32], idx: usize, st: &mut ElState) -> rquickjs::Result<()> {
    if let Some(a) = num(o, "alpha") {
        st.tv.opacity = a;
    }
    if let Some(t) = obj(o, "transform") {
        if let Some(l) = obj(&t, "location") {
            match (num(&l, "x"), num(&l, "y"), num(&l, "z")) {
                (Some(x), Some(y), Some(z)) => st.tv.location = [x, y, z],
                (Some(x), Some(y), None) => st.tv.location = [x, y, st.tv.location[2]],
                _ => {}
            }
        }
        if let Some(s) = obj(&t, "scale")
            && let (Some(x), Some(y)) = (num(&s, "x"), num(&s, "y"))
        {
            st.tv.scale = [x, y];
        }
        if let Some(a) = num(&t, "angle") {
            st.tv.rotation = a;
        }
    }
    if let Some(c) = obj(o, "fillColor") {
        let ch = |k| num(&c, k);
        st.fill = Color { r: ch("r").unwrap_or(0.0), g: ch("g").unwrap_or(0.0), b: ch("b").unwrap_or(0.0), a: ch("a").unwrap_or(1.0) };
    }
    if let Some(text) = o.get::<_, Value>("text")?.as_string() {
        st.text = text.to_string()?;
    }
    if let Some(groups) = o.get::<_, Value>("shaderGroups")?.as_array() {
        let on: Vec<i32> = groups.iter::<i32>().collect::<rquickjs::Result<_>>()?;
        st.disabled.insert(idx, all.iter().copied().filter(|g| !on.contains(g)).collect());
    }
    Ok(())
}

/// `p` / `pPrev`: numbers, booleans, `{r,g,b,a}` and `{x,y[,z]}`; quaternions are not passed.
fn params<'js>(ctx: &Ctx<'js>, def: &EffectDef, values: &[(String, UValue)]) -> rquickjs::Result<Object<'js>> {
    let o = Object::new(ctx.clone())?;
    for (name, v) in values {
        let kind = def.params.iter().find(|p| &p.id == name).map(|p| &p.kind);
        let keys: &[&str] = match kind {
            Some(ParamKind::Color(_)) => &["r", "g", "b", "a"],
            Some(ParamKind::Vec2(_) | ParamKind::Vec3(_)) => &["x", "y", "z"],
            _ => &[],
        };
        match (kind, v) {
            (Some(ParamKind::Quat(_)), _) => {}
            (Some(ParamKind::Bool(_)), UValue::Int(i)) => o.set(name.as_str(), *i != 0)?,
            (_, UValue::Int(i)) => o.set(name.as_str(), *i)?,
            (_, UValue::F(f)) if keys.is_empty() => o.set(name.as_str(), f[0] as f64)?,
            (_, UValue::F(f)) => {
                let v = Object::new(ctx.clone())?;
                for (k, x) in keys.iter().zip(f) {
                    v.set(*k, *x as f64)?;
                }
                o.set(name.as_str(), v)?;
            }
        }
    }
    Ok(o)
}
