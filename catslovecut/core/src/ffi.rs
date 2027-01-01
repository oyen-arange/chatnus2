//! C ABI for the mobile app.
//!
//! Results cross as NUL-terminated UTF-8 JSON strings owned by Rust. The caller must release each
//! one with `am_string_free`. Every result has `"ok": true|false`; failures carry `"error"`.

use crate::Document;
use crate::inspect::inspect;
use serde_json::{Value, json};
use std::ffi::{CString, c_char};

fn inspect_json(bytes: &[u8]) -> Value {
    let doc = match Document::parse(bytes) {
        Ok(doc) => doc,
        Err(e) => return json!({ "ok": false, "error": e.to_string() }),
    };
    let i = inspect(&doc);
    let s = &i.scene;
    let layers: Vec<Value> = i
        .layers
        .iter()
        .map(|l| {
            json!({
                "kind": l.kind,
                "id": l.id,
                "label": l.label,
                "start_time": l.start_time,
                "end_time": l.end_time,
                "parent": l.parent,
                "group_depth": l.group_depth,
                "effects": l.effects,
                "keyframed": l.keyframed,
            })
        })
        .collect();
    json!({
        "ok": true,
        "scene": {
            "title": s.title, "width": s.width, "height": s.height, "fps": s.fps,
            "total_time": s.total_time, "amver": s.amver, "amplatform": s.amplatform,
            "type": s.kind, "template_link": s.template_link,
        },
        "layers": layers,
        "unknown_elements": i.unknown_elements,
    })
}

fn to_c(value: Value) -> *mut c_char {
    // serde_json escapes control characters, so the text never contains an interior NUL.
    CString::new(value.to_string()).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// Inspect an export. Returns JSON (see module docs); never null unless allocation fails.
///
/// # Safety
/// `data` must point to `len` readable bytes, or be null (read as empty input).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_inspect_json(data: *const u8, len: usize) -> *mut c_char {
    let bytes: &[u8] = if data.is_null() {
        &[]
    } else {
        // SAFETY: the caller guarantees `len` readable bytes at `data`.
        unsafe { std::slice::from_raw_parts(data, len) }
    };
    let value = std::panic::catch_unwind(|| inspect_json(bytes))
        .unwrap_or_else(|_| json!({ "ok": false, "error": "internal error" }));
    to_c(value)
}

/// Release a string returned by this library. Null is ignored.
///
/// # Safety
/// `s` must come from this library and must not be used or freed again afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_string_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: `s` was produced by CString::into_raw in `to_c`.
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    fn call(bytes: &[u8]) -> Value {
        unsafe {
            let p = am_inspect_json(bytes.as_ptr(), bytes.len());
            let v = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
            am_string_free(p);
            v
        }
    }

    #[test]
    fn inspects_through_the_c_abi() {
        let v = call(br#"<scene title="a &amp; &quot;b&quot;" fps="60"><shape id="1" label="x"><mystery /></shape></scene>"#);
        assert_eq!(v["ok"], true);
        assert_eq!(v["scene"]["title"], "a & \"b\"");
        assert_eq!(v["layers"][0]["id"], "1");
        assert_eq!(v["unknown_elements"]["mystery"], 1);
        assert_eq!(v["scene"]["type"], serde_json::Value::Null);
        assert_eq!(call(br#"<scene type="element"/>"#)["scene"]["type"], "element");
        assert_eq!(call(br#"<scene templateLink="xml:a.xml"/>"#)["scene"]["template_link"], "xml:a.xml");
    }

    #[test]
    fn reports_errors_and_handles_null() {
        assert_eq!(call(b"<a>")["ok"], false);
        assert!(
            call(b"<!DOCTYPE a><a/>")["error"]
                .as_str()
                .unwrap()
                .contains("DOCTYPE")
        );
        let v = unsafe {
            let p = am_inspect_json(std::ptr::null(), 0);
            let v: Value = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
            am_string_free(p);
            v
        };
        assert_eq!(v["ok"], false);
        unsafe { am_string_free(std::ptr::null_mut()) };
    }
}
