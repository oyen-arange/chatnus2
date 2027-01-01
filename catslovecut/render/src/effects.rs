//! AM shader effects (spec 04): definitions from `assets/effects/*.xml`, and their GLSL ES 1.00
//! fragment shaders translated to Vulkan-style GLSL 450 so naga can compile them for wgpu.

use am_core::Document;
use am_core::model::eval::{Affine, Env};
use am_core::model::{Color, Keyable, PropValue, Property, Vec2, Vec3, Vec4};
use std::collections::{BTreeMap, HashMap};
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Accum {
    None,
    Hz,
    Rpm,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum TexSrc {
    Content,
    Buffer,
    Comp,
    Image,
    User,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ParamKind {
    /// slider, spinner, hue-ring.
    Float(f32, Accum),
    /// `<float value>`: fixed, no UI.
    Fixed(f32),
    /// selector.
    Int(i32),
    /// switch.
    Bool(bool),
    Color(Color),
    /// point.
    Vec2(Vec2),
    /// xyz, hue-disc.
    Vec3(Vec3),
    /// orient: x, y, z, w.
    Quat(Vec4),
    /// `file`: the `src` image, relative to the effects folder until `load` joins it.
    Texture { src: TexSrc, downsample: u32, file: Option<std::path::PathBuf> },
}

#[derive(Debug, Clone, PartialEq)]
pub struct Param {
    pub id: String,
    pub kind: ParamKind,
}

#[derive(Debug, Clone, Default)]
pub struct Group {
    pub fragment: Option<String>,
    pub vertex: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Pass {
    /// `None` is `-`: the chain output.
    pub target: Option<String>,
    /// `None` is `-`: the chain input.
    pub src: Option<String>,
    pub effect: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Iterations {
    Count(i32),
    Param(String),
}

#[derive(Debug, Clone)]
pub struct EffectDef {
    pub id: String,
    pub params: Vec<Param>,
    pub groups: BTreeMap<i32, Group>,
    pub passes: Vec<Pass>,
    pub iterations: Option<Iterations>,
    /// JavaScript sources, in file order.
    pub scripts: Vec<String>,
    /// Built-in scripts implemented in app code (`<script external>`).
    pub external: Vec<String>,
    /// `overdraw` and `max-overdraw` (or `maxOverdraw`): how far past the frame, as a fraction of
    /// its size, the scene may be drawn so the effect can sample there.
    pub overdraw: bool,
    pub max_overdraw: f32,
}

/// Every `assets/effects/*.xml`, by id.
pub fn load(dir: &Path) -> Result<HashMap<String, EffectDef>, String> {
    let mut out = HashMap::new();
    let entries = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().is_none_or(|x| x != "xml") {
            continue;
        }
        let bytes = std::fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        let mut def = parse(&bytes).map_err(|e| format!("{}: {e}", path.display()))?;
        // AM appends `src` to the effect's URI, the folder its XML is in.
        for p in &mut def.params {
            if let ParamKind::Texture { file: Some(f), .. } = &mut p.kind {
                *f = dir.join(&*f);
            }
        }
        if out.contains_key(&def.id) {
            return Err(format!("{}: duplicate effect id {}", path.display(), def.id));
        }
        out.insert(def.id.clone(), def);
    }
    Ok(out)
}

/// Every effect in `dir`, or every live shape, for the app's Effects and Edit Shape panels,
/// sorted by name. Each has `id`, `name`, `category`,
/// `browse` (false for those flagged internal, deprecated or experimental, which AM's browser
/// leaves out but still renders) and `params`: `id`, `tag` (`slider`, `selector`, `section`, …), `label`,
/// `kind` (`float`, `int`, `bool`, `color`, `vec2`, `vec3`, `quat`; none for text and textures),
/// `default` as floats, the tag's other attributes in `attrs`, and `choices` for selectors.
/// `@am:string/` names are looked up in the JSON file `strings` when it is there.
pub fn catalog(dir: &Path, strings: &Path) -> Result<serde_json::Value, String> {
    use serde_json::{Map, Value, json};
    let strings: HashMap<String, String> = std::fs::read(strings)
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default();
    let text = |s: Option<String>| -> String {
        let s = s.unwrap_or_default();
        match s.strip_prefix("@am:string/").or_else(|| s.strip_prefix("@string/")) {
            Some(key) => strings.get(key).cloned().unwrap_or_else(|| key.replace('_', " ")),
            None => s,
        }
    };
    let mut out = Vec::new();
    let entries = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().is_none_or(|x| x != "xml") {
            continue;
        }
        let bytes = std::fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
        let doc = Document::parse(&bytes).map_err(|e| format!("{}: {e}", path.display()))?;
        let Some(root) = doc.root() else { continue };
        let flagged = ["internal", "deprecated", "experimental"].iter().any(|f| root.attr(f).as_deref() == Some("true"));
        let Some(id) = root.attr("id") else { continue };
        let mut params = Vec::new();
        for p in root.elements().filter(|c| c.name() == "params").flat_map(|c| c.elements()) {
            let (kind, default) = match parse_param(p).map_err(|e| format!("{}: {e}", path.display()))?.map(|p| p.kind) {
                Some(ParamKind::Float(v, _)) => ("float", vec![v]),
                Some(ParamKind::Int(v)) => ("int", vec![v as f32]),
                Some(ParamKind::Bool(v)) => ("bool", vec![if v { 1.0 } else { 0.0 }]),
                Some(ParamKind::Color(c)) => ("color", vec![c.r, c.g, c.b, c.a]),
                Some(ParamKind::Vec2(v)) => ("vec2", v.to_vec()),
                Some(ParamKind::Vec3(v)) => ("vec3", v.to_vec()),
                Some(ParamKind::Quat(v)) => ("quat", v.to_vec()),
                Some(ParamKind::Fixed(_) | ParamKind::Texture { .. }) => continue,
                None => ("", Vec::new()),
            };
            let attrs: Map<String, Value> = p.attrs().into_iter().map(|(k, v)| (k, Value::String(v))).collect();
            let choices: Vec<Value> = p
                .elements()
                .filter(|c| c.name() == "choice")
                .map(|c| json!({ "label": text(c.attr("label")), "value": c.attr("value"), "enableTargets": c.attr("enableTargets") }))
                .collect();
            params.push(json!({
                "id": p.attr("id"), "tag": p.name(), "label": text(p.attr("label")),
                // A section's or tip's words (UPP:2693-2725).
                "text": text(p.attr("text")),
                "kind": kind, "default": default, "attrs": attrs, "choices": choices,
            }));
        }
        out.push(json!({
            "id": id, "name": text(root.attr("name")), "category": root.attr("category"),
            "browse": !flagged, "params": params,
            // kW's name suffix: the first of these flags set.
            "flag": (["deprecated", "experimental", "internal"].iter().find(|f| root.attr(f).as_deref() == Some("true"))),
            // For the effect browser (VisualEffectParserKt.readEffect): its description, tags,
            // layer type (shader when absent), affinity, `thumb`, and the asset file it came from,
            // whose order is AM's getVisualEffects order.
            "desc": text(root.attr("desc")), "tags": root.attr("tags"), "type": root.attr("type"),
            "affinity": root.attr("affinity"), "thumb": root.attr("thumb"),
            "file": path.file_name().and_then(|f| f.to_str()),
            // For the parser's automatic tag: whether it has shaders, and its first script's kind.
            "shader": root.elements().any(|c| c.name() == "shader"),
            "script": (root.elements().find(|c| c.name() == "script")
                .map(|c| if c.attr("external").is_some() { "external" } else { "js" })),
            // Edit Shape's lock and center buttons work only with such a handle (Ag0.nUi).
            "lock_ratio": root.elements().any(|c| c.name() == "handle" && c.attr("lock-ratio").as_deref() == Some("true")),
        }));
    }
    out.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
    Ok(Value::Array(out))
}

fn floats(s: &str) -> Option<Vec<f32>> {
    s.split(',').map(|x| x.trim().parse().ok()).collect()
}

fn parse(bytes: &[u8]) -> Result<EffectDef, String> {
    let doc = Document::parse(bytes).map_err(|e| e.to_string())?;
    let root = doc.root().ok_or("empty file")?;
    let id = root.attr("id").ok_or("effect without id")?;
    let mut def = EffectDef {
        id,
        params: Vec::new(),
        groups: BTreeMap::new(),
        passes: vec![Pass { target: None, src: None, effect: None }],
        iterations: None,
        scripts: Vec::new(),
        external: Vec::new(),
        overdraw: root.attr("overdraw").is_some_and(|x| x == "true"),
        max_overdraw: root.attr("max-overdraw").and_then(|x| x.parse().ok()).or_else(|| root.attr("maxOverdraw").and_then(|x| x.parse().ok())).unwrap_or(0.0),
    };
    for c in root.elements() {
        match c.name().as_str() {
            "params" => {
                for p in c.elements() {
                    if let Some(param) = parse_param(p)? {
                        def.params.push(param);
                    }
                }
            }
            "shader" => {
                let group: i32 = c.attr("group").map_or(Ok(0), |g| g.trim().parse()).map_err(|_| "bad shader group")?;
                let g = def.groups.entry(group).or_default();
                let slot = match c.attr("type").as_deref() {
                    Some("fragment") => &mut g.fragment,
                    Some("vertex") => &mut g.vertex,
                    other => return Err(format!("bad shader type {other:?}")),
                };
                if slot.replace(c.text()).is_some() {
                    return Err(format!("two shaders of one type in group {group}"));
                }
            }
            "passes" => {
                let dash = |v: Option<String>| v.filter(|v| v != "-");
                def.passes = c
                    .elements()
                    .filter(|p| p.name() == "pass")
                    .map(|p| Pass {
                        target: dash(p.attr("target")),
                        src: dash(p.attr("src")),
                        effect: p.attr("effect").filter(|v| v != "none"),
                    })
                    .collect();
                if def.passes.is_empty() {
                    return Err("<passes> without <pass>".into());
                }
            }
            "iterations" => {
                def.iterations = match (c.attr("param"), c.attr("count")) {
                    (Some(p), _) => Some(Iterations::Param(p)),
                    (None, Some(n)) => Some(Iterations::Count(n.trim().parse().map_err(|_| "bad iteration count")?)),
                    (None, None) => None,
                }
            }
            "script" => match c.attr("external").filter(|x| !x.trim().is_empty()) {
                Some(x) => def.external.push(x),
                None if c.attr("lang").as_deref() == Some("js") => def.scripts.push(c.text()),
                None => return Err("script without lang=\"js\"".into()),
            },
            _ => {}
        }
    }
    Ok(def)
}

/// One `<params>` child (spec 04 §A.7.2); `None` for static text and unknown kinds.
fn parse_param(p: &am_core::Element) -> Result<Option<Param>, String> {
    let tag = p.name();
    if matches!(tag.as_str(), "tip" | "section") {
        return Ok(None);
    }
    let id = p.attr("id").ok_or_else(|| format!("<{tag}> without id"))?;
    let bad = |what: &str| format!("param {id}: bad {what}");
    let default = p.attr("default");
    let num = |d: Option<String>| d.map_or(Ok(0.0), |d| d.trim().parse::<f32>().map_err(|_| bad("default")));
    let vec = |n: usize, d: Option<String>, z: &[f32]| match d {
        None => Ok(z.to_vec()),
        Some(d) => floats(&d).filter(|v| v.len() == n).ok_or_else(|| bad("default")),
    };
    let kind = match tag.as_str() {
        "slider" | "spinner" | "hue-ring" => {
            let accum = match p.attr("type").as_deref() {
                Some("hz") => Accum::Hz,
                Some("rpm") => Accum::Rpm,
                _ => Accum::None,
            };
            ParamKind::Float(num(default)?, accum)
        }
        "float" => ParamKind::Fixed(num(p.attr("value"))?),
        "selector" => {
            let first = p.elements().find(|c| c.name() == "choice").and_then(|c| c.attr("value"));
            let d = default.or(first).ok_or_else(|| bad("selector without choices"))?;
            ParamKind::Int(d.trim().parse().map_err(|_| bad("default"))?)
        }
        "switch" => ParamKind::Bool(match default.as_deref() {
            None | Some("true") => true,
            Some("false") => false,
            Some(_) => return Err(bad("default")),
        }),
        "color" => ParamKind::Color(match default {
            None => Color::BLACK,
            Some(d) => Color::parse(d.trim()).ok_or_else(|| bad("default"))?,
        }),
        "point" => {
            let v = vec(2, default, &[0.0, 0.0])?;
            ParamKind::Vec2([v[0], v[1]])
        }
        "xyz" | "hue-disc" => {
            let v = vec(3, default, &[0.0; 3])?;
            ParamKind::Vec3([v[0], v[1], v[2]])
        }
        "orient" => {
            let v = vec(4, default, &[0.0, 0.0, 0.0, 1.0])?;
            ParamKind::Quat([v[0], v[1], v[2], v[3]])
        }
        "texture" => {
            let src = match p.attr("srcType").as_deref() {
                Some("content") => TexSrc::Content,
                Some("buffer") => TexSrc::Buffer,
                Some("comp") => TexSrc::Comp,
                Some("image") => TexSrc::Image,
                Some("user") => TexSrc::User,
                None if p.attr("src").is_some() => TexSrc::Image,
                None => TexSrc::User,
                Some(_) => return Err(bad("srcType")),
            };
            let downsample = p.attr("downsample").map_or(Ok(1), |d| d.trim().parse()).map_err(|_| bad("downsample"))?;
            ParamKind::Texture { src, downsample: downsample.max(1), file: p.attr("src").map(Into::into) }
        }
        _ => return Ok(None),
    };
    Ok(Some(Param { id, kind }))
}

/// A uniform value, as floats in column order; ints and bools go as `Int`.
#[derive(Debug, Clone, PartialEq)]
pub enum UValue {
    F(Vec<f32>),
    Int(i32),
}

/// Current value of every non-texture parameter (spec 04 §B.3, §B.5); the element's stored value
/// wins over the definition default.
pub fn param_values(def: &EffectDef, props: &[Property], env: &Env) -> Vec<(String, UValue)> {
    let mut out = Vec::new();
    for p in &def.params {
        let given = props.iter().find(|q| q.name == p.id).map(|q| &q.value);
        let v = match (&p.kind, given) {
            (ParamKind::Float(_, accum), Some(PropValue::Float(k))) => UValue::F(vec![float_at(k, *accum, env)]),
            (ParamKind::Float(d, accum), _) => UValue::F(vec![float_at(&Keyable::constant(*d), *accum, env)]),
            (ParamKind::Fixed(v), _) => UValue::F(vec![*v]),
            (ParamKind::Int(_), Some(PropValue::Int(i))) => UValue::Int(*i),
            (ParamKind::Int(d), _) => UValue::Int(*d),
            (ParamKind::Bool(_), Some(PropValue::Bool(b))) => UValue::Int(*b as i32),
            (ParamKind::Bool(d), _) => UValue::Int(*d as i32),
            (ParamKind::Color(_), Some(PropValue::Color(k))) => color(k.at(env)),
            (ParamKind::Color(d), _) => color(*d),
            (ParamKind::Vec2(_), Some(PropValue::Vec2(k))) => UValue::F(k.at(env).to_vec()),
            (ParamKind::Vec2(d), _) => UValue::F(d.to_vec()),
            (ParamKind::Vec3(_), Some(PropValue::Vec3(k))) => UValue::F(k.at(env).to_vec()),
            (ParamKind::Vec3(d), _) => UValue::F(d.to_vec()),
            (ParamKind::Quat(_), Some(PropValue::Quat(k))) => {
                UValue::F(quat_mat4(k.value_at_with(env.time, am_core::model::eval::slerp)))
            }
            (ParamKind::Quat(d), _) => UValue::F(quat_mat4(*d)),
            (ParamKind::Texture { .. }, _) => continue,
        };
        out.push((p.id.clone(), v));
    }
    out
}

fn color(c: Color) -> UValue {
    UValue::F(vec![c.r, c.g, c.b, c.a])
}

/// `valueAtTimeAccum`: `hz` and `rpm` spinners integrate over the element's time (spec 04 §B.5).
fn float_at(k: &Keyable<f32>, accum: Accum, env: &Env) -> f32 {
    let per = match accum {
        Accum::None => return k.at(env),
        Accum::Hz => 120.0,
        Accum::Rpm => 20.0,
    };
    let elapsed = env.duration_s * env.time as f64;
    if !k.keyed {
        let v = k.at(env) as f64 * elapsed;
        return (if accum == Accum::Rpm { v * 6.0 } else { v }) as f32;
    }
    let n = (120.0 * elapsed).round() as i64;
    let total = (120.0 * env.duration_s).round().max(1.0);
    (0..=n).map(|i| k.value_at((i as f64 / total) as f32) as f64 / per).sum::<f64>() as f32
}

/// `QuaternionKt.toMat4`, column-major.
fn quat_mat4([x, y, z, w]: Vec4) -> Vec<f32> {
    let (x2, y2, z2) = (x * x, y * y, z * z);
    let (xz, xy, yz, wx, wy, wz) = (x * z, x * y, y * z, w * x, w * y, w * z);
    vec![
        1.0 - (y2 + z2) * 2.0, (xy + wz) * 2.0, (xz - wy) * 2.0, 0.0,
        (xy - wz) * 2.0, 1.0 - (z2 + x2) * 2.0, (yz + wx) * 2.0, 0.0,
        (xz + wy) * 2.0, (yz - wx) * 2.0, 1.0 - (x2 + y2) * 2.0, 0.0,
        0.0, 0.0, 0.0, 1.0,
    ]
}

/// The built-in uniforms of spec 04 §B.1 in prelude order. Bools are sent as ints.
pub const BUILTINS: &[(&str, &str)] = &[
    ("acProjectSize", "vec2"),
    ("acScreenSize", "vec2"),
    ("acPreviewSize", "vec2"),
    ("acLayerScale", "vec2"),
    ("acLayerCenter", "vec2"),
    ("acLayerCenterNorm", "vec2"),
    ("acLayerPivot", "vec2"),
    ("acLayerSize", "vec2"),
    ("acLayerSizeNorm", "vec2"),
    ("acVelocity", "vec2"),
    ("acAngularVelocity", "float"),
    ("acScaleVelocity", "float"),
    ("acTime", "float"),
    ("acStartTime", "float"),
    ("acEndTime", "float"),
    ("acPass", "int"),
    ("acIter", "int"),
    ("acLayerTransform", "mat3"),
    ("acScreenToLayer", "mat4"),
    ("acLayerToScreen", "mat4"),
    ("acVtoRSpace", "mat4"),
    ("acShowGuides", "bool"),
    // Not in AM's fragment prelude: its vertex shader applies acTransform, and gl_FragCoord is y up
    // there. Motive does both in the fragment, so it needs them here.
    ("acTransform", "mat4"),
    ("ac_TargetSize", "vec2"),
];

fn glsl_type(k: &ParamKind) -> Option<&'static str> {
    Some(match k {
        ParamKind::Float(..) | ParamKind::Fixed(_) => "float",
        ParamKind::Int(_) => "int",
        ParamKind::Bool(_) => "bool",
        ParamKind::Color(_) => "vec4",
        ParamKind::Vec2(_) => "vec2",
        ParamKind::Vec3(_) => "vec3",
        ParamKind::Quat(_) => "mat4",
        ParamKind::Texture { .. } => return None,
    })
}

/// Plain identifiers in GLSL ES 1.00 that are keywords in GLSL 450, renamed with `ac_kw_`.
const KEYWORDS: [&str; 11] =
    ["sample", "smooth", "flat", "noperspective", "centroid", "buffer", "shared", "restrict", "readonly", "writeonly", "layout"];

fn safe(name: &str) -> String {
    if KEYWORDS.contains(&name) { format!("ac_kw_{name}") } else { name.to_owned() }
}

fn is_ident(c: u8) -> bool {
    c.is_ascii_alphanumeric() || c == b'_'
}

/// Replaces whole-identifier occurrences of `from` (which may contain `.`) in `s[range]`.
fn replace_word(s: &str, from: &str, to: &str) -> String {
    let b = s.as_bytes();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < s.len() {
        if s[i..].starts_with(from)
            && (i == 0 || !is_ident(b[i - 1]))
            && b.get(i + from.len()).is_none_or(|&c| !is_ident(c))
        {
            out.push_str(to);
            i += from.len();
        } else {
            let ch = s[i..].chars().next().unwrap();
            out.push(ch);
            i += ch.len_utf8();
        }
    }
    out
}

/// Functions taking `sampler2D NAME` get a texture and a sampler instead; uses of NAME in their
/// body become the pair, which the `texture2D` macro takes.
fn split_sampler_params(src: &str) -> String {
    let mut s = src.to_owned();
    while let Some(at) = s.find("sampler2D ") {
        let rest = &s[at + "sampler2D ".len()..];
        let name: String = rest.trim_start().bytes().take_while(|&c| is_ident(c)).map(char::from).collect();
        if name.is_empty() {
            break;
        }
        let decl_end = at + "sampler2D ".len() + (rest.len() - rest.trim_start().len()) + name.len();
        let Some(open) = s[decl_end..].find('{').map(|o| decl_end + o) else { break };
        let mut depth = 0;
        let mut close = s.len();
        for (i, c) in s[open..].char_indices() {
            match c {
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if depth == 0 {
                        close = open + i;
                        break;
                    }
                }
                _ => {}
            }
        }
        let body = replace_word(&s[open..close], &name, &format!("{name}_t, {name}_s"));
        s = format!("{}texture2D {name}_t, sampler {name}_s{}{body}{}", &s[..at], &s[decl_end..open], &s[close..]);
    }
    s
}

