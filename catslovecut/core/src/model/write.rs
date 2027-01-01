//! Writes a [`Scene`] back to AM's XML, mirroring AM 5.0.273's serializer: the same attribute
//! order, defaults that are left out, number and color formats, and the pretty-print layout of
//! Android's `KXmlSerializer` (two-space indent, CRLF, no trailing newline). Sources:
//! `SceneSerializerKt.writeScene`, `SceneElementKt.serializeCommon*`, `KeyableSerializerKt`,
//! `TransformKt`, `EdgeDecorationKt`, `GradientFillKt`, `UserParameterKt`, `CubicBSplineKt.toSVGPath`
//! and the per-type `serialize` methods.

use super::keyable::{Easing, Keyable};
use super::shape::{Contour, Direction, DrawingTool, EdgeDecoration, EdgeKind, Gradient, GradientType};
use super::*;

/// The project file AM would export for `scene`.
pub fn write_project(scene: &Scene) -> String {
    let mut w = Xml { out: String::from("<?xml version='1.0' encoding='UTF-8' ?><!--\nCreated by Motive\n-->"), ..Xml::default() };
    w.indent.push(true);
    write_scene(&mut w, scene, true);
    w.out
}

/// `KXmlSerializer` with `indent-output` on.
#[derive(Default)]
struct Xml {
    out: String,
    /// Per depth: whether tags at that depth start on a new line. Text turns it off.
    indent: Vec<bool>,
    pending: bool,
}

impl Xml {
    fn close_pending(&mut self) {
        if self.pending {
            self.out.push('>');
            self.pending = false;
        }
    }

    fn start(&mut self, name: &str) {
        self.close_pending();
        let depth = self.indent.len() - 1;
        if self.indent[depth] {
            self.out.push_str("\r\n");
            self.out.push_str(&"  ".repeat(depth));
        }
        self.out.push('<');
        self.out.push_str(name);
        self.indent.push(self.indent[depth]);
        self.pending = true;
    }

    fn attr(&mut self, name: &str, value: &str) {
        self.out.push(' ');
        self.out.push_str(name);
        self.out.push_str("=\"");
        escape(&mut self.out, value, true);
        self.out.push('"');
    }

    fn text(&mut self, s: &str) {
        self.close_pending();
        *self.indent.last_mut().unwrap() = false;
        escape(&mut self.out, s, false);
    }

    fn end(&mut self, name: &str) {
        let inner = self.indent.pop().unwrap();
        if self.pending {
            self.out.push_str(" />");
            self.pending = false;
            return;
        }
        if inner {
            self.out.push_str("\r\n");
            self.out.push_str(&"  ".repeat(self.indent.len() - 1));
        }
        self.out.push_str("</");
        self.out.push_str(name);
        self.out.push('>');
    }
}

/// libcore `KXmlSerializer.writeEscaped`.
fn escape(out: &mut String, s: &str, attr: bool) {
    for c in s.chars() {
        match c {
            '\n' | '\r' | '\t' if attr => out.push_str(&format!("&#{};", c as u32)),
            '&' => out.push_str("&amp;"),
            '>' => out.push_str("&gt;"),
            '<' => out.push_str("&lt;"),
            '"' if attr => out.push_str("&quot;"),
            '\n' | '\r' | '\t' | ' '..='\u{d7ff}' | '\u{e000}'..='\u{fffd}' => out.push(c),
            // A UTF-16 surrogate pair goes out as a character reference.
            c if c as u32 > 0xffff => out.push_str(&format!("&#{};", c as u32)),
            // shortcut: AM throws on characters XML cannot hold; we drop them, as no reader accepts them.
            _ => {}
        }
    }
}

/// Java `String.format("%.Nf")` of a float: the double's shortest decimal digits, rounded half up.
fn fixed(v: f32, places: usize) -> String {
    let s = format!("{}", v as f64);
    let (neg, s) = match s.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, s.as_str()),
    };
    if !v.is_finite() {
        return if v.is_nan() { "NaN".into() } else { format!("{}Infinity", if neg { "-" } else { "" }) };
    }
    let (int, frac) = s.split_once('.').unwrap_or((s, ""));
    let mut digits: Vec<u8> = int.bytes().chain(frac.bytes().chain(std::iter::repeat(b'0')).take(places)).collect();
    if frac.as_bytes().get(places).is_some_and(|d| *d >= b'5') {
        let mut i = digits.len();
        loop {
            if i == 0 {
                digits.insert(0, b'1');
                break;
            }
            i -= 1;
            if digits[i] == b'9' {
                digits[i] = b'0';
            } else {
                digits[i] += 1;
                break;
            }
        }
    }
    let n = digits.len() - places;
    let mut out = String::from(if neg { "-" } else { "" });
    out.push_str(std::str::from_utf8(&digits[..n]).unwrap());
    if places > 0 {
        out.push('.');
        out.push_str(std::str::from_utf8(&digits[n..]).unwrap());
    }
    out
}

