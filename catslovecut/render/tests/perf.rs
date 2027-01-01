//! Per-effect cost sweep (re/notes/effect-perf.md). Ignored: it takes minutes and only prints.
//! `cargo test --release --test perf -- --ignored --nocapture`; `MOTIVE_ASSETS` points at AM's
//! extracted assets (default re/extracted/assets), `MOTIVE_PERF_FRAMES` sets frames per effect.
use am_core::Document;
use am_core::model::read_project;
use am_render::{Renderer, effects, shapes::Assets};
use std::path::PathBuf;
use std::time::Instant;

fn scene(fx: &str, w: u32, h: u32) -> am_core::model::Scene {
    // One full-frame gradient rect, the usual case of an effect on a picture or video layer.
    let src = format!(
        r##"<scene width="{w}" height="{h}" fps="30" bgcolor="#ff202020"><shape id="1" startTime="0" endTime="2000" fillType="gradient" s=".rect">
          <transform><location value="{cx}.0,{cy}.0,0.0" /></transform><property name="size" type="vec2" value="{w}.0,{h}.0" />
          <gradient type="linear" startColor="#ffe53935" endColor="#ff1e88e5" start="0.0,0.0" end="1.0,1.0" />{fx}</shape></scene>"##,
        cx = w / 2,
        cy = h / 2
    );
    read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap().0
}

fn median(mut v: Vec<f64>) -> f64 {
    v.sort_by(|a, b| a.total_cmp(b));
    v[v.len() / 2]
}

#[test]
#[ignore]
fn effect_cost_sweep() {
    let dir = std::env::var("MOTIVE_ASSETS").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets"));
    let assets = Assets::load(&dir).unwrap();
    let frames: usize = std::env::var("MOTIVE_PERF_FRAMES").ok().and_then(|s| s.parse().ok()).unwrap_or(9);
    let (w, h) = (1080, 1920);
    let r = Renderer::new().unwrap();
    let ms = |t: Instant| t.elapsed().as_secs_f64() * 1000.0;
    let mut ids: Vec<&String> = assets.effects.keys().collect();
    ids.sort();
    let base = (scene("", w, h), scene("", 16, 16));
    for _ in 0..3 {
        r.render(&base.0, &assets, 500).unwrap();
        r.render(&base.1, &assets, 500).unwrap();
    }
    println!("id\tpath\tgroups\tpasses\titer\tloops\tsamples\tnaga_ms\tbuild_ms\tgpu_ms\tcpu_ms\tskipped");
    for id in ids {
        let def = &assets.effects[id];
        let frag: String = def.groups.values().filter_map(|g| g.fragment.clone()).collect();
        let path = match (def.groups.is_empty(), def.scripts.is_empty(), def.external.is_empty()) {
            (_, _, false) => "external",
            (true, true, true) => "app",
            (true, false, _) => "js",
            (false, true, _) => "glsl",
            (false, false, _) => "glsl+js",
        };
        let iter = match &def.iterations {
            Some(effects::Iterations::Count(n)) => n.to_string(),
            Some(effects::Iterations::Param(p)) => p.clone(),
            None => "-".into(),
        };
        let t = Instant::now();
        for &g in def.groups.keys() {
            let _ = effects::compile(def, g);
        }
        let naga = ms(t);
        let fx = format!(r#"<effect id="{id}" />"#);
        let (big, small) = (scene(&fx, w, h), scene(&fx, 16, 16));
        // First frame: naga translation plus the driver's pipeline build, on top of a warm frame.
        let t = Instant::now();
        let f = r.render(&big, &assets, 500).unwrap();
        let first = ms(t);
        // Each effect frame is paired with a plain frame just before it, so clock changes cancel.
        let (mut gpu, mut cpu, mut full) = (Vec::new(), Vec::new(), Vec::new());
        for i in 0..frames {
            let at = 400 + 10 * i as i64;
            let t = Instant::now();
            r.render(&base.0, &assets, at).unwrap();
            let b = ms(t);
            let t = Instant::now();
            r.render(&big, &assets, at).unwrap();
            full.push(ms(t));
            gpu.push(ms(t) - b);
            let t = Instant::now();
            r.render(&base.1, &assets, at).unwrap();
            let b = ms(t);
            let t = Instant::now();
            r.render(&small, &assets, at).unwrap();
            cpu.push(ms(t) - b);
        }
        let (gpu, cpu) = (median(gpu), median(cpu));
        let warm = median(full);
        println!(
            "{id}\t{path}\t{}\t{}\t{iter}\t{}\t{}\t{naga:.1}\t{:.1}\t{gpu:.2}\t{cpu:.2}\t{}",
            def.groups.len(),
            def.passes.len(),
            frag.matches("for").count(),
            frag.matches("texture2D").count(),
            first - warm,
            f.skipped.join("; ")
        );
    }
}

/// First-use hitch of effects that come on screen after opening (at 1 s), cold and after
/// `Renderer::warm` (re/notes/effect-perf.md).
#[test]
#[ignore]
fn warm_first_use_hitch() {
    let dir = std::env::var("MOTIVE_ASSETS").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets"));
    let assets = Assets::load(&dir).unwrap();
    let ids = ["effects.grunge", "effects.bumpmap", "effects.extrude", "effect.glass2", "effects.longshadow", "effects.volumetricclouds", "effects.gaussianblur", "effects.motionblur4"];
    let layers: String = ids
        .iter()
        .enumerate()
        .map(|(i, id)| {
            format!(
                r##"<shape id="{n}" startTime="1000" endTime="3000" fillType="color" s=".rect"><transform><location value="540.0,960.0,0.0" /></transform>
                  <property name="size" type="vec2" value="400.0,400.0" /><effect id="com.alightcreative.{id}" /></shape>"##,
                n = i + 1
            )
        })
        .collect();
    let src = format!(r##"<scene width="1080" height="1920" fps="30" bgcolor="#ff202020">{layers}</scene>"##);
    let scene = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap().0;
    let ms = |t: Instant| t.elapsed().as_secs_f64() * 1000.0;
    for warm in [false, true, false, true] {
        let r = Renderer::new().unwrap();
        r.render(&scene, &assets, 0).unwrap();
        let t = Instant::now();
        if warm {
            r.warm(&scene, &assets);
            while !r.warmed() {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
        }
        let warming = ms(t);
        let t = Instant::now();
        r.render(&scene, &assets, 1000).unwrap();
        let first = ms(t);
        let t = Instant::now();
        r.render(&scene, &assets, 1033).unwrap();
        println!("warm {warm}: warm-up {warming:.0} ms (in the background), first frame at 1 s {first:.0} ms, next {:.0} ms", ms(t));
    }
}