/// GLSL 450 source for one shader group's fragment shader (spec 04 §B.1). Uniforms go in one
/// block at set 0; texture parameter `i` is a texture at set 1 binding `2i` and a sampler at `2i+1`.
/// `vertex` is the group's vertex shader. AM runs it at the layer quad's corners (`F.gy`), but
/// every one it ships only sets its varyings from uniforms, so here it runs before each fragment,
/// without the functions the fragment shader also defines.
pub fn translate(def: &EffectDef, fragment: &str, vertex: Option<&str>, helpers: bool) -> String {
    let mut block = String::new();
    let mut privates = String::new();
    let mut init = String::new();
    let mut textures = String::new();
    // Varyings become globals that the vertex shader sets.
    let (varyings, rest): (Vec<_>, Vec<_>) = fragment.lines().partition(|l| l.trim_start().starts_with("varying "));
    let varyings: String = varyings.iter().map(|l| l.trim_start().trim_start_matches("varying ").to_owned() + "\n").collect();
    let mut body = rest.join("\n");
    if let Some(v) = vertex {
        let mut v: String = v.lines().filter(|l| !l.trim_start().starts_with("varying ")).collect::<Vec<_>>().join("\n");
        let shared: Vec<_> = functions(&body).into_iter().map(|f| f.0).filter(|n| n != "main").collect();
        for (_, range) in functions(&v).into_iter().filter(|f| shared.contains(&f.0)).rev() {
            v.replace_range(range, "");
        }
        // After the fragment shader, whose functions it may call.
        body = format!("{body}\nvoid vertShaderInit() {{}}\n{}\n", replace_word(&v, "main", "ac_vmain"));
    }
    body = varyings + &body;
    let decls = BUILTINS.iter().map(|&(n, t)| (n, t)).chain(def.params.iter().filter_map(|p| Some((p.id.as_str(), glsl_type(&p.kind)?))));
    for (name, ty) in decls {
        let name = safe(name);
        if ty == "bool" {
            block += &format!("    int ac_bool_{name};\n");
            privates += &format!("bool {name};\n");
            init += &format!("    {name} = ac_bool_{name} != 0;\n");
        } else {
            block += &format!("    {ty} {name};\n");
        }
    }
    let tex: Vec<&Param> = def.params.iter().filter(|p| matches!(p.kind, ParamKind::Texture { .. })).collect();
    for (i, p) in tex.iter().enumerate() {
        let id = &p.id;
        block += &format!("    vec2 {id}_size;\n");
        textures += &format!(
            "layout(set = 1, binding = {}) uniform texture2D {id}_t;\nlayout(set = 1, binding = {}) uniform sampler {id}_s;\n",
            2 * i,
            2 * i + 1
        );
        body = replace_word(&body, &format!("{id}.texture"), &format!("{id}_t, {id}_s"));
        body = replace_word(&body, &format!("{id}.size"), &format!("{id}_size"));
    }
    body = split_sampler_params(&body);
    body = replace_word(&body, "main", "ac_main");
    for kw in KEYWORDS {
        body = replace_word(&body, kw, &format!("ac_kw_{kw}"));
    }
    body = body.replace("const in ", "in ");
    let frag_coord = body.contains("gl_FragCoord");
    if frag_coord {
        privates += "vec4 ac_FragCoord;\n";
        init += "    ac_FragCoord = vec4(gl_FragCoord.x, ac_TargetSize.y - gl_FragCoord.y, gl_FragCoord.zw);\n";
        body = replace_word(&body, "gl_FragCoord", "ac_FragCoord");
    }
    body = replace_word(&body, "gl_FragColor", "ac_FragColor");
    body = replace_word(&body, "asin", "ac_asin");
    let helpers = if helpers {
        "int max(int a, int b) { return a > b ? a : b; }\nint min(int a, int b) { return a < b ? a : b; }\n\
         int abs(int a) { return a < 0 ? -a : a; }\nint clamp(int x, int a, int b) { return min(max(x, a), b); }\n\
         float saturate(float x) { return clamp(x, 0.0, 1.0); }\nvec2 saturate(vec2 x) { return clamp(x, 0.0, 1.0); }\n\
         vec3 saturate(vec3 x) { return clamp(x, 0.0, 1.0); }\nvec4 saturate(vec4 x) { return clamp(x, 0.0, 1.0); }\n"
    } else {
        ""
    };
    format!(
        "#version 450\n\
         layout(location = 0) in vec2 ac_texcoord;\n\
         layout(location = 0) out vec4 ac_FragColor;\n\
         layout(set = 0, binding = 0) uniform ACUniforms {{\n{block}}};\n\
         {textures}{privates}vec2 acScreenNorm;\nvec2 acLayerNorm;\n\
         // GL samples with y up; wgpu textures start at the top row.\n\
         #define texture2D(t, s, p) textureLod(sampler2D(t, s), ac_flip(p), 0.0)\n\
         #define texture2DCv(t, s, p) texture2D(t, s, (vec4((p).xy, 0.0, 1.0) * acVtoRSpace).xy)\n\
         vec2 ac_flip(vec2 p) {{ return vec2(p.x, 1.0 - p.y); }}\n\
         // The s3d shapes take asin(length(w)) of two unit vectors' cross product, a hair over 1 on\n\
         // flat faces. Metal returns NaN there and speckles the faces; AM's frames show none.\n\
         float ac_asin(float x) {{ return asin(clamp(x, -1.0, 1.0)); }}\n\
         vec2 ac_asin(vec2 x) {{ return asin(clamp(x, -1.0, 1.0)); }}\n\
         vec3 ac_asin(vec3 x) {{ return asin(clamp(x, -1.0, 1.0)); }}\n\
         vec4 ac_asin(vec4 x) {{ return asin(clamp(x, -1.0, 1.0)); }}\n\
         vec2 getTexSize(vec2 size) {{ return (vec4(size.xy, 0.0, 1.0) * acVtoRSpace).xy; }}\n\
         {helpers}\n{body}\n\
         void main() {{\n\
         \x20   acScreenNorm = (vec4(ac_texcoord, 0.0, 1.0) * acTransform).xy;\n\
         \x20   acLayerNorm = (vec4(acScreenNorm, 0.0, 1.0) * acScreenToLayer).xy;\n{init}\
         \x20   ac_FragColor = vec4(0.0);\n{vmain}\
         \x20   ac_main();\n}}\n",
        vmain = if vertex.is_some() { "    ac_vmain();\n" } else { "" },
    )
}

