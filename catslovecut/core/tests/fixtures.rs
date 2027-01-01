use am_core::Document;
use am_core::inspect::inspect;
use std::path::{Path, PathBuf};

const PROFILE: &str = "android/5.0.273.1028427";

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures")
}

fn xml_files(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return out;
    };
    for e in entries.flatten() {
        let p = e.path();
        if p.is_dir() {
            out.extend(xml_files(&p));
        } else if p.extension().is_some_and(|x| x == "xml") {
            out.push(p);
        }
    }
    out.sort();
    out
}

fn load(name: &str) -> Document {
    let bytes = std::fs::read(fixtures().join("anonymized").join(PROFILE).join(name)).unwrap();
    Document::parse(&bytes).unwrap()
}

#[test]
fn anonymized_fixtures_round_trip_byte_for_byte() {
    let files = xml_files(&fixtures().join("anonymized"));
    assert!(
        files.len() >= 10,
        "expected the committed fixtures, found {}",
        files.len()
    );
    for f in files {
        let bytes = std::fs::read(&f).unwrap();
        let doc = Document::parse(&bytes).unwrap_or_else(|e| panic!("{}: {e}", f.display()));
        assert!(
            doc.to_bytes() == bytes,
            "round trip changed {}",
            f.display()
        );
    }
}

/// Raw exports and community files are not committed; this checks them when present locally.
#[test]
fn local_raw_corpus_round_trips_when_present() {
    let files = xml_files(&fixtures().join("raw"));
    eprintln!("raw corpus: {} files", files.len());
    for f in files {
        let bytes = std::fs::read(&f).unwrap();
        let doc = Document::parse(&bytes).unwrap_or_else(|e| panic!("{}: {e}", f.display()));
        assert!(
            doc.to_bytes() == bytes,
            "round trip changed {}",
            f.display()
        );
        assert!(
            inspect(&doc).unknown_elements.is_empty(),
            "unknown elements in {}",
            f.display()
        );
    }
}

#[test]
fn empty_scene() {
    let i = inspect(&load("01-empty.xml"));
    assert_eq!(i.scene.title.as_deref(), Some("01-empty"));
    assert_eq!(i.scene.total_time.as_deref(), Some("0"));
    assert_eq!(i.scene.fps.as_deref(), Some("60"));
    assert_eq!(i.scene.amver.as_deref(), Some("1028427"));
    assert_eq!(i.scene.amplatform.as_deref(), Some("android"));
    assert!(i.layers.is_empty());
    assert!(i.unknown_elements.is_empty());
}

#[test]
fn image_and_audio_layers() {
    let img = inspect(&load("02-image.xml"));
    assert_eq!(img.layers.len(), 1);
    let l = &img.layers[0];
    assert_eq!(
        (l.kind.as_str(), l.label.as_deref()),
        ("shape", Some("image-01.jpg"))
    );
    assert_eq!(
        (l.start_time.as_deref(), l.end_time.as_deref()),
        (Some("0"), Some("2015"))
    );

    let aud = inspect(&load("04-audio.xml"));
    assert_eq!(aud.layers.len(), 1);
    assert_eq!(aud.layers[0].kind, "audio");
}

#[test]
fn transforms_sample() {
    let doc = load("14-transforms.xml");
    let i = inspect(&doc);
    let labels: Vec<_> = i.layers.iter().map(|l| l.label.clone().unwrap()).collect();
    assert_eq!(
        labels,
        [
            "control", "fillred", "kf3", "skewx20", "opa50", "rot45", "size100"
        ]
    );
    let kf3 = i
        .layers
        .iter()
        .find(|l| l.label.as_deref() == Some("kf3"))
        .unwrap();
    assert_eq!(kf3.keyframed, ["transform/location"]);
    assert!(
        i.layers
            .iter()
            .filter(|l| l.label.as_deref() != Some("kf3"))
            .all(|l| l.keyframed.is_empty())
    );

    let rot = doc
        .root()
        .unwrap()
        .elements()
        .find(|e| e.attr("label").as_deref() == Some("rot45"))
        .unwrap();
    let value = rot
        .child("transform")
        .and_then(|t| t.child("rotation"))
        .and_then(|r| r.attr("value"));
    assert_eq!(value.as_deref(), Some("-45.000000"));
}

