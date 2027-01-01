//! Defensive, lossless parser for Alight Motion XML project exports.
//!
//! `Document::parse` keeps every event it reads (declaration, comments, whitespace, attribute
//! order and quoting), so `to_bytes` reproduces the input byte for byte. Unknown elements stay in
//! the tree untouched. Interpretation lives in [`inspect`] and only covers observed elements.
//!
//! Evidence for this format profile: Android 5.0.273.1028427, `fixtures/experiments/exp-001` to `exp-006`.

pub mod diff;
pub mod edit;
pub mod ffi;
pub mod inspect;
pub mod model;

use quick_xml::events::{BytesEnd, BytesStart, Event};
use quick_xml::{Reader, Writer, XmlVersion};
use std::fmt;

/// Largest input accepted. The biggest sample seen so far is 188 KB.
pub const MAX_BYTES: usize = 20 * 1024 * 1024;
/// Deepest element nesting accepted. Samples nest groups (embedScene > scene) a few levels deep.
pub const MAX_DEPTH: usize = 64;
/// Most nodes (elements and other events) accepted in one document.
pub const MAX_NODES: usize = 1_000_000;

#[derive(Debug, PartialEq)]
pub enum Error {
    TooLarge(usize),
    DocTypeNotAllowed,
    TooDeep,
    TooManyNodes,
    /// Malformed XML, with the byte offset where the reader stopped.
    Xml {
        position: u64,
        message: String,
    },
    /// Unclosed elements at end of input, or no root element.
    Structure(&'static str),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::TooLarge(n) => write!(f, "file is {n} bytes, limit is {MAX_BYTES}"),
            Error::DocTypeNotAllowed => write!(f, "DOCTYPE declarations are not allowed"),
            Error::TooDeep => write!(f, "elements nest deeper than {MAX_DEPTH} levels"),
            Error::TooManyNodes => write!(f, "document has more than {MAX_NODES} nodes"),
            Error::Xml { position, message } => {
                write!(f, "malformed XML at byte {position}: {message}")
            }
            Error::Structure(m) => write!(f, "{m}"),
        }
    }
}

impl std::error::Error for Error {}

#[derive(Debug, Clone)]
pub enum Node {
    Element(Element),
    /// Text, comment, declaration, CDATA, processing instruction or entity reference, kept as read.
    Other(Event<'static>),
}

#[derive(Debug, Clone)]
pub struct Element {
    pub start: BytesStart<'static>,
    /// `None` for a self-closing element such as `<location value="..." />`.
    pub end: Option<BytesEnd<'static>>,
    pub children: Vec<Node>,
}

impl Element {
    pub fn name(&self) -> String {
        AsRef::<str>::as_ref(&self.start.name()).to_owned()
    }

    /// Attribute value, unescaped and normalized as XML 1.0 (every export declares version 1.0).
    /// Malformed attributes read as absent.
    pub fn attr(&self, key: &str) -> Option<String> {
        self.start
            .attributes()
            .flatten()
            .find(|a| AsRef::<str>::as_ref(&a.key) == key)
            .and_then(|a| {
                a.normalized_value(XmlVersion::Explicit1_0)
                    .ok()
                    .map(|v| v.into_owned())
            })
    }

    /// All attributes in document order, normalized like [`Element::attr`].
    pub fn attrs(&self) -> Vec<(String, String)> {
        self.start
            .attributes()
            .flatten()
            .filter_map(|a| {
                let v = a.normalized_value(XmlVersion::Explicit1_0).ok()?;
                Some((AsRef::<str>::as_ref(&a.key).to_owned(), v.into_owned()))
            })
            .collect()
    }

    /// Text content as AM's pull parser joins it (plain text, entities and CDATA).
    pub fn text(&self) -> String {
        let mut out = String::new();
        for n in &self.children {
            match n {
                Node::Other(Event::Text(t)) => out.push_str(&t.xml_content(XmlVersion::Explicit1_0)),
                Node::Other(Event::CData(t)) => out.push_str(&t.xml_content(XmlVersion::Explicit1_0)),
                Node::Other(Event::GeneralRef(r)) => match r.resolve_char_ref() {
                    Ok(Some(c)) => out.push(c),
                    _ => out.push_str(match AsRef::<str>::as_ref(r) {
                        "amp" => "&",
                        "lt" => "<",
                        "gt" => ">",
                        "quot" => "\"",
                        "apos" => "'",
                        _ => "",
                    }),
                },
                _ => {}
            }
        }
        out
    }

