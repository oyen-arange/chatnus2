//! C ABI for the mobile app's preview.
//!
//! Results cross as NUL-terminated UTF-8 JSON strings owned by Rust; release each one with
//! `am_render_string_free`. Every result has `"ok": true|false`, and failures carry `"error"`.
//! A viewer may be called from any thread; calls on one viewer run one at a time.

use crate::Renderer;
use crate::shapes::Assets;
use am_core::Document;
use am_core::model::ops::{AlignItem, Op, Project, align_ops, bookmarks, element_at, outline};
use am_core::model::{Scene, read_project, write_project};
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard};

/// An opened project, ready to render frames and take edits. Its sound has a lock of its own,
/// so the playback clock can be read while a frame renders.
pub struct Viewer(Mutex<Inner>, Mutex<Option<crate::audio::Playback>>, crate::export::Progress);

struct Inner {
    project: Project,
    assets: Assets,
    renderer: Renderer,
    /// AM's view-mode Solo button (gLa/Ts, SceneRenderingKt): 1 shows only the `ids` of the main
    /// scene, 2 draws them at half opacity; 0 or no ids draws as usual. Preview only.
    solo: (i32, Vec<i64>),
    /// AM's camera view button (EA.RTt): the preview looks through the camera layer. Off by
    /// default, as when AM opens a project; export always looks through it.
    camera_view: bool,
    /// The window the renderer draws into; after `renderer`, so its surface goes first.
    #[cfg(target_os = "android")]
    window: Option<NativeWindow>,
}

/// A reference to an Android window, released on drop.
#[cfg(target_os = "android")]
struct NativeWindow(std::ptr::NonNull<ndk_sys::ANativeWindow>);

// SAFETY: an ANativeWindow reference may be used and released on any thread.
#[cfg(target_os = "android")]
unsafe impl Send for NativeWindow {}

#[cfg(target_os = "android")]
impl Drop for NativeWindow {
    fn drop(&mut self) {
        // SAFETY: the reference came from ANativeWindow_fromSurface and is released once.
        unsafe { ndk_sys::ANativeWindow_release(self.0.as_ptr()) };
    }
}

/// `MainActivity.nativeAttach`: draw the preview into the `android.view.Surface` `surface`,
/// `w` x `h`, or into nothing when it is null. Returns whether the window took it.
///
/// # Safety
/// Called by the JVM: `env` is the thread's JNIEnv, `surface` a Surface or null, and `viewer`
/// comes from `am_viewer_open` and is not closed.
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_coflyn_motive_MainActivity_nativeAttach(
    env: *mut std::ffi::c_void,
    _this: *mut std::ffi::c_void,
    viewer: i64,
    surface: *mut std::ffi::c_void,
    w: i32,
    h: i32,
) -> u8 {
    let viewer = viewer as usize as *mut Viewer;
    if viewer.is_null() {
        return 0;
    }
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: guaranteed by the caller.
        let mut v = unsafe { lock(viewer) };
        v.renderer.detach();
        v.window = None;
        if surface.is_null() {
            return 1;
        }
        // SAFETY: `env` and `surface` come from the JVM for this call.
        let Some(win) = std::ptr::NonNull::new(unsafe { ndk_sys::ANativeWindow_fromSurface(env as _, surface as _) }) else {
            return 0;
        };
        let handle = wgpu::rwh::RawWindowHandle::AndroidNdk(wgpu::rwh::AndroidNdkWindowHandle::new(win.cast()));
        let window = NativeWindow(win);
        // SAFETY: `window` keeps the reference until the renderer has dropped its surface.
        let ok = unsafe { v.renderer.attach(handle, w.max(1) as u32, h.max(1) as u32) }.is_ok();
        v.window = Some(window);
        ok as u8
    }))
    .unwrap_or(0)
}

