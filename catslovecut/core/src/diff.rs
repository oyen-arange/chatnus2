//! Structural diff of two exports, for one-variable experiments.
//!
//! Child elements are matched by key, not by position: `tag[id=...]` when the element has an `id`
//! attribute (layer ids are stable across re-exports, exp-004 obs-019; effects carry their effect
//! id), `tag[name=...]` for named elements such as `<property>`, otherwise the tag alone. A `#n`
//! suffix separates repeats of the same key among siblings. `<kf>` elements are keyed by their
//! rank in time (`kf[time-order=2]`), so dragging a keyframe past another shows as changed `t`
//! values plus an order change. Comparing two separately created
//! projects therefore shows their layers as removed and added, because their ids differ (exp-002).
//!
//! Changes known to happen on every export are flagged `volatile`, with the evidence, and are
//! still reported so nothing is hidden.

use crate::{Document, Element, Node};
use quick_xml::events::Event;
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, PartialEq)]
pub enum ChangeKind {
    ElementAdded,
    ElementRemoved,
    AttrAdded {
        name: String,
        value: String,
    },
    AttrRemoved {
        name: String,
        value: String,
    },
    AttrChanged {
        name: String,
        old: String,
        new: String,
    },
    /// Non-whitespace text, comments or CDATA directly inside the element (or at top level).
    TextChanged {
        old: String,
        new: String,
    },
    /// The same children appear in a different order. Lists hold the keys of matched children.
    OrderChanged {
        old: Vec<String>,
        new: Vec<String>,
    },
}

#[derive(Debug, Clone, PartialEq)]
pub struct Change {
    /// Key path such as `scene/shape[id=1787713697464]/transform/rotation`; empty for top level.
    pub path: String,
    pub kind: ChangeKind,
    /// Evidence that this change happens on every export, if it does.
    pub volatile: Option<&'static str>,
}

/// (element, attribute, evidence) pairs whose values change on export without any edit.
const VOLATILE_ATTRS: &[(&str, &str, &str)] = &[
    ("scene", "modifiedTime", "exp-003 obs-016, exp-004 obs-020"),
    ("media", "infoUpdated", "exp-004 obs-019, obs-021"),
];
const VOLATILE_HEADER: &str = "exp-003 obs-016";

pub fn diff(a: &Document, b: &Document) -> Vec<Change> {
    let mut out = Vec::new();
    let (ta, tb) = (own_text(&a.nodes), own_text(&b.nodes));
    if ta != tb {
        let volatile =
            (without_export_time(&ta) == without_export_time(&tb)).then_some(VOLATILE_HEADER);
        out.push(Change {
            path: String::new(),
            kind: ChangeKind::TextChanged { old: ta, new: tb },
            volatile,
        });
    }
    match (a.root(), b.root()) {
        (Some(ra), Some(rb)) => {
            let (ka, kb) = (keys(&[ra]), keys(&[rb]));
            if ka == kb {
                compare(ra, rb, &ka[0], &mut out);
            } else {
                out.push(Change {
                    path: ka[0].clone(),
                    kind: ChangeKind::ElementRemoved,
                    volatile: None,
                });
                out.push(Change {
                    path: kb[0].clone(),
                    kind: ChangeKind::ElementAdded,
                    volatile: None,
                });
            }
        }
        _ => unreachable!("Document::parse guarantees a root element"),
    }
    out
}

