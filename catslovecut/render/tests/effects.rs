use am_render::effects;
use std::path::Path;

/// Every fragment shader AM ships, with its group's vertex shader, must translate and pass naga
/// validation.
#[test]
fn asset_shaders_compile() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets/effects");
    if !dir.exists() {
        eprintln!("skipped: {} not found", dir.display());
        return;
    }
    let defs = effects::load(&dir).unwrap();
    assert_eq!(defs.len(), 315);
    let (mut ok, mut failed) = (0, Vec::new());
    let mut ids: Vec<_> = defs.keys().collect();
    ids.sort();
    for id in ids {
        let def = &defs[id];
        for (&g, grp) in &def.groups {
            if grp.fragment.is_none() {
                continue;
            }
            match effects::compile(def, g) {
                Ok(_) => ok += 1,
                Err(e) => failed.push(format!("{id}#{g}: {e}")),
            }
        }
    }
    for f in &failed {
        println!("{f}");
    }
    println!("compiled {ok}, failed {}", failed.len());
    assert!(failed.is_empty());
}
