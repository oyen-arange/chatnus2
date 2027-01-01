use am_core::Document;
use am_core::model::*;
use std::path::{Path, PathBuf};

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

fn read(src: &[u8]) -> std::result::Result<(Scene, Vec<String>), ModelError> {
    read_project(&Document::parse(src).unwrap())
}

fn load(name: &str) -> Scene {
    let path = fixtures().join("anonymized/android/5.0.273.1028427").join(name);
    read(&std::fs::read(path).unwrap()).unwrap().0
}

/// Every fixture must load, and the model must read every attribute and element in it.
/// `raw/` (not committed) holds community projects and is checked when present.
#[test]
fn every_fixture_loads_with_nothing_unread() {
    let mut files = xml_files(&fixtures().join("anonymized"));
    files.extend(xml_files(&fixtures().join("generated")));
    assert!(files.len() >= 19, "expected the committed fixtures, found {}", files.len());
    files.extend(xml_files(&fixtures().join("raw")));
    eprintln!("model check: {} files", files.len());
    for f in files {
        let (_, unread) = read(&std::fs::read(&f).unwrap()).unwrap_or_else(|e| panic!("{}: {e}", f.display()));
        assert!(unread.is_empty(), "{}: unread {unread:?}", f.display());
    }
}

fn by_label<'a>(s: &'a Scene, label: &str) -> &'a SceneElement {
    s.elements.iter().find(|e| e.label == label).unwrap()
}

#[test]
fn transforms_sample_values() {
    let s = load("14-transforms.xml");
    assert_eq!((s.fphs, s.retime), (6000, Retime::Freeze));

    let kf3 = by_label(&s, "kf3");
    assert_eq!((kf3.start_time, kf3.end_time), (0, 2015));
    let loc = &kf3.transform.location;
    assert!(loc.keyed);
    assert_eq!(loc.keyframes.len(), 3);
    assert_eq!(loc.keyframes[1].t, 0.500248);
    assert_eq!(loc.keyframes[1].value, [540.0, 960.0, 0.0]);
    let fill = kf3.fill_color.keyframes[0].value;
    assert_eq!((fill.r, fill.a), (0xb2 as f32 / 255.0, 1.0));
    let ElementKind::Shape { live, properties, .. } = &kf3.kind else { panic!() };
    assert_eq!(live.as_deref(), Some("com.alightcreative.shapes.rect"));
    assert!(matches!(&properties[0].value, PropValue::Vec2(k) if k.keyframes[0].value == [100.0, 100.0]));

    assert_eq!(by_label(&s, "skewx20").transform.skew.keyframes[0].value, [0.349066, 0.0]);
    assert_eq!(by_label(&s, "opa50").transform.opacity.keyframes[0].value, 0.5);
    assert_eq!(by_label(&s, "rot45").transform.rotation.keyframes[0].value, -45.0);
}

#[test]
fn media_layers() {
    let video = &load("03-video.xml").elements[0];
    assert_eq!(video.fill_type, FillType::Media);
    assert_eq!((video.in_time, video.out_time), (0, 16875));
    assert!(video.fill_video.is_some());
    assert_eq!(video.media_fill_mode, MediaFillMode::Fill);

    let audio = &load("04-audio.xml").elements[0];
    assert_eq!(audio.kind, ElementKind::Audio);
    assert_eq!(audio.out_time, 1802);
    assert!(audio.src.is_some());
}

#[test]
fn groups_effects_text_and_ids() {
    let src = br##"<scene ffver="106" fps="29.97" bgcolor="#00000000">
        <shape id="5" startTime="0" endTime="1000"><path d="M 0.0 0.0L 10.0 0.0L 10.0 10.0Z" /></shape>
        <shape id="5" startTime="0" endTime="1000" blending="bogus" />
        <embedScene id="9" startTime="0" endTime="2000" outTime="1500">
          <effect id="com.alightcreative.effects.tile" hidden="true"><property name="offs" type="vec2"><kf t="0" v="1,1" e="elastic 0.25 1.0 0.5 1.0" /><kf t="1" v="2,2" /></property><property name="mode" type="int" value="2" /></effect>
          <scene retime="off"><text id="1" startTime="0" endTime="500" size="24.000000" align="center"><content>a &amp; b&#33;</content></text></scene>
        </embedScene>
        <bookmark t="100" /><bookmark t="100" a="2" />
      </scene>"##;
    let (s, unread) = read(src).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    assert_eq!((s.fphs, s.background.a), (2997, 0.0));
    assert_eq!(s.bookmarks, [(100, 2)]);
    assert_eq!(s.elements[1].id, 6, "repeated id is made unique");
    assert_eq!(s.elements[1].blending, "normal");
    let ElementKind::Shape { path, live: None, .. } = &s.elements[0].kind else { panic!() };
    assert_eq!((path[0].knots.len(), path[0].closed), (3, true));

    let g = &s.elements[2];
    assert_eq!((g.fill_type, g.out_time), (FillType::Intrinsic, 1500));
    let fx = &g.effects[0];
    assert!(fx.hidden);
    let PropValue::Vec2(offs) = &fx.properties[0].value else { panic!() };
    assert_eq!(offs.keyframes[0].easing, Easing::Elastic { step: 0.25, attack: 1.0, decay: 0.5, magnitude: 1.0 });
    assert_eq!(fx.properties[1].value, PropValue::Int(2));
    let ElementKind::Nested { scene, .. } = &g.kind else { panic!() };
    assert_eq!(scene.retime, Retime::Off);
    let ElementKind::Text(t) = &scene.elements[0].kind else { panic!() };
    assert_eq!((t.size, t.align, t.wrap_width, t.content.as_str()), (24.0, Align::Center, 512, "a & b!"));
}