#[test]
fn unknown_elements_are_counted_and_preserved() {
    let src =
        b"<scene title=\"t\"><shape id=\"1\"><futureThing a=\"b\" /></shape><mystery /></scene>";
    let doc = Document::parse(src).unwrap();
    let i = inspect(&doc);
    assert_eq!(i.unknown_elements.get("futureThing"), Some(&1));
    assert_eq!(i.unknown_elements.get("mystery"), Some(&1));
    assert_eq!(i.layers.len(), 1);
    assert_eq!(doc.to_bytes(), src.to_vec());
}

#[test]
fn groups_effects_and_effect_keyframes() {
    let src = br#"<scene><embedScene id="9" label="Group 1"><transform><location value="0,0,0" /></transform><effect id="com.alightcreative.effects.tile" locallyApplied="false"><property name="offs" type="vec2"><kf t="0" v="1,1" /></property></effect><scene><shape id="10" parent="9" /></scene></embedScene></scene>"#;
    let i = inspect(&Document::parse(src).unwrap());
    assert_eq!(i.layers.len(), 2);
    assert_eq!(i.layers[0].effects, ["com.alightcreative.effects.tile"]);
    assert_eq!(
        i.layers[0].keyframed,
        ["effect:com.alightcreative.effects.tile/offs"]
    );
    assert_eq!(
        (i.layers[1].group_depth, i.layers[1].parent.as_deref()),
        (1, Some("9"))
    );
}

#[test]
fn reexport_of_unchanged_project_has_only_volatile_changes() {
    use am_core::diff::diff;
    for (a, b, expected) in [
        ("01-empty.xml", "01-empty-reexport.xml", 2),
        ("02-image.xml", "02-image-reexport.xml", 3),
    ] {
        let c = diff(&load(a), &load(b));
        assert_eq!(c.len(), expected, "{a} vs {b}: {c:#?}");
        assert!(c.iter().all(|c| c.volatile.is_some()), "{a} vs {b}: {c:#?}");
    }
}

#[test]
fn adding_an_image_shows_media_and_layer() {
    use am_core::diff::{ChangeKind, diff};
    let c = diff(&load("01-empty.xml"), &load("02-image.xml"));
    let added: Vec<_> = c
        .iter()
        .filter(|c| c.kind == ChangeKind::ElementAdded)
        .map(|c| c.path.as_str())
        .collect();
    assert_eq!(added, ["scene/media", "scene/shape[id=1787713697455]"]);
    assert!(c.iter().any(|c| c.kind
        == ChangeKind::AttrChanged {
            name: "totalTime".into(),
            old: "0".into(),
            new: "2015".into()
        }));
}

/// exp-007: same project edited between exports, so every layer matches by id.
#[test]
fn edits_in_the_same_project_diff_cleanly() {
    use am_core::diff::{ChangeKind, diff};
    let real = |a, b| {
        diff(&load(a), &load(b))
            .into_iter()
            .filter(|c| c.volatile.is_none())
            .collect::<Vec<_>>()
    };
    let ab = real("14-transforms.xml", "14-transforms-a.xml");
    let paths: Vec<_> = ab.iter().map(|c| c.path.as_str()).collect();
    assert_eq!(
        paths,
        [
            "scene/shape[id=1787713697467]/transform/location/kf[time-order=1]",
            "scene/shape[id=1787713697467]/transform/location/kf[time-order=3]",
            "scene/shape[id=1787713697466]/transform/skew",
            "scene/shape[id=1787713697464]/transform/rotation",
        ]
    );
    let bc = real("14-transforms-a.xml", "14-transforms-b.xml");
    assert_eq!(bc.len(), 1);
    assert_eq!(
        bc[0].path,
        "scene/shape[id=1787713697467]/transform/location/kf[time-order=2]"
    );
    assert_eq!(
        bc[0].kind,
        ChangeKind::AttrAdded {
            name: "e".into(),
            value: "cubicBezier 0.42 0.0 0.58 1.0".into()
        }
    );
}

/// exp-009: Alight Motion imported our edited file and its re-export differs only in volatile values.
#[test]
fn generated_file_survives_import_and_reexport() {
    use am_core::diff::diff;
    let path = fixtures()
        .join("generated")
        .join(PROFILE)
        .join("15-import-test.xml");
    let bytes = std::fs::read(path).unwrap();
    let generated = Document::parse(&bytes).unwrap();
    assert!(generated.to_bytes() == bytes);
    let changes = diff(&generated, &load("15-import-test-reexport.xml"));
    assert_eq!(changes.len(), 2, "{changes:#?}");
    assert!(changes.iter().all(|c| c.volatile.is_some()), "{changes:#?}");
}