/// Each top-level function definition in GLSL source: its name and byte range.
fn functions(src: &str) -> Vec<(String, std::ops::Range<usize>)> {
    let (mut out, mut depth, mut start, mut name) = (Vec::new(), 0, 0, String::new());
    for (i, c) in src.char_indices() {
        match c {
            '{' if depth == 0 => {
                let head = &src[start..i];
                let before = head.rfind('(').map_or("", |p| head[..p].trim_end());
                name = before.rsplit(|c: char| !(c.is_ascii_alphanumeric() || c == '_')).next().unwrap_or_default().to_owned();
                depth = 1;
            }
            '{' => depth += 1,
            '}' if depth > 0 => {
                depth -= 1;
                if depth == 0 {
                    out.push((std::mem::take(&mut name), start..i + 1));
                    start = i + 1;
                }
            }
            ';' if depth == 0 => start = i + 1,
            // A preprocessor line or comment before a function is not part of it.
            '\n' if depth == 0 => {
                let line = src[..i].rsplit('\n').next().unwrap_or_default().trim_start();
                if line.starts_with('#') || line.starts_with("//") {
                    start = i + 1;
                }
            }
            _ => {}
        }
    }
    out
}

/// A compiled fragment shader and where each uniform lives in its block.
pub struct Program {
    pub module: naga::Module,
    /// Name, byte offset, and column stride for matrices.
    pub uniforms: HashMap<String, (u32, u32)>,
    pub block_size: u32,
    /// Texture parameter ids in binding order.
    pub textures: Vec<String>,
}