/// Draws the frame at `t_ms` into the window `nativeAttach` gave; with `ahead` (playback) it shows
/// the frame the call before drew and keeps this one for the next (`Renderer::present`). The JSON
/// result has `skipped`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_present(viewer: *mut Viewer, t_ms: i64, ahead: u8) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    let r = catch_unwind(AssertUnwindSafe(|| preview(&v, |r, s| r.present(s, &v.assets, t_ms, ahead != 0))));
    to_c(match r {
        Ok(Ok(skipped)) => json!({ "ok": true, "skipped": skipped }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// # Safety
/// `viewer` comes from `am_viewer_open`, is not closed and is not null.
unsafe fn lock<'a>(viewer: *mut Viewer) -> MutexGuard<'a, Inner> {
    // A panic inside a call is caught and leaves the project as it was, so a poisoned lock is safe to reuse.
    // SAFETY: guaranteed by the caller.
    unsafe { &*viewer }.0.lock().unwrap_or_else(|e| e.into_inner())
}

fn open(bytes: &[u8], assets_dir: PathBuf, media: Option<PathBuf>) -> Result<(Viewer, Value), String> {
    let doc = Document::parse(bytes).map_err(|e| e.to_string())?;
    let (mut scene, unread) = read_project(&doc).map_err(|e| e.to_string())?;
    let assets = Assets::load(&assets_dir)?;
    assets.fill_live_params(&mut scene);
    // The renderer keeps compiled pipelines beside the assets, in the app's own folder.
    let mut renderer = Renderer::with_pipeline_cache(assets_dir.parent())?;
    renderer.media_dir = media;
    renderer.premultiplied = true;
    renderer.warm(&scene, &assets);
    let info = json!({
        "ok": true,
        "width": scene.width,
        "height": scene.height,
        "duration_ms": duration_ms(&scene),
        "fphs": scene.fphs,
        "unread": unread,
        // Media on the device the project was made on, for the app to open (am_viewer_media_file).
        "device_media": scene.media.iter().map(|m| &m.uri).filter(|u| u.starts_with("content://")).collect::<Vec<_>>(),
    });
    let inner = Inner {
        project: Project::new(scene),
        assets,
        renderer,
        solo: (0, Vec::new()),
        camera_view: false,
        #[cfg(target_os = "android")]
        window: None,
    };
    Ok((Viewer(Mutex::new(inner), Mutex::new(None), Default::default()), info))
}

fn duration_ms(scene: &Scene) -> i32 {
    scene.elements.iter().map(|e| e.end_time).max().unwrap_or(0).max(0)
}

/// What the app needs after an edit: the new length and whether undo and redo are available.
fn state(p: &Project) -> Value {
    json!({
        "ok": true,
        "duration_ms": duration_ms(&p.scene),
        "width": p.scene.width,
        "height": p.scene.height,
        "fphs": p.scene.fphs,
        "can_undo": p.can_undo(),
        "can_redo": p.can_redo(),
    })
}

fn error(e: impl std::fmt::Display) -> Value {
    json!({ "ok": false, "error": e.to_string() })
}

fn to_c(value: Value) -> *mut c_char {
    // serde_json escapes control characters, so the text never contains an interior NUL.
    CString::new(value.to_string()).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// `p` is null or a NUL-terminated string.
unsafe fn path(p: *const c_char) -> Option<PathBuf> {
    // SAFETY: guaranteed by the caller.
    (!p.is_null()).then(|| PathBuf::from(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()))
}

/// Opens an XML export. `assets` is the folder with AM's `effects/` and `shapes/`; `media`, which
/// may be null, holds the project's `am:` media files. On success `*out` is the viewer and the
/// JSON has `width`, `height`, `duration_ms`, `fphs` and `unread`; on failure `*out` is null.
///
/// # Safety
/// `data` points to `len` readable bytes or is null; `assets` and `media` are null or
/// NUL-terminated; `out` is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_open(
    data: *const u8,
    len: usize,
    assets: *const c_char,
    media: *const c_char,
    out: *mut *mut Viewer,
) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    unsafe { *out = std::ptr::null_mut() };
    let bytes: &[u8] = if data.is_null() { &[] } else { unsafe { std::slice::from_raw_parts(data, len) } };
    // SAFETY: guaranteed by the caller.
    let (Some(assets), media) = (unsafe { path(assets) }, unsafe { path(media) }) else {
        return to_c(error("no assets folder"));
    };
    let value = match catch_unwind(|| open(bytes, assets, media)) {
        Ok(Ok((viewer, info))) => {
            crate::audio::warm(sound_files(&viewer.0.lock().unwrap_or_else(|e| e.into_inner())).into_values().collect());
            // SAFETY: guaranteed by the caller.
            unsafe { *out = Box::into_raw(Box::new(viewer)) };
            info
        }
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    };
    to_c(value)
}

/// Unpacks the AM project package at `package`: writes its media into the folder `media`, to pass
/// to `am_viewer_open`, and returns its projects as the JSON's `projects`: `name` (the entry) and
/// `xml` each, in the package's order.
///
/// # Safety
/// `package` and `media` are null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_package_unpack(package: *const c_char, media: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let (Some(package), Some(media)) = (unsafe { path(package) }, unsafe { path(media) }) else {
        return to_c(error("null argument"));
    };
    let value = match catch_unwind(|| crate::package::unpack(&package, &media)) {
        Ok(Ok(projects)) => json!({
            "ok": true,
            "projects": projects.iter().map(|(name, xml)| json!({ "name": name, "xml": String::from_utf8_lossy(xml) })).collect::<Vec<_>>(),
        }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    };
    to_c(value)
}

/// Motive's backup: writes every file under the folder `dir` into the zip `out` when `write` is
/// 1, else unpacks the zip `dir` into the folder `out` (`crate::backup`); `files` is the count.
///
/// # Safety
/// `dir` and `out` are null or NUL-terminated paths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_backup(dir: *const c_char, out: *const c_char, write: u8) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let (Some(dir), Some(out)) = (unsafe { path(dir) }, unsafe { path(out) }) else {
        return to_c(error("null argument"));
    };
    let done = catch_unwind(|| if write != 0 { crate::backup::write(&dir, &out) } else { crate::backup::read(&dir, &out) });
    to_c(match done {
        Ok(Ok(n)) => json!({ "ok": true, "files": n }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// Writes the project `xml` with the media it names from `media` as an AM project package at
/// `out` ([`crate::package::write`]); answers `{ok, files}`. `device` is null or a JSON object of
/// entry names to their gallery copies.
///
/// # Safety
/// `xml` and `device` are null or NUL-terminated UTF-8; `media` and `out` are null or
/// NUL-terminated paths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_package(xml: *const c_char, media: *const c_char, out: *const c_char, device: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let text = |p: *const c_char| (!p.is_null()).then(|| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned());
    let (Some(xml), Some(media), Some(out)) = (text(xml), unsafe { path(media) }, unsafe { path(out) }) else {
        return to_c(error("null argument"));
    };
    let device: std::collections::HashMap<String, String> = match text(device).map(|d| serde_json::from_str(&d)) {
        None => Default::default(),
        Some(Ok(d)) => d,
        Some(Err(e)) => return to_c(error(format!("gallery copies: {e}"))),
    };
    to_c(match catch_unwind(AssertUnwindSafe(|| crate::package::write(&xml, &media, &out, &device))) {
        Ok(Ok(n)) => json!({ "ok": true, "files": n }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// Gives `to` the media file `from`, both linked to one copy in `pool` (a plain copy where links
/// fail); see [`crate::media_store`].
///
/// # Safety
/// All three are null or NUL-terminated paths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_media_link(from: *const c_char, to: *const c_char, pool: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let (Some(from), Some(to), Some(pool)) = (unsafe { path(from) }, unsafe { path(to) }, unsafe { path(pool) }) else {
        return to_c(error("null argument"));
    };
    to_c(match crate::media_store::link_or_copy(&from, &to, &pool) {
        Ok(()) => json!({ "ok": true }),
        Err(e) => error(e.to_string()),
    })
}

/// A media file's display size and length: `{ok, width, height, ms}`.
///
/// # Safety
/// `file` is null or a NUL-terminated path.
#[cfg(not(target_os = "android"))]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_media_probe(file: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let Some(file) = (unsafe { path(file) }) else {
        return to_c(error("null argument"));
    };
    to_c(match crate::video::probe(&file) {
        Some((w, h, ms)) => json!({ "ok": true, "width": w, "height": h, "ms": ms }),
        None => error("the system could not read the file"),
    })
}

/// Pools the media files of the projects under `root` in `pool`, one copy per content, and drops
/// pool files nothing links to (see [`crate::media_store::dedupe`]); answers the bytes freed.
///
/// # Safety
/// Both are null or NUL-terminated paths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_media_dedupe(root: *const c_char, pool: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let (Some(root), Some(pool)) = (unsafe { path(root) }, unsafe { path(pool) }) else {
        return to_c(error("null argument"));
    };
    to_c(match catch_unwind(|| crate::media_store::dedupe(&root, &pool)) {
        Ok(Ok(freed)) => json!({ "ok": true, "freed": freed }),
        Ok(Err(e)) => error(e.to_string()),
        Err(_) => error("internal error"),
    })
}

