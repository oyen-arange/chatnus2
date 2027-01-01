//! Read-only summary of a parsed project for the inspector.
//!
//! Only elements seen in our evidence are recognized; anything else is counted in
//! `Inspection::unknown_elements` and never guessed at. All meanings here are status
//! `observed` for Android 5.0.273.1028427 unless an experiment says otherwise.

use crate::{Document, Element};
use std::collections::BTreeMap;

/// Element names seen in exports, with the experiment that recorded them.
pub const RECOGNIZED_ELEMENTS: &[(&str, &str)] = &[
    ("scene", "exp-001 obs-003"),
    ("media", "exp-001 obs-005"),
    ("shape", "exp-001 obs-006"),
    ("fillColor", "exp-001 obs-006"),
    ("audio", "exp-001 obs-007"),
    ("transform", "exp-001 obs-008"),
    ("location", "exp-001 obs-008"),
    ("property", "exp-001 obs-009"),
    ("scale", "exp-006 obs-033"),
    ("rotation", "exp-006 obs-034"),
    ("opacity", "exp-006 obs-035"),
    ("skew", "exp-006 obs-036"),
    ("kf", "exp-006 obs-037"),
    ("text", "exp-005 obs-023"),
    ("path", "exp-005 obs-023"),
    ("embedScene", "exp-005 obs-024"),
    ("nullobj", "exp-005 obs-025"),
    ("effect", "exp-005 obs-026"),
    ("pivot", "exp-005 obs-027"),
    ("bookmark", "exp-005 obs-031"),
    ("gradient", "exp-005 obs-031"),
    ("content", "exp-005 obs-031"),
    ("shadow", "exp-005 obs-031"),
    ("path-stroke", "exp-005 obs-031"),
    ("gain", "exp-005 obs-031"),
    ("color", "exp-005 obs-031"),
    ("offset", "exp-005 obs-031"),
    ("size", "exp-005 obs-031"),
    ("border", "exp-012 obs-065"),
    ("contour", "exp-012 obs-065"),
    ("knot", "exp-012 obs-065"),
    ("p", "exp-012 obs-065"),
    ("in", "exp-012 obs-065"),
    ("out", "exp-012 obs-065"),
    ("drawing", "exp-012 obs-065"),
    ("stroke", "exp-012 obs-065"),
    ("animator", "exp-012 obs-065"),
    ("speedMap", "exp-012 obs-065"),
    ("camera", "exp-012 obs-065"),
    ("fov", "exp-012 obs-065"),
    ("fog", "exp-012 obs-065"),
    ("near-z", "exp-012 obs-065"),
    ("far-z", "exp-012 obs-065"),
];

/// Direct children of `<scene>` that are layers (exp-001 obs-006/007, exp-005 obs-023, exp-012 obs-065).
pub const LAYER_ELEMENTS: &[&str] = &["shape", "audio", "text", "nullobj", "embedScene", "drawing", "camera"];

#[derive(Debug, Default)]
pub struct Inspection {
    pub scene: SceneInfo,
    /// Layers in document order, including layers inside groups (`embedScene`).
    pub layers: Vec<Layer>,
    /// Count of elements whose names are not in `RECOGNIZED_ELEMENTS`.
    pub unknown_elements: BTreeMap<String, usize>,
}

/// Root `<scene>` attributes as written, not converted.
#[derive(Debug, Default)]
pub struct SceneInfo {
    pub title: Option<String>,
    pub width: Option<String>,
    pub height: Option<String>,
    pub fps: Option<String>,
    pub total_time: Option<String>,
    pub amver: Option<String>,
    pub amplatform: Option<String>,
    /// The root's `type`: `element` or `preset`; absent for a plain project.
    pub kind: Option<String>,
    /// Where an imported project came from; AM lists such projects under Your Templates.
    pub template_link: Option<String>,
}

#[derive(Debug)]
pub struct Layer {
    /// Element name: shape, audio, text, nullobj or embedScene.
    pub kind: String,
    pub id: Option<String>,
    pub label: Option<String>,
    pub start_time: Option<String>,
    pub end_time: Option<String>,
    pub parent: Option<String>,
    /// 0 for top-level layers, +1 for each enclosing group.
    pub group_depth: usize,
    /// Effect ids in document order.
    pub effects: Vec<String>,
    /// Animated values, e.g. `transform/location` or `effect:<id>/<property name>`.
    pub keyframed: Vec<String>,
}

pub fn inspect(doc: &Document) -> Inspection {
    let mut out = Inspection::default();
    let Some(root) = doc.root() else { return out };
    count_unknown(root, &mut out.unknown_elements);
    if root.name() != "scene" {
        return out;
    }
    out.scene = SceneInfo {
        title: root.attr("title"),
        width: root.attr("width"),
        height: root.attr("height"),
        fps: root.attr("fps"),
        total_time: root.attr("totalTime"),
        amver: root.attr("amver"),
        amplatform: root.attr("amplatform"),
        kind: root.attr("type"),
        template_link: root.attr("templateLink"),
    };
    collect_layers(root, 0, &mut out.layers);
    out
}

fn count_unknown(el: &Element, out: &mut BTreeMap<String, usize>) {
    let name = el.name();
    if !RECOGNIZED_ELEMENTS.iter().any(|(n, _)| *n == name) {
        *out.entry(name).or_default() += 1;
    }
    el.elements().for_each(|c| count_unknown(c, out));
}

fn has_kf(el: &Element) -> bool {
    el.elements().any(|c| c.name() == "kf")
}

fn collect_layers(scene: &Element, depth: usize, out: &mut Vec<Layer>) {
    for el in scene.elements() {
        let kind = el.name();
        if !LAYER_ELEMENTS.contains(&kind.as_str()) {
            continue;
        }
        let mut keyframed = Vec::new();
        if let Some(t) = el.child("transform") {
            keyframed.extend(
                t.elements()
                    .filter(|c| has_kf(c))
                    .map(|c| format!("transform/{}", c.name())),
            );
        }
        for c in el
            .elements()
            .filter(|c| c.name() != "transform" && c.name() != "effect" && has_kf(c))
        {
            keyframed.push(match c.attr("name") {
                Some(n) => format!("{}/{n}", c.name()),
                None => c.name(),
            });
        }
        let mut effects = Vec::new();
        for e in el.elements().filter(|c| c.name() == "effect") {
            let id = e.attr("id").unwrap_or_default();
            for p in e.elements().filter(|p| p.name() == "property" && has_kf(p)) {
                keyframed.push(format!(
                    "effect:{id}/{}",
                    p.attr("name").unwrap_or_default()
                ));
            }
            effects.push(id);
        }
        out.push(Layer {
            kind: kind.clone(),
            id: el.attr("id"),
            label: el.attr("label"),
            start_time: el.attr("startTime"),
            end_time: el.attr("endTime"),
            parent: el.attr("parent"),
            group_depth: depth,
            effects,
            keyframed,
        });
        if kind == "embedScene" {
            el.elements()
                .filter(|c| c.name() == "scene")
                .for_each(|s| collect_layers(s, depth + 1, out));
        }
    }
}