/// Compiles group `group`'s fragment shader. Like AM, a failed compile is retried with the
/// `saturate` and int helpers added.
pub fn compile(def: &EffectDef, group: i32) -> Result<Program, String> {
    let src = def.groups.get(&group).and_then(|g| g.fragment.clone()).unwrap_or_else(|| {
        "void main() { gl_FragColor = vec4(0.5, 0.5, 0.5, 1.0); }".into()
    });
    let vertex = def.groups.get(&group).and_then(|g| g.vertex.as_deref());
    let first = parse_and_validate(&translate(def, &src, vertex, false));
    let module = match first {
        Ok(m) => m,
        Err(_) => parse_and_validate(&translate(def, &src, vertex, true))?,
    };
    let block = module
        .global_variables
        .iter()
        .find(|(_, g)| g.binding.as_ref().is_some_and(|b| b.group == 0 && b.binding == 0))
        .map(|(_, g)| g.ty)
        .ok_or("uniform block missing")?;
    let naga::TypeInner::Struct { members, span } = &module.types[block].inner else {
        return Err("uniform block is not a struct".into());
    };
    let mut uniforms = HashMap::new();
    for m in members {
        let stride = match module.types[m.ty].inner {
            naga::TypeInner::Matrix { rows, .. } => if rows == naga::VectorSize::Bi { 8 } else { 16 },
            _ => 0,
        };
        let name = m.name.as_deref().unwrap_or_default();
        uniforms.insert(name.trim_start_matches("ac_bool_").trim_start_matches("ac_kw_").to_owned(), (m.offset, stride));
    }
    let textures = def.params.iter().filter(|p| matches!(p.kind, ParamKind::Texture { .. })).map(|p| p.id.clone()).collect();
    Ok(Program { uniforms, block_size: *span, module, textures })
}

