//! Generator: applies only edits that passed an import test, to a copy of the project.
//!
//! Edits change existing static values, or add a missing rotation, opacity, scale or skew to a
//! shape's `<transform>` in the order and layout the app writes (exp-011). Nothing is removed.
//! `apply` is all-or-nothing: it edits a
//! clone, re-parses the result, and diffs it against the source to prove that only the targeted
//! attributes changed. Writing the bytes to a new file is the caller's job.

use crate::diff::{ChangeKind, diff};
use crate::{Document, Element, Error, Node};
use quick_xml::events::{BytesStart, Event};
use std::collections::HashSet;
use std::fmt;

#[derive(Debug, Clone, PartialEq)]
pub enum Edit {
    /// Root scene title. exp-009 (L5).
    SetSceneTitle(String),
    /// Static rotation in XML degrees; the UI shows the opposite sign (hyp-015). exp-009 (L5).
    SetShapeRotation { layer_id: String, xml_degrees: f64 },
    /// Static canvas position in XML coordinates; z is kept as written. exp-010 (L5).
    SetShapeLocation { layer_id: String, x: f64, y: f64 },
    /// Static opacity from 0 to 1. exp-010 (L5).
    SetShapeOpacity { layer_id: String, opacity: f64 },
    /// Opaque fill color 0xRRGGBB of a color-filled shape, written as `#ffrrggbb`. exp-010 (L5).
    SetShapeFillColor { layer_id: String, rgb: u32 },
    /// Static scale multipliers, both above 0. exp-010 (L5).
    SetShapeScale { layer_id: String, x: f64, y: f64 },
    /// Static skew in radians. exp-010 (L5).
    SetShapeSkew { layer_id: String, x: f64, y: f64 },
}

/// Every edit targets a top-level `<shape>` (or the root scene). Rotation, opacity, scale and skew
/// are added to the shape's `<transform>` when missing (exp-011); every other target must already
/// hold a static `value`. Keyframed values and layers inside groups are refused.
#[derive(Debug, PartialEq)]
pub enum EditError {
    Parse(Error),
    NoEdits,
    /// The root is not a `<scene>` with a `title` attribute.
    NoSceneTitle,
    /// No top-level `<shape>` has this id. Layers inside groups are not supported yet.
    ShapeNotFound(String),
    /// The element or its `value` is missing; adding one has not been import-tested.
    NoStaticValue {
        layer_id: String,
        element: &'static str,
    },
    /// The value is animated with keyframes; editing keyframes has not been import-tested.
    Keyframed {
        layer_id: String,
        element: &'static str,
    },
    /// Fill color edits are only tested on shapes with `fillType="color"`.
    NotColorFill(String),
    /// The existing value does not have the format seen in exports.
    UnexpectedFormat {
        layer_id: String,
        element: &'static str,
    },
    /// A number outside the tested range (or not finite).
    OutOfRange {
        what: &'static str,
        value: String,
    },
    /// The output differs from the source in a way the edits do not explain. Internal bug guard.
    UnexpectedChange(String),
}

impl fmt::Display for EditError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            EditError::Parse(e) => write!(f, "cannot read source: {e}"),
            EditError::NoEdits => write!(f, "no edits given"),
            EditError::NoSceneTitle => write!(f, "root element is not a scene with a title"),
            EditError::ShapeNotFound(id) => write!(f, "no top-level shape layer with id {id}"),
            EditError::NoStaticValue { layer_id, element } => write!(
                f,
                "shape {layer_id} has no {element} value to change; adding one is not import-tested yet"
            ),
            EditError::Keyframed { layer_id, element } => write!(
                f,
                "shape {layer_id} has keyframed {element}; editing keyframes is not import-tested yet"
            ),
            EditError::NotColorFill(id) => write!(
                f,
                "shape {id} is not color-filled; fill color edits are only tested on color fills"
            ),
            EditError::UnexpectedFormat { layer_id, element } => {
                write!(
                    f,
                    "shape {layer_id} has a {element} value in an unknown format"
                )
            }
            EditError::OutOfRange { what, value } => {
                write!(f, "{what} {value} is outside the import-tested range")
            }
            EditError::UnexpectedChange(c) => {
                write!(f, "refused: output has an unplanned change: {c}")
            }
        }
    }
}