fn compare(a: &Element, b: &Element, path: &str, out: &mut Vec<Change>) {
    let tag = a.name();
    let volatile = |name: &str| {
        VOLATILE_ATTRS
            .iter()
            .find(|(t, n, _)| *t == tag && *n == name)
            .map(|v| v.2)
    };
    let (aa, ba) = (a.attrs(), b.attrs());
    let bmap: HashMap<_, _> = ba.iter().cloned().collect();
    let amap: HashMap<_, _> = aa.iter().cloned().collect();
    for (name, old) in &aa {
        let kind = match bmap.get(name) {
            None => ChangeKind::AttrRemoved {
                name: name.clone(),
                value: old.clone(),
            },
            Some(new) if new != old => ChangeKind::AttrChanged {
                name: name.clone(),
                old: old.clone(),
                new: new.clone(),
            },
            Some(_) => continue,
        };
        out.push(Change {
            path: path.to_owned(),
            kind,
            volatile: volatile(name),
        });
    }
    for (name, value) in ba.iter().filter(|(n, _)| !amap.contains_key(n)) {
        let kind = ChangeKind::AttrAdded {
            name: name.clone(),
            value: value.clone(),
        };
        out.push(Change {
            path: path.to_owned(),
            kind,
            volatile: volatile(name),
        });
    }

    let (ta, tb) = (own_text(&a.children), own_text(&b.children));
    if ta != tb {
        out.push(Change {
            path: path.to_owned(),
            kind: ChangeKind::TextChanged { old: ta, new: tb },
            volatile: None,
        });
    }

    let (ca, cb): (Vec<_>, Vec<_>) = (a.elements().collect(), b.elements().collect());
    let (ka, kb) = (keys(&ca), keys(&cb));
    let (sa, sb): (HashSet<_>, HashSet<_>) = (ka.iter().collect(), kb.iter().collect());
    let child = |k: &str| format!("{path}/{k}");
    for k in ka.iter().filter(|k| !sb.contains(k)) {
        out.push(Change {
            path: child(k),
            kind: ChangeKind::ElementRemoved,
            volatile: None,
        });
    }
    for k in kb.iter().filter(|k| !sa.contains(k)) {
        out.push(Change {
            path: child(k),
            kind: ChangeKind::ElementAdded,
            volatile: None,
        });
    }
    let common_a: Vec<String> = ka.iter().filter(|k| sb.contains(k)).cloned().collect();
    let common_b: Vec<String> = kb.iter().filter(|k| sa.contains(k)).cloned().collect();
    if common_a != common_b {
        out.push(Change {
            path: path.to_owned(),
            kind: ChangeKind::OrderChanged {
                old: common_a.clone(),
                new: common_b,
            },
            volatile: None,
        });
    }
    let bpos: HashMap<_, _> = kb.iter().zip(&cb).collect();
    for (k, ea) in ka.iter().zip(&ca) {
        if let Some(eb) = bpos.get(k) {
            compare(ea, eb, &child(k), out);
        }
    }
}

/// Keys for sibling elements, in order. See the module docs.
pub(crate) fn keys(elements: &[&Element]) -> Vec<String> {
    // Keyframes have no id and their document order can differ from time order (exp-008 obs-048),
    // so a <kf> is keyed by its rank in time among its siblings.
    let times: Vec<Option<f64>> = elements
        .iter()
        .map(|e| {
            (e.name() == "kf")
                .then(|| e.attr("t")?.parse().ok())
                .flatten()
        })
        .collect();
    let mut by_time: Vec<usize> = (0..elements.len())
        .filter(|&i| times[i].is_some())
        .collect();
    by_time.sort_by(|&a, &b| times[a].partial_cmp(&times[b]).unwrap().then(a.cmp(&b)));
    let mut rank = vec![0; elements.len()];
    for (r, &i) in by_time.iter().enumerate() {
        rank[i] = r + 1;
    }
    let mut seen: HashMap<String, usize> = HashMap::new();
    elements
        .iter()
        .enumerate()
        .map(|(i, e)| {
            let base = match (e.attr("id"), e.attr("name")) {
                _ if rank[i] > 0 => format!("kf[time-order={}]", rank[i]),
                (Some(id), _) => format!("{}[id={id}]", e.name()),
                (None, Some(n)) => format!("{}[name={n}]", e.name()),
                (None, None) => e.name(),
            };
            let n = seen.entry(base.clone()).or_default();
            *n += 1;
            if *n == 1 { base } else { format!("{base}#{n}") }
        })
        .collect()
}

/// Meaningful non-element content of a node list, as written. Whitespace-only text is layout.
fn own_text(nodes: &[Node]) -> String {
    let mut s = String::new();
    for n in nodes {
        let Node::Other(ev) = n else { continue };
        match ev {
            Event::Text(t) if !t.trim().is_empty() => s.push_str(t),
            Event::GeneralRef(r) => s.push_str(&format!("&{};", &**r)),
            Event::CData(c) => s.push_str(&format!("<![CDATA[{}]]>", &**c)),
            Event::Comment(c) => s.push_str(&format!("<!--{}-->", &**c)),
            _ => {}
        }
    }
    s
}