/// `%f`.
fn f6(v: f32) -> String {
    fixed(v, 6)
}

/// Java `Float.toString`.
fn jfloat(v: f32) -> String {
    if v.is_nan() {
        return "NaN".into();
    }
    if v.is_infinite() {
        return if v > 0.0 { "Infinity".into() } else { "-Infinity".into() };
    }
    let a = v.abs();
    if a == 0.0 || (1e-3..1e7).contains(&a) {
        let s = format!("{v}");
        return if s.contains('.') { s } else { s + ".0" };
    }
    let s = format!("{v:e}");
    let (m, e) = s.split_once('e').unwrap();
    format!("{}E{e}", if m.contains('.') { m.to_string() } else { format!("{m}.0") })
}

/// `"#" + toHexString(Color.argb((int)(a*255), ...))` padded to 8 digits.
fn hex(c: &Color) -> String {
    let ch = |v: f32| (v * 255.0) as i32;
    let argb = (ch(c.a) << 24) | (ch(c.r) << 16) | (ch(c.g) << 8) | ch(c.b);
    format!("#{:08x}", argb as u32)
}

/// Kotlin data-class equality, which compares floats with `Float.compare`: -0.0 is not 0.0.
/// The Debug text keeps that sign, so it serves as the comparison.
fn same<T: std::fmt::Debug>(a: &T, b: &T) -> bool {
    format!("{a:?}") == format!("{b:?}")
}

trait Fmt {
    fn am(&self) -> String;
}

impl Fmt for f32 {
    fn am(&self) -> String {
        f6(*self)
    }
}

impl<const N: usize> Fmt for [f32; N] {
    fn am(&self) -> String {
        self.iter().map(|v| f6(*v)).collect::<Vec<_>>().join(",")
    }
}

impl Fmt for Color {
    fn am(&self) -> String {
        hex(self)
    }
}

pub(crate) fn easing(e: &Easing) -> String {
    let j = |vs: &[f32]| vs.iter().map(|v| jfloat(*v)).collect::<Vec<_>>().join(" ");
    match e {
        Easing::Linear => "linear".into(),
        Easing::CubicBezier { p1, p2 } => format!("cubicBezier {}", j(&[p1[0], p1[1], p2[0], p2[1]])),
        Easing::Step { length, smoothing } => format!("step {}", j(&[*length, *smoothing])),
        Easing::Bounce { first_step, bounciness } => format!("bounce {}", j(&[*first_step, *bounciness])),
        Easing::Elastic { step, attack, decay, magnitude } => {
            format!("elastic {}", j(&[*step, *attack, *decay, *magnitude]))
        }
        Easing::ElasticStep { step, magnitude } => format!("elasticStep {}", j(&[*step, *magnitude])),
        Easing::Cyclic { step, sharpness, skew, decay, reserved } => {
            format!("cyclic {}", j(&[*step, *sharpness, *skew, *decay, *reserved]))
        }
        Easing::Random { frequency, magnitude, seed, attenuation, warp, tilt } => {
            format!("random {}", j(&[*frequency, *magnitude, *seed, *attenuation, *warp, *tilt]))
        }
        Easing::Reverse(b) => format!("reverse {}", easing(b)),
    }
}