/// The generator reproduces the exp-009 file that Alight Motion imported, byte for byte.
#[test]
fn generator_reproduces_the_import_tested_file() {
    use am_core::edit::{Edit, apply};
    let source = std::fs::read(
        fixtures()
            .join("anonymized")
            .join(PROFILE)
            .join("14-transforms.xml"),
    )
    .unwrap();
    let out = apply(
        &source,
        &[
            Edit::SetSceneTitle("15-import-test".into()),
            Edit::SetShapeRotation {
                layer_id: "1787713697464".into(),
                xml_degrees: -90.0,
            },
        ],
    )
    .unwrap();
    let expected = std::fs::read(
        fixtures()
            .join("generated")
            .join(PROFILE)
            .join("15-import-test.xml"),
    )
    .unwrap();
    assert!(out == expected);
}

/// exp-010: the generator reproduces the multi-edit file Alight Motion imported, and the app's
/// re-export of it differs only in volatile values.
#[test]
fn generator_reproduces_exp010_file() {
    use am_core::diff::diff;
    use am_core::edit::{Edit, apply};
    let source = std::fs::read(
        fixtures()
            .join("anonymized")
            .join(PROFILE)
            .join("14-transforms.xml"),
    )
    .unwrap();
    let id = |s: &str| s.to_string();
    let out = apply(
        &source,
        &[
            Edit::SetSceneTitle("16-import-multi".into()),
            Edit::SetShapeLocation {
                layer_id: id("1787713697462"),
                x: 300.0,
                y: 500.0,
            },
            Edit::SetShapeOpacity {
                layer_id: id("1787713697465"),
                opacity: 0.2,
            },
            Edit::SetShapeFillColor {
                layer_id: id("1787713697468"),
                rgb: 0x0000ff,
            },
            Edit::SetShapeScale {
                layer_id: id("1787713697463"),
                x: 1.5,
                y: 0.5,
            },
            Edit::SetShapeSkew {
                layer_id: id("1787713697466"),
                x: std::f64::consts::FRAC_PI_6, // 30 degrees; written with six decimals as 0.523599
                y: 0.0,
            },
        ],
    )
    .unwrap();
    let expected = std::fs::read(
        fixtures()
            .join("generated")
            .join(PROFILE)
            .join("16-import-multi.xml"),
    )
    .unwrap();
    assert!(out == expected);
    let changes = diff(
        &Document::parse(&out).unwrap(),
        &load("16-import-multi-reexport.xml"),
    );
    assert_eq!(changes.len(), 2, "{changes:#?}");
    assert!(changes.iter().all(|c| c.volatile.is_some()));
}

/// exp-011: the generator adds missing transform elements exactly where and how Alight Motion
/// writes them, reproducing the imported file byte for byte.
#[test]
fn generator_reproduces_exp011_added_elements() {
    use am_core::diff::diff;
    use am_core::edit::{Edit, apply};
    let source = std::fs::read(
        fixtures()
            .join("anonymized")
            .join(PROFILE)
            .join("14-transforms.xml"),
    )
    .unwrap();
    let id = |s: &str| s.to_string();
    let out = apply(
        &source,
        &[
            Edit::SetSceneTitle("17-import-add".into()),
            Edit::SetShapeRotation {
                layer_id: id("1787713697462"),
                xml_degrees: -30.0,
            },
            Edit::SetShapeOpacity {
                layer_id: id("1787713697468"),
                opacity: 0.3,
            },
            Edit::SetShapeScale {
                layer_id: id("1787713697464"),
                x: 0.5,
                y: 0.5,
            },
            Edit::SetShapeSkew {
                layer_id: id("1787713697465"),
                x: 15f64.to_radians(),
                y: 0.0,
            },
            Edit::SetShapeOpacity {
                layer_id: id("1787713697466"),
                opacity: 0.7,
            },
            Edit::SetShapeRotation {
                layer_id: id("1787713697463"),
                xml_degrees: -60.0,
            },
        ],
    )
    .unwrap();
    let expected = std::fs::read(
        fixtures()
            .join("generated")
            .join(PROFILE)
            .join("17-import-add.xml"),
    )
    .unwrap();
    assert!(out == expected);
    let changes = diff(
        &Document::parse(&out).unwrap(),
        &load("17-import-add-reexport.xml"),
    );
    assert_eq!(changes.len(), 2, "{changes:#?}");
    assert!(changes.iter().all(|c| c.volatile.is_some()));
}
