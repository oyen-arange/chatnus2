use am_core::Document;
use am_core::model::read_project;
use am_render::export::{Options, export};
use am_render::{Renderer, shapes::Assets};
use std::path::Path;

/// AM's extracted assets live in the git-ignored `re/` folder; without them this test is skipped.
fn assets() -> Option<Assets> {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets");
    if !dir.exists() {
        eprintln!("skipped: {} not found", dir.display());
        return None;
    }
    Some(Assets::load(&dir).unwrap())
}

#[test]
fn shapes_colors_opacity_and_keyframes() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="200" height="100" fps="30" bgcolor="#ff0000ff">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,50.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="20.0,20.0" />
      </shape>
      <shape id="2" startTime="0" endTime="1000" fillType="color">
        <transform><location value="150.0,50.0,0.0" /><opacity value="0.5" /></transform>
        <fillColor value="#ff00ff00" />
        <path d="M 0.0 -20.0L 20.0 20.0L -20.0 20.0L 0.0 -20.0Z" />
      </shape>
      <shape id="3" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location><kf t="0" v="10.0,90.0,0.0" /><kf t="1" v="190.0,90.0,0.0" /></location></transform>
        <property name="size" type="vec2" value="5.0,5.0" />
      </shape>
      <shape id="4" startTime="0" endTime="1000" hidden="true" s=".rect"><transform><location value="100.0,20.0,0.0" /></transform></shape>
      <shape id="5" startTime="600" endTime="1000" s=".rect"><transform><location value="100.0,40.0,0.0" /></transform></shape>
    </scene>"##;
    let (scene, unread) = read_project(&Document::parse(src).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 500).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);

    assert_eq!(f.pixel(50, 50), [255, 0, 0, 255], "live rect, red");
    assert_eq!(f.pixel(75, 50), [0, 0, 255, 255], "outside the rect (half size 20)");
    let tri = f.pixel(150, 60);
    assert!(tri[1].abs_diff(128) <= 1 && tri[2].abs_diff(127) <= 1, "50% green over blue: {tri:?}");
    assert_eq!(f.pixel(100, 90), [255, 255, 255, 255], "keyframed rect halfway, default white fill");
    assert_eq!(f.pixel(100, 20), [0, 0, 255, 255], "hidden layer");
    assert_eq!(f.pixel(100, 40), [0, 0, 255, 255], "layer not started yet");
}

#[test]
fn shader_effects_run() {
    let Some(assets) = assets() else { return };
    // Blue background. Bottom: a 20x20-bounds path whose top-left quadrant is green (the tiny
    // bottom-right square only widens the bounds), tiled over the frame. Middle: a red square
    // inverted except red, so white. Top: a red square lifted (fill 0), so it shows what is below.
    let src = br##"<scene width="200" height="100" fps="30" bgcolor="#ff0000ff">
      <shape id="1" startTime="0" endTime="1000" fillType="color">
        <transform><location value="150.0,50.0,0.0" /></transform>
        <fillColor value="#ff00ff00" />
        <path d="M -10.0 -10.0L 0.0 -10.0L 0.0 0.0L -10.0 0.0ZM 9.0 9.0L 10.0 9.0L 10.0 10.0L 9.0 10.0Z" />
        <effect id="com.alightcreative.effects.tile" />
      </shape>
      <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,50.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="20.0,20.0" />
        <effect id="com.alightcreative.effects.invert"><property name="invertRed" type="bool" value="false" /></effect>
      </shape>
      <shape id="3" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="105.0,85.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="6.0,6.0" />
        <effect id="com.alightcreative.effects.lift" />
      </shape>
    </scene>"##;
    let (scene, unread) = read_project(&Document::parse(src).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 500).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    // Tiles repeat every 20 px from x = 140, y = 40; each tile's top-left quadrant is green.
    assert_eq!(f.pixel(5, 5), [0, 255, 0, 255], "tile, top-left quadrant");
    assert_eq!(f.pixel(5, 15), [0, 0, 255, 255], "tile, bottom-left quadrant is empty (y not flipped)");
    assert_eq!(f.pixel(15, 5), [0, 0, 255, 255], "tile, top-right quadrant is empty");
    assert_eq!(f.pixel(50, 50), [255, 255, 255, 255], "invert with red off");
    assert_eq!(f.pixel(105, 85), [0, 255, 0, 255], "lift shows the tiles below, not its red");
}