/// `KeyableSerializerKt.serialize`. `default` is `None` where AM passes null: the value is
/// then always written.
fn keyable<T: Fmt + std::fmt::Debug>(w: &mut Xml, k: &Keyable<T>, default: Option<&T>, tag: &str, extras: &[(&str, &str)]) {
    let Some(first) = k.keyframes.first() else { return };
    let is_default = default.is_some_and(|d| same(&first.value, d));
    if !k.keyed && is_default && k.animators.is_empty() {
        return;
    }
    w.start(tag);
    for (n, v) in extras {
        w.attr(n, v);
    }
    if !k.keyed && !is_default {
        w.attr("value", &first.value.am());
    }
    for a in &k.animators {
        // AM writes the animator's Kotlin properties via reflection, which lists them by name.
        // shortcut: the name order is inferred from kotlin-reflect, not seen in an AM file; AM's reader does not depend on it.
        let names = keyable::ANIMATORS.iter().find(|(n, _)| *n == a.kind).map_or(&[][..], |(_, p)| *p);
        let mut pairs: Vec<(&str, f32)> = names.iter().copied().zip(a.params.iter().copied()).collect();
        pairs.sort_by_key(|(n, _)| *n);
        w.start("animator");
        w.attr("type", &a.kind);
        for (n, v) in pairs {
            w.attr(n, &jfloat(v));
        }
        w.end("animator");
    }
    if k.keyed {
        for kf in &k.keyframes {
            w.start("kf");
            w.attr("t", &f6(kf.t));
            w.attr("v", &kf.value.am());
            if kf.easing != Easing::Linear {
                w.attr("e", &easing(&kf.easing));
            }
            if kf.smoothing_auto {
                w.attr("s", "auto");
            }
            w.end("kf");
        }
    }
    w.end(tag);
}

/// `fpsStringFromFPHS`.
fn fps(fphs: i32) -> String {
    let frac = fphs % 100;
    match frac {
        -9..=-1 => String::new(),
        0 => (fphs / 100).to_string(),
        1..=9 => format!("{}.0{frac}", fphs / 100),
        _ => format!("{}.{frac}", fphs / 100),
    }
}

/// `getSerializedFormatVersion`: 108 once any layer, nested ones included, has a speed curve.
fn ffver(s: &Scene) -> i32 {
    fn speed_curve(s: &Scene) -> bool {
        s.elements.iter().any(|e| {
            e.speed_map.keyframes.len() > 1 || matches!(&e.kind, ElementKind::Nested { scene, .. } if speed_curve(scene))
        })
    }
    if speed_curve(s) {
        108
    } else if s.kind == SceneType::Preset {
        107
    } else {
        106
    }
}

fn write_scene(w: &mut Xml, s: &Scene, root: bool) {
    w.start("scene");
    w.attr("title", &s.title);
    w.attr("width", &s.width.to_string());
    w.attr("height", &s.height.to_string());
    w.attr("exportWidth", &s.export_width.to_string());
    w.attr("exportHeight", &s.export_height.to_string());
    w.attr(
        "precompose",
        match s.precompose {
            Precompose::Off => "off",
            Precompose::Dynamic => "dynamicResolution",
            Precompose::Fixed => "fixedResolution",
        },
    );
    w.attr("bgcolor", &hex(&s.background));
    w.attr("totalTime", &s.elements.iter().map(|e| e.end_time).max().unwrap_or(0).to_string());
    w.attr("fps", &fps(s.fphs));
    w.attr("modifiedTime", &s.modified_time.to_string());
    w.attr("amver", "1028427");
    w.attr("ffver", &ffver(s).to_string());
    w.attr("am", "com.alightcreative.motion/5.0.273.1028427");
    w.attr("amplatform", "android");
    if let Some(l) = s.template_link.as_ref().filter(|_| root) {
        w.attr("templateLink", l);
    }
    match s.kind {
        SceneType::Scene => {}
        SceneType::Element => w.attr("type", "element"),
        SceneType::Preset => w.attr("type", "preset"),
    }
    w.attr(
        "retime",
        match s.retime {
            Retime::Stretch => "stretch",
            Retime::Freeze => "freeze",
            Retime::Loop => "loop",
            Retime::LoopStretch => "loop-stretch",
            Retime::Blank => "blank",
            Retime::Off => "off",
        },
    );
    if s.thumbnail_time >= 0 {
        w.attr("thumbnailTime", &s.thumbnail_time.to_string());
    }
    if s.retime_in != 0 {
        w.attr("retimeIn", &s.retime_in.to_string());
    }
    if s.retime_out != 0 {
        w.attr("retimeOut", &s.retime_out.to_string());
    }
    w.attr("retimeAdaptFPS", &s.retime_adapt_fps.to_string());
    if root {
        for m in &s.media {
            w.start("media");
            w.attr("uri", &m.uri);
            for (n, v) in [("filename", &m.filename), ("title", &m.title), ("type", &m.mime)] {
                if let Some(v) = v {
                    w.attr(n, v);
                }
            }
            if m.duration_us >= 0 {
                w.attr("duration", &m.duration_us.to_string());
            }
            if m.size >= 0 {
                w.attr("size", &m.size.to_string());
            }
            if m.fphs >= 0 {
                w.attr("fps", &fps(m.fphs));
            }
            if let Some(sig) = &m.sig {
                w.attr("sig", sig);
            }
            if m.orientation >= 0 {
                w.attr("orientation", &m.orientation.to_string());
            }
            if m.info_updated > 0 {
                w.attr("infoUpdated", &m.info_updated.to_string());
            }
            if m.width >= 0 && m.height >= 0 {
                w.attr("width", &m.width.to_string());
                w.attr("height", &m.height.to_string());
            }
            w.end("media");
        }
    }
    for (t, a) in &s.bookmarks {
        w.start("bookmark");
        w.attr("t", &t.to_string());
        if *a != 0 {
            w.attr("a", &a.to_string());
        }
        w.end("bookmark");
    }
    for e in &s.elements {
        write_element(w, e);
    }
    w.end("scene");
}