#[test]
fn unknown_parts_are_reported_not_guessed() {
    let src = br##"<scene><shape id="1" startTime="0" endTime="9" future="x"><futureThing /></shape><mystery /></scene>"##;
    let (_, unread) = read(src).unwrap();
    assert_eq!(unread, ["scene/shape@future", "scene/shape/futureThing", "scene/mystery"]);
}

#[test]
fn imports_that_am_rejects_fail() {
    let cases: &[(&[u8], &str)] = &[
        (br##"<scene><shape id="1" endTime="9" /></scene>"##, "startTime missing"),
        (br##"<scene ffver="109" />"##, "upgrade failed"),
        (br##"<scene bgcolor="#zz" />"##, "bad color"),
        (br##"<scene><shape startTime="0" endTime="9"><transform><rotation value="1"><kf v="2" /></rotation></transform></shape></scene>"##, "both"),
        (br##"<scene><shape startTime="0" endTime="9"><transform><rotation><kf t="0" v="x" /></rotation></transform></shape></scene>"##, "bad keyframe value"),
        (br##"<scene><shape startTime="0" endTime="9"><glow /></shape></scene>"##, "glow"),
        (br##"<scene><shape startTime="0" endTime="9"><shadow direction="inside" /></shape></scene>"##, "cannot load"),
        (br##"<scene><shape startTime="0" endTime="9"><effect id="x"><property name="a" type="weird" /></effect></shape></scene>"##, "invalid type"),
        (br##"<scene><nullobj startTime="0" endTime="9"><transform><scale><animator type="v2d.sine" /></scale></transform></nullobj></scene>"##, "missing required"),
    ];
    for (src, want) in cases {
        let err = read(src).unwrap_err().to_string();
        assert!(err.contains(want), "{}: got `{err}`", String::from_utf8_lossy(src));
    }
    let err = read(cases[3].0).unwrap_err();
    assert_eq!(err.path, "scene/shape/transform/rotation");
}

/// What follows AM's header comment, where the writer must match AM byte for byte.
fn body(xml: &str) -> &str {
    &xml[xml.find("-->").expect("header comment") + 3..]
}

/// Files AM 5.0.273 exported come back byte for byte, header comment aside. `raw/` holds
/// more AM exports, including community projects, and is checked when present.
#[test]
fn writer_matches_am_exports() {
    let mut files = xml_files(&fixtures().join("anonymized/android/5.0.273.1028427"));
    assert!(!files.is_empty());
    files.extend(xml_files(&fixtures().join("raw")));
    let mut bad = Vec::new();
    for f in &files {
        let src = std::fs::read_to_string(f).unwrap();
        let out = write_project(&read(src.as_bytes()).unwrap().0);
        if body(&out) != body(&src) {
            let (a, b) = (body(&src), body(&out));
            let at = a.bytes().zip(b.bytes()).take_while(|(x, y)| x == y).count();
            let from = at.saturating_sub(120);
            bad.push(format!(
                "{}\n  AM:  {:?}\n  out: {:?}",
                f.display(),
                &a[from..(at + 80).min(a.len())],
                &b[from..(at + 80).min(b.len())]
            ));
        }
    }
    assert!(bad.is_empty(), "{} of {} differ:\n{}", bad.len(), files.len(), bad.join("\n"));
}

/// Writing what was read is stable, and reads back with nothing unknown, on every fixture.
#[test]
fn writer_round_trips_every_fixture() {
    let mut files = xml_files(&fixtures().join("anonymized"));
    files.extend(xml_files(&fixtures().join("generated")));
    files.extend(xml_files(&fixtures().join("raw")));
    for f in files {
        // A closed contour whose first knot has an out handle and no in handle gains a knot on
        // every write and read in AM too: toSVGPath always writes the closing segment, and
        // linkKnotEndsIfNeeded (CubicBSplineKt) drops that end knot only when both its handles
        // match the first knot's. These two Motive-made files have such a curve.
        if f.file_name().is_some_and(|n| n.to_string_lossy().starts_with("35-move-along-path")) {
            continue;
        }
        // AM reads its own `ZM` as an open contour, so a closed contour followed by another opens
        // on the first write and read; from then on the text is stable.
        let first = write_project(&read(&std::fs::read(&f).unwrap()).unwrap().0);
        let once = write_project(&read(first.as_bytes()).unwrap().0);
        let (scene, unread) = read(once.as_bytes()).unwrap_or_else(|e| panic!("{}: {e}", f.display()));
        assert!(unread.is_empty(), "{}: unread {unread:?}", f.display());
        assert_eq!(write_project(&scene), once, "{}", f.display());
    }
}

/// Parts no AM export in the fixtures uses. Their format comes from AM's serializer code only,
/// so this checks that they survive a write and read back unchanged. Inputs avoid what AM
/// itself loses: 8-bit colors, 2-decimal stroke points, and the extra knot AM's path reader
/// keeps when a closed contour's first knot has an out handle and the last segment is `L`.
#[test]
fn writer_round_trips_parts_missing_from_the_fixtures() {
    let src = r##"<scene title="t" width="100" height="100" bgcolor="#ff000000" fps="30" ffver="106">
  <shape id="1" startTime="0" endTime="1000" speed="2.0">
    <path>
      <contour exclude="true" d="M 0.0 0.0L 20.0 0.0C 20.0 10.0, 10.0 20.0, 0.0 20.0Z" />
      <contour closed="true">
        <knot><in value="-1.0,0.0" /><p><kf t="0.0" v="1.0,1.0" e="bounce 0.3 0.5" /><kf t="1.0" v="2.0,2.0" s="auto" /></p></knot>
        <knot><p value="5.0,5.0" /><out value="0.5,0.5" /></knot>
      </contour>
    </path>
    <border direction="outside" id="3"><color value="#ff00ff00" /><size value="2.0" /></border>
    <border direction="inside" enabled="false" />
  </shape>
  <drawing id="2" startTime="0" endTime="1000">
    <transform><rotation value="15.0"><animator type="float.sine.mult" frequency="1.5" low="-2.0" high="3.0" /></rotation></transform>
    <stroke color="#ff112233" width="4.0" type="brush" points="1.25,2.0,0.5;3.0,4.0,1.0" />
  </drawing>
  <camera id="3" startTime="0" endTime="1000" type="orthographic">
    <fov value="45.0" />
    <fog><near-z value="10.0" /></fog>
  </camera>
  <shape id="4" startTime="0" endTime="1000" s=".rect">
    <speedMap><kf t="0.0" v="1.0" /><kf t="1.0" v="3.0" e="reverse cubicBezier 0.1 0.2 0.3 0.4" /></speedMap>
    <effect id="x"><property name="q" type="quat" value="0.0,0.0,0.7,0.7" /><property name="s" type="string">a &amp; b
c</property></effect>
  </shape>
</scene>"##;
    let (scene, unread) = read(src.as_bytes()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let once = write_project(&scene);
    let (again, unread) = read(once.as_bytes()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    assert_eq!(again, scene);
    assert_eq!(write_project(&again), once);
    for part in [
        r#"ffver="108""#,
        r#"<animator type="float.sine.mult" frequency="1.5" high="3.0" low="-2.0" />"#,
        r#"points="1.25,2.00,0.50;3.00,4.00,1.00""#,
        r#"<kf t="0.000000" v="1.000000,1.000000" e="bounce 0.3 0.5" />"#,
        r#"<contour exclude="true" d="M 0.0 0.0L 20.0 0.0C 20.0 10.0, 10.0 20.0, 0.0 20.0L 0.0 0.0Z" />"#,
        "a &amp; b\nc</property>",
    ] {
        assert!(once.contains(part), "missing {part}\n{once}");
    }
}

#[test]
fn nested_scenes_retime_like_am() {
    use am_core::model::ElementKind;
    use am_core::model::eval::{Retimed, retime_nested};
    let group = |end: i32, retime: &str| {
        let src = format!(
            r#"<scene fps="30"><embedScene id="1" startTime="0" endTime="{end}"><scene fps="30" retime="{retime}"><shape id="2" startTime="0" endTime="2000" /></scene></embedScene></scene>"#
        );
        read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap().0.elements.remove(0)
    };
    let at = |e: &am_core::model::SceneElement, ms| {
        let ElementKind::Nested { scene, .. } = &e.kind else { panic!() };
        retime_nested(e, scene, ms, 3000)
    };
    // Off: the scene's own time. The frame rate is 16 times the parent's, times 2 here because
    // the group is twice as long as its scene.
    let off = group(4000, "off");
    assert_eq!(at(&off, 500), Retimed { fphs: 96000, frame: 480, render: true });
    assert_eq!(at(&off, 3500), Retimed { fphs: 96000, frame: 1919, render: true }, "held on the last ms");
    // Twice as long: the frame rate doubles; stretch spreads 1983 ms of scene over 3983 ms.
    assert_eq!(at(&group(4000, "stretch"), 2000), Retimed { fphs: 96000, frame: 948, render: true });
    // Loop: 2984 ms local time wraps at 1983 ms to 1001 ms; 2.5 times as long rounds up to 4.
    assert_eq!(at(&group(5000, "loop"), 3000), Retimed { fphs: 192000, frame: 1921, render: true });
    // Blank: nothing past the scene's end.
    assert!(!at(&group(4000, "blank"), 3000).render);
}
