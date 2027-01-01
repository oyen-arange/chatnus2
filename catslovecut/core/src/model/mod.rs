//! Typed view of an Alight Motion project, built from a parsed [`Document`](crate::Document).
//!
//! The rules follow `docs/am-format/` (AM Android 5.0.273). Where AM fails an import, the reader
//! returns an error; where AM falls back to a default, so does the reader. The DOM stays the
//! lossless copy: this model is for rendering and editing, not for byte-exact rewriting.
//!
//! Every attribute and element the reader looks at is recorded in [`Cx`], so
//! [`read_project`] can report what a file contains that the model does not understand.

pub mod eval;
pub mod keyable;
pub mod ops;
pub mod scene;
pub mod shape;
pub mod write;

pub use keyable::{Animator, Easing, Keyable, Keyframe};
pub use scene::*;
pub use shape::*;
pub use write::write_project;

use crate::{Document, Element};
use std::cell::RefCell;
use std::collections::HashSet;
use std::fmt;

pub type Vec2 = [f32; 2];
pub type Vec3 = [f32; 3];
pub type Vec4 = [f32; 4];

/// RGBA, each channel 0..1, not premultiplied. Interpolation does not clamp (spec 02 §1.3).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Color {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

impl Color {
    pub const BLACK: Color = Color { r: 0.0, g: 0.0, b: 0.0, a: 1.0 };
    pub const WHITE: Color = Color { r: 1.0, g: 1.0, b: 1.0, a: 1.0 };
    pub const BLUE: Color = Color { r: 0.0, g: 0.0, b: 1.0, a: 1.0 };
    pub const LIGHT_GRAY: Color = Color { r: 0.85, g: 0.85, b: 0.85, a: 1.0 };

    /// AM's color reader: optional `#`, hex parsed as a long, truncated to 32-bit ARGB.
    /// Six digits therefore give alpha 0 (spec 01 §2.1).
    pub fn parse(s: &str) -> Option<Color> {
        let hex = s.strip_prefix('#').unwrap_or(s);
        let argb = i64::from_str_radix(hex, 16).ok()? as u32;
        let ch = |shift: u32| ((argb >> shift) & 0xff) as f32 / 255.0;
        Some(Color { a: ch(24), r: ch(16), g: ch(8), b: ch(0) })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ModelError {
    /// Element path such as `scene/shape[3]/transform/location`.
    pub path: String,
    pub message: String,
}

impl fmt::Display for ModelError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.path, self.message)
    }
}

impl std::error::Error for ModelError {}

pub type Result<T> = std::result::Result<T, ModelError>;

/// Read context: records which elements and attributes the reader consumed.
#[derive(Default)]
pub struct Cx {
    seen: RefCell<HashSet<(usize, String)>>,
}

fn key(el: &Element) -> usize {
    el as *const Element as usize
}

impl Cx {
    pub(crate) fn attr(&self, el: &Element, name: &str) -> Option<String> {
        self.seen.borrow_mut().insert((key(el), name.to_owned()));
        el.attr(name)
    }

    /// Attributes AM writes but never reads back; marked so they do not show as unknown.
    pub(crate) fn ignore(&self, el: &Element, names: &[&str]) {
        for n in names {
            self.attr(el, n);
        }
    }

    pub(crate) fn visit(&self, el: &Element) {
        self.seen.borrow_mut().insert((key(el), String::new()));
    }

    /// Error raised while reading `el`'s own attributes. Each reader wraps its body in
    /// [`within`], which adds the element names to the path.
    pub(crate) fn err<T>(&self, message: impl Into<String>) -> Result<T> {
        Err(ModelError { path: String::new(), message: message.into() })
    }

    /// Typed attribute: missing or unparsable gives `None` (AM's `toXOrNull` pattern).
    pub(crate) fn parse<T: std::str::FromStr>(&self, el: &Element, name: &str) -> Option<T> {
        self.attr(el, name).and_then(|v| v.trim().parse().ok())
    }

    /// Java `Boolean.parseBoolean`: only `true`, any case, is true.
    pub(crate) fn flag(&self, el: &Element, name: &str) -> Option<bool> {
        self.attr(el, name).map(|v| v.eq_ignore_ascii_case("true"))
    }

    /// Lists `element@attribute` (or `element` alone) for everything under `root` the reader
    /// never looked at. Paths use element names joined by `/`.
    pub fn unread(&self, root: &Element) -> Vec<String> {
        let seen = self.seen.borrow();
        let mut out = Vec::new();
        fn walk(el: &Element, path: &str, seen: &HashSet<(usize, String)>, out: &mut Vec<String>) {
            let path = if path.is_empty() { el.name() } else { format!("{path}/{}", el.name()) };
            if !seen.contains(&(key(el), String::new())) {
                out.push(path);
                return;
            }
            for (a, _) in el.attrs() {
                if !seen.contains(&(key(el), a.clone())) {
                    out.push(format!("{path}@{a}"));
                }
            }
            for c in el.elements() {
                walk(c, &path, seen, out);
            }
        }
        walk(root, "", &seen, &mut out);
        out
    }
}

/// Builds the typed project. `unread` lists what the model skipped (see [`Cx::unread`]).
pub fn read_project(doc: &Document) -> Result<(Scene, Vec<String>)> {
    let Some(root) = doc.root() else {
        return Err(ModelError { path: String::new(), message: "no root element".into() });
    };
    let cx = Cx::default();
    let scene = scene::read_scene(&cx, root, true)?;
    let unread = cx.unread(root);
    Ok((scene, unread))
}

/// Adds the element name to an error path on the way out.
pub(crate) fn within<T>(el: &Element, r: Result<T>) -> Result<T> {
    r.map_err(|mut e| {
        e.path = if e.path.is_empty() { el.name() } else { format!("{}/{}", el.name(), e.path) };
        e
    })
}