#[test]
fn effect_scripts_move_layers_and_pick_shader_groups() {
    let Some(assets) = assets() else { return };
    // Both squares carry Motion Blur, whose script enables its position-blur shader only while
    // the layer moves. The top one also oscillates along x (2 Hz, 25 px); at 250 ms it is back at
    // its keyframed spot but moving about 10 px per frame, so its edges blur. The bottom one is
    // still, so its script turns every shader group off and its edges stay sharp.
    let src = br##"<scene width="200" height="100" fps="30" bgcolor="#ff000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,30.0,0.0" /></transform>
        <fillColor value="#ffffffff" />
        <property name="size" type="vec2" value="10.0,10.0" />
        <effect id="com.alightcreative.effects.oscillate3"><property name="angle" type="float" value="0.0" /></effect>
        <effect id="com.alightcreative.effects.motionblur4" />
      </shape>
      <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,70.0,0.0" /></transform>
        <fillColor value="#ffffffff" />
        <property name="size" type="vec2" value="10.0,10.0" />
        <effect id="com.alightcreative.effects.motionblur4" />
      </shape>
    </scene>"##;
    let (scene, unread) = read_project(&Document::parse(src).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let r = Renderer::new().unwrap();
    let f = r.render(&scene, &assets, 250).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let blurred = f.pixel(62, 30)[0];
    assert!((20..235).contains(&blurred), "moving edge is blurred: {blurred}");
    assert_eq!(f.pixel(50, 30), [255, 255, 255, 255], "moving square's middle");
    assert_eq!(f.pixel(59, 70), [255, 255, 255, 255], "still square, inside its edge");
    assert_eq!(f.pixel(61, 70), [0, 0, 0, 255], "still square, outside its edge");
    // At 125 ms the oscillation peaks: 25 px to the right, and momentarily still.
    let f = r.render(&scene, &assets, 125).unwrap();
    assert_eq!(f.pixel(80, 30), [255, 255, 255, 255], "moved right by 25 px");
    assert_eq!(f.pixel(45, 30), [0, 0, 0, 255], "no longer at its keyframed spot");
}

#[test]
fn blend_modes_and_clipping_masks() {
    let Some(assets) = assets() else { return };
    let rect = |id: u32, attrs: &str, x: f32, half_w: f32, color: &str, opacity: &str| {
        format!(
            r##"<shape id="{id}" startTime="0" endTime="1000" fillType="color" s=".rect" {attrs}>
              <transform><location value="{x},20.0,0.0" /><opacity value="{opacity}" /></transform>
              <fillColor value="{color}" /><property name="size" type="vec2" value="{half_w},20.0" /></shape>"##
        )
    };
    let src = [
        r##"<scene width="100" height="40" fps="30" bgcolor="#ff000000">"##.to_owned(),
        rect(1, "", 50.0, 50.0, "#ff808080", "1.0"),
        rect(2, r#"blending="screen""#, 15.0, 5.0, "#ff404040", "1.0"),
        rect(3, r#"blending="linear-dodge""#, 35.0, 5.0, "#ff404040", "1.0"),
        // A blended layer without shader effects gets its opacity twice, as AM's code does.
        rect(4, r#"blending="screen""#, 50.0, 5.0, "#ffffffff", "0.5"),
        rect(5, "", 70.0, 10.0, "#ffffffff", "1.0"),
        rect(6, r#"clippingMask="true""#, 80.0, 10.0, "#ffff0000", "1.0"),
        "</scene>".to_owned(),
    ]
    .concat();
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let near = |x, want: [u8; 3]| {
        let p = f.pixel(x, 20);
        assert!((0..3).all(|c| p[c].abs_diff(want[c]) <= 1), "x={x}: {p:?}, want {want:?}");
    };
    near(5, [128, 128, 128]);
    near(15, [160, 160, 160]); // screen: 1 - (1 - 0.502)(1 - 0.251)
    near(35, [192, 192, 192]); // linear dodge: 0.502 + 0.251
    near(50, [160, 160, 160]); // screen with white at 0.5 x 0.5
    near(65, [255, 255, 255]); // clip base, outside the clipped layer
    near(75, [255, 0, 0]); // clipped layer over its base
    near(85, [128, 128, 128]); // clipped layer outside its base: not drawn
}

#[test]
fn media_fill_modes() {
    let Some(assets) = assets() else { return };
    // A 40x10 image: green, red, blue, green in 10-pixel columns.
    let dir = std::env::temp_dir().join(format!("am-render-media-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut px = Vec::new();
    for _ in 0..10 {
        for x in 0..40 {
            px.extend_from_slice(match x / 10 {
                0 | 3 => &[0, 255, 0, 255],
                1 => &[255, 0, 0, 255],
                _ => &[0, 0, 255, 255],
            });
        }
    }
    let file = std::fs::File::create(dir.join("strip.png")).unwrap();
    let mut enc = png::Encoder::new(file, 40, 10);
    enc.set_color(png::ColorType::Rgba);
    enc.write_header().unwrap().write_image_data(&px).unwrap();

    let mut r = Renderer::new().unwrap();
    r.media_dir = Some(dir.clone());
    let render = |mode: &str, image: &str| {
        let src = format!(
            r##"<scene width="40" height="40" fps="30" bgcolor="#ff000000">
              <shape id="1" startTime="0" endTime="1000" fillType="media" fillImage="{image}" mediaFillMode="{mode}" s=".rect">
                <transform><location value="20.0,20.0,0.0" /></transform>
                <property name="size" type="vec2" value="20.0,20.0" /></shape></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        r.render(&scene, &assets, 0).unwrap()
    };
    const G: [u8; 4] = [0, 255, 0, 255];
    const R: [u8; 4] = [255, 0, 0, 255];
    const B: [u8; 4] = [0, 0, 255, 255];
    const BLACK: [u8; 4] = [0, 0, 0, 255];
    // The whole image over the 40x40 square.
    let f = render("stretch", "am:strip.png");
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    assert_eq!([f.pixel(3, 3), f.pixel(15, 36), f.pixel(25, 20)], [G, R, B]);
    // Cropped to the middle half of its width, so the green columns fall outside.
    let f = render("fill", "am:strip.png");
    assert_eq!([f.pixel(3, 3), f.pixel(36, 36)], [R, B]);
    // Shrunk to 40x10 in the middle; the rest stays empty.
    let f = render("fit", "amproj:strip.png");
    assert_eq!([f.pixel(3, 20), f.pixel(15, 20), f.pixel(15, 12), f.pixel(15, 28)], [G, R, BLACK, BLACK]);
    let f = render("fill", "content://media/external/images/media/1");
    assert_eq!(f.skipped, ["shape ``: image content://media/external/images/media/1 not found"]);
    assert_eq!(f.pixel(20, 20), BLACK);
    // Text paints the image through its glyph outlines, stretched over the glyphs' bounds: the
    // columns run green, red, blue, green from the first letter to the last.
    let src = r##"<scene width="200" height="60" fps="30" bgcolor="#ff000000">
      <text id="1" startTime="0" endTime="1000" fillType="media" fillImage="am:strip.png" mediaFillMode="stretch" size="30.0" font="" wrapWidth="900" align="center">
        <transform><location value="100.0,30.0,0.0" /></transform><content>IIIIIIII</content></text></scene>"##;
    let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    let f = r.render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let row: Vec<[u8; 4]> = (0..200).map(|x| f.pixel(x, 30)).filter(|p| *p != BLACK).collect();
    let mut runs = row.clone();
    runs.dedup();
    assert_eq!(runs.first(), Some(&G), "{runs:?}");
    assert!(runs.contains(&R) && runs.contains(&B) && runs.last() == Some(&G), "{runs:?}");
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn unsupported_parts_are_reported() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="10" height="10">
      <shape id="1" startTime="0" endTime="9" fillType="intrinsic" s=".rect" />
      <shape id="2" startTime="0" endTime="9" s=".rect" blending="mask">
        <effect id="com.alightcreative.effects.blur" />
        <effect id="com.alightcreative.effects.drawing.stroketaper" />
        <effect id="com.alightcreative.effect.growparts" />
      </shape>
      <text id="3" startTime="0" endTime="9" label="hello" fillType="color" font="imported?name=missing.ttf"><content>hi</content></text>
    </scene>"##;
    let (scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert_eq!(
        f.skipped,
        [
            "shape ``: Intrinsic fill",
            "shape ``: effect com.alightcreative.effects.blur: not in assets",
            "shape ``: effect com.alightcreative.effects.drawing.stroketaper: app-code effect, not run yet",
            "shape ``: effect com.alightcreative.effect.growparts: built-in script com.alightcreative.script.growparts, not run yet",
        ]
    );
}

/// A font that is not loaded draws in Roboto, as AM's null typeface falls back to Android's
/// default, instead of the text going missing.
#[test]
fn text_in_a_missing_font_falls_back_to_roboto() {
    let Some(assets) = assets() else { return };
    if !assets.fonts.contains_key("Roboto-400.ttf") {
        return;
    }
    let frame = |font: &str| {
        let src = format!(
            r##"<scene width="200" height="100" fps="30" bgcolor="#ff000000">
              <text id="1" startTime="0" endTime="1000" fillType="color" size="10" font="{font}" wrapWidth="200" align="center">
                <transform><location value="100.0,50.0,0.0" /></transform>
                <fillColor value="#ffffffff" /><content>Hello</content></text></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        Renderer::new().unwrap().render(&scene, &assets, 0).unwrap()
    };
    let (missing, roboto) = (frame("googlefonts?name=Nope&amp;weight=400"), frame(""));
    assert!(missing.skipped.is_empty(), "{:?}", missing.skipped);
    assert!(roboto.rgba.chunks(4).any(|p| p[0] > 128), "Roboto draws");
    assert_eq!(missing.rgba, roboto.rgba);
}

/// AM runs these with V8; every asset script must also run under QuickJS with default parameters.
#[test]
fn every_asset_script_runs() {
    let Some(assets) = assets() else { return };
    let mut ids: Vec<&String> = assets.effects.iter().filter(|(_, d)| !d.scripts.is_empty()).map(|(id, _)| id).collect();
    ids.sort();
    let r = Renderer::new().unwrap();
    let mut failed = Vec::new();
    for id in &ids {
        let src = format!(
            r##"<scene width="64" height="64" fps="30"><shape id="1" startTime="0" endTime="2000" fillType="color" s=".rect">
              <transform><location value="32.0,32.0,0.0" /></transform><effect id="{id}" /></shape></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        let f = r.render(&scene, &assets, 500).unwrap();
        failed.extend(f.skipped.into_iter().filter(|s| s.contains("script failed")));
    }
    assert_eq!(ids.len(), 38);
    assert!(failed.is_empty(), "{failed:#?}");
}

#[test]
fn viewer_aligns_layers_by_their_rendered_bounds() {
    use am_render::ffi::*;
    use std::ffi::{CStr, CString};
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets");
    if !dir.exists() {
        return;
    }
    let json = |p: *mut std::ffi::c_char| unsafe {
        let v: serde_json::Value = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
        am_render_string_free(p);
        v
    };
    // Two 10x10 rects at x 20 and 50; a null has no bounds and stays put.
    let src = br##"<scene width="100" height="100" fps="30" bgcolor="#ff000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="20.0,30.0,0.0" /></transform><property name="size" type="vec2" value="10.0,10.0" /></shape>
      <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,70.0,0.0" /></transform><property name="size" type="vec2" value="10.0,10.0" /></shape>
      <nullobj id="3" startTime="0" endTime="1000"><transform><location value="90.0,90.0,0.0" /></transform></nullobj></scene>"##;
    let assets = CString::new(dir.to_str().unwrap()).unwrap();
    let mut viewer = std::ptr::null_mut();
    assert_eq!(json(unsafe { am_viewer_open(src.as_ptr(), src.len(), assets.as_ptr(), std::ptr::null(), &mut viewer) })["ok"], true);
    let apply = |op: &str| json(unsafe { am_viewer_apply(viewer, CString::new(op).unwrap().as_ptr()) });
    let s = apply(r#"{"op":"align","paths":[[1],[2],[3]],"action":"left","ms":0}"#);
    assert_eq!((s["ok"].clone(), s["can_undo"].clone()), (true.into(), true.into()), "{s}");
    let xml = json(unsafe { am_viewer_save(viewer) })["xml"].as_str().unwrap().to_owned();
    assert_eq!(xml.matches(r#"<location value="20.000000,"#).count(), 2, "{xml}");
    assert!(xml.contains(r#"<location value="90.000000,90.000000,0.000000" />"#), "the null stays: {xml}");
    // Aligned already: no edit and no second undo step.
    json(unsafe { am_viewer_undo(viewer, false) });
    apply(r#"{"op":"align","paths":[[1],[2],[3]],"action":"left","ms":0}"#);
    let s = apply(r#"{"op":"align","paths":[[1],[2]],"action":"left","ms":0}"#);
    assert_eq!(s["ok"], true);
    json(unsafe { am_viewer_undo(viewer, false) });
    assert_eq!(json(unsafe { am_viewer_undo(viewer, false) })["changed"], false, "one undo step only");
    unsafe { am_viewer_close(viewer) };
}

#[test]
fn viewer_measures_a_layer_scaled_to_nothing() {
    use am_render::ffi::*;
    use std::ffi::{CStr, CString};
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets");
    if !dir.exists() {
        return;
    }
    let json = |p: *mut std::ffi::c_char| unsafe {
        let v: serde_json::Value = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
        am_render_string_free(p);
        v
    };
    // 200x100 at scale 1.
    let src = br##"<scene width="1080" height="1080" fps="30" bgcolor="#ff000000"><shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
      <transform><location value="540.0,540.0,0.0" /></transform><property name="size" type="vec2" value="100.0,50.0" /></shape></scene>"##;
    let assets = CString::new(dir.to_str().unwrap()).unwrap();
    let mut viewer = std::ptr::null_mut();
    assert_eq!(json(unsafe { am_viewer_open(src.as_ptr(), src.len(), assets.as_ptr(), std::ptr::null(), &mut viewer) })["ok"], true);
    let path = CString::new("[1]").unwrap();
    let unit = |scale: &str| {
        let op = CString::new(format!(r#"{{"op":"set_value","path":[1],"prop":"scale","value":[{scale}]}}"#)).unwrap();
        assert_eq!(json(unsafe { am_viewer_apply(viewer, op.as_ptr()) })["ok"], true);
        json(unsafe { am_viewer_bounds(viewer, path.as_ptr(), 0) })["unit"].clone()
    };
    assert_eq!(unit("0.5,0.5"), serde_json::Value::Null);
    assert_eq!(unit("0,0"), serde_json::json!([1.0, 1.0, 200.0, 100.0]));
    // The sides keep their proportion while there is one, and a side with a size keeps it.
    assert_eq!(unit("0.0000001,-0.0000002"), serde_json::json!([0.5, -1.0, 100.0, 100.0]));
    assert_eq!(unit("0,3"), serde_json::json!([1.0, 3.0, 200.0, 300.0]));
    unsafe { am_viewer_close(viewer) };
}

#[test]
fn viewer_drags_a_shape_handle() {
    use am_render::ffi::*;
    use std::ffi::{CStr, CString};
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets");
    if !dir.exists() {
        return;
    }
    let json = |p: *mut std::ffi::c_char| unsafe {
        let v: serde_json::Value = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
        am_render_string_free(p);
        v
    };
    let src = br##"<scene width="100" height="100" fps="30" bgcolor="#ff000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,50.0,0.0" /></transform><property name="size" type="vec2" value="20.0,20.0" /></shape></scene>"##;
    let assets = CString::new(dir.to_str().unwrap()).unwrap();
    let mut viewer = std::ptr::null_mut();
    assert_eq!(json(unsafe { am_viewer_open(src.as_ptr(), src.len(), assets.as_ptr(), std::ptr::null(), &mut viewer) })["ok"], true);
    let apply = |op: &str| json(unsafe { am_viewer_apply(viewer, CString::new(op).unwrap().as_ptr()) });
    // The west handle (1) 10 px left, from the edge: half the width more, and the layer follows
    // so the east edge stays at 60.
    let s = apply(r#"{"op":"drag_handle","path":[1],"handle":1,"from":[40,50],"to":[30,50],"ms":0,"t":0,"lock":false,"from_center":false}"#);
    assert_eq!(s["ok"], true, "{s}");
    let xml = json(unsafe { am_viewer_save(viewer) })["xml"].as_str().unwrap().to_owned();
    assert!(xml.contains(r#"value="25.000000,20.000000""#), "{xml}");
    assert!(xml.contains(r#"<location value="45.000000,50.000000,0.000000" />"#), "{xml}");
    assert_eq!(apply(r#"{"op":"drag_handle","path":[1],"handle":99,"from":[0,0],"to":[1,1],"ms":0,"t":0,"lock":false,"from_center":false}"#)["ok"], false);
    unsafe { am_viewer_close(viewer) };
}

#[test]
fn viewer_c_abi_opens_renders_and_edits() {
    use am_render::ffi::*;
    use std::ffi::{CStr, CString};
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../re/extracted/assets");
    if !dir.exists() {
        return;
    }
    let json = |p: *mut std::ffi::c_char| unsafe {
        let v: serde_json::Value = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
        am_render_string_free(p);
        v
    };
    let src = br##"<scene width="4" height="2" fps="30" bgcolor="#ff0000ff">
      <shape id="1" startTime="0" endTime="500" fillType="color" s=".rect">
        <transform><location value="1.0,1.0,0.0" /></transform>
        <fillColor value="#ffff0000" /><property name="size" type="vec2" value="1.0,1.0" /></shape>
      <text id="2" startTime="0" endTime="800" fillType="none"><content>x</content></text></scene>"##;
    let assets = CString::new(dir.to_str().unwrap()).unwrap();
    let mut viewer = std::ptr::null_mut();
    let info = json(unsafe { am_viewer_open(src.as_ptr(), src.len(), assets.as_ptr(), std::ptr::null(), &mut viewer) });
    assert_eq!(info["ok"], true, "{info}");
    assert_eq!((info["width"].as_i64(), info["height"].as_i64(), info["duration_ms"].as_i64()), (Some(4), Some(2), Some(800)));
    let mut rgba = vec![0u8; 4 * 2 * 4];
    let r = json(unsafe { am_viewer_render(viewer, 100, 4, 2, rgba.as_mut_ptr(), rgba.len()) });
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!((&rgba[0..4], &rgba[12..16]), (&[255, 0, 0, 255][..], &[0, 0, 255, 255][..]));
    let r = json(unsafe { am_viewer_render(viewer, 100, 4, 2, rgba.as_mut_ptr(), 3) });
    assert_eq!(r["ok"], false);
    // Half the size: one pixel each for the red and blue halves.
    let mut small = vec![0u8; 2 * 4];
    let r = json(unsafe { am_viewer_render(viewer, 100, 2, 1, small.as_mut_ptr(), small.len()) });
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!((&small[0..4], &small[4..8]), (&[255, 0, 0, 255][..], &[0, 0, 255, 255][..]));

    let apply = |op: &str| json(unsafe { am_viewer_apply(viewer, CString::new(op).unwrap().as_ptr()) });
    let s = apply(r#"{"op":"set_value","path":[1],"prop":"fill_color","value":[0,1,0,1]}"#);
    assert_eq!((s["ok"].clone(), s["can_undo"].clone(), s["duration_ms"].as_i64()), (true.into(), true.into(), Some(800)));
    json(unsafe { am_viewer_render(viewer, 100, 4, 2, rgba.as_mut_ptr(), rgba.len()) });
    assert_eq!(&rgba[0..4], &[0, 255, 0, 255]);
    let bad = apply(r#"{"op":"set_value","path":[5],"prop":"opacity","value":[1]}"#);
    assert_eq!((bad["ok"].clone(), bad["error"].as_str()), (false.into(), Some("no layer 5")));
    assert_eq!(apply("not json")["ok"], false);
    let saved = json(unsafe { am_viewer_save(viewer) });
    assert!(saved["xml"].as_str().unwrap().contains(r##"<fillColor value="#ff00ff00" />"##), "{saved}");
    let u = json(unsafe { am_viewer_undo(viewer, false) });
    assert_eq!((u["changed"].clone(), u["can_undo"].clone(), u["can_redo"].clone()), (true.into(), false.into(), true.into()));
    json(unsafe { am_viewer_render(viewer, 100, 4, 2, rgba.as_mut_ptr(), rgba.len()) });
    assert_eq!(&rgba[0..4], &[255, 0, 0, 255]);
    assert_eq!(json(unsafe { am_viewer_undo(viewer, false) })["changed"], false);
    assert_eq!(json(unsafe { am_viewer_undo(viewer, true) })["changed"], true);
    let l = json(unsafe { am_viewer_layers(viewer, 100) });
    assert_eq!((l["layers"][0]["kind"].as_str(), l["layers"][1]["id"].as_i64()), (Some("text"), Some(1)));
    assert_eq!(l["layers"][1]["props"]["fill_color"]["value"], serde_json::json!([0.0, 1.0, 0.0, 1.0]));
    unsafe { am_viewer_close(viewer) };
    let bad = json(unsafe { am_viewer_open(b"<a>".as_ptr(), 3, assets.as_ptr(), std::ptr::null(), &mut viewer) });
    assert!(bad["ok"] == false && viewer.is_null(), "{bad}");
}

#[test]
fn gradient_fills_follow_am_shaders() {
    let Some(assets) = assets() else { return };
    let square = |id: i32, x: i32, g: &str| {
        format!(
            r##"<shape id="{id}" startTime="0" endTime="1000" fillType="gradient">
              <transform><location value="{x}.0,50.0,0.0" /></transform>
              <path d="M -50.0 -50.0L 50.0 -50.0L 50.0 50.0L -50.0 50.0L -50.0 -50.0Z" />{g}</shape>"##
        )
    };
    let src = format!(
        r##"<scene width="300" height="100" fps="30" bgcolor="#ff000000">{}{}{}</scene>"##,
        square(1, 50, r##"<gradient type="linear" startColor="#ffff0000" endColor="#ff0000ff" start="0.0,0.0" end="1.0,0.0" />"##),
        square(2, 150, r##"<gradient type="radial" startColor="#ffffffff" endColor="#ff000000" start="0.5,0.5" end="1.0,0.5" />"##),
        square(3, 250, r##"<gradient type="sweep" startColor="#ffff0000" endColor="#ff00ff00" start="0.5,0.5" end="0.5,1.0" />"##),
    );
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let near = |x: u32, want: [u8; 4]| {
        let got = f.pixel(x, 50);
        assert!(got.iter().zip(want).all(|(g, w)| g.abs_diff(w) <= 2), "pixel {x}: {got:?}, want {want:?}");
    };
    // Pixel centers: x + 0.5. Linear: f = smoothstep(u) along x.
    near(10, [247, 0, 8, 255]);
    near(50, [126, 0, 129, 255]);
    // Radial: f = smoothstep(distance / 0.5).
    near(150, [255, 255, 255, 255]);
    near(190, [24, 24, 24, 255]);
    // Sweep from straight down, the angle as a fraction of 6.28: about 0.247 at 3 o'clock.
    near(275, [192, 63, 0, 255]);
}

/// Frames exported from AM, listed in the git-ignored `fixtures/raw/reference-frames.json` as
/// `{xml, png, ms, min_psnr}` with paths relative to `fixtures/raw`, must match the render: the
/// PSNR over RGBA must reach `min_psnr`. Skipped without the list or AM's assets.
#[test]
fn am_reference_frames_match_when_present() {
    let raw = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/raw");
    let Ok(list) = std::fs::read(raw.join("reference-frames.json")) else {
        eprintln!("skipped: no fixtures/raw/reference-frames.json");
        return;
    };
    let Some(assets) = assets() else { return };
    let entries: Vec<serde_json::Value> = serde_json::from_slice(&list).unwrap();
    let mut renderer = Renderer::new().unwrap();
    let mut failures = Vec::new();
    for e in &entries {
        let (xml, png) = (e["xml"].as_str().unwrap(), e["png"].as_str().unwrap());
        // `media`: the folder of the project's `am:` files, relative to fixtures/raw.
        renderer.media_dir = e["media"].as_str().map(|m| raw.join(m));
        let (ms, min) = (e["ms"].as_i64().unwrap(), e["min_psnr"].as_f64().unwrap());
        let bytes = std::fs::read(raw.join(xml)).unwrap_or_else(|err| panic!("{xml}: {err}"));
        let (scene, _) = read_project(&Document::parse(&bytes).unwrap()).unwrap();
        let f = renderer.render(&scene, &assets, ms).unwrap();
        let am = image::open(raw.join(png)).unwrap_or_else(|err| panic!("{png}: {err}")).to_rgba8();
        assert_eq!((am.width(), am.height()), (f.width, f.height), "{png}: size");
        let sq: f64 = am.as_raw().iter().zip(&f.rgba).map(|(a, b)| (*a as f64 - *b as f64).powi(2)).sum();
        let mse = sq / f.rgba.len() as f64;
        let psnr = if mse == 0.0 { f64::INFINITY } else { 10.0 * (255.0 * 255.0 / mse).log10() };
        eprintln!("{xml} at {ms} ms: PSNR {psnr:.1} dB (min {min}), not drawn: {:?}", f.skipped);
        if psnr < min {
            failures.push(format!("{xml} at {ms} ms: PSNR {psnr:.1} dB < {min}"));
        }
    }
    assert!(failures.is_empty(), "{failures:#?}");
}

/// A preview drawn at half size, as AM draws its preview at the size of the view, must look like
/// the full frame scaled down: every AM reference frame, compared after a 2x2 box filter. An entry's
/// `half_min_psnr` lowers the bar for lines thinner than a pixel at half size.
#[test]
fn half_size_preview_matches_the_full_frame() {
    let raw = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/raw");
    let Ok(list) = std::fs::read(raw.join("reference-frames.json")) else {
        eprintln!("skipped: no fixtures/raw/reference-frames.json");
        return;
    };
    let Some(assets) = assets() else { return };
    let entries: Vec<serde_json::Value> = serde_json::from_slice(&list).unwrap();
    let mut renderer = Renderer::new().unwrap();
    let mut failures = Vec::new();
    for e in &entries {
        let xml = e["xml"].as_str().unwrap();
        renderer.media_dir = e["media"].as_str().map(|m| raw.join(m));
        let ms = e["ms"].as_i64().unwrap();
        let (scene, _) = read_project(&Document::parse(&std::fs::read(raw.join(xml)).unwrap()).unwrap()).unwrap();
        let full = renderer.render(&scene, &assets, ms).unwrap();
        let (w, h) = (full.width / 2, full.height / 2);
        let half = renderer.render_sized(&scene, &assets, ms, w, h).unwrap();
        assert_eq!((half.width, half.height), (w, h), "{xml}: size");
        let mut sq = 0.0;
        for y in 0..h {
            for x in 0..w {
                let px = |dx, dy| full.pixel(2 * x + dx, 2 * y + dy);
                let box_ = [px(0, 0), px(1, 0), px(0, 1), px(1, 1)];
                let got = half.pixel(x, y);
                for c in 0..4 {
                    let want = box_.iter().map(|p| p[c] as f64).sum::<f64>() / 4.0;
                    sq += (want - got[c] as f64).powi(2);
                }
            }
        }
        let mse = sq / (w * h * 4) as f64;
        let psnr = if mse == 0.0 { f64::INFINITY } else { 10.0 * (255.0 * 255.0 / mse).log10() };
        eprintln!("{xml} at {ms} ms, half size: PSNR {psnr:.1} dB");
        if psnr < e["half_min_psnr"].as_f64().unwrap_or(30.0) {
            failures.push(format!("{xml} at {ms} ms: PSNR {psnr:.1} dB"));
        }
    }
    assert!(failures.is_empty(), "{failures:#?}");
}

#[test]
fn groups_draw_their_scene() {
    let Some(assets) = assets() else { return };
    let group = |id: i32, x: i32, fill: &str| {
        format!(
            r##"<embedScene id="{id}" startTime="0" endTime="1000" {fill}>
              <transform><location value="{x}.0,50.0,0.0" /></transform>
              <scene width="100" height="100" fps="30" bgcolor="#00000000" retime="off">
                <shape id="{}" startTime="0" endTime="500" fillType="color" s=".rect">
                  <transform><location value="50.0,50.0,0.0" /></transform>
                  <fillColor value="#ffff0000" />
                  <property name="size" type="vec2" value="20.0,20.0" />
                </shape>
              </scene></embedScene>"##,
            id + 10
        )
    };
    let src = format!(
        r##"<scene width="200" height="100" fps="30" bgcolor="#ff000000">{}{}</scene>"##,
        group(1, 50, r#"fillType="intrinsic""#),
        group(2, 150, r##"fillType="color"><fillColor value="#ff00ff00" /"##),
    );
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    // At 700 ms the inner shape has ended, but `retime="off"` holds the scene's last ms.
    let f = Renderer::new().unwrap().render(&scene, &assets, 700).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    assert_eq!(f.pixel(50, 50), [255, 0, 0, 255], "intrinsic: the scene as drawn");
    assert_eq!(f.pixel(25, 50), [0, 0, 0, 255], "outside the inner rect");
    assert_eq!(f.pixel(150, 50), [0, 255, 0, 255], "color: the fill over the scene's coverage");
    assert_eq!(f.pixel(125, 50), [0, 0, 0, 255], "color leaves uncovered parts clear");
}

#[test]
fn borders_shadows_and_path_strokes() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="400" height="100" fps="30" bgcolor="#ff404040">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,50.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <border direction="outside" id="1"><color value="#ffffffff" /><size value="100.0" /></border>
        <property name="size" type="vec2" value="20.0,20.0" />
      </shape>
      <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="150.0,50.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <shadow direction="outside"><color value="#ff000000" /><size value="0.0" /><offset value="10.0,10.0" /></shadow>
        <property name="size" type="vec2" value="20.0,20.0" />
      </shape>
      <shape id="3" startTime="0" endTime="1000" fillType="none">
        <transform><location value="250.0,50.0,0.0" /><scale value="2.0,2.0" /></transform>
        <path-stroke direction="centered" cap="butt" end="t-line"><color value="#ffffffff" /><size value="8.0" /></path-stroke>
        <path d="M -15.0 0.0L 15.0 0.0" />
      </shape>
      <shape id="4" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="350.0,50.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <border direction="centered" id="1"><color value="#ffffffff" /><size value="8.0" /></border>
        <property name="size" type="vec2" value="20.0,20.0" />
      </shape>
    </scene>"##;
    let (scene, unread) = read_project(&Document::parse(src).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 500).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let near = |x, y, want: [u8; 4], what: &str| {
        let got = f.pixel(x, y);
        assert!(got.iter().zip(want).all(|(g, w)| g.abs_diff(w) <= 8), "{what}: {got:?} at ({x}, {y})");
    };
    near(50, 50, [255, 0, 0, 255], "fill under an outside border");
    // AM's border shaders count the size in 1/2048ths of the frame width: 100 is 19.5 px here.
    near(50, 22, [255, 255, 255, 255], "outside border, 8 px out");
    near(50, 6, [64, 64, 64, 255], "past the border");
    near(175, 75, [0, 0, 0, 255], "hard shadow offset by (10, 10)");
    near(150, 50, [255, 0, 0, 255], "shape over its shadow");
    // Width 8 in scene pixels: the stroke ignores the layer's 2x scale.
    near(250, 53, [255, 255, 255, 255], "stroke");
    near(250, 57, [64, 64, 64, 255], "past the unscaled stroke");
    near(280, 57, [255, 255, 255, 255], "t-line end, 1.5 x 8 = 12 px each side");
    near(280, 64, [64, 64, 64, 255], "past the t-line");
    // A shape's centered border is an 8 px stroke on the outline, not a border shader.
    near(350, 33, [255, 255, 255, 255], "centered border, inside half");
    near(350, 27, [255, 255, 255, 255], "centered border, outside half");
    near(350, 24, [64, 64, 64, 255], "past the centered border");
    near(350, 50, [255, 0, 0, 255], "fill inside the centered border");
}

#[test]
fn layer_parenting_and_masks() {
    let Some(assets) = assets() else { return };
    let rect = |id: u32, attrs: &str, transform: &str, color: &str, half: &str| {
        format!(
            r##"<shape id="{id}" startTime="0" endTime="1000" fillType="color" s=".rect" {attrs}>
              <transform>{transform}</transform>
              <fillColor value="{color}" /><property name="size" type="vec2" value="{half}" /></shape>"##
        )
    };
    let parenting = [
        r##"<scene width="100" height="100" fps="30" bgcolor="#ff0000ff">"##.to_owned(),
        rect(1, "", r#"<location value="50.0,50.0,0.0" /><rotation value="90.0" /><scale value="1.5,1.5" />"#, "#ffff0000", "10.0,10.0"),
        // At (20, 0) in the parent's space: 30 px down once scaled and turned, and turned itself.
        rect(2, r#"parent="1""#, r#"<location value="20.0,0.0,0.0" />"#, "#ff00ff00", "8.0,2.0"),
        "</scene>".to_owned(),
    ]
    .concat();
    let (scene, unread) = read_project(&Document::parse(parenting.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let r = Renderer::new().unwrap();
    let f = r.render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    assert_eq!(f.pixel(50, 50), [255, 0, 0, 255], "parent");
    assert_eq!(f.pixel(50, 80), [0, 255, 0, 255], "child under the parent, not right of it");
    assert_eq!(f.pixel(50, 90), [0, 255, 0, 255], "child turned: 8 x 1.5 = 12 px half height");
    assert_eq!(f.pixel(56, 80), [0, 0, 255, 255], "child turned: 2 x 1.5 = 3 px half width");

    let masks = [
        r##"<scene width="100" height="40" fps="30" bgcolor="#ff0000ff">"##.to_owned(),
        rect(1, "", r#"<location value="30.0,20.0,0.0" />"#, "#ffff0000", "30.0,20.0"),
        rect(2, r#"blending="mask""#, r#"<location value="50.0,20.0,0.0" /><opacity value="0.5" />"#, "#ffffffff", "40.0,20.0"),
        rect(3, r#"blending="exclude""#, r#"<location value="50.0,20.0,0.0" />"#, "#ffffffff", "10.0,20.0"),
        "</scene>".to_owned(),
    ]
    .concat();
    let (scene, unread) = read_project(&Document::parse(masks.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = r.render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let near = |x, want: [u8; 4], what: &str| {
        let got = f.pixel(x, 20);
        assert!(got.iter().zip(want).all(|(g, w)| g.abs_diff(w) <= 1), "{what}: {got:?} at x={x}");
    };
    // The mask keeps what is below it times its alpha, background included; its opacity counts once.
    near(5, [0, 0, 0, 0], "outside the mask");
    near(25, [255, 0, 0, 128], "red under the half-opaque mask");
    near(75, [0, 0, 255, 128], "background under the mask");
    near(50, [0, 0, 0, 0], "cut out by exclude");
}

#[test]
fn depth_sorting_and_the_default_camera() {
    let Some(assets) = assets() else { return };
    let rect = |id: u32, x: f32, z: f32, color: &str, half: f32| {
        format!(
            r##"<shape id="{id}" startTime="0" endTime="1000" fillType="color" s=".rect">
              <transform><location value="{x},50.0,{z}" /></transform>
              <fillColor value="{color}" /><property name="size" type="vec2" value="{half},{half}" /></shape>"##
        )
    };
    // The default camera sits 100 / tan(30°) / 2 = 86.6 in front of z = 0 and looks at the center.
    let src = [
        r##"<scene width="200" height="100" fps="30" bgcolor="#ff0000ff">"##.to_owned(),
        rect(1, 50.0, 0.0, "#ffff0000", 10.0),
        // Twice as far: half size, and half as far from the center (x 100), so at x 75.
        rect(2, 50.0, 86.60254, "#ff00ff00", 40.0),
        rect(3, 150.0, -100.0, "#ffffffff", 10.0),
        "</scene>".to_owned(),
    ]
    .concat();
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    assert_eq!(f.pixel(50, 50), [255, 0, 0, 255], "z = 0 as it is");
    assert_eq!(f.pixel(58, 50), [255, 0, 0, 255], "the nearer layer is drawn last, though it comes first");
    assert_eq!(f.pixel(80, 50), [0, 255, 0, 255], "the far layer, moved and shrunk");
    assert_eq!(f.pixel(97, 50), [0, 0, 255, 255], "the far layer is half size");
    assert_eq!(f.pixel(150, 50), [0, 0, 255, 255], "behind the camera: hidden");
}

/// Strokes are dots along the points: a pen keeps its width, a brush follows the pressure, an
/// eraser clears the layer's own strokes and a fill stroke is an opaque polygon.
#[test]
fn drawing_layers_draw_their_strokes() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="100" height="60" fps="30" bgcolor="#ff000000">
      <drawing id="1" startTime="0" endTime="1000">
        <transform><location value="0.0,0.0,0.0" /></transform>
        <stroke color="#ffff0000" width="10" type="pen" points="10,15,0.2;90,15,0.2" />
        <stroke color="#ffffffff" width="10" type="eraser" points="50,5,1;50,25,1" />
        <stroke color="#8000ff00" width="5" type="fill" points="10,30,1;40,30,1;40,55,1;10,55,1" />
        <stroke color="#ff0000ff" width="20" type="brush" points="60,40,0.1;90,40,1" />
      </drawing>
    </scene>"##;
    let (scene, unread) = read_project(&Document::parse(src).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    assert_eq!(f.pixel(30, 15), [255, 0, 0, 255], "pen, pressure left out");
    assert_eq!(f.pixel(30, 18), [255, 0, 0, 255], "pen, 5 px radius");
    assert_eq!(f.pixel(30, 22), [0, 0, 0, 255], "outside the pen stroke");
    assert_eq!(f.pixel(50, 15), [0, 0, 0, 255], "erased down to the background");
    assert_eq!(f.pixel(25, 42), [0, 255, 0, 255], "fill, its alpha left out");
    assert_eq!(f.pixel(63, 45), [0, 0, 0, 255], "thin brush start");
    assert_eq!(f.pixel(87, 45), [0, 0, 255, 255], "wide brush end");
}

/// Text with AM's default font, Roboto 400, from the assets' `fonts` folder: Android's bitmap of the
/// layout, and outlines once the layer is scaled past 2.
#[test]
fn text_layers_draw_their_glyphs() {
    let Some(assets) = assets() else { return };
    if !assets.fonts.contains_key("Roboto-400.ttf") {
        return;
    }
    let text = |scale: f32| {
        format!(
            r##"<scene width="100" height="100" fps="30" bgcolor="#ff000000">
              <text id="1" startTime="0" endTime="1000" fillType="color" size="{}" font="" wrapWidth="100" align="center">
                <transform><location value="50.0,50.0,0.0" /><scale value="{scale},{scale}" /></transform>
                <fillColor value="#ffffffff" /><content>I</content></text></scene>"##,
            30.0 / scale
        )
    };
    let r = Renderer::new().unwrap();
    for scale in [1.0, 3.0] {
        let (scene, unread) = read_project(&Document::parse(text(scale).as_bytes()).unwrap()).unwrap();
        assert!(unread.is_empty(), "{unread:?}");
        let f = r.render(&scene, &assets, 0).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        // A 90 px "I": a stem about 9 px wide, centered, white through.
        let lit = (0..100).filter(|&y| f.pixel(50, y) == [255, 255, 255, 255]).count();
        assert!((55..75).contains(&lit), "scale {scale}: {lit} white rows in the stem");
        assert_eq!(f.pixel(30, 50), [0, 0, 0, 255], "scale {scale}: beside the stem");
    }
}

/// textprogress and textrand return a new `el.text`, and AM lays out that text: "ABCD" cut to its
/// first half draws as "AB", and "ab c" with every letter randomized to `*` draws as "** *".
#[test]
fn text_scripts_replace_the_text() {
    let Some(assets) = assets() else { return };
    if !assets.fonts.contains_key("Roboto-400.ttf") {
        return;
    }
    let frame = |content: &str, fx: &str| {
        let src = format!(
            r##"<scene width="200" height="60" fps="30" bgcolor="#ff000000">
              <text id="1" startTime="0" endTime="1000" fillType="color" size="10" font="" wrapWidth="200" align="center">
                <transform><location value="100.0,30.0,0.0" /></transform>
                <fillColor value="#ffffffff" />{fx}<content>{content}</content></text></scene>"##
        );
        let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        assert!(unread.is_empty(), "{unread:?}");
        let f = Renderer::new().unwrap().render(&scene, &assets, 500).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        f.rgba
    };
    let progress = r#"<effect id="com.alightcreative.effects.textprogress"><property name="end" type="float" value="0.5" /></effect>"#;
    assert!(frame("ABCD", progress) == frame("AB", ""), "textprogress");
    let rand = r#"<effect id="com.alightcreative.effects.textrand"><property name="amount" type="float" value="1.0" /><property name="charset" type="int" value="6" /></effect>"#;
    assert!(frame("ab c", rand) == frame("** *", ""), "textrand");
}

/// A video fill shows the last frame at or before AM's media time: the scene frame's middle, plus
/// `inTime`.
#[test]
fn video_fills_show_the_frame_at_media_time() {
    let Some(assets) = assets() else { return };
    let dir = std::env::temp_dir().join(format!("am-render-video-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let gray = |n: f32| ((20.0 * n) * 255.0 / 219.0).round() as i32;
    // 10 fps, frame n is gray Y = 16 + 20n.
    let steps: String = (0..10)
        .map(|n| {
            let (v, at) = (gray(n as f32), n * 100);
            format!(
                r##"<shape id="{}" startTime="{at}" endTime="{}" fillType="color" s=".rect"><transform><location value="160.0,120.0,0.0" /></transform>
                <fillColor value="#ff{v:02x}{v:02x}{v:02x}" /><property name="size" type="vec2" value="320.0,240.0" /></shape>"##,
                n + 1,
                at + 100
            )
        })
        .collect();
    let clip = format!(r##"<scene width="320" height="240" fps="10" bgcolor="#ff000000">{steps}</scene>"##);
    let (clip, _) = read_project(&Document::parse(clip.as_bytes()).unwrap()).unwrap();
    let mut r = Renderer::new().unwrap();
    let opts = Options::parse(r#"{"kind":"video","short":240,"rate":"full","quality":100}"#).unwrap();
    export(&r, &clip, &assets, &Default::default(), &dir.join("gray.mp4"), &opts, &Default::default()).unwrap();
    r.media_dir = Some(dir.clone());
    let render = |in_time: i32, ms: i64| {
        let src = format!(
            r##"<scene width="20" height="20" fps="30" bgcolor="#ff000000">
              <shape id="1" startTime="0" endTime="1000" fillType="media" fillVideo="am:gray.mp4" inTime="{in_time}" outTime="1000" mediaFillMode="stretch" s=".rect">
                <transform><location value="10.0,10.0,0.0" /></transform>
                <property name="size" type="vec2" value="20.0,20.0" /></shape></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        let f = r.render(&scene, &assets, ms).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        f.pixel(10, 10)[0]
    };
    // Frame 15 at 30 fps: its middle is 516 ms, so the 500 ms frame, n = 5.
    assert!((render(0, 500) as i32 - gray(5.0)).abs() <= 2, "{}", render(0, 500));
    // Trimmed by 300 ms: 816 ms, n = 8.
    assert!((render(300, 500) as i32 - gray(8.0)).abs() <= 2, "{}", render(300, 500));
    std::fs::remove_dir_all(&dir).ok();
}

/// `repeat.line`: copies spread along `position`, colored from the fill toward `fillColor` as the
/// default ramp takes them (3/8, 5/8 and 7/8 of the way for three copies).
#[test]
fn line_repeat_draws_its_copies() {
    let Some(assets) = assets() else { return };
    let src = r##"<scene width="100" height="20" fps="30" bgcolor="#ff000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="10.0,10.0,0.0" /></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="4.0,4.0" />
        <effect id="com.alightcreative.effects.repeat.line">
          <property name="count" type="float" value="3.0" />
          <property name="position" type="vec2" value="80.0,0.0" />
          <property name="blend" type="float" value="1.0" />
          <property name="fillColor" type="color" value="#ff0000ff" />
        </effect></shape></scene>"##;
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let mixed = |v: f32| [(255.0 * (1.0 - v)).round() as u8, 0, (255.0 * v).round() as u8, 255];
    for (x, v) in [(10, 0.375), (50, 0.625), (90, 0.875)] {
        let (got, want) = (f.pixel(x, 10), mixed(v));
        assert!(got.iter().zip(want).all(|(a, b)| a.abs_diff(b) <= 1), "copy at {x}: {got:?}, want {want:?}");
    }
    assert_eq!(f.pixel(30, 10), [0, 0, 0, 255], "between copies");
}

/// `echokf` and `repeat` with a time offset draw the layer where it was earlier. At 600 ms a rect
/// moving from x 10 to 110 over 1 s is at 70. The echo 0.2 s back is at 50 with half opacity and
/// the one 0.4 s back fades out; the repeat copy 6 frames back is at frame 12's middle, 416 ms.
#[test]
fn time_repeats_draw_the_layer_earlier() {
    let Some(assets) = assets() else { return };
    let layer = |id, y, fx: &str| {
        format!(
            r##"<shape id="{id}" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location><kf t="0" v="10.0,{y}.0,0.0" /><kf t="1" v="110.0,{y}.0,0.0" /></location></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="4.0,4.0" />{fx}</shape>"##
        )
    };
    let echo = r#"<effect id="com.alightcreative.effects.repeat.echokf"><property name="count" type="float" value="2.0" />
        <property name="seconds" type="float" value="0.4" /><property name="alpha" type="float" value="0.0" /></effect>"#;
    let repeat = r#"<effect id="com.alightcreative.effects.repeat"><property name="count" type="float" value="2.0" />
        <property name="time" type="float" value="6.0" /></effect>"#;
    let src = format!(r##"<scene width="120" height="40" fps="30" bgcolor="#ff000000">{}{}</scene>"##, layer(1, 10, echo), layer(2, 30, repeat));
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let f = Renderer::new().unwrap().render(&scene, &assets, 600).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let near = |got: [u8; 4], want: [u8; 4]| got.iter().zip(want).all(|(a, b)| a.abs_diff(b) <= 1);
    for (x, y, want) in [(70, 10, [255, 0, 0, 255]), (50, 10, [128, 0, 0, 255]), (30, 10, [0, 0, 0, 255]), (70, 30, [255, 0, 0, 255]), (52, 30, [255, 0, 0, 255]), (40, 30, [0, 0, 0, 255])] {
        let got = f.pixel(x, y);
        assert!(near(got, want), "({x}, {y}): {got:?}, want {want:?}");
    }
}

#[test]
fn timequant_holds_the_layer_mid_step() {
    let Some(assets) = assets() else { return };
    let frame = |fx: &str, ms| {
        let src = format!(
            r##"<scene width="120" height="20" fps="30" bgcolor="#ff000000">
        <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location><kf t="0" v="10.0,10.0,0.0" /><kf t="1" v="110.0,10.0,0.0" /></location></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="4.0,4.0" />{fx}</shape></scene>"##
        );
        let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        assert!(unread.is_empty(), "{unread:?}");
        let f = Renderer::new().unwrap().render(&scene, &assets, ms).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        f.rgba
    };
    // 4 steps a second: 600 ms falls in the step from 500 to 750, held at 625.
    let quant = r#"<effect id="com.alightcreative.effects.timequant"><property name="stepsPerSecond" type="float" value="4.0" /></effect>"#;
    assert!(frame(quant, 600) == frame("", 625));
    assert!(frame(quant, 600) != frame("", 600));
}

#[test]
fn spherize_runs_its_vertex_shader() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="100" height="100" fps="30" bgcolor="#ff000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,50.0,0.0" /></transform>
        <fillColor value="#ff0000ff" />
        <property name="size" type="vec2" value="40.0,40.0" />
        <effect id="com.alightcreative.effects.spherize2"><property name="shadingType" type="int" value="0" /></effect>
      </shape></scene>"##;
    let (scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    let px = |x: usize, y: usize| &f.rgba[(y * 100 + x) * 4..][..4];
    // Flat shading keeps the blue texture; the sphere reaches past the 40 px layer, the corners stay empty.
    assert_eq!(px(50, 50)[..3], [0, 0, 255]);
    assert_eq!(px(50, 22)[..3], [0, 0, 255]);
    assert_eq!(px(2, 2)[..3], [0, 0, 0]);
}

#[test]
fn timequant_holds_a_groups_frame() {
    let Some(assets) = assets() else { return };
    let frame = |fx: &str, ms| {
        let src = format!(
            r##"<scene width="120" height="20" fps="30" bgcolor="#ff000000">
        <embedScene id="1" startTime="0" endTime="1000" fillType="intrinsic">
        <transform><location value="60.0,10.0,0.0" /></transform>
        <scene width="120" height="20" bgcolor="#00000000" fps="30" retime="off">
        <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location><kf t="0" v="10.0,10.0,0.0" /><kf t="1" v="110.0,10.0,0.0" /></location></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="4.0,4.0" /></shape></scene>{fx}</embedScene></scene>"##
        );
        let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        assert!(unread.is_empty(), "{unread:?}");
        let f = Renderer::new().unwrap().render(&scene, &assets, ms).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        f.rgba
    };
    // 2 steps a second: frame 18 (600 ms) has its middle in the step from 500 to 1000 ms, held at 750.
    let quant = r#"<effect id="com.alightcreative.effects.timequant"><property name="stepsPerSecond" type="float" value="2.0" /></effect>"#;
    assert!(frame(quant, 600) == frame("", 750));
    assert!(frame(quant, 600) != frame("", 600));
}

/// movealongpath puts the layer `progress` along the first contour of the layer below it, turned
/// along the path; movealongpath3 does it on its parent's path and takes the pivot off.
#[test]
fn move_along_path_follows_the_path_below() {
    let Some(assets) = assets() else { return };
    let red = |fx: &str, parent: &str| {
        let src = format!(
            r##"<scene width="100" height="100" fps="30" bgcolor="#ff000000">
          <shape id="1" startTime="0" endTime="1000" fillType="none">
            <transform><location value="10.0,50.0,0.0" /></transform>
            <path d="M 0.0 0.0L 80.0 0.0" /></shape>
          <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect"{parent}>
            <transform><location value="0.0,0.0,0.0" /></transform>
            <fillColor value="#ffff0000" />
            <property name="size" type="vec2" value="4.0,10.0" />{fx}</shape></scene>"##
        );
        let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        assert!(unread.is_empty(), "{unread:?}");
        let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        let px: Vec<(u32, u32)> = (0..100).flat_map(|y| (0..100).map(move |x| (x, y))).filter(|&(x, y)| f.pixel(x, y)[0] > 128).collect();
        let (xs, ys): (Vec<u32>, Vec<u32>) = px.into_iter().unzip();
        [*xs.iter().min().unwrap(), *xs.iter().max().unwrap(), *ys.iter().min().unwrap(), *ys.iter().max().unwrap()]
    };
    let fx = |id: &str, tangent: bool| {
        format!(r#"<effect id="com.alightcreative.effect.{id}"><property name="progress" type="float" value="0.25" /><property name="tangent" type="bool" value="{tangent}" /></effect>"#)
    };
    // 20 px along the line from (10, 50): the rect, 8 by 20 px, centered on (30, 50).
    assert_eq!(red(&fx("movealongpath", false), ""), [26, 33, 40, 59]);
    // Turned along the line, a quarter turn: now 20 wide and 8 high.
    assert_eq!(red(&fx("movealongpath", true), ""), [20, 39, 46, 53]);
    // movealongpath3 needs a parent; without one nothing moves.
    let [x0, ..] = red(&fx("movealongpath3", false), "");
    assert!(x0 < 5);
    assert_eq!(red(&fx("movealongpath3", false), r#" parent="1""#), [26, 33, 40, 59]);
}

/// AM draws the scene larger when a layer with an `overdraw` effect reaches past the frame, so a
/// blur there spreads in what lies just outside.
#[test]
fn blur_spreads_in_from_past_the_frame() {
    let Some(assets) = assets() else { return };
    let edge = |shape: &str| {
        let src = format!(
            r##"<scene width="200" height="200" fps="30" bgcolor="#ff000000">
          <shape id="1" startTime="0" endTime="1000" fillType="color"{shape}
            <fillColor value="#ffffffff" />
            <effect id="com.alightcreative.effects.gaussianblur"><property name="strength" type="float" value="1.0" /></effect>
          </shape></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        f.pixel(199, 100)[0]
    };
    // A white square from x 203 to 263, all past the right edge.
    let path = r#">
            <transform><location value="233.0,100.0,0.0" /></transform>
            <path d="M -30.0 -30.0L 30.0 -30.0L 30.0 30.0L -30.0 30.0Z" />"#;
    assert!(edge(path) > 20, "{}", edge(path));
    let live = r#" s=".rect">
            <transform><location value="233.0,100.0,0.0" /></transform>
            <property name="size" type="vec2" value="30.0,30.0" />"#;
    assert_eq!(edge(live), edge(path));
}

/// softglow and edgeglow run gaussianblur (and findedges-edgeglow) in a pass of their own, with
/// the outer effect's parameter values (`OT2.Ub`). softglow's blur of the layer brightens it.
#[test]
fn passes_run_their_inner_effects() {
    let Some(assets) = assets() else { return };
    let draw = |fx: &str| {
        let src = format!(
            r##"<scene width="100" height="100" fps="30" bgcolor="#ff000000">
          <shape id="1" startTime="0" endTime="1000" fillType="color">
            <transform><location value="50.0,50.0,0.0" /></transform>
            <fillColor value="#ff808080" />
            <path d="M -20.0 -20.0L 20.0 -20.0L 20.0 20.0L -20.0 20.0Z" />{fx}</shape></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        let f = Renderer::new().unwrap().render(&scene, &assets, 0).unwrap();
        assert!(f.skipped.is_empty(), "{:?}", f.skipped);
        f.pixel(50, 50)
    };
    let plain = draw("");
    let soft = draw(r#"<effect id="com.alightcreative.effects.softglow"><property name="strength" type="float" value="0.3" /></effect>"#);
    assert!(soft[0] > plain[0], "{soft:?} vs {plain:?}");
    draw(r#"<effect id="com.alightcreative.effects.edgeglow" />"#);
}

#[test]
fn add_menu_lists_live_shapes_in_am_order() {
    let Some(assets) = assets() else { return };
    let shapes = assets.menu_shapes().unwrap();
    let ids: Vec<&str> = shapes.iter().map(|(id, _)| id.as_str()).collect();
    assert_eq!(ids[..4], ["circle", "pie", "rect", "roundrect"]);
    assert_eq!(ids[15], "callout.roundrect");
    assert!(!ids.contains(&"testshape"));
    let (_, line) = &shapes[8];
    assert!(shapes[0].1.closed && !line.closed, "line is open");
}

/// The editor's frames come premultiplied, as Flutter takes them: color times alpha.
#[test]
fn premultiplied_frames_scale_color_by_alpha() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="20" height="20" fps="30" bgcolor="#00000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="10.0,10.0,0.0" /><opacity value="0.5" /></transform>
        <fillColor value="#ffff8000" />
        <property name="size" type="vec2" value="20.0,20.0" />
      </shape>
    </scene>"##;
    let (scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    let mut r = Renderer::new().unwrap();
    let straight = r.render(&scene, &assets, 500).unwrap().pixel(10, 10);
    r.premultiplied = true;
    let pre = r.render(&scene, &assets, 500).unwrap().pixel(10, 10);
    assert!(straight[3].abs_diff(128) <= 1, "half opacity: {straight:?}");
    assert_eq!(pre[3], straight[3]);
    for c in 0..3 {
        let want = (straight[c] as u32 * straight[3] as u32 + 127) / 255;
        assert!((pre[c] as u32).abs_diff(want) <= 1, "channel {c}: {pre:?} from {straight:?}");
    }
    assert_eq!(straight[0], 255, "straight keeps the full color");
}

/// Effects that sample an image from the effects folder load it and change the layer.
#[test]
fn image_texture_effects_run() {
    let Some(assets) = assets() else { return };
    let r = Renderer::new().unwrap();
    let frame = |fx: &str| {
        let src = format!(
            r##"<scene width="64" height="64" fps="30" bgcolor="#ff202020"><shape id="1" startTime="0" endTime="2000" fillType="gradient" s=".rect">
              <transform><location value="32.0,32.0,0.0" /></transform><property name="size" type="vec2" value="20.0,20.0" />
              <gradient type="linear" startColor="#ffe53935" endColor="#ff1e88e5" start="0.0,0.0" end="1.0,1.0" />{fx}</shape></scene>"##
        );
        let (scene, _) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
        r.render(&scene, &assets, 500).unwrap()
    };
    let plain = frame("").rgba;
    for id in ["bumpmap", "bumpmap2", "grunge", "volumetricclouds", "test2"] {
        let f = frame(&format!(r#"<effect id="com.alightcreative.effects.{id}" />"#));
        assert!(f.skipped.is_empty(), "{id}: {:?}", f.skipped);
        assert!(f.rgba != plain, "{id} left the layer as it was");
    }
}

/// exp-032: the mix of fixture 39 (a sweep with a gain ramp, plus a video's tone that starts
/// late, trimmed and at half gain) must match the sound of AM's MP4 export. AM's AAC keeps the
/// encoder's 2048 priming samples, and AAC itself limits the match to about 45 dB. Skipped
/// without the export.
#[test]
fn am_audio_export_matches_when_present() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures");
    let generated = root.join("generated/android/5.0.273.1028427");
    let export = root.join("raw/android/5.0.273.1028427/39-audio [01B3499].mp4");
    if !export.exists() {
        return;
    }
    // At its own rate and full gain, a file goes through the mixer unchanged. It has 193,536 frames.
    let whole = br#"<scene width="10" height="10" fps="30"><audio id="1" startTime="0" endTime="4100" src="am" outTime="4100" /></scene>"#;
    let (whole, _) = read_project(&Document::parse(whole).unwrap()).unwrap();
    let am = am_render::audio::Mixer::new(&whole, |_| Some(export.clone())).render(0, 193_536);
    let (scene, _) = read_project(&Document::parse(&std::fs::read(generated.join("39-audio.xml")).unwrap()).unwrap()).unwrap();
    let mixer = am_render::audio::Mixer::new(&scene, |u| match u {
        "content://media/external/audio/media/144783" => Some(generated.join("39-sweep.wav")),
        "content://media/external/video/media/144784" => Some(generated.join("39-tone.mp4")),
        _ => None,
    });
    let ours = mixer.render(0, 4 * 48_000);
    for c in 0..2 {
        let (mut sig, mut err) = (0f64, 0f64);
        for f in 0..(4 * 48_000).min(am.len() / 2 - 2048) {
            let (x, y) = (ours[f * 2 + c] as f64, am[(f + 2048) * 2 + c] as f64);
            sig += x * x;
            err += (x - y) * (x - y);
        }
        let snr = 10.0 * (sig / err).log10();
        eprintln!("fixture 39 channel {c}: {snr:.1} dB against AM's export");
        assert!(snr > 43.0, "channel {c}: {snr:.1} dB");
    }
}

/// The FFI hands one viewer to whichever Dart isolate thread calls next, so its scripts must run on
/// a thread other than the one that loaded them. Without rquickjs's `parallel` QuickJS kept the
/// loading thread's stack top and, on a thread whose stack lies lower (as here on macOS), failed
/// with "Maximum call stack size exceeded".
#[test]
fn shape_scripts_run_on_another_thread() {
    let Some(assets) = std::thread::spawn(assets).join().unwrap() else { return };
    assert!(!assets.menu_shapes().unwrap().is_empty());
}

#[test]
fn thumbnail_frames_the_layer_alone() {
    let Some(assets) = assets() else { return };
    // An 80x40 red rect far off-centre, fading in and moving, under a green one that must not show.
    let src = br##"<scene width="400" height="400" fps="30" bgcolor="#ff0000ff">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="200.0,200.0,0.0" /></transform>
        <fillColor value="#ff00ff00" />
        <property name="size" type="vec2" value="400.0,400.0" />
      </shape>
      <shape id="2" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform>
          <location><kf t="0" v="300.0,50.0,0.0" /><kf t="1" v="350.0,50.0,0.0" /></location>
          <opacity><kf t="0" v="0.0" /><kf t="1" v="1.0" /></opacity>
        </transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="40.0,20.0" />
      </shape>
    </scene>"##;
    let (scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    let f = Renderer::new().unwrap().thumbnail(&scene, &assets, &[2], 256).unwrap().unwrap();
    // The scene is the rect's bounds, which keep their 2:1 shape, scaled up to 256 wide.
    assert_eq!((f.width, f.height), (256, 128));
    assert_eq!(f.pixel(128, 64), [255, 0, 0, 255], "centred, at full opacity");
    assert_eq!(f.pixel(5, 64)[3], 0, "the 80% scale leaves a transparent margin");
    assert!(Renderer::new().unwrap().thumbnail(&scene, &assets, &[9], 256).is_err());
}

#[test]
fn live_shapes_get_missing_parameters_at_their_defaults() {
    use am_core::model::{ElementKind, PropValue};
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="200" height="100" fps="30">
      <shape id="1" startTime="0" endTime="1000" s=".roundrect">
        <property name="size" type="vec2" value="20.0,30.0" />
        <effect id="com.alightcreative.effects.bendwarp"><property name="amount" type="float" value="5.0" /></effect>
      </shape>
      <embedScene id="2" startTime="0" endTime="1000"><scene width="200" height="100">
        <shape id="3" startTime="0" endTime="1000" s=".arc" />
      </scene></embedScene>
    </scene>"##;
    let (mut scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    assets.fill_live_params(&mut scene);
    let props = |k: &ElementKind| match k {
        ElementKind::Shape { properties, .. } => properties.clone(),
        _ => panic!(),
    };
    let rr = props(&scene.elements[0].kind);
    let names: Vec<&str> = rr.iter().map(|p| p.name.as_str()).collect();
    assert_eq!(names, ["size", "cornerRadius"]);
    assert!(matches!(&rr[0].value, PropValue::Vec2(k) if k.keyframes[0].value == [20.0, 30.0]));
    assert!(matches!(&rr[1].value, PropValue::Float(k) if k.keyframes[0].value == 25.0));
    let ElementKind::Nested { scene: inner, .. } = &scene.elements[1].kind else { panic!() };
    assert!(props(&inner.elements[0].kind).iter().any(|p| p.name == "closed" && p.value == PropValue::Bool(false)));
    // Effects too: the value set stays, the rest take their defaults; the texture gets none.
    let fx = &scene.elements[0].effects[0].properties;
    assert!(matches!(&fx[0].value, PropValue::Float(k) if k.keyframes[0].value == 5.0));
    assert!(fx.iter().any(|p| p.name == "originType" && p.value == PropValue::Int(3)));
    assert!(!fx.iter().any(|p| p.name == "inputImg"));
}

#[test]
fn live_shape_handles_come_from_the_script() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="200" height="100" fps="30">
      <shape id="1" startTime="0" endTime="1000" s=".roundrect">
        <transform><location value="100.0,50.0,0.0" /><rotation value="90.0" /></transform>
        <property name="size" type="vec2" value="40.0,30.0" />
      </shape>
      <shape id="2" startTime="0" endTime="1000" s=".pie" />
      <shape id="3" startTime="0" endTime="1000"><path d="M 0 0 L 1 1 Z" /></shape>
    </scene>"##;
    let (mut scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    assets.fill_live_params(&mut scene);
    let r = Renderer::new().unwrap();
    let h = r.handles(&scene, &assets, &[1], 0).unwrap();
    let all = h["handles"].as_array().unwrap();
    let ids: Vec<&str> = all.iter().map(|x| x["id"].as_str().unwrap()).collect();
    assert_eq!(ids, ["r", "e", "w", "n", "s", "se", "ne", "sw", "nw"]);
    // r sits at (-width + radius, -height) with the default radius 25.
    assert_eq!(all[0]["pos"], serde_json::json!([-15.0, -30.0]));
    assert_eq!((all[0]["style"].as_str(), all[0]["icon"].as_str()), (Some("square"), Some("grip")));
    assert_eq!(all[2]["invert"], serde_json::json!([true, false]));
    assert_eq!(all[5]["lock_ratio"], serde_json::json!(true));
    assert_eq!(h["location"], serde_json::json!([100.0, 50.0]));
    assert_eq!(h["rotation"], serde_json::json!(90.0));
    // The angle handle's axis is perpendicular to its position.
    let pie = r.handles(&scene, &assets, &[2], 0).unwrap();
    let s = &pie["handles"].as_array().unwrap()[1];
    let (p, a) = (&s["pos"], &s["axis"]);
    let dot = p[0].as_f64().unwrap() * a[0].as_f64().unwrap() + p[1].as_f64().unwrap() * a[1].as_f64().unwrap();
    assert!(dot.abs() < 1e-3, "{p} {a}");
    // A drawn path gets only its transform, for Edit Points.
    let drawn = r.handles(&scene, &assets, &[3], 0).unwrap();
    assert_eq!(drawn["handles"], serde_json::json!([]), "{drawn}");
}

#[test]
fn hits_follow_the_transformed_outline_and_the_time() {
    let Some(assets) = assets() else { return };
    // A 80 x 60 rounded rect turned 90 degrees covers x 70..130 and y 10..90; a text layer on top.
    let src = br##"<scene width="200" height="100" fps="30">
      <shape id="1" startTime="0" endTime="1000" s=".roundrect">
        <transform><location value="100.0,50.0,0.0" /><rotation value="90.0" /></transform>
        <property name="size" type="vec2" value="40.0,30.0" />
      </shape>
      <audio id="2" startTime="0" endTime="1000" src="x" />
      <shape id="3" startTime="500" endTime="1000" s=".roundrect">
        <transform><location value="20.0,20.0,0.0" /></transform>
        <property name="size" type="vec2" value="10.0,10.0" />
      </shape>
    </scene>"##;
    let (mut scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    assets.fill_live_params(&mut scene);
    let r = Renderer::new().unwrap();
    let hit = |x: f32, y: f32, t: i64| r.hits(&scene, &assets, &[], x, y, t).unwrap();
    assert_eq!(hit(100.0, 85.0, 0), [1], "inside along the turned long side");
    assert!(hit(135.0, 50.0, 0).is_empty(), "outside the turned short side");
    assert!(hit(100.0, 50.0, 1000).is_empty(), "after the end");
    assert!(hit(20.0, 20.0, 0).is_empty(), "before the start");
    assert_eq!(hit(20.0, 20.0, 600), [3]);
}

#[test]
fn gif_and_frame_zip_exports_cover_the_range() {
    use am_render::export::{Kind, Options, Progress, Rate, export};
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="100" height="200" fps="30" bgcolor="#ff0000ff">
      <shape id="1" startTime="0" endTime="2000" fillType="color" s=".rect"><fillColor value="#ff00ff00" /></shape>
    </scene>"##;
    let scene = read_project(&Document::parse(src).unwrap()).unwrap().0;
    let r = Renderer::new().unwrap();
    let dir = std::env::temp_dir().join(format!("motive-export-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    // 0.5 s to 1 s at 30 fps, Reduced: 15 fps, so frames 7..15 (8 frames).
    let opts = Options { kind: Kind::Gif, short: 50, rate: Rate::Reduced, hevc: false, quality: 50, jpeg: false, start_ms: Some(500), end_ms: Some(1000) };
    let gif = dir.join("a.gif");
    let p = Progress::default();
    export(&r, &scene, &assets, &Default::default(), &gif, &opts, &p).unwrap();
    use image::AnimationDecoder;
    let frames = image::codecs::gif::GifDecoder::new(std::io::BufReader::new(std::fs::File::open(&gif).unwrap())).unwrap().into_frames().collect_frames().unwrap();
    assert_eq!(frames.len(), 8);
    assert_eq!(frames[0].buffer().dimensions(), (50, 100));
    // AM writes 0 for the first frame, then 1/15 s as 6, 7, 7 hundredths (the rest carried).
    let delays: Vec<u32> = frames.iter().map(|f| f.delay().numer_denom_ms().0 / 10).collect();
    assert_eq!(&delays[..4], &[0, 6, 7, 7]);
    let zip = dir.join("a.zip");
    export(&r, &scene, &assets, &Default::default(), &zip, &Options { kind: Kind::Images, jpeg: true, ..opts }, &p).unwrap();
    let list = std::process::Command::new("unzip").arg("-Z1").arg(&zip).output().unwrap();
    let names = String::from_utf8(list.stdout).unwrap();
    assert_eq!(names.lines().take(3).collect::<Vec<_>>(), ["0001_0.jpeg", "0002_6.jpeg", "0003_7.jpeg"]);
    assert_eq!(names.lines().count(), 8);
    assert!(std::process::Command::new("unzip").arg("-tq").arg(&zip).status().unwrap().success());
    std::fs::remove_dir_all(&dir).unwrap();
}

/// Fog mixes a layer toward the fog color by its distance from the camera (CEK:121-129); the
/// editor's camera view off looks through AM's default camera, which has no fog.
#[test]
fn camera_fog_and_camera_view_off() {
    let Some(assets) = assets() else { return };
    // The camera sits 200 / tan(30°) / 2 = 173.2 in front of z = 0, the default camera's place,
    // so only its fog shows.
    let src = r##"<scene width="200" height="100" fps="30" bgcolor="#ff000000">
      <shape id="1" startTime="0" endTime="1000" fillType="color" s=".rect">
        <transform><location value="50.0,50.0,0.0" /></transform>
        <fillColor value="#ffff0000" /><property name="size" type="vec2" value="10.0,10.0" /></shape>
      <camera id="2" startTime="0" endTime="1000" type="perspective">
        <transform><location value="100.0,50.0,-173.20508" /></transform>
        <fov value="60.0" />
        <fog><color value="#ff00ff00" /><near-z value="0.0" /><far-z value="346.41016" /></fog>
      </camera>
    </scene>"##;
    let (scene, unread) = read_project(&Document::parse(src.as_bytes()).unwrap()).unwrap();
    assert!(unread.is_empty(), "{unread:?}");
    let r = Renderer::new().unwrap();
    let f = r.render(&scene, &assets, 0).unwrap();
    assert!(f.skipped.is_empty(), "{:?}", f.skipped);
    // Half way from near to far: half red, half the fog's green.
    let p = f.pixel(50, 50);
    assert!(p[0].abs_diff(128) <= 2 && p[1].abs_diff(128) <= 2 && p[2] == 0, "{p:?}");
    r.camera_view.set(false);
    assert_eq!(r.render(&scene, &assets, 0).unwrap().pixel(50, 50), [255, 0, 0, 255], "default camera: no fog");
}

/// `Renderer::warm` builds programs and effect images on another thread with the same code as
/// first use, so frames come out byte for byte the same.
#[test]
fn warmed_effects_render_the_same() {
    let Some(assets) = assets() else { return };
    let src = br##"<scene width="96" height="96" fps="30" bgcolor="#ff202020">
      <shape id="1" startTime="0" endTime="2000" fillType="gradient" s=".rect" blending="multiply">
        <transform><location value="48.0,48.0,0.0" /></transform><property name="size" type="vec2" value="60.0,60.0" />
        <gradient type="linear" startColor="#ffe53935" endColor="#ff1e88e5" start="0.0,0.0" end="1.0,1.0" />
        <effect id="com.alightcreative.effects.grunge" /><effect id="com.alightcreative.effects.bumpmap" />
        <effect id="com.alightcreative.effect.glass2" /><effect id="com.alightcreative.effects.gaussianblur" /></shape>
    </scene>"##;
    let (scene, _) = read_project(&Document::parse(src).unwrap()).unwrap();
    let cold = Renderer::new().unwrap().render(&scene, &assets, 500).unwrap();
    let r = Renderer::new().unwrap();
    r.warm(&scene, &assets);
    while !r.warmed() {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    let warm = r.render(&scene, &assets, 500).unwrap();
    assert!(cold.skipped.is_empty() && warm.skipped.is_empty(), "{:?}", cold.skipped);
    assert!(cold.rgba == warm.rgba);
}