/// Renders the frame at `t_ms` at `w` x `h` pixels into `rgba`: w × h × 4 bytes, premultiplied alpha,
/// rows from the top. A size below the scene's draws a smaller preview, as AM does. The JSON
/// lists in `skipped` what was not drawn.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `rgba` points to `len` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_render(viewer: *mut Viewer, t_ms: i64, w: u32, h: u32, rgba: *mut u8, len: usize) -> *mut c_char {
    if viewer.is_null() || rgba.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    let value = match catch_unwind(AssertUnwindSafe(|| preview(&v, |r, s| r.render_sized(s, &v.assets, t_ms, w, h)))) {
        Ok(Ok(frame)) if frame.rgba.len() == len => {
            // SAFETY: `rgba` has `len` writable bytes, and `len` is the frame's size.
            unsafe { std::ptr::copy_nonoverlapping(frame.rgba.as_ptr(), rgba, len) };
            json!({ "ok": true, "skipped": frame.skipped })
        }
        Ok(Ok(frame)) => error(format!("buffer has {len} bytes, frame needs {}", frame.rgba.len())),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    };
    to_c(value)
}

/// The timeline header's picture of the layer at `path` (a JSON array of ids), at most `max` px
/// on its longer side, into `rgba` (premultiplied, `len` >= max * max * 4 bytes). The JSON result
/// has `width` and `height`, both 0 when the layer has no area.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `path` is null or NUL-terminated;
/// `rgba` is null or has `len` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_thumbnail(viewer: *mut Viewer, path: *const c_char, max: u32, rgba: *mut u8, len: usize) -> *mut c_char {
    if viewer.is_null() || path.is_null() || rgba.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (v, path) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(path) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let path: Vec<i64> = serde_json::from_str(&path).map_err(|e| e.to_string())?;
        v.renderer.thumbnail(&v.project.scene, &v.assets, &path, max)
    }));
    to_c(match value {
        Ok(Ok(None)) => json!({ "ok": true, "width": 0, "height": 0 }),
        Ok(Ok(Some(frame))) if frame.rgba.len() <= len => {
            // SAFETY: `rgba` has `len` writable bytes, at least the frame's size.
            unsafe { std::ptr::copy_nonoverlapping(frame.rgba.as_ptr(), rgba, frame.rgba.len()) };
            json!({ "ok": true, "width": frame.width, "height": frame.height })
        }
        Ok(Ok(Some(frame))) => error(format!("buffer has {len} bytes, thumbnail needs {}", frame.rgba.len())),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// A timeline tile of media `uri`, straight RGBA in `rgba` (`len` >= max * max * 4 bytes): for a
/// video (`video` 1) the picture AM shows for media time `ms`, fitted inside `max` px; for an
/// image the whole image fitted inside `max` px. The JSON result has `width` and `height`, both 0
/// when the file cannot be read. Takes the viewer's lock only to find the file.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `uri` is null or NUL-terminated;
/// `rgba` is null or has `len` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_media_thumb(viewer: *mut Viewer, uri: *const c_char, ms: i64, video: u8, max: u32, rgba: *mut u8, len: usize) -> *mut c_char {
    if viewer.is_null() || uri.is_null() || rgba.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let uri = unsafe { CStr::from_ptr(uri) }.to_string_lossy();
    // `file://` is a picked file outside the project (the color picker's From Image).
    let file = match uri.strip_prefix("file://") {
        Some(path) => Some(std::path::PathBuf::from(path)),
        // SAFETY: guaranteed by the caller.
        None => unsafe { lock(viewer) }.renderer.media_file(&uri),
    };
    let value = catch_unwind(AssertUnwindSafe(|| {
        let file = file?;
        if video != 0 {
            return crate::video::thumb(&file, ms, max as usize);
        }
        let decode = image::ImageReader::open(&file).ok()?.with_guessed_format().ok()?.decode().ok()?;
        let small = decode.thumbnail(max, max).into_rgba8();
        Some((small.width() as usize, small.height() as usize, small.into_raw()))
    }));
    to_c(match value {
        Ok(None) => json!({ "ok": true, "width": 0, "height": 0 }),
        Ok(Some((w, h, px))) if px.len() <= len => {
            // SAFETY: `rgba` has `len` writable bytes, at least the picture's size.
            unsafe { std::ptr::copy_nonoverlapping(px.as_ptr(), rgba, px.len()) };
            json!({ "ok": true, "width": w, "height": h })
        }
        Ok(Some(_)) => error("buffer too small"),
        Err(_) => error("internal error"),
    })
}

/// The waveform of the sound of media `uri` (`audio::peaks`): `count` values written to `out`
/// (at most `len`), and `done` false while the file is still being decoded.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `uri` is null or NUL-terminated;
/// `out` is null or has `len` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_peaks(viewer: *mut Viewer, uri: *const c_char, out: *mut i8, len: usize) -> *mut c_char {
    if viewer.is_null() || uri.is_null() || out.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let uri = unsafe { CStr::from_ptr(uri) }.to_string_lossy();
    // SAFETY: guaranteed by the caller.
    let file = unsafe { lock(viewer) }.renderer.media_file(&uri);
    let value = catch_unwind(AssertUnwindSafe(|| crate::audio::peaks(&file?)));
    to_c(match value {
        Ok(None) => json!({ "ok": true, "count": 0, "done": true }),
        Ok(Some((peaks, done))) => {
            let n = peaks.len().min(len);
            // SAFETY: `out` has `len` writable bytes, at least `n`.
            unsafe { std::ptr::copy_nonoverlapping(peaks.as_ptr(), out, n) };
            json!({ "ok": true, "count": n, "done": done && n == peaks.len() })
        }
        Err(_) => error("internal error"),
    })
}

