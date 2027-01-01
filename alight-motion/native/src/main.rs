//! ChatNUS Alight Motion — engine native Rust.
//!
//! Perintah:
//!   alight-motion-native bitrate            (JSON di stdin: {durationSec,targetSizeMB,...})
//!   alight-motion-native xml [--preset 5mb] (JSON proyek ChatNUS di stdin)
//!
//! Keluaran `xml` berupa dokumen XML mentah (format `chatnus-alight-xml`) agar bisa
//! dipakai langsung oleh server TypeScript (`src/alightnative.ts`) atau disimpan sebagai file.

use serde_json::Value;
use std::io::{self, Read};

struct Preset {
    id: &'static str,
    name: &'static str,
    target_mb: f64,
    fps: i64,
    container: &'static str,
    aspect: Option<&'static str>,
}

fn find_preset(id: &str) -> Preset {
    let k = id.trim().to_lowercase();
    match k.as_str() {
        "1080p" => Preset { id: "1080p", name: "Full HD 1080p", target_mb: 0.0, fps: 30, container: "mp4", aspect: None },
        "720p" => Preset { id: "720p", name: "HD 720p hemat", target_mb: 0.0, fps: 30, container: "mp4", aspect: None },
        "tiktok" => Preset { id: "tiktok", name: "TikTok / Reels 9:16", target_mb: 0.0, fps: 30, container: "mp4", aspect: Some("9:16") },
        "square" => Preset { id: "square", name: "Instagram 1:1", target_mb: 0.0, fps: 30, container: "mp4", aspect: Some("1:1") },
        "xml" => Preset { id: "xml", name: "XML Proyek", target_mb: 0.0, fps: 30, container: "xml", aspect: None },
        _ => Preset { id: "5mb", name: "Preset 5MB", target_mb: 5.0, fps: 30, container: "mp4", aspect: None },
    }
}

fn num(v: Option<&Value>, d: f64) -> f64 {
    match v {
        Some(Value::Number(n)) => n.as_f64().unwrap_or(d),
        Some(Value::String(s)) => s.trim().parse::<f64>().unwrap_or(d),
        Some(Value::Bool(b)) => { if *b { 1.0 } else { 0.0 } }
        _ => d,
    }
}

fn clamp(v: f64, lo: f64, hi: f64) -> f64 {
    if v < lo { lo } else if v > hi { hi } else { v }
}

fn field<'a>(v: &'a Value, key: &str) -> Option<&'a Value> {
    if let Value::Object(m) = v { m.get(key) } else { None }
}

fn sfield(v: &Value, key: &str) -> String {
    match field(v, key) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        Some(Value::Bool(b)) => b.to_string(),
        _ => String::new(),
    }
}

/// Escape XML 1.0 (atribut), buang karakter kontrol yang tidak valid.
fn esc(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len() + 8);
    for ch in raw.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c if (c as u32) < 0x20 && !matches!(c, '\t' | '\n' | '\r') => {}
            c => out.push(c),
        }
    }
    out
}

struct Bitrate {
    target_bytes: i64,
    duration_sec: f64,
    total_kbps: i64,
    video_kbps: i64,
    video_bps: i64,
    audio_kbps: i64,
}

fn compute_bitrate(duration_sec: f64, target_mb: f64, audio_kbps: f64, overhead: f64) -> Bitrate {
    let dur = if duration_sec.is_finite() { duration_sec.max(0.5) } else { 0.5 };
    let mb = if target_mb.is_finite() { target_mb.max(0.1) } else { 5.0 };
    let target_bytes = (mb * 1024.0 * 1024.0).round() as i64;
    let total_kbps = (target_bytes as f64 * 8.0 * overhead) / dur / 1000.0;
    let video_kbps = ((total_kbps - audio_kbps).floor()).clamp(120.0, 50000.0) as i64;
    Bitrate {
        target_bytes,
        duration_sec: dur,
        total_kbps: total_kbps.round() as i64,
        video_kbps,
        video_bps: video_kbps * 1000,
        audio_kbps: audio_kbps.max(0.0).floor() as i64,
    }
}