fn parse_and_validate(src: &str) -> Result<naga::Module, String> {
    let opts = naga::front::glsl::Options::from(naga::ShaderStage::Fragment);
    let module = naga::front::glsl::Frontend::default()
        .parse(&opts, src)
        .map_err(|e| e.emit_to_string(src).lines().next().unwrap_or("parse error").to_owned())?;
    naga::valid::Validator::new(naga::valid::ValidationFlags::all(), naga::valid::Capabilities::default())
        .validate(&module)
        .map_err(|e| {
            let mut msg = e.as_inner().to_string();
            let mut src: Option<&dyn std::error::Error> = std::error::Error::source(e.as_inner());
            while let Some(s) = src {
                msg += &format!(": {s}");
                src = s.source();
            }
            msg
        })?;
    Ok(module)
}

/// Writes `value` for uniform `name` into the block bytes; unknown names are ignored, as
/// `optionalUniform` does.
pub fn write_uniform(prog: &Program, buf: &mut [u8], name: &str, value: &UValue) {
    let Some(&(offset, stride)) = prog.uniforms.get(name) else {
        return;
    };
    let mut put = |at: u32, bytes: [u8; 4]| buf[at as usize..at as usize + 4].copy_from_slice(&bytes);
    match value {
        UValue::Int(i) => put(offset, i.to_le_bytes()),
        UValue::F(v) if stride == 0 => v.iter().enumerate().for_each(|(i, f)| put(offset + 4 * i as u32, f.to_le_bytes())),
        UValue::F(v) => {
            let rows = if v.len() == 9 { 3 } else { (v.len() as f32).sqrt() as usize };
            for (i, f) in v.iter().enumerate() {
                put(offset + (i / rows) as u32 * stride + 4 * (i % rows) as u32, f.to_le_bytes());
            }
        }
    }
}