/// The beats of the sound of media `uri` (`audio::beats`, Motive's Bookmark Beats): `bpm`, and
/// `onsets`, `kicks` and `beats` in ms from the start of the file. Waits for the decode.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `uri` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_beats(viewer: *mut Viewer, uri: *const c_char) -> *mut c_char {
    if viewer.is_null() || uri.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let uri = unsafe { CStr::from_ptr(uri) }.to_string_lossy();
    // SAFETY: guaranteed by the caller.
    let file = unsafe { lock(viewer) }.renderer.media_file(&uri);
    let value = catch_unwind(AssertUnwindSafe(|| crate::audio::beats(&file?)));
    to_c(match value {
        Ok(None) => error("no sound in this file"),
        Ok(Some(b)) => json!({ "ok": true, "bpm": b.bpm, "onsets": b.onsets, "strength": b.strength, "kicks": b.kicks, "beats": b.beats }),
        Err(_) => error("internal error"),
    })
}

/// The bounds of the layer at `path` (a JSON array of ids) at `t_ms`, as AM's `boundsAtTime`
/// gives them: `bounds` is `[left, top, right, bottom]` in the scene holding the layer, and
/// `unit` is `Renderer::unit_size` (null while the layer has a size).
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `path` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_bounds(viewer: *mut Viewer, path: *const c_char, t_ms: i64) -> *mut c_char {
    if viewer.is_null() || path.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (v, path) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(path) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let path: Vec<i64> = serde_json::from_str(&path).map_err(|e| e.to_string())?;
        let bounds = v.renderer.bounds(&v.project.scene, &v.assets, &path, t_ms)?;
        Ok::<_, String>((bounds, v.renderer.unit_size(&v.project.scene, &v.assets, &path, t_ms)?))
    }));
    to_c(match value {
        Ok(Ok((b, unit))) => json!({ "ok": true, "bounds": b, "unit": unit }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// The layers hit at point (`x`, `y`) of the scene at `parent` (a JSON array of group ids) at
/// `t_ms`, as `Renderer::hits` gives them: `hits` holds their ids, bottom first.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `parent` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_hits(viewer: *mut Viewer, parent: *const c_char, x: f32, y: f32, t_ms: i64) -> *mut c_char {
    if viewer.is_null() || parent.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (v, parent) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(parent) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let parent: Vec<i64> = serde_json::from_str(&parent).map_err(|e| e.to_string())?;
        v.renderer.hits(&v.project.scene, &v.assets, &parent, x, y, t_ms)
    }));
    to_c(match value {
        Ok(Ok(h)) => json!({ "ok": true, "hits": h }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// The selection outline of the layer at `path` (a JSON array of ids) at `t_ms`, as
/// `Renderer::selection` gives it: `polys` (lists of `[x, y]` in the scene holding the layer) and
/// `dot` (or null).
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `path` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_selection(viewer: *mut Viewer, path: *const c_char, t_ms: i64) -> *mut c_char {
    if viewer.is_null() || path.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (v, path) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(path) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let path: Vec<i64> = serde_json::from_str(&path).map_err(|e| e.to_string())?;
        v.renderer.selection(&v.project.scene, &v.assets, &path, t_ms)
    }));
    to_c(match value {
        Ok(Ok((polys, dot))) => json!({ "ok": true, "polys": polys, "dot": dot }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// The live shape edit mode data of the layer at `path` (a JSON array of ids) at `t_ms`, as
/// `Renderer::handles` gives it, under `handles`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `path` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_handles(viewer: *mut Viewer, path: *const c_char, t_ms: i64) -> *mut c_char {
    if viewer.is_null() || path.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (v, path) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(path) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let path: Vec<i64> = serde_json::from_str(&path).map_err(|e| e.to_string())?;
        v.renderer.handles(&v.project.scene, &v.assets, &path, t_ms)
    }));
    to_c(match value {
        Ok(Ok(h)) => json!({ "ok": true, "handles": h }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// Applies one edit, given as the JSON form of `am_core::model::ops::Op`, as one undo step.
/// The JSON result has `duration_ms`, `can_undo` and `can_redo`. A failed edit changes nothing.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `op` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_apply(viewer: *mut Viewer, op: *const c_char) -> *mut c_char {
    if viewer.is_null() || op.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (mut v, op) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(op) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let op: Op = serde_json::from_str(&op).map_err(|e| e.to_string())?;
        let op = match op {
            Op::Align { paths, action, ms } => Op::Batch { ops: align(&v, &paths, &action, ms) },
            Op::DragHandle { path, handle, from, to, ms, t, lock, from_center } => {
                Op::Batch { ops: v.renderer.drag_handle(&v.project.scene, &v.assets, &path, handle, from, to, ms, t, lock, from_center)? }
            }
            op => op,
        };
        // An align with nothing to move is no edit, and no undo step.
        if op != (Op::Batch { ops: Vec::new() }) {
            v.project.apply(&op)?;
        }
        // A shape just added gets its parameters, as AM gives a new shape every default.
        let v = &mut *v;
        v.assets.fill_live_params(&mut v.project.scene);
        // A sound just added is decoded now; ones already decoded cost nothing.
        crate::audio::warm(sound_files(&v).into_values().collect());
        Ok::<_, String>(state(&v.project))
    }));
    to_c(match value {
        Ok(Ok(state)) => state,
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// [`Op::Align`] as translates: each layer's bounds (none for audio, nulls and cameras) and
/// location at `ms` in its scope's time, in one call instead of one bounds call per layer.
fn align(v: &Inner, paths: &[Vec<i64>], action: &str, ms: i32) -> Vec<Op> {
    use am_core::model::ElementKind;
    let scene = &v.project.scene;
    let items: Vec<AlignItem> = paths
        .iter()
        .filter_map(|p| {
            let e = element_at(scene, p)?;
            let visual = !matches!(e.kind, ElementKind::Audio | ElementKind::Camera(_) | ElementKind::NullObject);
            let t = (ms - e.start_time) as f32 / (e.end_time - e.start_time).max(1) as f32;
            let at = e.transform.location.value_at(t);
            let bounds = if visual { v.renderer.bounds(scene, &v.assets, p, ms as i64).ok() } else { None };
            Some(AlignItem { path: p.clone(), bounds, location: [at[0], at[1]] })
        })
        .collect();
    align_ops(&items, action)
}

/// Opens (`open`) or closes an undo batch: the edits applied between are one undo step, as
/// during a drag. Undo and redo close it. The result is as for `am_viewer_apply`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_batch(viewer: *mut Viewer, open: bool) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let mut v = unsafe { lock(viewer) };
    v.project.batch(open);
    to_c(state(&v.project))
}

/// Undoes (`redo` false) or redoes one edit. `changed` is false when there was nothing to
/// undo or redo; the rest is as for `am_viewer_apply`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_undo(viewer: *mut Viewer, redo: bool) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let mut v = unsafe { lock(viewer) };
    let p = &mut v.project;
    let changed = if redo { p.redo() } else { p.undo() };
    let mut value = state(p);
    value["changed"] = changed.into();
    to_c(value)
}

/// Draws media `uri` from the file at `path`: the app opens the phone's `content://` media.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `uri` and `path` are null or
/// NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_media_file(viewer: *mut Viewer, uri: *const c_char, path: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let (Some(uri), Some(path)) = (unsafe { self::path(uri) }, unsafe { self::path(path) }) else {
        return to_c(error("null argument"));
    };
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let mut v = unsafe { lock(viewer) };
    v.renderer.media_files.insert(uri.to_string_lossy().into_owned(), path);
    crate::audio::warm(sound_files(&v).into_values().collect());
    to_c(json!({ "ok": true }))
}