fn cmd_bitrate(input: &Value) -> String {
    let dur = num(field(input, "durationSec"), 5.0);
    let mb = num(field(input, "targetSizeMB"), 5.0);
    let audio = num(field(input, "audioKbps"), 96.0);
    let overhead = num(field(input, "overhead"), 0.9);
    let b = compute_bitrate(dur, mb, audio, overhead);
    format!(
        "{{\"targetSizeMB\":{},\"targetBytes\":{},\"durationSec\":{},\"totalKbps\":{},\"videoKbps\":{},\"videoBps\":{},\"audioKbps\":{},\"overhead\":{}}}",
        mb, b.target_bytes, b.duration_sec, b.total_kbps, b.video_kbps, b.video_bps, b.audio_kbps, overhead
    )
}

fn build_xml(project: &Value, preset_id: &str) -> String {
    let preset = find_preset(preset_id);
    let width = clamp(num(field(project, "width"), 1080.0), 16.0, 7680.0).round() as i64;
    let height = clamp(num(field(project, "height"), 1920.0), 16.0, 7680.0).round() as i64;
    let fps_in = num(field(project, "fps"), preset.fps as f64);
    let fps = clamp(fps_in, 1.0, 120.0).round() as i64;
    let layers: Vec<&Value> = match field(project, "layers").and_then(|v| v.as_array()) {
        Some(a) => a.iter().filter(|x| x.is_object()).collect(),
        None => Vec::new(),
    };
    let effects: Vec<&Value> = match field(project, "effects").and_then(|v| v.as_array()) {
        Some(a) => a.iter().filter(|x| x.is_object()).collect(),
        None => Vec::new(),
    };

    let mut max_end = 0.0_f64;
    for l in &layers {
        max_end = max_end.max(num(field(l, "end"), 0.0));
    }
    let duration_raw = num(field(project, "duration"), 0.0).max(max_end).max(1.0);
    let duration = (duration_raw * 1000.0).round() / 1000.0;
    let (audio_kbps, overhead) = if preset.id == "5mb" { (96.0, 0.88) } else { (128.0, 0.95) };
    let br = compute_bitrate(duration, if preset.target_mb > 0.0 { preset.target_mb } else { 5.0 }, audio_kbps, overhead);
    let target_bytes = if preset.id == "5mb" { br.target_bytes } else { 0 };
    let name = {
        let n = sfield(project, "name");
        if n.is_empty() { "Proyek Alight Motion".to_string() } else { n }
    };
    let bg_raw = sfield(project, "background");
    let bg = if bg_raw.starts_with('#') && (bg_raw.len() == 4 || bg_raw.len() == 7 || bg_raw.len() == 9) { bg_raw } else { "#000000".to_string() };

    let mut x = String::new();
    x.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    x.push_str("<alightmotion version=\"1.0\" generator=\"ChatNUS Alight Motion (Rust)\" format=\"chatnus-alight-xml\">\n");
    x.push_str(&format!(
        "  <project name=\"{}\" width=\"{}\" height=\"{}\" fps=\"{}\" duration=\"{}\" background=\"{}\">\n",
        esc(&name), width, height, fps, duration, esc(&bg)
    ));
    x.push_str(&format!(
        "    <preset id=\"{}\" name=\"{}\" targetSizeMB=\"{}\" targetBytes=\"{}\" videoBitrateKbps=\"{}\" videoBitrateBps=\"{}\" audioBitrateKbps=\"{}\" fps=\"{}\" container=\"{}\"{}{} />\n",
        preset.id, esc(preset.name),
        if preset.id == "5mb" { 5 } else { 0 },
        target_bytes, br.video_kbps, br.video_bps, br.audio_kbps, fps, esc(preset.container),
        if preset.aspect.is_some() { " aspect=\"" } else { "" },
        if let Some(a) = preset.aspect { format!("{}{}", esc(a), "\"") } else { String::new() }
    ));

    x.push_str(&format!("    <effects count=\"{}\">\n", effects.len()));
    for ef in &effects {
        let ty = {
            let t = sfield(ef, "type");
            if t.is_empty() { "vignette".to_string() } else { t }
        };
        x.push_str(&format!(
            "      <effect type=\"{}\" start=\"{}\" end=\"{}\" intensity=\"{}\" />\n",
            esc(&ty), num(field(ef, "start"), 0.0), num(field(ef, "end"), duration), num(field(ef, "intensity"), 0.5)
        ));
    }
    x.push_str("    </effects>\n");

    x.push_str(&format!("    <layers count=\"{}\">\n", layers.len()));
    for (idx, l) in layers.iter().enumerate() {
        let ty_raw = sfield(l, "type");
        let ty = if ty_raw.is_empty() { "video".to_string() } else { ty_raw };
        let start = num(field(l, "start"), 0.0).max(0.0);
        let mut end = num(field(l, "end"), duration).max(start + 0.05);
        if !end.is_finite() { end = start + 0.05; }
        let mut id = sfield(l, "id");
        if id.is_empty() { id = format!("layer_{}", idx); }
        let mut lname = sfield(l, "name");
        if lname.is_empty() { lname = format!("{} {}", ty, idx + 1); }

        let mut attrs = format!(
            "index=\"{}\" id=\"{}\" type=\"{}\" name=\"{}\" start=\"{}\" end=\"{}\" x=\"{}\" y=\"{}\" scale=\"{}\" rotation=\"{}\" opacity=\"{}\" visible=\"{}\"",
            idx, esc(&id), esc(&ty), esc(&lname), start, end,
            num(field(l, "x"), 50.0), num(field(l, "y"), 50.0),
            num(field(l, "scale"), 100.0), num(field(l, "rotation"), 0.0), num(field(l, "opacity"), 100.0),
            if matches!(field(l, "hidden"), Some(Value::Bool(true))) { "false" } else { "true" }
        );
        let anim = sfield(l, "anim");
        if !anim.is_empty() { attrs.push_str(&format!(" anim=\"{}\"", esc(&anim))); }
        let blend = sfield(l, "blend");
        if !blend.is_empty() && blend != "source-over" { attrs.push_str(&format!(" blend=\"{}\"", esc(&blend))); }
        x.push_str(&format!("      <layer {}>\n", attrs));

        if ty == "video" || ty == "audio" || ty == "image" {
            let mut fname = sfield(l, "fileName");
            if fname.is_empty() { fname = lname.clone(); }
            let fit_raw = sfield(l, "fit");
            let fit = if fit_raw.is_empty() { "cover".to_string() } else { fit_raw };
            x.push_str(&format!(
                "        <source file=\"{}\" trimStart=\"{}\" speed=\"{}\" volume=\"{}\" fit=\"{}\" w=\"{}\" h=\"{}\" />\n",
                esc(&fname), num(field(l, "trimStart"), 0.0), num(field(l, "speed"), 1.0),
                num(field(l, "volume"), 100.0), esc(&fit), num(field(l, "w"), 100.0), num(field(l, "h"), 100.0)
            ));
        }
        if ty == "text" {
            let fw_raw = sfield(l, "fontWeight");
            let fw = if fw_raw.is_empty() { "800".to_string() } else { fw_raw };
            let col_raw = sfield(l, "color");
            let col = if col_raw.is_empty() { "#ffffff".to_string() } else { col_raw };
            let align_raw = sfield(l, "align");
            let align = if align_raw.is_empty() { "center".to_string() } else { align_raw };
            x.push_str(&format!(
                "        <text content=\"{}\" fontSize=\"{}\" color=\"{}\" fontWeight=\"{}\" align=\"{}\" stroke=\"{}\" strokeWidth=\"{}\" background=\"{}\" letterSpacing=\"{}\" />\n",
                esc(&sfield(l, "text")), num(field(l, "fontSize"), 72.0), esc(&col), esc(&fw), esc(&align),
                esc(&sfield(l, "stroke")), num(field(l, "strokeWidth"), 0.0), esc(&sfield(l, "textBg")),
                num(field(l, "letterSpacing"), 0.0)
            ));
        }
        if ty == "shape" {
            let kind_raw = sfield(l, "shape");
            let kind = if kind_raw.is_empty() { "rect".to_string() } else { kind_raw };
            let fill_raw = sfield(l, "fill");
            let fill = if fill_raw.is_empty() { "#ff3b6b".to_string() } else { fill_raw };
            x.push_str(&format!(
                "        <shape kind=\"{}\" fill=\"{}\" stroke=\"{}\" strokeWidth=\"{}\" w=\"{}\" h=\"{}\" radius=\"{}\" />\n",
                esc(&kind), esc(&fill), esc(&sfield(l, "stroke")), num(field(l, "strokeWidth"), 0.0),
                num(field(l, "w"), 30.0), num(field(l, "h"), 30.0), num(field(l, "radius"), 12.0)
            ));
        }

        if let Some(f) = field(l, "filter") {
            if f.is_object() {
                let mut parts: Vec<String> = Vec::new();
                for k in ["brightness", "contrast", "saturate", "blur", "grayscale", "sepia", "hue"] {
                    if let Some(v) = field(f, k) {
                        if !v.is_null() {
                            let def = if matches!(k, "brightness" | "contrast" | "saturate") { 100.0 } else { 0.0 };
                            parts.push(format!("{}=\"{}\"", k, num(Some(v), def)));
                        }
                    }
                }
                if !parts.is_empty() {
                    x.push_str(&format!("        <filter {} />\n", parts.join(" ")));
                }
            }
        }

        let mut keyframe_count = 0usize;
        let mut kf_lines = String::new();
        if let Some(kfs) = field(l, "keyframes") {
            if let Value::Object(map) = kfs {
                for (prop, arr) in map {
                    if let Value::Array(items) = arr {
                        for kf in items {
                            if !kf.is_object() { continue; }
                            keyframe_count += 1;
                            let easing_raw = sfield(kf, "easing");
                            let easing = if easing_raw.is_empty() { "linear".to_string() } else { easing_raw };
                            kf_lines.push_str(&format!(
                                "          <keyframe prop=\"{}\" t=\"{}\" v=\"{}\" easing=\"{}\" />\n",
                                esc(prop), num(field(kf, "t"), 0.0), num(field(kf, "v"), 0.0), esc(&easing)
                            ));
                        }
                    }
                }
            }
        }
        x.push_str(&format!("        <keyframes count=\"{}\">\n{}        </keyframes>\n", keyframe_count, kf_lines));
        x.push_str("      </layer>\n");
    }
    x.push_str("    </layers>\n  </project>\n</alightmotion>\n");
    x
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let cmd = args.get(1).map(|s| s.as_str()).unwrap_or("xml");
    let mut preset_from_arg: Option<String> = None;
    let mut i = 2;
    while i < args.len() {
        if args[i] == "--preset" && i + 1 < args.len() {
            preset_from_arg = Some(args[i + 1].clone());
            i += 2;
        } else {
            i += 1;
        }
    }
    let mut input = String::new();
    if let Err(e) = io::stdin().read_to_string(&mut input) {
        eprintln!("gagal membaca stdin: {}", e);
        std::process::exit(1);
    }
    let parsed: Value = serde_json::from_str(if input.trim().is_empty() { "{}" } else { &input }).unwrap_or(Value::Null);

    match cmd {
        "bitrate" => println!("{}", cmd_bitrate(&parsed)),
        "version" | "--version" => println!("alight-motion-native 1.0.0"),
        _ => {
            // Dukung dua bentuk: {project, preset} atau objek proyek langsung.
            let (project, preset) = match field(&parsed, "project") {
                Some(p) if p.is_object() && field(&parsed, "layers").is_none() => {
                    let ps = sfield(&parsed, "preset");
                    (p, preset_from_arg.unwrap_or(ps))
                }
                _ => {
                    let ps = sfield(&parsed, "preset");
                    (&parsed, preset_from_arg.unwrap_or(ps))
                }
            };
            let pid = if preset.is_empty() { "5mb".to_string() } else { preset };
            print!("{}", build_xml(project, &pid));
        }
    }
}