impl std::error::Error for EditError {}

/// Exports write numbers with six decimals (exp-001 to exp-010).
fn num(what: &'static str, v: f64, ok: impl Fn(f64) -> bool) -> Result<String, EditError> {
    if v.is_finite() && ok(v) {
        Ok(format!("{v:.6}"))
    } else {
        Err(EditError::OutOfRange {
            what,
            value: v.to_string(),
        })
    }
}

/// The root and the top-level `<shape>` with this id.
fn shape<'a>(doc: &'a Document, layer_id: &str) -> Result<(&'a Element, &'a Element), EditError> {
    let not_found = || EditError::ShapeNotFound(layer_id.to_owned());
    let root = doc.root().ok_or_else(not_found)?;
    let shape = root
        .elements()
        .find(|e| e.name() == "shape" && e.attr("id").as_deref() == Some(layer_id))
        .ok_or_else(not_found)?;
    Ok((root, shape))
}

fn shape_path(root: &Element, layer_id: &str, rest: &str) -> String {
    let root_key = crate::diff::keys(&[root]).remove(0);
    format!("{root_key}/shape[id={layer_id}]/{rest}")
}

/// Path and current value of `<shape id=layer_id>/<elements...>`, which must hold a static value.
fn target(
    doc: &Document,
    layer_id: &str,
    elements: &[&'static str],
) -> Result<(String, String), EditError> {
    let (root, mut el) = shape(doc, layer_id)?;
    let element = elements[elements.len() - 1];
    let missing = || EditError::NoStaticValue {
        layer_id: layer_id.to_owned(),
        element,
    };
    for name in elements {
        el = el.child(name).ok_or_else(missing)?;
    }
    if el.child("kf").is_some() {
        return Err(EditError::Keyframed {
            layer_id: layer_id.to_owned(),
            element,
        });
    }
    let value = el.attr("value").ok_or_else(missing)?;
    Ok((shape_path(root, layer_id, &elements.join("/")), value))
}

/// Child order inside `<transform>`, seen without exception in 532 transforms (exp-011).
const TRANSFORM_ORDER: &[&str] = &["location", "pivot", "scale", "skew", "rotation", "opacity"];

/// Where a value goes: an existing element, or a new element in the shape's `<transform>`.
enum Slot {
    Set(String),
    Add { transform: String, path: String },
}

/// Like `target`, but a rotation, opacity, scale or skew the transform lacks is added (exp-011).
fn transform_slot(doc: &Document, layer_id: &str, name: &'static str) -> Result<Slot, EditError> {
    match target(doc, layer_id, &["transform", name]) {
        Err(EditError::NoStaticValue { .. }) => {}
        other => return other.map(|(path, _)| Slot::Set(path)),
    }
    let (root, shape) = shape(doc, layer_id)?;
    match shape.child("transform") {
        // Adding to a shape without <transform> is not import-tested.
        Some(t) if t.child(name).is_none() => Ok(Slot::Add {
            transform: shape_path(root, layer_id, "transform"),
            path: shape_path(root, layer_id, &format!("transform/{name}")),
        }),
        _ => Err(EditError::NoStaticValue {
            layer_id: layer_id.to_owned(),
            element: name,
        }),
    }
}

/// Insert `<name value="..." />` into a transform at its place in `TRANSFORM_ORDER`, copying the
/// whitespace that precedes the neighbouring sibling so indent and line endings match the export.
fn insert_transform_child(
    transform: &mut Element,
    layer_id: &str,
    name: &str,
    value: &str,
) -> Result<(), EditError> {
    let bad = || EditError::UnexpectedFormat {
        layer_id: layer_id.to_owned(),
        element: "transform",
    };
    let rank = |n: &str| TRANSFORM_ORDER.iter().position(|o| *o == n);
    let new_rank = rank(name).ok_or_else(bad)?;
    let elements: Vec<(usize, usize)> = transform
        .children
        .iter()
        .enumerate()
        .filter_map(|(i, n)| match n {
            Node::Element(e) => Some(rank(&e.name()).map(|r| (i, r))),
            Node::Other(_) => None,
        })
        .collect::<Option<_>>()
        .ok_or_else(bad)?;
    let (&(first, _), _) = elements.split_first().ok_or_else(bad)?;
    let indent = match first.checked_sub(1).map(|i| &transform.children[i]) {
        Some(Node::Other(Event::Text(t))) if t.trim().is_empty() => {
            Node::Other(Event::Text(t.clone()))
        }
        _ => return Err(bad()),
    };
    let escaped = quick_xml::escape::escape(value);
    let new = Node::Element(Element {
        start: BytesStart::from_content(format!("{name} value=\"{escaped}\" "), name.len()),
        end: None,
        children: Vec::new(),
    });
    match elements.iter().rev().find(|(_, r)| *r < new_rank) {
        Some(&(after, _)) => {
            transform
                .children
                .splice(after + 1..after + 1, [indent, new]);
        }
        None => {
            transform.children.splice(first..first, [new, indent]);
        }
    }
    Ok(())
}

/// Apply `edits` to a copy of `source` and return the new file's bytes.
pub fn apply(source: &[u8], edits: &[Edit]) -> Result<Vec<u8>, EditError> {
    if edits.is_empty() {
        return Err(EditError::NoEdits);
    }
    let original = Document::parse(source).map_err(EditError::Parse)?;
    let mut doc = original.clone();
    let mut planned: HashSet<(String, Option<&str>)> = HashSet::new();
    let any = |_| true;

    for edit in edits {
        let (slot, attr, value) = match edit {
            Edit::SetSceneTitle(title) => {
                let root = doc
                    .root()
                    .filter(|r| r.name() == "scene" && r.attr("title").is_some());
                let root = root.ok_or(EditError::NoSceneTitle)?;
                let path = crate::diff::keys(&[root]).remove(0);
                (Slot::Set(path), "title", title.clone())
            }
            Edit::SetShapeRotation {
                layer_id,
                xml_degrees,
            } => {
                let value = num("rotation", *xml_degrees, any)?;
                (transform_slot(&doc, layer_id, "rotation")?, "value", value)
            }
            Edit::SetShapeLocation { layer_id, x, y } => {
                let (x, y) = (num("location x", *x, any)?, num("location y", *y, any)?);
                let (path, old) = target(&doc, layer_id, &["transform", "location"])?;
                let parts: Vec<&str> = old.split(',').collect();
                let [_, _, z] = parts.as_slice() else {
                    return Err(EditError::UnexpectedFormat {
                        layer_id: layer_id.clone(),
                        element: "location",
                    });
                };
                (Slot::Set(path), "value", format!("{x},{y},{z}"))
            }
            Edit::SetShapeOpacity { layer_id, opacity } => {
                let value = num("opacity", *opacity, |v| (0.0..=1.0).contains(&v))?;
                (transform_slot(&doc, layer_id, "opacity")?, "value", value)
            }
            Edit::SetShapeFillColor { layer_id, rgb } => {
                if *rgb > 0xff_ffff {
                    return Err(EditError::OutOfRange {
                        what: "rgb",
                        value: format!("{rgb:#x}"),
                    });
                }
                let (path, _) = target(&doc, layer_id, &["fillColor"])?;
                if shape(&doc, layer_id)?.1.attr("fillType").as_deref() != Some("color") {
                    return Err(EditError::NotColorFill(layer_id.clone()));
                }
                (Slot::Set(path), "value", format!("#ff{rgb:06x}"))
            }
            Edit::SetShapeScale { layer_id, x, y } => {
                let positive = |v: f64| v > 0.0;
                let value = format!(
                    "{},{}",
                    num("scale x", *x, positive)?,
                    num("scale y", *y, positive)?
                );
                (transform_slot(&doc, layer_id, "scale")?, "value", value)
            }
            Edit::SetShapeSkew { layer_id, x, y } => {
                let value = format!("{},{}", num("skew x", *x, any)?, num("skew y", *y, any)?);
                (transform_slot(&doc, layer_id, "skew")?, "value", value)
            }
        };
        let lost = |p: &str| EditError::UnexpectedChange(format!("lost {p}"));
        match slot {
            Slot::Set(path) => {
                doc.find_mut(&path)
                    .ok_or_else(|| lost(&path))?
                    .set_attr(attr, &value);
                planned.insert((path, Some(attr)));
            }
            Slot::Add { transform, path } => {
                let layer_id = match edit {
                    Edit::SetShapeRotation { layer_id, .. }
                    | Edit::SetShapeOpacity { layer_id, .. }
                    | Edit::SetShapeScale { layer_id, .. }
                    | Edit::SetShapeSkew { layer_id, .. } => layer_id,
                    _ => unreachable!("only transform edits add elements"),
                };
                let name = path.rsplit('/').next().unwrap_or_default();
                let t = doc.find_mut(&transform).ok_or_else(|| lost(&transform))?;
                insert_transform_child(t, layer_id, name, &value)?;
                planned.insert((path, None));
            }
        }
    }

    let bytes = doc.to_bytes();
    let reread = Document::parse(&bytes).map_err(EditError::Parse)?;
    for change in diff(&original, &reread) {
        let explained = match &change.kind {
            ChangeKind::AttrChanged { name, .. } => {
                planned.contains(&(change.path.clone(), Some(name.as_str())))
            }
            ChangeKind::ElementAdded => planned.contains(&(change.path.clone(), None)),
            _ => false,
        };
        if !explained {
            return Err(EditError::UnexpectedChange(format!(
                "{} {:?}",
                change.path, change.kind
            )));
        }
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SRC: &str = "<?xml version='1.0' ?><!--\nExported: x\n-->\r\n<scene title=\"a\" fps=\"60\">\r\n  <shape id=\"1\" s=\".rect\">\r\n    <transform>\r\n      <location value=\"0,0,0\" />\r\n      <rotation value=\"-45.000000\" />\r\n    </transform>\r\n  </shape>\r\n  <shape id=\"2\"><transform><location value=\"0,0,0\" /></transform></shape>\r\n  <shape id=\"3\"><transform><rotation><kf t=\"0\" v=\"1\" /></rotation></transform></shape>\r\n  <shape id=\"4\" s=\".rect\" />\r\n  <shape id=\"5\">\r\n    <transform>\r\n      <mystery value=\"1\" />\r\n    </transform>\r\n  </shape>\r\n</scene>";

    fn rot(id: &str, d: f64) -> Edit {
        Edit::SetShapeRotation {
            layer_id: id.into(),
            xml_degrees: d,
        }
    }

    #[test]
    fn changes_only_the_value_bytes() {
        let out = apply(
            SRC.as_bytes(),
            &[rot("1", -90.0), Edit::SetSceneTitle("b & <c>".into())],
        )
        .unwrap();
        let expected = SRC
            .replace("-45.000000", "-90.000000")
            .replace("title=\"a\"", "title=\"b &amp; &lt;c&gt;\"");
        assert_eq!(String::from_utf8(out).unwrap(), expected);
    }

    #[test]
    fn refuses_unvalidated_targets_and_changes_nothing() {
        let src = SRC.as_bytes();
        assert_eq!(apply(src, &[]), Err(EditError::NoEdits));
        assert_eq!(
            apply(src, &[rot("9", 1.0)]),
            Err(EditError::ShapeNotFound("9".into()))
        );
        assert_eq!(
            apply(src, &[rot("2", 1.0)]),
            Err(EditError::UnexpectedFormat {
                layer_id: "2".into(),
                element: "transform"
            })
        );
        assert_eq!(
            apply(src, &[rot("3", 1.0)]),
            Err(EditError::Keyframed {
                layer_id: "3".into(),
                element: "rotation"
            })
        );
        assert!(matches!(
            apply(src, &[rot("1", f64::NAN)]),
            Err(EditError::OutOfRange { .. })
        ));
        // One bad edit refuses the whole batch.
        assert_eq!(
            apply(src, &[rot("1", 10.0), rot("2", 1.0)]),
            Err(EditError::UnexpectedFormat {
                layer_id: "2".into(),
                element: "transform"
            })
        );
        assert_eq!(
            apply(b"<other title=\"x\" />", &[Edit::SetSceneTitle("y".into())]),
            Err(EditError::NoSceneTitle)
        );
    }

    #[test]
    fn exp010_edits_check_ranges_and_targets() {
        let src = SRC.as_bytes();
        let id = || "1".to_string();
        let out = apply(
            src,
            &[Edit::SetShapeLocation {
                layer_id: id(),
                x: 1.5,
                y: -2.0,
            }],
        )
        .unwrap();
        assert!(
            String::from_utf8(out)
                .unwrap()
                .contains("<location value=\"1.500000,-2.000000,0\" />")
        );
        let err = |e: Edit| apply(src, &[e]).unwrap_err();
        assert!(matches!(
            err(Edit::SetShapeOpacity {
                layer_id: id(),
                opacity: 1.2
            }),
            EditError::OutOfRange { .. }
        ));
        assert!(matches!(
            err(Edit::SetShapeScale {
                layer_id: id(),
                x: -1.0,
                y: 1.0
            }),
            EditError::OutOfRange { .. }
        ));
        assert!(matches!(
            err(Edit::SetShapeFillColor {
                layer_id: id(),
                rgb: 0x1_000000
            }),
            EditError::OutOfRange { .. }
        ));
        assert_eq!(
            err(Edit::SetShapeOpacity {
                layer_id: "4".into(),
                opacity: 0.5
            }),
            EditError::NoStaticValue {
                layer_id: "4".into(),
                element: "opacity"
            }
        );
        assert_eq!(
            err(Edit::SetShapeOpacity {
                layer_id: "5".into(),
                opacity: 0.5
            }),
            EditError::UnexpectedFormat {
                layer_id: "5".into(),
                element: "transform"
            }
        );
        assert_eq!(
            err(Edit::SetShapeLocation {
                layer_id: "4".into(),
                x: 0.0,
                y: 0.0
            }),
            EditError::NoStaticValue {
                layer_id: "4".into(),
                element: "location"
            }
        );
        let fill = br##"<scene title="t"><shape id="1" fillType="media"><fillColor value="#ff000000" /></shape></scene>"##;
        assert_eq!(
            apply(
                fill,
                &[Edit::SetShapeFillColor {
                    layer_id: id(),
                    rgb: 0xff
                }]
            )
            .unwrap_err(),
            EditError::NotColorFill(id())
        );
        let loc = br#"<scene><shape id="1"><transform><location value="1,2" /></transform></shape></scene>"#;
        assert_eq!(
            apply(
                loc,
                &[Edit::SetShapeLocation {
                    layer_id: id(),
                    x: 0.0,
                    y: 0.0
                }]
            )
            .unwrap_err(),
            EditError::UnexpectedFormat {
                layer_id: id(),
                element: "location"
            }
        );
    }

    #[test]
    fn adds_missing_transform_elements_in_app_order() {
        let out = apply(
            SRC.as_bytes(),
            &[
                Edit::SetShapeOpacity {
                    layer_id: "1".into(),
                    opacity: 0.25,
                },
                Edit::SetShapeScale {
                    layer_id: "1".into(),
                    x: 2.0,
                    y: 2.0,
                },
            ],
        )
        .unwrap();
        let expected = SRC.replace(
            "      <location value=\"0,0,0\" />\r\n      <rotation value=\"-45.000000\" />\r\n",
            "      <location value=\"0,0,0\" />\r\n      <scale value=\"2.000000,2.000000\" />\r\n      <rotation value=\"-45.000000\" />\r\n      <opacity value=\"0.250000\" />\r\n",
        );
        assert_eq!(String::from_utf8(out).unwrap(), expected);
    }

    #[test]
    fn set_attr_keeps_quotes_and_trailing_space() {
        let mut doc = Document::parse(b"<a  x='1'   y=\"2\" />").unwrap();
        let el = doc.find_mut("a").unwrap();
        assert!(el.set_attr("x", "3"));
        assert!(!el.set_attr("z", "3"));
        assert_eq!(doc.to_bytes(), b"<a  x='3'   y=\"2\" />".to_vec());
    }
}