fn write_element(w: &mut Xml, e: &SceneElement) {
    let (tag, visual, audio) = match &e.kind {
        ElementKind::Shape { .. } => ("shape", true, false),
        ElementKind::Drawing(_) => ("drawing", true, false),
        ElementKind::Text(_) => ("text", true, false),
        ElementKind::Nested { .. } => ("embedScene", true, false),
        ElementKind::Audio => ("audio", false, true),
        ElementKind::Camera(_) => ("camera", false, false),
        ElementKind::NullObject => ("nullobj", false, false),
    };
    w.start(tag);

    // serializeCommonAttributes
    w.attr("id", &e.id.to_string());
    if let Some(t) = e.tag.as_ref().filter(|t| !t.trim().is_empty()) {
        w.attr("tag", t);
    }
    if !e.label.trim().is_empty() {
        w.attr("label", &e.label);
    }
    if e.hidden {
        w.attr("hidden", "true");
    }
    w.attr("startTime", &e.start_time.to_string());
    w.attr("endTime", &e.end_time.to_string());
    if e.clipping_mask {
        w.attr("clippingMask", "true");
    }
    if visual {
        w.attr(
            "fillType",
            match e.fill_type {
                FillType::None => "none",
                FillType::Color => "color",
                FillType::Media => "media",
                FillType::Gradient => "gradient",
                FillType::Intrinsic => "intrinsic",
            },
        );
        if e.blending != "normal" {
            w.attr("blending", &e.blending);
        }
        if let Some(i) = &e.fill_image {
            w.attr("fillImage", i);
        }
    }
    let trim = |w: &mut Xml, looped: bool| {
        if e.in_time != 0 {
            w.attr("inTime", &e.in_time.to_string());
        }
        if e.out_time != i32::MAX {
            w.attr("outTime", &e.out_time.to_string());
        }
        if looped && e.looped {
            w.attr("loop", "true");
        }
    };
    match &e.kind {
        ElementKind::Nested { scene, .. } if scene.retime == Retime::Off => trim(w, false),
        _ if audio => {
            w.attr("src", e.src.as_deref().unwrap_or(""));
            trim(w, true);
        }
        _ if visual && e.fill_video.is_some() => {
            w.attr("fillVideo", e.fill_video.as_deref().unwrap());
            trim(w, true);
        }
        _ => {}
    }
    if let [kf] = e.speed_map.keyframes.as_slice()
        && kf.value != 1.0
    {
        w.attr("speed", &f6(kf.value));
    }
    w.attr(
        "mediaFillMode",
        match e.media_fill_mode {
            MediaFillMode::Stretch => "stretch",
            MediaFillMode::Fit => "fit",
            MediaFillMode::Fill => "fill",
        },
    );
    if let Some(p) = e.parent {
        w.attr("parent", &p.to_string());
    }
    if let Some(v) = &e.template_pp_id {
        w.attr("templatePPId", v);
    }
    if let Some(v) = &e.preset_id {
        w.attr("presetId", v);
    }

    // Type attributes.
    match &e.kind {
        ElementKind::Shape { live: Some(id), .. } => {
            let short = id.strip_prefix("com.alightcreative.shapes.").map_or(id.clone(), |r| format!(".{r}"));
            w.attr("s", &short);
        }
        ElementKind::Text(t) => {
            w.attr("size", &f6(t.size));
            w.attr("font", &t.font);
            w.attr("wrapWidth", &t.wrap_width.to_string());
            w.attr(
                "align",
                match t.align {
                    Align::Left => "left",
                    Align::Center => "center",
                    Align::Right => "right",
                    Align::Justify => "justify",
                },
            );
        }
        ElementKind::Nested { link: Some(l), .. } => w.attr("link", l),
        ElementKind::Camera(c) => w.attr("type", if c.orthographic { "orthographic" } else { "perspective" }),
        // The model keeps no camera settings for a null object; AM writes its default type.
        ElementKind::NullObject => w.attr("type", "perspective"),
        _ => {}
    }

    // serializeCommonChildTags
    if !audio {
        write_transform(w, &e.transform);
    }
    if visual {
        keyable(w, &e.fill_color, Some(&Color::WHITE), "fillColor", &[]);
        write_gradient(w, &e.gradient);
    }
    if !audio {
        for fx in &e.effects {
            w.start("effect");
            w.attr("id", &fx.id);
            if fx.hidden {
                w.attr("hidden", "true");
            }
            w.attr("locallyApplied", &fx.locally_applied.to_string());
            write_properties(w, &fx.properties);
            w.end("effect");
        }
    }
    if visual || audio {
        keyable(w, &e.gain, Some(&1.0), "gain", &[]);
    }
    if e.speed_map.keyframes.len() > 1 {
        keyable(w, &e.speed_map, Some(&1.0), "speedMap", &[]);
    }
    if visual {
        for b in &e.borders {
            write_edge(w, b);
        }
        for d in [&e.stroke, &e.shadow].into_iter().flatten() {
            write_edge(w, d);
        }
    }

    // Type children.
    match &e.kind {
        ElementKind::Shape { live: Some(_), properties, .. } => write_properties(w, properties),
        ElementKind::Shape { live: None, path, .. } => write_path(w, path),
        ElementKind::Drawing(strokes) => {
            for s in strokes {
                w.start("stroke");
                w.attr("color", &hex(&s.color));
                w.attr("width", &f6(s.width));
                w.attr(
                    "type",
                    match s.tool {
                        DrawingTool::Pen => "pen",
                        DrawingTool::Brush => "brush",
                        DrawingTool::Fill => "fill",
                        DrawingTool::Eraser => "eraser",
                    },
                );
                let points: Vec<String> =
                    s.points.iter().map(|p| format!("{},{},{}", fixed(p[0], 2), fixed(p[1], 2), fixed(p[2], 2))).collect();
                w.attr("points", &points.join(";"));
                w.end("stroke");
            }
        }
        ElementKind::Text(t) if !t.content.is_empty() => {
            w.start("content");
            w.text(&t.content);
            w.end("content");
        }
        ElementKind::Nested { properties, scene, .. } => {
            write_properties(w, properties);
            write_scene(w, scene, false);
        }
        ElementKind::Camera(c) => write_camera(w, c),
        _ => {}
    }
    w.end(tag);
}