    pub fn elements(&self) -> impl Iterator<Item = &Element> {
        self.children.iter().filter_map(|n| match n {
            Node::Element(e) => Some(e),
            Node::Other(_) => None,
        })
    }

    pub fn child(&self, name: &str) -> Option<&Element> {
        self.elements().find(|e| e.name() == name)
    }

    /// Replace the value of an existing attribute. Only the value's bytes change; attribute order,
    /// spacing, quote style and a trailing space before `/>` stay as read. Returns false if the
    /// attribute is absent.
    pub fn set_attr(&mut self, key: &str, value: &str) -> bool {
        let content: &str = self.start.as_ref();
        let name_len = self.start.name().as_ref().len();
        let b = content.as_bytes();
        let skip_ws = |mut i: usize| {
            while i < b.len() && b[i].is_ascii_whitespace() {
                i += 1;
            }
            i
        };
        let mut i = name_len;
        loop {
            i = skip_ws(i);
            let key_start = i;
            while i < b.len() && b[i] != b'=' && !b[i].is_ascii_whitespace() {
                i += 1;
            }
            let key_end = i;
            i = skip_ws(i);
            if i >= b.len() || b[i] != b'=' {
                return false;
            }
            i = skip_ws(i + 1);
            let Some(&quote) = b.get(i).filter(|q| **q == b'"' || **q == b'\'') else {
                return false;
            };
            let value_start = i + 1;
            let Some(len) = b[value_start..].iter().position(|c| *c == quote) else {
                return false;
            };
            let value_end = value_start + len;
            if &content[key_start..key_end] == key {
                let escaped = quick_xml::escape::escape(value);
                let new = format!(
                    "{}{escaped}{}",
                    &content[..value_start],
                    &content[value_end..]
                );
                self.start = BytesStart::from_content(new, name_len);
                return true;
            }
            i = value_end + 1;
        }
    }

    pub fn elements_mut(&mut self) -> impl Iterator<Item = &mut Element> {
        self.children.iter_mut().filter_map(|n| match n {
            Node::Element(e) => Some(e),
            Node::Other(_) => None,
        })
    }
}

#[derive(Debug, Clone)]
pub struct Document {
    /// Top-level nodes: XML declaration, header comment, whitespace and the root element.
    pub nodes: Vec<Node>,
}

impl Document {
    pub fn parse(bytes: &[u8]) -> Result<Self, Error> {
        if bytes.len() > MAX_BYTES {
            return Err(Error::TooLarge(bytes.len()));
        }
        let mut reader = Reader::from_reader(bytes);
        let config = reader.config_mut();
        config.trim_text(false);
        config.trim_markup_names_in_closing_tags = false;
        config.check_end_names = true;

        let mut top: Vec<Node> = Vec::new();
        let mut stack: Vec<Element> = Vec::new();
        let mut count = 0usize;

        fn push(top: &mut Vec<Node>, stack: &mut [Element], node: Node) {
            match stack.last_mut() {
                Some(parent) => parent.children.push(node),
                None => top.push(node),
            }
        }

        loop {
            let event = reader.read_event().map_err(|e| Error::Xml {
                position: reader.error_position(),
                message: e.to_string(),
            })?;
            count += 1;
            if count > MAX_NODES {
                return Err(Error::TooManyNodes);
            }
            match event {
                Event::Eof => break,
                Event::DocType(_) => return Err(Error::DocTypeNotAllowed),
                Event::Start(s) => {
                    if stack.len() >= MAX_DEPTH {
                        return Err(Error::TooDeep);
                    }
                    stack.push(Element {
                        start: s.into_owned(),
                        end: None,
                        children: Vec::new(),
                    });
                }
                Event::End(e) => {
                    // check_end_names guarantees a matching open element.
                    let mut el = stack
                        .pop()
                        .ok_or(Error::Structure("closing tag without opening tag"))?;
                    el.end = Some(e.into_owned());
                    push(&mut top, &mut stack, Node::Element(el));
                }
                Event::Empty(s) => {
                    if stack.len() >= MAX_DEPTH {
                        return Err(Error::TooDeep);
                    }
                    push(
                        &mut top,
                        &mut stack,
                        Node::Element(Element {
                            start: s.into_owned(),
                            end: None,
                            children: Vec::new(),
                        }),
                    );
                }
                other => push(&mut top, &mut stack, Node::Other(other.into_owned())),
            }
        }
        if !stack.is_empty() {
            return Err(Error::Structure("unclosed element at end of file"));
        }
        let doc = Document { nodes: top };
        if doc.root().is_none() {
            return Err(Error::Structure("no root element"));
        }
        Ok(doc)
    }

