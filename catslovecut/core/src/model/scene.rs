//! Scene root, the common element layer and the per-type parts (spec 01, 04 §C.4-C.5, 05 §1).

use super::keyable::{self, Keyable};
use super::shape::{self, Contour, EdgeDecoration, EdgeKind, Gradient, Stroke, color_attr};
use super::{Color, Cx, Result, Vec2, Vec3, Vec4, within};
use crate::Element;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Precompose {
    Off,
    Dynamic,
    Fixed,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum SceneType {
    Scene,
    Element,
    Preset,
}

/// How a nested scene is fitted to its `embedScene` length (spec 01 §2.1).
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Retime {
    Stretch,
    Freeze,
    Loop,
    LoopStretch,
    Blank,
    Off,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Scene {
    pub title: String,
    pub width: i32,
    pub height: i32,
    pub export_width: i32,
    pub export_height: i32,
    pub precompose: Precompose,
    pub background: Color,
    /// Frames per hundred seconds: fps × 100, so 2997 is 29.97 fps.
    pub fphs: i32,
    /// Epoch milliseconds.
    pub modified_time: i64,
    pub template_link: Option<String>,
    pub kind: SceneType,
    pub retime: Retime,
    /// Milliseconds; -1 when unset.
    pub thumbnail_time: i32,
    pub retime_in: i32,
    /// 0 means the end of the scene.
    pub retime_out: i32,
    pub retime_adapt_fps: bool,
    pub media: Vec<Media>,
    /// (time in ms, appearance index), document order; a repeated time keeps the last entry.
    pub bookmarks: Vec<(i32, i32)>,
    /// Z order: first is the bottom layer.
    pub elements: Vec<SceneElement>,
}

impl Default for Scene {
    /// `EMPTY_SCENE`: what an `embedScene` without a `<scene>` child holds.
    fn default() -> Self {
        Scene {
            title: String::new(),
            width: 1280,
            height: 720,
            export_width: 1280,
            export_height: 720,
            precompose: Precompose::Dynamic,
            background: Color::LIGHT_GRAY,
            fphs: 3000,
            modified_time: 0,
            template_link: None,
            kind: SceneType::Scene,
            retime: Retime::Freeze,
            thumbnail_time: -1,
            retime_in: 0,
            retime_out: 0,
            retime_adapt_fps: false,
            media: Vec::new(),
            bookmarks: Vec::new(),
            elements: Vec::new(),
        }
    }
}

/// Cached facts about a media file. Elements hold their own URIs; this is optional.
#[derive(Debug, Clone, PartialEq)]
pub struct Media {
    pub uri: String,
    pub filename: Option<String>,
    pub title: Option<String>,
    pub mime: Option<String>,
    /// Microseconds, -1 if unknown.
    pub duration_us: i64,
    pub size: i64,
    /// fps × 100, -1 if unknown.
    pub fphs: i32,
    pub sig: Option<String>,
    pub orientation: i32,
    pub info_updated: i64,
    pub width: i32,
    pub height: i32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum FillType {
    None,
    Color,
    Media,
    Gradient,
    Intrinsic,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum MediaFillMode {
    Stretch,
    Fit,
    Fill,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Transform {
    /// Pixels in the parent's space; z is depth.
    pub location: Keyable<Vec3>,
    pub pivot: Keyable<Vec2>,
    pub scale: Keyable<Vec2>,
    /// Stored in radians; AM feeds the raw number to the matrix as a shear factor (spec 02 §4.3).
    pub skew: Keyable<Vec2>,
    /// Degrees, clockwise on screen.
    pub rotation: Keyable<f32>,
    pub opacity: Keyable<f32>,
    pub orientation: f32,
    pub size: f32,
    pub lock_aspect_ratio: bool,
}

impl Default for Transform {
    fn default() -> Self {
        Transform {
            location: Keyable::constant([0.0; 3]),
            pivot: Keyable::constant([0.0; 2]),
            scale: Keyable::constant([1.0; 2]),
            skew: Keyable::constant([0.0; 2]),
            rotation: Keyable::constant(0.0),
            opacity: Keyable::constant(1.0),
            orientation: 0.0,
            size: 1.0,
            lock_aspect_ratio: true,
        }
    }
}

/// `<property>`: a user parameter value on an effect, live shape or nested scene.
#[derive(Debug, Clone, PartialEq)]
pub enum PropValue {
    Float(Keyable<f32>),
    Color(Keyable<Color>),
    Vec2(Keyable<Vec2>),
    Vec3(Keyable<Vec3>),
    Vec4(Keyable<Vec4>),
    /// x, y, z, w.
    Quat(Keyable<Vec4>),
    Int(i32),
    Bool(bool),
    Uri(String),
    String(String),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Property {
    pub name: String,
    pub value: PropValue,
}

/// An effect instance. Parameters missing here take the definition's default.
#[derive(Debug, Clone, PartialEq)]
pub struct Effect {
    pub id: String,
    pub hidden: bool,
    pub locally_applied: bool,
    pub properties: Vec<Property>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Align {
    Left,
    Center,
    Right,
    /// Parses, but AM's text renderer throws on it.
    Justify,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Text {
    /// AM points; glyph em size in scene px is `size * 3`.
    pub size: f32,
    /// `googlefonts?name=..&weight=..`, `imported?name=..`, or `""` (spec 05 §2).
    pub font: String,
    pub wrap_width: i32,
    pub align: Align,
    pub content: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Camera {
    pub orthographic: bool,
    pub fov: Keyable<f32>,
    pub focus_blur: bool,
    pub blur_strength: Keyable<f32>,
    pub depth_of_field: Keyable<f32>,
    pub focus_distance: Keyable<f32>,
    pub fog: bool,
    pub fog_color: Keyable<Color>,
    pub fog_near: Keyable<f32>,
    pub fog_far: Keyable<f32>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ElementKind {
    /// `live`: full live shape id such as `com.alightcreative.shapes.rect`; its outline comes
    /// from the shape's script and `properties`, and `path` is ignored. Without it, `path` is
    /// the outline.
    Shape { live: Option<String>, properties: Vec<Property>, path: Vec<Contour> },
    Drawing(Vec<Stroke>),
    Text(Text),
    /// A group or precomposition.
    Nested { link: Option<String>, properties: Vec<Property>, scene: Box<Scene> },
    Audio,
    Camera(Box<Camera>),
    NullObject,
}

/// A layer (spec 01 §2.4).
#[derive(Debug, Clone, PartialEq)]
pub struct SceneElement {
    pub id: i64,
    /// Color label such as `+red`.
    pub tag: Option<String>,
    pub label: String,
    pub hidden: bool,
    /// Milliseconds on the parent timeline; `end_time` is exclusive.
    pub start_time: i32,
    pub end_time: i32,
    pub clipping_mask: bool,
    pub fill_type: FillType,
    /// Blend mode id such as `normal`, `multiply`, `soft-light`.
    pub blending: String,
    pub fill_image: Option<String>,
    pub fill_video: Option<String>,
    /// Audio source URI.
    pub src: Option<String>,
    /// Trim inside the source media, ms. `out_time` is `i32::MAX` for "to the end".
    pub in_time: i32,
    pub out_time: i32,
    pub looped: bool,
    pub media_fill_mode: MediaFillMode,
    pub parent: Option<i64>,
    pub template_pp_id: Option<String>,
    pub preset_id: Option<String>,
    pub transform: Transform,
    pub fill_color: Keyable<Color>,
    pub gradient: Gradient,
    /// Render order.
    pub effects: Vec<Effect>,
    pub gain: Keyable<f32>,
    /// From `speed` or `<speedMap>`. Keyframe times of a multi-keyframe map may be
    /// source-media nanoseconds (spec 02 §6, unconfirmed).
    pub speed_map: Keyable<f32>,
    pub borders: Vec<EdgeDecoration>,
    pub stroke: Option<EdgeDecoration>,
    pub shadow: Option<EdgeDecoration>,
    pub kind: ElementKind,
}

const ELEMENT_TAGS: &[&str] = &["shape", "drawing", "embedScene", "text", "audio", "camera", "nullobj"];
const COLOR_TAGS: &[&str] = &[
    "+ruby", "+red", "+orange", "+yellow", "+green", "+blue", "+darkblue", "+purple", "+magenta", "+gray",
    "+black",
];
pub(crate) const BLEND_MODES: &[&str] = &[
    "normal", "multiply", "screen", "mask", "clipping-mask", "exclude", "diff", "exclusion", "lighten",
    "darken", "lighter-color", "darker-color", "color-burn", "linear-burn", "color-dodge", "linear-dodge",
    "overlay", "soft-light", "hard-light", "soft-overlay", "vivid-light", "linear-light", "pin-light", "hue",
    "saturation", "color", "luminance", "subtract", "divide",
];

/// `readScene`. `root` enables the format version check, which AM runs on the root only.
pub fn read_scene(cx: &Cx, el: &Element, root: bool) -> Result<Scene> {
    within(el, (|| {
        cx.visit(el);
        if el.name() != "scene" {
            return cx.err("root element is not <scene>");
        }
        cx.ignore(el, &["totalTime", "amver", "am", "amplatform"]);
        let ffver = match cx.parse::<i32>(el, "ffver").unwrap_or(106) {
            107 | 108 => 106,
            v => v,
        };
        if root && ffver > 106 {
            return cx.err(format!("Project upgrade failed; expected 106 but got {ffver}"));
        }
        if root && ffver < 106 {
            // shortcut: AM's upgrade steps for ffver 101-105 (spec 01 §3) are not ported; port them if an old file turns up.
            return cx.err(format!("format version {ffver} needs AM's upgrader, which is not implemented"));
        }
        let d = Scene::default();
        let width = cx.parse(el, "width").unwrap_or(d.width);
        let height = cx.parse(el, "height").unwrap_or(d.height);
        let mut s = Scene {
            title: cx.attr(el, "title").unwrap_or_default(),
            width,
            height,
            export_width: cx.parse(el, "exportWidth").unwrap_or(width),
            export_height: cx.parse(el, "exportHeight").unwrap_or(height),
            precompose: match cx.attr(el, "precompose").as_deref() {
                Some("off") => Precompose::Off,
                Some("fixedResolution") => Precompose::Fixed,
                _ => Precompose::Dynamic,
            },
            background: color_attr(cx, el, "bgcolor", d.background)?,
            fphs: cx.parse::<f64>(el, "fps").map_or(3000, |f| (f * 100.0).round() as i32),
            modified_time: cx.parse(el, "modifiedTime").unwrap_or(0),
            template_link: cx.attr(el, "templateLink"),
            kind: match cx.attr(el, "type").map(|s| s.to_uppercase()).as_deref() {
                Some("ELEMENT") => SceneType::Element,
                Some("PRESET") => SceneType::Preset,
                _ => SceneType::Scene,
            },
            retime: match cx.attr(el, "retime").map(|s| s.to_uppercase().replace('-', "_")).as_deref() {
                Some("STRETCH") => Retime::Stretch,
                Some("LOOP") => Retime::Loop,
                Some("LOOP_STRETCH") => Retime::LoopStretch,
                Some("BLANK") => Retime::Blank,
                Some("OFF") => Retime::Off,
                _ => Retime::Freeze,
            },
            thumbnail_time: cx.parse(el, "thumbnailTime").unwrap_or(-1),
            retime_in: cx.parse(el, "retimeIn").unwrap_or(0),
            retime_out: cx.parse(el, "retimeOut").unwrap_or(0),
            retime_adapt_fps: cx.flag(el, "retimeAdaptFPS").unwrap_or(false),
            ..d
        };
        for c in el.elements() {
            let name = c.name();
            match name.as_str() {
                "bookmark" => {
                    cx.visit(c);
                    if let Some(t) = cx.parse::<i32>(c, "t") {
                        let a = cx.parse(c, "a").unwrap_or(0);
                        s.bookmarks.retain(|(bt, _)| *bt != t);
                        s.bookmarks.push((t, a));
                    }
                }
                "media" => {
                    if let Some(m) = read_media(cx, c) {
                        s.media.push(m);
                    }
                }
                n if ELEMENT_TAGS.contains(&n) => s.elements.push(read_element(cx, c)?),
                _ => {}
            }
        }
        uniquify_ids(&mut s.elements);
        Ok(s)
    })())
}

fn read_media(cx: &Cx, el: &Element) -> Option<Media> {
    cx.visit(el);
    let m = Media {
        uri: cx.attr(el, "uri").filter(|u| !u.trim().is_empty()).unwrap_or_default(),
        filename: cx.attr(el, "filename"),
        title: cx.attr(el, "title"),
        mime: cx.attr(el, "type"),
        duration_us: cx.parse(el, "duration").unwrap_or(-1),
        size: cx.parse(el, "size").unwrap_or(-1),
        fphs: cx.parse::<f64>(el, "fps").map_or(-1, |f| (f * 100.0).round() as i32),
        sig: cx.attr(el, "sig"),
        orientation: cx.parse(el, "orientation").unwrap_or(-1),
        info_updated: cx.parse(el, "infoUpdated").unwrap_or(-1),
        width: cx.parse(el, "width").unwrap_or(-1),
        height: cx.parse(el, "height").unwrap_or(-1),
    };
    (!m.uri.is_empty()).then_some(m)
}

/// `SceneKt.uniquifyIds`: a repeated id becomes (largest id so far + 1). `parent` is not remapped.
fn uniquify_ids(elements: &mut [SceneElement]) {
    let mut seen = std::collections::HashSet::new();
    let mut max = i64::MIN;
    for e in elements {
        if !seen.insert(e.id) {
            e.id = max + 1;
            seen.insert(e.id);
        }
        max = max.max(e.id);
    }
}

fn read_element(cx: &Cx, el: &Element) -> Result<SceneElement> {
    within(el, (|| {
        cx.visit(el);
        let name = el.name();
        let time = |attr: &str| match cx.parse::<i32>(el, attr) {
            Some(t) => Ok(t),
            None => cx.err(format!("{attr} missing")),
        };
        let fill_image = cx.attr(el, "fillImage");
        let fill_video = cx.attr(el, "fillVideo");
        let fill_type = match cx.attr(el, "fillType").map(|s| s.to_uppercase()).as_deref() {
            Some("NONE") => FillType::None,
            Some("COLOR") => FillType::Color,
            Some("MEDIA") => FillType::Media,
            Some("GRADIENT") => FillType::Gradient,
            Some("INTRINSIC") => FillType::Intrinsic,
            _ if fill_image.is_some() || fill_video.is_some() => FillType::Media,
            _ if matches!(name.as_str(), "drawing" | "embedScene") => FillType::Intrinsic,
            _ if matches!(name.as_str(), "shape" | "text") => FillType::Color,
            _ => FillType::None,
        };
        let speed = cx.parse::<f32>(el, "speed").unwrap_or(1.0);
        let mut e = SceneElement {
            id: cx.parse(el, "id").unwrap_or(0),
            tag: cx.attr(el, "tag").filter(|t| COLOR_TAGS.contains(&t.as_str())),
            label: cx.attr(el, "label").unwrap_or_default(),
            hidden: cx.flag(el, "hidden").unwrap_or(false),
            start_time: time("startTime")?,
            end_time: time("endTime")?,
            clipping_mask: cx.flag(el, "clippingMask").unwrap_or(false),
            fill_type,
            blending: cx
                .attr(el, "blending")
                .filter(|b| BLEND_MODES.contains(&b.as_str()))
                .unwrap_or_else(|| "normal".into()),
            fill_image,
            fill_video,
            src: cx.attr(el, "src"),
            in_time: cx.parse(el, "inTime").unwrap_or(0),
            out_time: cx.parse(el, "outTime").unwrap_or(i32::MAX),
            looped: cx.flag(el, "loop").unwrap_or(false),
            media_fill_mode: match cx.attr(el, "mediaFillMode").map(|s| s.to_uppercase()).as_deref() {
                Some("FIT") => MediaFillMode::Fit,
                Some("FILL") => MediaFillMode::Fill,
                _ => MediaFillMode::Stretch,
            },
            parent: cx.parse(el, "parent"),
            template_pp_id: cx.attr(el, "templatePPId"),
            preset_id: cx.attr(el, "presetId"),
            transform: Transform::default(),
            fill_color: Keyable::constant(Color::WHITE),
            gradient: Gradient::default(),
            effects: Vec::new(),
            gain: Keyable::constant(1.0),
            speed_map: Keyable::constant(speed),
            borders: Vec::new(),
            stroke: None,
            shadow: None,
            kind: ElementKind::NullObject,
        };
        let mut properties = Vec::new();
        let mut path = Vec::new();
        let mut strokes = Vec::new();
        let mut content = String::new();
        let mut nested: Option<Scene> = None;
        let mut camera = Camera {
            orthographic: false,
            fov: Keyable::constant(60.0),
            focus_blur: false,
            blur_strength: Keyable::constant(0.5),
            depth_of_field: Keyable::constant(100.0),
            focus_distance: Keyable::constant(500.0),
            fog: false,
            fog_color: Keyable::constant(Color::WHITE),
            fog_near: Keyable::constant(0.0),
            fog_far: Keyable::constant(500.0),
        };
        for c in el.elements() {
            match (name.as_str(), c.name().as_str()) {
                (_, "transform") => e.transform = read_transform(cx, c)?,
                (_, "fillColor") => e.fill_color = keyable::read(cx, c, Color::WHITE)?,
                (_, "gradient") => e.gradient = shape::read_gradient(cx, c)?,
                (_, "effect") => e.effects.push(read_effect(cx, c)?),
                (_, "gain") => e.gain = keyable::read(cx, c, 1.0)?,
                (_, "speedMap") => e.speed_map = keyable::read(cx, c, 1.0)?,
                (_, "border" | "path-stroke" | "shadow" | "glow") => {
                    let d = shape::read_edge(cx, c)?;
                    match d.kind {
                        EdgeKind::Border => add_border(&mut e.borders, d),
                        EdgeKind::PathStroke => e.stroke = Some(d),
                        EdgeKind::Shadow => e.shadow = Some(d),
                    }
                }
                ("shape" | "embedScene", "property") => properties.push(read_property(cx, c)?),
                ("shape", "path") => path = shape::read_path(cx, c)?,
                ("drawing", "stroke") => strokes.push(shape::read_stroke(cx, c)?),
                ("text", "content") => {
                    cx.visit(c);
                    content = c.text();
                }
                ("embedScene", "scene") if nested.is_some() => {
                    return cx.err("second <scene> in <embedScene> (Did not consume all tag contents)");
                }
                ("embedScene", "scene") => nested = Some(read_scene(cx, c, false)?),
                ("camera", "fov") => camera.fov = keyable::read(cx, c, 60.0)?,
                ("camera", "focus-blur") => {
                    cx.visit(c);
                    camera.focus_blur = cx.flag(c, "enabled").unwrap_or(true);
                    for k in c.elements() {
                        match k.name().as_str() {
                            "strength" => camera.blur_strength = keyable::read(cx, k, 0.5)?,
                            "depth-of-field" => camera.depth_of_field = keyable::read(cx, k, 100.0)?,
                            "distance" => camera.focus_distance = keyable::read(cx, k, 500.0)?,
                            _ => {}
                        }
                    }
                }
                ("camera", "fog") => {
                    cx.visit(c);
                    camera.fog = cx.flag(c, "enabled").unwrap_or(true);
                    for k in c.elements() {
                        match k.name().as_str() {
                            "color" => camera.fog_color = keyable::read(cx, k, Color::WHITE)?,
                            "near-z" => camera.fog_near = keyable::read(cx, k, 0.0)?,
                            "far-z" => camera.fog_far = keyable::read(cx, k, 500.0)?,
                            _ => {}
                        }
                    }
                }
                _ => {}
            }
        }
        e.kind = match name.as_str() {
            "shape" => {
                let live = cx.attr(el, "s").map(|s| match s.strip_prefix('.') {
                    Some(rest) => format!("com.alightcreative.shapes.{rest}"),
                    None => s,
                });
                ElementKind::Shape { live, properties, path }
            }
            "drawing" => ElementKind::Drawing(strokes),
            "text" => ElementKind::Text(Text {
                size: cx.parse(el, "size").unwrap_or(18.0),
                font: cx.attr(el, "font").unwrap_or_default(),
                wrap_width: cx.parse(el, "wrapWidth").unwrap_or(512),
                align: match cx.attr(el, "align").map(|s| s.to_uppercase()).as_deref() {
                    Some("CENTER") => Align::Center,
                    Some("RIGHT") => Align::Right,
                    Some("JUSTIFY") => Align::Justify,
                    _ => Align::Left,
                },
                content,
            }),
            "embedScene" => {
                let link = cx.attr(el, "link");
                if let Some(l) = link.as_ref().filter(|l| !is_uuid(l)) {
                    return cx.err(format!("bad link UUID `{l}`"));
                }
                ElementKind::Nested { link, properties, scene: Box::new(nested.unwrap_or_default()) }
            }
            "audio" => ElementKind::Audio,
            "camera" => {
                camera.orthographic = cx.attr(el, "type").as_deref() == Some("orthographic");
                ElementKind::Camera(Box::new(camera))
            }
            _ => {
                cx.ignore(el, &["type"]);
                ElementKind::NullObject
            }
        };
        Ok(e)
    })())
}

/// Keeps a free positive id, else takes (largest id + 1). Order stays as in the file.
fn add_border(borders: &mut Vec<EdgeDecoration>, mut b: EdgeDecoration) {
    if b.id <= 0 || borders.iter().any(|o| o.id == b.id) {
        b.id = borders.iter().map(|o| o.id).max().unwrap_or(0) + 1;
    }
    borders.push(b);
}

/// Java `UUID.fromString` accepts five `-`-separated hex groups.
fn is_uuid(s: &str) -> bool {
    let parts: Vec<&str> = s.split('-').collect();
    parts.len() == 5 && parts.iter().all(|p| !p.is_empty() && p.len() <= 16 && p.chars().all(|c| c.is_ascii_hexdigit()))
}

fn read_transform(cx: &Cx, el: &Element) -> Result<Transform> {
    within(el, (|| {
        cx.visit(el);
        let mut t = Transform {
            lock_aspect_ratio: cx.flag(el, "lockAspectRatio").unwrap_or(true),
            orientation: cx.parse(el, "orientation").unwrap_or(0.0),
            size: cx.parse(el, "size").unwrap_or(1.0),
            ..Transform::default()
        };
        for c in el.elements() {
            match c.name().as_str() {
                "location" => t.location = keyable::read(cx, c, [0.0; 3])?,
                "pivot" => t.pivot = keyable::read(cx, c, [0.0; 2])?,
                "scale" => t.scale = keyable::read(cx, c, [1.0; 2])?,
                "skew" => t.skew = keyable::read(cx, c, [0.0; 2])?,
                "rotation" => t.rotation = keyable::read(cx, c, 0.0)?,
                "opacity" => t.opacity = keyable::read(cx, c, 1.0)?,
                _ => {}
            }
        }
        Ok(t)
    })())
}

fn read_effect(cx: &Cx, el: &Element) -> Result<Effect> {
    within(el, (|| {
        cx.visit(el);
        let Some(id) = cx.attr(el, "id") else { return cx.err("effect without id") };
        let properties = el
            .elements()
            .filter(|c| c.name() == "property")
            .map(|c| read_property(cx, c))
            .collect::<Result<_>>()?;
        Ok(Effect {
            id,
            hidden: cx.flag(el, "hidden").unwrap_or(false),
            locally_applied: cx.flag(el, "locallyApplied").unwrap_or(false),
            properties,
        })
    })())
}

/// `UserParameterKt.unserializeUserParameterValue`.
fn read_property(cx: &Cx, el: &Element) -> Result<Property> {
    within(el, (|| {
        cx.visit(el);
        let (Some(name), Some(kind)) = (cx.attr(el, "name"), cx.attr(el, "type")) else {
            return cx.err("property needs `name` and `type`");
        };
        let value = match kind.as_str() {
            "float" => PropValue::Float(keyable::read_inner(cx, el, 0.0)?),
            "color" => PropValue::Color(keyable::read_inner(cx, el, Color::BLACK)?),
            "vec2" => PropValue::Vec2(keyable::read_inner(cx, el, [0.0; 2])?),
            "vec3" => PropValue::Vec3(keyable::read_inner(cx, el, [0.0; 3])?),
            "vec4" => PropValue::Vec4(keyable::read_inner(cx, el, [0.0; 4])?),
            "quat" => PropValue::Quat(keyable::read_inner(cx, el, [0.0, 0.0, 0.0, 1.0])?),
            "int" => match cx.parse(el, "value") {
                Some(v) => PropValue::Int(v),
                None => return cx.err("int property without a number `value`"),
            },
            "bool" => PropValue::Bool(cx.attr(el, "value").as_deref() == Some("true")),
            "uri" => match cx.attr(el, "value") {
                Some(v) => PropValue::Uri(v),
                None => return cx.err("uri property without `value`"),
            },
            "string" => PropValue::String(el.text()),
            other => return cx.err(format!("invalid type '{other}'")),
        };
        Ok(Property { name, value })
    })())
}