fn write_transform(w: &mut Xml, t: &Transform) {
    w.start("transform");
    if !t.lock_aspect_ratio {
        w.attr("lockAspectRatio", "false");
    }
    if t.orientation != 0.0 {
        w.attr("orientation", &f6(t.orientation));
    }
    if t.size != 1.0 {
        w.attr("size", &f6(t.size));
    }
    keyable(w, &t.location, Some(&[0.0; 3]), "location", &[]);
    keyable(w, &t.pivot, Some(&[0.0; 2]), "pivot", &[]);
    keyable(w, &t.scale, Some(&[1.0; 2]), "scale", &[]);
    keyable(w, &t.skew, Some(&[0.0; 2]), "skew", &[]);
    keyable(w, &t.rotation, Some(&0.0), "rotation", &[]);
    keyable(w, &t.opacity, Some(&1.0), "opacity", &[]);
    w.end("transform");
}

fn write_gradient(w: &mut Xml, g: &Gradient) {
    if same(g, &Gradient::default()) {
        return;
    }
    w.start("gradient");
    w.attr(
        "type",
        match g.kind {
            GradientType::Linear => "linear",
            GradientType::Radial => "radial",
            GradientType::Sweep => "sweep",
        },
    );
    w.attr("startColor", &hex(&g.start_color));
    w.attr("endColor", &hex(&g.end_color));
    w.attr("start", &g.start.am());
    w.attr("end", &g.end.am());
    w.end("gradient");
}