/// Starts the project's sound from `t_ms`, replacing any that plays. Read where it is with
/// `am_viewer_play_ms` and stop it with `am_viewer_stop`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_play(viewer: *mut Viewer, t_ms: i64) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (scene, files) = {
        let v = unsafe { lock(viewer) };
        (v.project.scene.clone(), sound_files(&v))
    };
    // SAFETY: guaranteed by the caller.
    let mut sound = unsafe { &*viewer }.1.lock().unwrap_or_else(|e| e.into_inner());
    *sound = Some(crate::audio::Playback::start(scene, files, t_ms));
    to_c(json!({ "ok": true }))
}

/// Draws the preview with `draw`: the Solo mode's scene, seen as the camera view button says.
fn preview<T>(v: &Inner, draw: impl FnOnce(&Renderer, &am_core::model::scene::Scene) -> T) -> T {
    v.renderer.camera_view.set(v.camera_view);
    let out = draw(&v.renderer, &preview_scene(v));
    v.renderer.camera_view.set(true);
    out
}

/// Turns AM's camera view on or off for the preview.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_camera_view(viewer: *mut Viewer, on: u8) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    unsafe { lock(viewer) }.camera_view = on != 0;
    to_c(json!({ "ok": true }))
}

/// The scene the preview draws: the project's, changed by the Solo mode.
fn preview_scene(v: &Inner) -> std::borrow::Cow<'_, am_core::model::scene::Scene> {
    let (mode, ids) = &v.solo;
    if *mode == 0 || ids.is_empty() {
        return std::borrow::Cow::Borrowed(&v.project.scene);
    }
    let mut scene = v.project.scene.clone();
    for e in &mut scene.elements {
        let picked = ids.contains(&e.id);
        match mode {
            1 if !picked => e.hidden = true,
            2 if picked => e.transform.opacity = am_core::model::keyable::Keyable::constant(0.5),
            _ => {}
        }
    }
    std::borrow::Cow::Owned(scene)
}