fn without_export_time(text: &str) -> Vec<&str> {
    text.lines()
        .filter(|l| !l.trim_start().starts_with("Exported:"))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(a: &str, b: &str) -> Vec<Change> {
        diff(
            &Document::parse(a.as_bytes()).unwrap(),
            &Document::parse(b.as_bytes()).unwrap(),
        )
    }

    #[test]
    fn identical_documents_have_no_changes() {
        let s =
            r#"<scene a="1"><shape id="1"><property name="size" value="1,1" /></shape></scene>"#;
        assert!(d(s, s).is_empty());
    }

    #[test]
    fn attribute_changes_and_volatile_flags() {
        let c = d(
            r#"<scene modifiedTime="1" title="a" fps="60"><shape id="1" /></scene>"#,
            r##"<scene modifiedTime="2" title="b" bgcolor="#ff000000"><shape id="1" /></scene>"##,
        );
        assert_eq!(c.len(), 4);
        assert_eq!(
            c[0].kind,
            ChangeKind::AttrChanged {
                name: "modifiedTime".into(),
                old: "1".into(),
                new: "2".into()
            }
        );
        assert!(c[0].volatile.is_some());
        assert_eq!(
            c[1].kind,
            ChangeKind::AttrChanged {
                name: "title".into(),
                old: "a".into(),
                new: "b".into()
            }
        );
        assert_eq!(
            c[2].kind,
            ChangeKind::AttrRemoved {
                name: "fps".into(),
                value: "60".into()
            }
        );
        assert_eq!(
            c[3].kind,
            ChangeKind::AttrAdded {
                name: "bgcolor".into(),
                value: "#ff000000".into()
            }
        );
        assert!(
            c[1..]
                .iter()
                .all(|c| c.volatile.is_none() && c.path == "scene")
        );
    }

    #[test]
    fn matches_children_by_key_not_position() {
        let c = d(
            r#"<scene><shape id="1"><transform><location value="0" /></transform></shape><shape id="2" /></scene>"#,
            r#"<scene><shape id="3" /><shape id="1"><transform><location value="0" /><rotation value="-45" /></transform></shape></scene>"#,
        );
        let paths: Vec<_> = c.iter().map(|c| (c.path.as_str(), &c.kind)).collect();
        assert_eq!(
            paths,
            [
                ("scene/shape[id=2]", &ChangeKind::ElementRemoved),
                ("scene/shape[id=3]", &ChangeKind::ElementAdded),
                (
                    "scene/shape[id=1]/transform/rotation",
                    &ChangeKind::ElementAdded
                ),
            ]
        );
    }

    #[test]
    fn repeated_keys_and_reordering() {
        let c = d(
            r#"<shape id="1"><effect id="e.tile" /><effect id="e.tile"><property name="p" value="1" /></effect><effect id="e.lift" /></shape>"#,
            r#"<shape id="1"><effect id="e.lift" /><effect id="e.tile" /><effect id="e.tile"><property name="p" value="2" /></effect></shape>"#,
        );
        assert_eq!(c.len(), 2);
        assert!(
            matches!(&c[0].kind, ChangeKind::OrderChanged { new, .. } if new[0] == "effect[id=e.lift]")
        );
        assert_eq!(
            c[1].path,
            "shape[id=1]/effect[id=e.tile]#2/property[name=p]"
        );
    }

    #[test]
    fn header_comment_export_time_is_volatile_but_other_edits_are_not() {
        let a = "<!--\nCreated\nExported: 10:53 AM\n5.0\n--><scene />";
        let c = d(a, &a.replace("10:53", "11:13"));
        assert_eq!(c.len(), 1);
        assert_eq!(c[0].volatile, Some(VOLATILE_HEADER));
        let c = d(a, &a.replace("5.0", "5.1"));
        assert_eq!(c[0].volatile, None);
    }

    #[test]
    fn keyframes_match_by_time_order_not_document_order() {
        let c = d(
            r#"<location><kf t="0.1" v="0" /><kf t="0.5" v="0" /><kf t="0.9" v="0" /></location>"#,
            r#"<location><kf t="0.1" v="0" /><kf t="0.9" v="0" e="step" /><kf t="0.5" v="7" /></location>"#,
        );
        let kinds: Vec<_> = c.iter().map(|c| (c.path.as_str(), &c.kind)).collect();
        assert!(matches!(kinds[0].1, ChangeKind::OrderChanged { .. }));
        assert_eq!(
            kinds[1],
            (
                "location/kf[time-order=2]",
                &ChangeKind::AttrChanged {
                    name: "v".into(),
                    old: "0".into(),
                    new: "7".into()
                }
            )
        );
        assert_eq!(
            kinds[2],
            (
                "location/kf[time-order=3]",
                &ChangeKind::AttrAdded {
                    name: "e".into(),
                    value: "step".into()
                }
            )
        );
        assert_eq!(c.len(), 3);
    }

    #[test]
    fn text_content_changes() {
        let c = d(
            "<text><content>hi</content></text>",
            "<text><content>yo</content></text>",
        );
        assert_eq!(
            c,
            [Change {
                path: "text/content".into(),
                kind: ChangeKind::TextChanged {
                    old: "hi".into(),
                    new: "yo".into()
                },
                volatile: None
            }]
        );
    }

    #[test]
    fn different_roots() {
        let c = d("<scene />", "<other />");
        assert_eq!(
            c.iter().map(|c| &c.kind).collect::<Vec<_>>(),
            [&ChangeKind::ElementRemoved, &ChangeKind::ElementAdded]
        );
    }
}