/// `EdgeDecorationKt.serialize`; a decoration equal to AM's "not set" one is left out.
fn write_edge(w: &mut Xml, d: &EdgeDecoration) {
    let def = EdgeDecoration::default_for(d.kind, d.direction);
    if same(d, &def) {
        return;
    }
    let tag = match d.kind {
        EdgeKind::Border => "border",
        EdgeKind::Shadow => "shadow",
        EdgeKind::PathStroke => "path-stroke",
    };
    w.start(tag);
    w.attr(
        "direction",
        match d.direction {
            Direction::Inside => "inside",
            Direction::Outside => "outside",
            Direction::Centered => "centered",
        },
    );
    if !d.enabled {
        w.attr("enabled", "false");
    }
    if d.kind == EdgeKind::Border && d.id > 0 {
        w.attr("id", &d.id.to_string());
    }
    if d.kind == EdgeKind::PathStroke {
        for (n, v, dv) in [("cap", &d.cap, &def.cap), ("join", &d.join, &def.join), ("end", &d.end, &def.end), ("start", &d.start, &def.start)] {
            if v != dv {
                w.attr(n, v);
            }
        }
        w.attr("end-size", &f6(d.end_size));
    }
    let first = |k: &Keyable<f32>| k.keyframes[0].value;
    keyable(w, &d.color, Some(&def.color.keyframes[0].value), "color", &[]);
    let shadow = d.kind == EdgeKind::Shadow;
    if shadow {
        keyable(w, &d.opacity, Some(&first(&def.opacity)), "opacity", &[]);
    }
    keyable(w, &d.size, Some(&first(&def.size)), "size", &[]);
    if shadow {
        keyable(w, &d.hardness, Some(&first(&def.hardness)), "hardness", &[]);
        keyable(w, &d.offset, Some(&def.offset.keyframes[0].value), "offset", &[]);
    }
    w.end(tag);
}

/// `UserParameterKt.serialize`. A vector or quaternion equal to zero (identity) is left out,
/// as in AM; reading it back gives the effect's own default.
fn write_properties(w: &mut Xml, props: &[Property]) {
    for p in props {
        let name = p.name.as_str();
        match &p.value {
            PropValue::Float(k) => keyable(w, k, None, "property", &[("name", name), ("type", "float")]),
            PropValue::Color(k) => keyable(w, k, None, "property", &[("name", name), ("type", "color")]),
            PropValue::Vec2(k) => keyable(w, k, Some(&[0.0; 2]), "property", &[("name", name), ("type", "vec2")]),
            PropValue::Vec3(k) => keyable(w, k, Some(&[0.0; 3]), "property", &[("name", name), ("type", "vec3")]),
            PropValue::Vec4(k) => keyable(w, k, Some(&[0.0; 4]), "property", &[("name", name), ("type", "vec4")]),
            PropValue::Quat(k) => {
                keyable(w, k, Some(&[0.0, 0.0, 0.0, 1.0]), "property", &[("name", name), ("type", "quat")])
            }
            PropValue::Int(v) => simple(w, name, "int", &v.to_string()),
            PropValue::Bool(v) => simple(w, name, "bool", &v.to_string()),
            PropValue::Uri(v) => simple(w, name, "uri", v),
            PropValue::String(v) => {
                w.start("property");
                w.attr("name", name);
                w.attr("type", "string");
                w.text(v);
                w.end("property");
            }
        }
    }
}

fn simple(w: &mut Xml, name: &str, kind: &str, value: &str) {
    w.start("property");
    w.attr("name", name);
    w.attr("type", kind);
    w.attr("value", value);
    w.end("property");
}

fn contour_keyed(c: &Contour) -> bool {
    c.knots.iter().any(|k| k.p.keyed || [&k.handle_in, &k.handle_out].into_iter().flatten().any(|h| h.keyed))
}