/// Makes the font file at `path` the one the renderer uses for `name` (what
/// `text::font_file` gives for a font id), for fonts downloaded or imported after opening.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `name` and `path` are null or
/// NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_add_font(viewer: *mut Viewer, name: *const c_char, path: *const c_char) -> *mut c_char {
    if viewer.is_null() || name.is_null() || path.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (mut v, name, path) = unsafe {
        (lock(viewer), CStr::from_ptr(name).to_string_lossy().into_owned(), CStr::from_ptr(path).to_string_lossy().into_owned())
    };
    to_c(match std::fs::read(&path) {
        Ok(bytes) => {
            v.assets.fonts.insert(name, bytes);
            json!({ "ok": true })
        }
        Err(e) => error(format!("cannot read {path}: {e}")),
    })
}

/// Sets the Solo mode: `mode` 0 normal, 1 solo, 2 half opacity, for the main scene layers
/// `ids` (a JSON array).
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `ids` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_solo(viewer: *mut Viewer, mode: i32, ids: *const c_char) -> *mut c_char {
    if viewer.is_null() || ids.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (mut v, ids) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(ids) }.to_string_lossy());
    to_c(match serde_json::from_str::<Vec<i64>>(&ids) {
        Ok(ids) => {
            v.solo = (mode, ids);
            json!({ "ok": true })
        }
        Err(e) => error(e.to_string()),
    })
}

/// The files of the media URIs whose sound the mix plays.
fn sound_files(v: &Inner) -> std::collections::HashMap<String, PathBuf> {
    let uris = v.project.scene.elements.iter().flat_map(|e| [e.src.as_deref(), e.fill_video.as_deref()]).flatten();
    uris.filter_map(|u| Some((u.to_owned(), v.renderer.media_file(u)?))).collect()
}