/// The layer geometry an effect sees.
pub struct LayerSpace {
    pub scene: Vec2,
    /// Control-point bounds of the outline in layer coordinates: min x, min y, max x, max y.
    pub bounds: [f32; 4],
    pub location: Vec2,
    pub pivot: Vec2,
    pub scale: Vec2,
    pub skew: Vec2,
    pub rotation: f32,
    /// Overdraw on each side of the frame, in pixels.
    pub margin: Vec2,
}

/// `v * M` in GLSL applies `m` (AM uploads the transpose of a column-major matrix).
pub fn glsl_mat4(m: &Affine) -> Vec<f32> {
    vec![m.a, m.c, 0.0, m.tx, m.b, m.d, 0.0, m.ty, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
}

fn shear(x: f32, y: f32) -> Affine {
    Affine { a: 1.0, b: y.tan(), c: x.tan(), d: 1.0, tx: 0.0, ty: 0.0 }
}

impl LayerSpace {
    /// `gy.omz` with skew on: scene-normalized (y up) to layer-normalized coordinates.
    pub fn screen_to_layer(&self) -> Affine {
        let [w, h] = [self.bounds[2] - self.bounds[0], self.bounds[3] - self.bounds[1]];
        let center = [(self.bounds[0] + self.bounds[2]) / 2.0, (self.bounds[1] + self.bounds[3]) / 2.0];
        let [sw, sh] = self.scene;
        let c = [self.location[0] + center[0] * self.scale[0], self.location[1] + center[1] * self.scale[1]];
        let neg = [-(c[0] / sw), c[1] / sh];
        let pv = [self.pivot[0] / sw * (sw / w), -(self.pivot[1] / sh) * (sh / h)];
        [
            Affine::translate(0.5, 0.5),
            Affine::translate(pv[0], pv[1]),
            shear(self.skew[0], self.skew[1]),
            Affine::scale(1.0 / self.scale[0], 1.0 / self.scale[1]),
            Affine::scale(h / w, 1.0),
            Affine::rotate(self.rotation),
            Affine::scale(w / h, 1.0),
            Affine::translate(-pv[0], -pv[1]),
            Affine::scale(sw / w, sh / h),
            Affine::translate(-0.5, -0.5),
            Affine::translate(neg[0], neg[1]),
            Affine::translate(0.5, -0.5),
        ]
        .iter()
        .fold(Affine::IDENTITY, |m, o| m.then_inner(o))
    }

    /// `gy.F`: the inverse, followed by the opposite shear.
    pub fn layer_to_screen(&self) -> Affine {
        invert(&self.screen_to_layer()).then_inner(&shear(-self.skew[0], -self.skew[1]))
    }
}

pub(crate) fn invert(m: &Affine) -> Affine {
    let det = m.a * m.d - m.b * m.c;
    let (a, b, c, d) = (m.d / det, -m.b / det, -m.c / det, m.a / det);
    Affine { a, b, c, d, tx: -(a * m.tx + c * m.ty), ty: -(b * m.tx + d * m.ty) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalog_lists_browser_effects_with_their_params() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets/effects");
        if !dir.exists() {
            return; // AM's assets are git-ignored.
        }
        let all = catalog(&dir, &dir.join("strings.json")).unwrap();
        let shapes = catalog(&dir.join("../shapes"), &dir.join("strings.json")).unwrap();
        let rect = shapes.as_array().unwrap().iter().find(|e| e["id"] == "com.alightcreative.shapes.rect").unwrap();
        assert_eq!(rect["params"][0]["kind"], "vec2");
        let all = all.as_array().unwrap();
        let bend = all.iter().find(|e| e["id"] == "com.alightcreative.effects.bendwarp").unwrap();
        let amount = bend["params"].as_array().unwrap().iter().find(|p| p["id"] == "amount").unwrap();
        assert_eq!((amount["kind"].as_str(), amount["attrs"]["max"].as_str()), (Some("float"), Some("180")));
        let origin = bend["params"].as_array().unwrap().iter().find(|p| p["id"] == "originType").unwrap();
        assert_eq!(origin["choices"].as_array().unwrap().len(), 4);
        let burn = all.iter().find(|e| e["id"] == "com.alightcreative.blend.colorburn").unwrap();
        assert_eq!((bend["browse"].as_bool(), burn["browse"].as_bool()), (Some(true), Some(false)));
        assert!(all.len() > 100, "{}", all.len());
    }

    #[test]
    fn layer_space_maps_bounds_to_unit_square() {
        // A 200x100 layer at (300, 200) in a 1000x500 scene, rotated 90 degrees clockwise.
        let mut s = LayerSpace {
            scene: [1000.0, 500.0],
            bounds: [-100.0, -50.0, 100.0, 50.0],
            location: [300.0, 200.0],
            pivot: [0.0, 0.0],
            scale: [1.0, 1.0],
            skew: [0.0, 0.0],
            rotation: 0.0,
            margin: [0.0, 0.0],
        };
        let norm = |x: f32, y: f32| [x / 1000.0, (500.0 - y) / 500.0];
        let close = |a: Vec2, b: Vec2| (a[0] - b[0]).abs() < 1e-4 && (a[1] - b[1]).abs() < 1e-4;
        let m = s.screen_to_layer();
        assert!(close(m.apply(norm(300.0, 200.0)), [0.5, 0.5]));
        assert!(close(m.apply(norm(200.0, 250.0)), [0.0, 0.0]), "{:?}", m.apply(norm(200.0, 250.0)));
        assert!(close(m.apply(norm(400.0, 150.0)), [1.0, 1.0]));
        assert!(close(s.layer_to_screen().apply([1.0, 1.0]), norm(400.0, 150.0)));
        s.rotation = 90.0;
        // The layer's right edge now points down on screen.
        assert!(close(s.screen_to_layer().apply(norm(300.0, 300.0)), [1.0, 0.5]), "{:?}", s.screen_to_layer().apply(norm(300.0, 300.0)));
    }

    #[test]
    fn sampler_params_are_split() {
        let src = "vec4 blur(sampler2D texture, vec2 p) { return texture2D(texture, p); }\nvoid main() { gl_FragColor = blur(img.texture, acScreenNorm); }";
        let out = split_sampler_params(src);
        assert!(out.starts_with("vec4 blur(texture2D texture_t, sampler texture_s, vec2 p) { return texture2D(texture_t, texture_s, p); }"), "{out}");
    }
}