    pub fn root(&self) -> Option<&Element> {
        self.nodes.iter().find_map(|n| match n {
            Node::Element(e) => Some(e),
            Node::Other(_) => None,
        })
    }

    pub fn root_mut(&mut self) -> Option<&mut Element> {
        self.nodes.iter_mut().find_map(|n| match n {
            Node::Element(e) => Some(e),
            Node::Other(_) => None,
        })
    }

    /// Element at a key path as `diff` prints it, e.g. `scene/shape[id=1]/transform/rotation`.
    // shortcut: splits on '/', so a key whose id or name contains '/' cannot be addressed; none seen in samples, upgrade if one appears.
    pub fn find_mut(&mut self, path: &str) -> Option<&mut Element> {
        let mut parts = path.split('/');
        let mut el = self.root_mut()?;
        if diff::keys(&[&*el])[0] != parts.next()? {
            return None;
        }
        for part in parts {
            let idx = diff::keys(&el.elements().collect::<Vec<_>>())
                .iter()
                .position(|k| k == part)?;
            let current = el;
            el = current.elements_mut().nth(idx)?;
        }
        Some(el)
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        fn write(w: &mut Writer<Vec<u8>>, node: &Node) {
            // Writing into a Vec cannot fail.
            match node {
                Node::Other(ev) => w.write_event(ev.borrow()).unwrap(),
                Node::Element(el) => match &el.end {
                    None => w.write_event(Event::Empty(el.start.borrow())).unwrap(),
                    Some(end) => {
                        w.write_event(Event::Start(el.start.borrow())).unwrap();
                        el.children.iter().for_each(|c| write(w, c));
                        w.write_event(Event::End(end.borrow())).unwrap();
                    }
                },
            }
        }
        let mut w = Writer::new(Vec::new());
        self.nodes.iter().for_each(|n| write(&mut w, n));
        w.into_inner()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_mixed_line_endings_and_quoting() {
        let src = b"<?xml version='1.0' encoding='UTF-8' ?><!--\nhead\n-->\r\n<scene a=\"1\" b='&amp;'>\r\n  <x  y=\"2\" />\r\n  <unknownThing>t&lt;</unknownThing>\r\n</scene>";
        let doc = Document::parse(src).unwrap();
        assert_eq!(doc.to_bytes(), src.to_vec());
        assert_eq!(doc.root().unwrap().attr("b").as_deref(), Some("&"));
    }

    #[test]
    fn rejects_doctype() {
        let src = b"<?xml version='1.0'?><!DOCTYPE s [<!ENTITY a \"aaaa\">]><s>&a;</s>";
        assert_eq!(Document::parse(src).unwrap_err(), Error::DocTypeNotAllowed);
    }

    #[test]
    fn rejects_deep_nesting() {
        let src = format!(
            "{}{}",
            "<a>".repeat(MAX_DEPTH + 1),
            "</a>".repeat(MAX_DEPTH + 1)
        );
        assert_eq!(Document::parse(src.as_bytes()).unwrap_err(), Error::TooDeep);
    }

    #[test]
    fn rejects_oversize_input() {
        let src = vec![b' '; MAX_BYTES + 1];
        assert_eq!(
            Document::parse(&src).unwrap_err(),
            Error::TooLarge(MAX_BYTES + 1)
        );
    }

    #[test]
    fn rejects_malformed_and_unclosed() {
        assert!(matches!(
            Document::parse(b"<a><b></a>"),
            Err(Error::Xml { .. })
        ));
        assert_eq!(
            Document::parse(b"<a><b>").unwrap_err(),
            Error::Structure("unclosed element at end of file")
        );
        assert_eq!(
            Document::parse(b"<!-- only -->").unwrap_err(),
            Error::Structure("no root element")
        );
    }
}