/// Writes the project to `path` as `options` asks (JSON, see `export::Options`: an MP4, GIF or
/// ZIP of frames, all or part of the scene). Blocks until done; other calls on the viewer wait.
/// Follow it with `am_viewer_export_progress` and stop it with `am_viewer_export_cancel`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `path` and `options` are null or
/// NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_export(viewer: *mut Viewer, path: *const c_char, options: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let (Some(path), Some(options)) = (unsafe { self::path(path) }, unsafe { self::path(options) }) else { return to_c(error("null argument")) };
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    let opts = match crate::export::Options::parse(&options.to_string_lossy()) {
        Ok(o) => o,
        Err(e) => return to_c(error(e)),
    };
    // SAFETY: guaranteed by the caller.
    let progress = &unsafe { &*viewer }.2;
    progress.cancel.store(false, std::sync::atomic::Ordering::Relaxed);
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    let files = sound_files(&v);
    let run = || crate::export::export(&v.renderer, &v.project.scene, &v.assets, &files, &path, &opts, progress);
    to_c(match catch_unwind(AssertUnwindSafe(run)) {
        Ok(Ok(())) => json!({ "ok": true }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// AM's size estimate for an export with `options` (JSON, as `am_viewer_export`), and the
/// bitrate and size it would use: `{"ok": true, "bytes", "video_bitrate", "width", "height",
/// "fphs"}`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `options` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_export_estimate(viewer: *mut Viewer, options: *const c_char) -> *mut c_char {
    // SAFETY: guaranteed by the caller.
    let Some(options) = (unsafe { self::path(options) }) else { return to_c(error("null argument")) };
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    let opts = match crate::export::Options::parse(&options.to_string_lossy()) {
        Ok(o) => o,
        Err(e) => return to_c(error(e)),
    };
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    let scene = &v.project.scene;
    let (width, height) = crate::export::size(scene, &opts);
    let fphs = crate::export::rate_fphs(scene.fphs.max(1), opts.rate);
    to_c(json!({
        "ok": true,
        "bytes": crate::export::estimate(scene, &opts),
        "video_bitrate": crate::export::scene_bitrate(scene, &opts),
        "width": width,
        "height": height,
        "fphs": fphs,
    }))
}

/// How far the running export is: `{"ok": true, "done": frames, "total": frames}`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_export_progress(viewer: *mut Viewer) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    use std::sync::atomic::Ordering::Relaxed;
    // SAFETY: guaranteed by the caller.
    let p = &unsafe { &*viewer }.2;
    to_c(json!({ "ok": true, "done": p.done.load(Relaxed), "total": p.total.load(Relaxed) }))
}

/// The running export's last frame, small (`export::PREVIEW_MAX` on its longer side), into `rgba`
/// (straight RGBA, `len` >= PREVIEW_MAX² × 4 bytes): `{"ok": true, "width", "height"}`, both 0
/// before the first frame.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `rgba` is null or has `len` writable
/// bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_export_frame(viewer: *mut Viewer, rgba: *mut u8, len: usize) -> *mut c_char {
    if viewer.is_null() || rgba.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let p = &unsafe { &*viewer }.2;
    let frame = p.frame.lock().unwrap_or_else(|e| e.into_inner());
    let (w, h) = match frame.as_ref() {
        Some(f) if f.rgba.len() <= len => {
            // SAFETY: `rgba` has `len` writable bytes, and the frame fits.
            unsafe { std::ptr::copy_nonoverlapping(f.rgba.as_ptr(), rgba, f.rgba.len()) };
            (f.width, f.height)
        }
        _ => (0, 0),
    };
    to_c(json!({ "ok": true, "width": w, "height": h }))
}

/// Stops the running export, which then fails with "cancelled".
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_export_cancel(viewer: *mut Viewer) {
    if !viewer.is_null() {
        // SAFETY: guaranteed by the caller.
        unsafe { &*viewer }.2.cancel.store(true, std::sync::atomic::Ordering::Relaxed);
    }
}

/// Where the sound is on the timeline in ms, or -1 when nothing plays and the app keeps time.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_play_ms(viewer: *mut Viewer) -> i64 {
    if viewer.is_null() {
        return -1;
    }
    // SAFETY: guaranteed by the caller.
    let sound = unsafe { &*viewer }.1.lock().unwrap_or_else(|e| e.into_inner());
    sound.as_ref().and_then(|p| p.ms()).unwrap_or(-1)
}

/// The level of the sound heard now (`Playback::level`), 0 when nothing plays.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_level(viewer: *mut Viewer) -> f32 {
    if viewer.is_null() {
        return 0.0;
    }
    // SAFETY: guaranteed by the caller.
    let sound = unsafe { &*viewer }.1.lock().unwrap_or_else(|e| e.into_inner());
    sound.as_ref().map_or(0.0, |p| p.level())
}

/// Stops the project's sound.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_stop(viewer: *mut Viewer) {
    if !viewer.is_null() {
        // SAFETY: guaranteed by the caller.
        *unsafe { &*viewer }.1.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }
}

/// The project as AM XML, in `xml`.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_save(viewer: *mut Viewer) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    to_c(match catch_unwind(AssertUnwindSafe(|| write_project(&v.project.scene))) {
        Ok(xml) => json!({ "ok": true, "xml": xml }),
        Err(_) => error("internal error"),
    })
}