/// `CubicBSplineKt.toSVGPath` at t=0. Every knot gets a segment to the next one, the last
/// wrapping to the first even on an open contour; AM's reader drops the duplicate end knot.
fn svg(c: &Contour) -> String {
    let Some(first) = c.knots.first() else { return String::new() };
    let p = |k: &shape::Knot| k.p.keyframes[0].value;
    let abs = |k: &shape::Knot, h: &Option<Keyable<Vec2>>| {
        h.as_ref().map(|h| [p(k)[0] + h.keyframes[0].value[0], p(k)[1] + h.keyframes[0].value[1]])
    };
    let pt = |v: Vec2| format!("{} {}", jfloat(v[0]), jfloat(v[1]));
    let mut s = format!("M {}", pt(p(first)));
    for (i, k) in c.knots.iter().enumerate() {
        let next = &c.knots[(i + 1) % c.knots.len()];
        let (out, inn) = (abs(k, &k.handle_out), abs(next, &next.handle_in));
        s += &match (out, inn) {
            (None, None) => format!("L {}", pt(p(next))),
            (o, i) => format!("C {}, {}, {}", pt(o.unwrap_or(p(k))), pt(i.unwrap_or(p(next))), pt(p(next))),
        };
    }
    if c.closed {
        s.push('Z');
    }
    s
}

fn write_knots(w: &mut Xml, c: &Contour) {
    w.attr("closed", &c.closed.to_string());
    for k in &c.knots {
        w.start("knot");
        if let Some(h) = &k.handle_in {
            keyable(w, h, None, "in", &[]);
        }
        keyable(w, &k.p, None, "p", &[]);
        if let Some(h) = &k.handle_out {
            keyable(w, h, None, "out", &[]);
        }
        w.end("knot");
    }
}

fn write_path(w: &mut Xml, contours: &[Contour]) {
    w.start("path");
    let keyed = contours.iter().any(contour_keyed);
    if !keyed && !contours.iter().skip(1).any(|c| c.exclude) {
        w.attr("d", &contours.iter().map(svg).collect::<String>());
    } else if keyed && contours.len() == 1 {
        write_knots(w, &contours[0]);
    } else {
        for c in contours {
            w.start("contour");
            if c.exclude {
                w.attr("exclude", "true");
            }
            if contour_keyed(c) {
                write_knots(w, c);
            } else {
                w.attr("d", &svg(c));
            }
            w.end("contour");
        }
    }
    w.end("path");
}

fn write_camera(w: &mut Xml, c: &Camera) {
    keyable(w, &c.fov, None, "fov", &[]);
    let k = Keyable::constant;
    if c.focus_blur || !same(&c.blur_strength, &k(0.5)) || !same(&c.depth_of_field, &k(100.0)) || !same(&c.focus_distance, &k(500.0)) {
        w.start("focus-blur");
        if !c.focus_blur {
            w.attr("enabled", "false");
        }
        keyable(w, &c.blur_strength, None, "strength", &[]);
        keyable(w, &c.depth_of_field, None, "depth-of-field", &[]);
        keyable(w, &c.focus_distance, None, "distance", &[]);
        w.end("focus-blur");
    }
    if c.fog || !same(&c.fog_color, &Keyable::constant(Color::WHITE)) || !same(&c.fog_near, &k(0.0)) || !same(&c.fog_far, &k(500.0)) {
        w.start("fog");
        if !c.fog {
            w.attr("enabled", "false");
        }
        keyable(w, &c.fog_color, Some(&Color::WHITE), "color", &[]);
        keyable(w, &c.fog_near, None, "near-z", &[]);
        keyable(w, &c.fog_far, None, "far-z", &[]);
        w.end("fog");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn number_formats_match_java() {
        assert_eq!(f6(540.0), "540.000000");
        assert_eq!(f6(0.0078125), "0.007813");
        assert_eq!(f6(-0.0000001), "-0.000000");
        assert_eq!(f6(0.9999996), "1.000000");
        assert_eq!(fixed(0.125, 2), "0.13");
        assert_eq!(jfloat(1.0), "1.0");
        assert_eq!(jfloat(0.42), "0.42");
        assert_eq!(jfloat(-100.0), "-100.0");
        assert_eq!(jfloat(0.0001), "1.0E-4");
        assert_eq!(jfloat(12345678.0), "1.2345678E7");
        assert_eq!(fps(2997), "29.97");
        assert_eq!(fps(2405), "24.05");
        assert_eq!(fps(6000), "60");
        assert_eq!(hex(&Color::parse("#80ff0000").unwrap()), "#80ff0000");
    }

    #[test]
    fn escapes_like_kxml() {
        let mut s = String::new();
        escape(&mut s, "a\"<&>\n😀\u{1}", true);
        assert_eq!(s, "a&quot;&lt;&amp;&gt;&#10;&#128512;");
    }
}