/// The layer tree with the editable values at `t_ms`, in `layers`; see
/// `am_core::model::ops::outline` for the fields.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_layers(viewer: *mut Viewer, t_ms: i64) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    let scene = |s: &am_core::model::Scene| {
        let c = s.background;
        json!({ "title": s.title, "width": s.width, "height": s.height, "fps": s.fphs as f64 / 100.0,
                "background": [c.r, c.g, c.b, c.a], "bookmarks": bookmarks(s), "thumbnail_ms": s.thumbnail_time })
    };
    to_c(match catch_unwind(AssertUnwindSafe(|| (outline(&v.project.scene, t_ms as f64), scene(&v.project.scene)))) {
        Ok((layers, scene)) => json!({ "ok": true, "layers": layers, "scene": scene }),
        Err(_) => error("internal error"),
    })
}

/// The layer at `path` (a JSON array of ids), or the layers at several paths (an array of such
/// arrays), as XML in `xml`, for the `paste` and `paste_style` ops.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed; `path` is null or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_copy(viewer: *mut Viewer, path: *const c_char) -> *mut c_char {
    if viewer.is_null() || path.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let (v, path) = (unsafe { lock(viewer) }, unsafe { CStr::from_ptr(path) }.to_string_lossy());
    let value = catch_unwind(AssertUnwindSafe(|| {
        let paths: Vec<Vec<i64>> = match serde_json::from_str::<Vec<i64>>(&path) {
            Ok(one) => vec![one],
            Err(_) => serde_json::from_str(&path).map_err(|e| e.to_string())?,
        };
        am_core::model::ops::copy_layers_xml(&v.project.scene, &paths)
    }));
    to_c(match value {
        Ok(Ok(xml)) => json!({ "ok": true, "xml": xml }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// Every effect and every live shape with their parameters, in `effects` and `shapes`; see
/// `effects::catalog`.
///
/// # Safety
/// `assets` is null or a NUL-terminated path to AM's extracted assets.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_catalog(assets: *const c_char) -> *mut c_char {
    if assets.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let dir = PathBuf::from(unsafe { CStr::from_ptr(assets) }.to_string_lossy().into_owned());
    let strings = dir.join("effects/strings.json");
    let read = || Ok::<_, String>((crate::effects::catalog(&dir.join("effects"), &strings)?, crate::effects::catalog(&dir.join("shapes"), &strings)?));
    to_c(match catch_unwind(read) {
        Ok(Ok((effects, shapes))) => json!({ "ok": true, "effects": effects, "shapes": shapes }),
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// The live shapes the add menu offers, in `shapes`: each with `id` (the short id `add_shape`
/// takes), `closed` and `path`, its default outline as SVG path data in shape units.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not closed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_shapes(viewer: *mut Viewer) -> *mut c_char {
    if viewer.is_null() {
        return to_c(error("null argument"));
    }
    // SAFETY: guaranteed by the caller.
    let v = unsafe { lock(viewer) };
    to_c(match catch_unwind(AssertUnwindSafe(|| v.assets.menu_shapes())) {
        Ok(Ok(shapes)) => {
            let shapes: Vec<Value> = shapes
                .iter()
                .map(|(id, o)| json!({ "id": id, "closed": o.closed, "path": svg_path(o) }))
                .collect();
            json!({ "ok": true, "shapes": shapes })
        }
        Ok(Err(e)) => error(e),
        Err(_) => error("internal error"),
    })
}

/// SVG path data for an outline, with the curves `lib.rs` draws for it.
fn svg_path(o: &crate::shapes::Outline) -> String {
    let k = &o.knots;
    let Some(first) = k.first() else { return String::new() };
    let mut d = format!("M{} {}", first.p[0], first.p[1]);
    for i in 0..k.len() {
        let next = match k.get(i + 1) {
            Some(n) => n,
            None if o.closed => &k[0],
            None => break,
        };
        match (k[i].handle_out, next.handle_in) {
            (None, None) => d += &format!("L{} {}", next.p[0], next.p[1]),
            (a, c) => {
                let [a, c] = [a.unwrap_or(k[i].p), c.unwrap_or(next.p)];
                d += &format!("C{} {} {} {} {} {}", a[0], a[1], c[0], c[1], next.p[0], next.p[1]);
            }
        }
    }
    if o.closed {
        d.push('Z');
    }
    d
}

/// Releases a viewer. Null is ignored.
///
/// # Safety
/// `viewer` comes from `am_viewer_open` and is not used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_viewer_close(viewer: *mut Viewer) {
    if !viewer.is_null() {
        // SAFETY: created by Box::into_raw in `am_viewer_open`.
        let viewer = unsafe { Box::from_raw(viewer) };
        // shortcut: pipelines compiled in a session the app is killed in are compiled again next
        // time; also save on the app's pause if that shows up in measurements.
        let _ = catch_unwind(AssertUnwindSafe(|| viewer.0.lock().unwrap_or_else(|e| e.into_inner()).renderer.save_pipeline_cache()));
        drop(viewer);
    }
}

/// Releases a string returned by this library. Null is ignored.
///
/// # Safety
/// `s` comes from this library and is not used or freed again afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn am_render_string_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: produced by CString::into_raw in `to_c`.
        drop(unsafe { CString::from_raw(s) });
    }
}
