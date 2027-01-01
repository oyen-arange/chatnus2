//! Renders a scene frame to RGBA with wgpu.
//!
//! Each visible shape layer is drawn into its own texture, run through its shader effects
//! (spec 04 Part B), and composited over the frame with its opacity. What is not drawn is listed
//! in [`Frame::skipped`] instead of being drawn wrong without notice.

pub mod audio;
pub mod backup;
pub mod beats;
pub mod effects;
pub mod export;
mod nanovg;
pub mod ffi;
pub mod media_store;
/// The system's decoders and encoders: AVFoundation on a Mac, Media Foundation on Windows.
#[cfg(target_vendor = "apple")]
#[path = "os/mac.rs"]
mod os;
#[cfg(windows)]
#[path = "os/windows.rs"]
mod os;
pub mod package;
pub mod repeat;
pub mod scripts;
pub mod shapes;
pub mod text;
pub mod video;

use am_core::model::eval::{Affine, Env, TransformValue, frame_middle_ms, frame_number, retime_nested};
use am_core::model::shape::{Direction, DrawingTool, EdgeDecoration, EdgeKind, GradientType, Stroke};
use am_core::model::{Align, Color, ElementKind, FillType, Keyable, MediaFillMode, Scene, SceneElement};
use effects::{EffectDef, Iterations, LayerSpace, ParamKind, TexSrc, UValue};
use lyon_tessellation::math::point;
use lyon_tessellation::path::Path;
use lyon_tessellation::{
    BuffersBuilder, FillOptions, FillRule, FillTessellator, FillVertex,
    VertexBuffers,
};
use scripts::{Clock, ElState, Group};
use shapes::{Assets, Outline};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;
use wgpu::util::DeviceExt;

/// An RGBA8 image, straight (not premultiplied) alpha, plus what the renderer left out.
pub struct Frame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
    pub skipped: Vec<String>,
}

impl Frame {
    pub fn pixel(&self, x: u32, y: u32) -> [u8; 4] {
        let i = ((y * self.width + x) * 4) as usize;
        [self.rgba[i], self.rgba[i + 1], self.rgba[i + 2], self.rgba[i + 3]]
    }

    pub fn write_png(&self, path: &std::path::Path) -> Result<(), String> {
        let file = std::fs::File::create(path).map_err(|e| format!("{}: {e}", path.display()))?;
        let mut enc = png::Encoder::new(std::io::BufWriter::new(file), self.width, self.height);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        let mut w = enc.write_header().map_err(|e| e.to_string())?;
        w.write_image_data(&self.rgba).map_err(|e| e.to_string())
    }
}

/// When a scene is drawn: `ms` on its timeline, its frame rate, and the root scene's, which sets
/// the previous-frame step (`RenderEnvironment.rootFPHS`). `nested`: inside a group, where AM
/// views the scene through a default camera and ignores its camera layers.
#[derive(Clone, Copy, PartialEq)]
struct At {
    ms: i64,
    fphs: i32,
    root_fphs: i32,
    nested: bool,
    /// Whether the scene's camera layers are looked through: AM's preview with camera view off
    /// uses its default camera instead (SceneRenderingKt:311).
    cameras: bool,
}

#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Vertex {
    /// Normalized device coordinates.
    pos: [f32; 2],
    /// Premultiplied RGBA, multiplied with the fill texture.
    color: [f32; 4],
    /// Fill texture coordinates. A media fill stores 0..1 over the layer bounds here until
    /// `draw_fill` maps them by `mediaFillMode`.
    uv: [f32; 2],
    /// NanoVG's `ftcoord` and `strokeMult`: the fragment keeps min(1, (1 - |2u - 1|) * mult) of
    /// its color, which fades an antialiased fringe out. `FULL` keeps all of it.
    aa: [f32; 3],
}

const FULL: [f32; 3] = [0.5, 1.0, 1.0];

const FILL_SHADER: &str = r#"
struct VOut { @builtin(position) pos: vec4<f32>, @location(0) color: vec4<f32>, @location(1) uv: vec2<f32>, @location(2) aa: vec3<f32> };
@vertex fn vs(@location(0) p: vec2<f32>, @location(1) c: vec4<f32>, @location(2) uv: vec2<f32>, @location(3) aa: vec3<f32>) -> VOut {
    var o: VOut;
    o.pos = vec4<f32>(p, 0.0, 1.0);
    o.color = c;
    o.uv = uv;
    o.aa = aa;
    return o;
}
@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var smp: sampler;
// `kind.x`: 0 the texture times the vertex color; 1 to 3 AM's assets/shaders/grad_{linear,radial,
// sweep}.frag; 4 tex2d_solid.frag and 5 to 7 tex2d_grad_{linear,radial,sweep}.frag, which paint
// over a group's texture with opacity `kind.y`; 8 assets/shaders/points.frag, a round dot over the
// quad. `ends` holds start.xy and end.xy, 0..1 over the layer bounds as `uv` is.
struct Grad { kind: vec4<f32>, ends: vec4<f32>, color_start: vec4<f32>, color_end: vec4<f32> };
@group(0) @binding(2) var<uniform> grad: Grad;
fn ramp(st: vec2<f32>, kind: f32) -> vec4<f32> {
    let start = grad.ends.xy;
    let end = grad.ends.zw;
    var f: f32;
    if kind == 1.0 || kind == 5.0 {
        let b = end - start;
        let p = clamp(dot(st - start, b) / dot(b, b), 0.0, 1.0) * b + start;
        f = smoothstep(0.0, 1.0, distance(p, start) / distance(end, start));
    } else if kind == 2.0 || kind == 6.0 {
        f = smoothstep(0.0, 1.0, distance(st, start) / distance(end, start));
    } else {
        let xy = st - start;
        let zw = end - start;
        // GLSL atan(y, x) with y = x component, as AM writes it.
        let a = atan2(xy.x, xy.y) - atan2(zw.x, zw.y);
        if kind == 3.0 {
            // GLSL mod floors.
            let m = a + 6.28;
            f = (m - 6.28 * floor(m / 6.28)) / 6.28;
        } else {
            f = (a + 3.14) / 6.28;
        }
    }
    return mix(grad.color_start, grad.color_end, f);
}
@fragment fn fs(v: VOut) -> @location(0) vec4<f32> {
    return paint(v) * min(1.0, (1.0 - abs(v.aa.x * 2.0 - 1.0)) * v.aa.z) * min(1.0, v.aa.y);
}
fn paint(v: VOut) -> vec4<f32> {
    let kind = grad.kind.x;
    if kind >= 1.0 && kind <= 3.0 {
        // AM paints the gradient as a quad over the bounds, clipped by the outline's stencil.
        if any(v.uv < vec2<f32>(-1e-5)) || any(v.uv > vec2<f32>(1.0 + 1e-5)) {
            discard;
        }
        return ramp(v.uv, kind);
    }
    if kind == 8.0 {
        return v.color * smoothstep(0.0, 0.3, 1.0 - distance(v.uv, vec2<f32>(0.5)) * 2.0);
    }
    // `fit` leaves part of the bounds outside the image.
    if any(v.uv < vec2<f32>(0.0)) || any(v.uv > vec2<f32>(1.0)) {
        return vec4<f32>(0.0);
    }
    let dst = textureSampleLevel(image, smp, v.uv, 0.0);
    if kind == 0.0 {
        return dst * v.color;
    }
    // AM's group quad runs `st` up from the bottom edge; a text bitmap's (`kind.z` 1) runs down.
    var src = grad.color_start;
    if kind > 4.0 {
        src = ramp(vec2<f32>(v.uv.x, select(1.0 - v.uv.y, v.uv.y, grad.kind.z == 1.0)), kind);
    }
    return (src * dst.a + dst * (1.0 - src.a) * vec4<f32>(1.0, 1.0, 1.0, dst.a)) * grad.kind.y;
}
"#;

/// One triangle over the whole target. `acScreenNorm` runs 0 to 1 with y up, as in AM.
const FULLSCREEN_SHADER: &str = r#"
struct VOut { @builtin(position) pos: vec4<f32>, @location(0) screen_norm: vec2<f32> };
@vertex fn fullscreen(@builtin(vertex_index) i: u32) -> VOut {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    var o: VOut;
    o.pos = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
    o.screen_norm = p;
    return o;
}
@group(0) @binding(0) var layer: texture_2d<f32>;
@group(0) @binding(1) var<uniform> opacity: vec4<f32>;
@fragment fn composite(v: VOut) -> @location(0) vec4<f32> {
    return textureLoad(layer, vec2<i32>(v.pos.xy), 0) * opacity.x;
}
"#;

/// YUV 4:2:0 planes to RGBA, turned clockwise by `k.rot`: `video::to_rgba` on the GPU. Each
/// output pixel reads its luma sample and interpolates chroma bilinearly between sample centres.
const YUV_SHADER: &str = r#"
struct K { kr: f32, kb: f32, y0: f32, ys: f32, cs: f32, rot: u32 };
@group(0) @binding(0) var ty: texture_2d<f32>;
@group(0) @binding(1) var tu: texture_2d<f32>;
@group(0) @binding(2) var tv: texture_2d<f32>;
@group(0) @binding(3) var<uniform> k: K;
fn bilerp(t: texture_2d<f32>, i0: vec2<i32>, i1: vec2<i32>, f: vec2<f32>) -> f32 {
    let top = mix(textureLoad(t, i0, 0).r, textureLoad(t, vec2<i32>(i1.x, i0.y), 0).r, f.x);
    let bottom = mix(textureLoad(t, vec2<i32>(i0.x, i1.y), 0).r, textureLoad(t, i1, 0).r, f.x);
    return mix(top, bottom, f.y) * 255.0;
}
@fragment fn yuv(v: VOut) -> @location(0) vec4<f32> {
    let o = vec2<i32>(v.pos.xy);
    let size = vec2<i32>(textureDimensions(ty));
    var s = o;
    switch k.rot {
        case 90u: { s = vec2<i32>(o.y, size.y - 1 - o.x); }
        case 180u: { s = size - 1 - o; }
        case 270u: { s = vec2<i32>(size.x - 1 - o.y, o.x); }
        default: {}
    }
    let cn = vec2<i32>(textureDimensions(tu));
    let c = max((vec2<f32>(s) + 0.5) / 2.0 - 0.5, vec2<f32>(0.0));
    let i0 = min(vec2<i32>(c), cn - 1);
    let i1 = min(i0 + 1, cn - 1);
    let f = c - vec2<f32>(i0);
    let l = (textureLoad(ty, s, 0).r * 255.0 - k.y0) * k.ys;
    let cb = (bilerp(tu, i0, i1, f) - 128.0) * k.cs;
    let cr = (bilerp(tv, i0, i1, f) - 128.0) * k.cs;
    let r = l + 2.0 * (1.0 - k.kr) * cr;
    let b = l + 2.0 * (1.0 - k.kb) * cb;
    let g = (l - k.kr * r - k.kb * b) / (1.0 - k.kr - k.kb);
    return vec4<f32>(clamp(vec3<f32>(r, g, b), vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}
"#;

/// A premultiplied RGBA frame to BT.709 limited-range YUV 4:2:0 in one R8 texture of the frame's
/// width and 1.5 × its height: the luma rows, then the chroma bytes, U and V interleaved (NV12)
/// when `fmt.x` is 1, else the U plane then the V plane (I420). Each chroma sample averages a
/// 2x2 block. `export::yuv420` on the GPU.
const TO_YUV_SHADER: &str = r#"
@group(0) @binding(0) var frame: texture_2d<f32>;
@group(0) @binding(1) var<uniform> fmt: vec4<u32>;
fn rgb(x: i32, y: i32) -> vec3<f32> {
    return textureLoad(frame, vec2<i32>(x, y), 0).rgb * 255.0;
}
@fragment fn to_yuv(v: VOut) -> @location(0) vec4<f32> {
    let size = vec2<i32>(textureDimensions(frame));
    let o = vec2<i32>(v.pos.xy);
    if o.y < size.y {
        let c = rgb(o.x, o.y);
        return vec4<f32>((16.0 + dot(c, vec3<f32>(0.2126, 0.7152, 0.0722)) * 219.0 / 255.0) / 255.0);
    }
    let cw = size.x / 2;
    let i = (o.y - size.y) * size.x + o.x;
    var j = i / 2;
    var is_v = i % 2 == 1;
    if fmt.x == 0u {
        let n = cw * (size.y / 2);
        is_v = i >= n;
        j = select(i, i - n, is_v);
    }
    let p = vec2<i32>(j % cw, j / cw) * 2;
    let c = (rgb(p.x, p.y) + rgb(p.x + 1, p.y) + rgb(p.x, p.y + 1) + rgb(p.x + 1, p.y + 1)) / 4.0;
    let k = select(vec3<f32>(-0.1146, -0.3854, 0.5), vec3<f32>(0.5, -0.4542, -0.0458), is_v);
    return vec4<f32>((128.0 + dot(c, k) * 224.0 / 255.0) / 255.0);
}
"#;

/// The finished frame copied as it is into a window's surface, both the same size.
const BLIT_SHADER: &str = r#"
@group(0) @binding(0) var src: texture_2d<f32>;
@fragment fn blit(v: VOut) -> @location(0) vec4<f32> {
    return textureLoad(src, vec2<i32>(v.pos.xy), 0);
}
"#;

/// A frame on its way back from the GPU (`Renderer::render_yuv_begin`).
pub struct Readback {
    buffer: wgpu::Buffer,
    /// None when wgpu gave no index: then waiting covers all work so far.
    submission: Option<wgpu::SubmissionIndex>,
    rx: std::sync::mpsc::Receiver<Result<(), wgpu::BufferAsyncError>>,
    /// Bytes of a row, and of a row in the buffer, padded as copies need.
    row: u32,
    padded: u32,
}

/// A window the preview draws straight into (`Renderer::attach`).
struct Window {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    /// The format drawn in: the surface's own, without sRGB encoding.
    view: wgpu::TextureFormat,
    blit: wgpu::RenderPipeline,
}

/// No MSAA: fills and strokes fade their edges out as NanoVG does (`fill_aa`, `stroke`).
const SAMPLES: u32 = 1;
/// AM blends in gamma space (no sRGB conversion), so targets are plain Unorm.
const FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Rgba8Unorm;
const PREMUL: Option<wgpu::BlendState> = Some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING);
/// The GL blend functions AM composites a layer buffer with, as indexes into
/// `Renderer::composite`: normal (ONE, ONE_MINUS_SRC_ALPHA), screen (ONE, ONE_MINUS_SRC_COLOR),
/// clipping mask (DST_ALPHA, ONE_MINUS_SRC_ALPHA), and for a target with alpha, mask (ZERO,
/// SRC_ALPHA) and exclude (ZERO, ONE_MINUS_SRC_ALPHA).
const NORMAL: usize = 0;
const SCREEN: usize = 1;
const CLIP: usize = 2;
const MASK: usize = 3;
const EXCLUDE: usize = 4;

/// A compiled effect shader group: pipelines without and with premultiplied blending.
struct Compiled {
    prog: effects::Program,
    layouts: [wgpu::BindGroupLayout; 2],
    module: wgpu::ShaderModule,
    layout: wgpu::PipelineLayout,
    /// The last pass's, with premultiplied blending.
    blended: wgpu::RenderPipeline,
    /// Other passes', without blending, made when first drawn: a one-pass effect has none, and
    /// each pipeline took the phone's driver 7 to 18 ms. Checked as `blended` was: they differ
    /// only in blending.
    plain: std::cell::OnceCell<wgpu::RenderPipeline>,
}

type CompileResult = Result<Rc<Compiled>, String>;

/// One shader-group run of an effect, as AM's chain lists them (spec 04 §B.6).
struct Entry<'a> {
    def: &'a EffectDef,
    prog: Rc<Compiled>,
    params: Rc<Vec<(String, UValue)>>,
    /// `acIter`: the iteration index, or -1 when the effect does not iterate by parameter.
    iter: i32,
    /// For each pass that runs another effect (`<pass effect>`), by pass index, that effect.
    inner: Rc<Vec<(usize, Entry<'a>)>>,
}

/// A visible shape layer, ready to draw.
struct Layer<'a> {
    e: &'a SceneElement,
    name: String,
    /// What the layer paints, one part per repeat copy, in order.
    parts: Vec<Part>,
    env: Env,
    tv: TransformValue,
    prev: TransformValue,
    bounds: [f32; 4],
    /// Shader groups the effect scripts turned off, by effect index.
    disabled: HashMap<usize, Vec<i32>>,
    /// `NORMAL`, `SCREEN` or `CLIP`.
    mode: usize,
    /// The `com.alightcreative.blend.*` effect that blends this layer with the frame below.
    blend_fx: Option<String>,
    /// A media fill's URI, the media time in ms when it is a video, the fill mode, and the width
    /// over the height of the bounds it spans.
    image: Option<(&'a str, Option<i64>, MediaFillMode, f32)>,
    /// A group's scene and when to draw it for the layer itself; each part's frame of it is that
    /// part's fill texture.
    group: Option<(&'a Scene, At)>,
    /// A drawing's strokes and the opacity its layer composites them with, per repeat copy.
    drawing: Option<Vec<(Vec<Mark>, f32)>>,
    /// A text's glyphs as AM rasterizes them (`getTextBitmap`): outlines in a bitmap of this size,
    /// which is the fill texture.
    glyphs: Option<(Vec<Outline>, [u32; 2])>,
    /// The active camera's focus blur and fog, appended to the layer's effects (CEK:121-159).
    camera_fx: Vec<InternalFx>,
}

/// An internal effect AM appends to a layer, with the parameters it sets.
type InternalFx = (&'static str, Vec<(String, UValue)>);

/// One copy of a layer's paint.
struct Part {
    geo: VertexBuffers<Vertex, u32>,
    /// The path stroke and its end shapes, in a plain color over the fill.
    stroke: VertexBuffers<Vertex, u32>,
    /// The fill shader's `Grad` uniform; all zero for fills without a gradient.
    gradient: [f32; 16],
    /// When to draw a group layer's scene for this copy.
    group: Option<At>,
}

/// One stroke of a drawing layer, as `DrawingElementTypeImpl.render` draws it.
enum Mark {
    /// A fill stroke: its polygon in scene pixels.
    Fill(VertexBuffers<Vertex, u32>),
    /// `OT2.drawWithCache`: dots drawn into a `size` texture, one texel per unit over the stroke's
    /// bounds, then that texture over `quad`, the bounds' corners in scene pixels.
    Dots { dots: Vec<[f32; 3]>, color: [f32; 4], size: [u32; 2], quad: [[f32; 2]; 4], alpha: f32, erase: bool },
}

/// A draw call: vertices in target pixels, indices, texture, `Grad` uniform and pipeline.
type Draw<'a> = (Vec<Vertex>, &'a [u32], &'a wgpu::Texture, [f32; 16], &'a wgpu::RenderPipeline);

pub struct Renderer {
    instance: wgpu::Instance,
    adapter: wgpu::Adapter,
    /// Where `present` draws; dropped before the window it was made from goes.
    window: RefCell<Option<Window>>,
    /// Why the last `attach` failed, for `present` to report.
    window_error: RefCell<Option<String>>,
    device: wgpu::Device,
    queue: wgpu::Queue,
    fill: wgpu::RenderPipeline,
    /// The fill shader without multisampling, as AM draws a stroke's dots.
    dots: wgpu::RenderPipeline,
    /// The fill shader blending as `Db.Erase`: what it draws clears what is below.
    erase: wgpu::RenderPipeline,
    composite: [wgpu::RenderPipeline; 5],
    yuv: wgpu::RenderPipeline,
    to_yuv: wgpu::RenderPipeline,
    fullscreen: wgpu::ShaderModule,
    sampler: wgpu::Sampler,
    /// Effects' image textures, which AM uploads with `GL_REPEAT`.
    repeat: wgpu::Sampler,
    dummy: wgpu::Texture,
    /// 1x1 white: the fill texture of solid fills.
    white: wgpu::Texture,
    /// Where `am:` and `amproj:` media names are looked up.
    pub media_dir: Option<std::path::PathBuf>,
    /// Files for other media URIs, such as the phone's `content://` ones, which the app opens.
    pub media_files: HashMap<String, std::path::PathBuf>,
    /// Frames come out with premultiplied alpha, as Flutter's `decodeImageFromPixels` takes them,
    /// instead of straight alpha, as PNG files store them.
    pub premultiplied: bool,
    /// Video frame times in µs by URI; `None` when the video could not be read.
    video_times: RefCell<HashMap<String, Option<Rc<[i64]>>>>,
    /// A running decoder per video URI; `None` when the video could not be opened.
    decoders: RefCell<HashMap<String, Option<video::Decoder>>>,
    /// The last frame drawn of each video, by URI, with its pts. Only one is kept: a frame
    /// of 1080p video is 8 MB.
    video_frames: RefCell<HashMap<String, (i64, Option<Rc<wgpu::Texture>>)>>,
    /// Decoded fill images by URI; `None` when loading failed.
    images: RefCell<HashMap<String, Option<Rc<wgpu::Texture>>>>,
    /// Compile results by effect id and shader group, failures included.
    programs: RefCell<HashMap<(String, i32), CompileResult>>,
    /// Pixels per scene unit of the frame being drawn: below 1 for a preview smaller than the scene.
    scale: Cell<[f32; 2]>,
    /// Textures the last frame used, free for this one, and those this frame has taken, by
    /// size, samples and usage. Phone GPU drivers spend a long time allocating new ones.
    pool: RefCell<Vec<(TexKey, wgpu::Texture)>>,
    lent: RefCell<Vec<(TexKey, wgpu::Texture)>>,
    /// Readback buffers not in use, kept for later frames of the same size.
    readback: RefCell<Vec<wgpu::Buffer>>,
    /// The frame `present` drew ahead during playback, shown by its next call.
    pending: RefCell<Option<(TexKey, wgpu::Texture)>>,
    /// The driver's compiled pipelines and the file they are saved to.
    pipeline_cache: Option<(wgpu::PipelineCache, std::path::PathBuf)>,
    /// Programs and effect images `warm` builds on another thread, taken in before each lookup.
    warmed: RefCell<Option<std::sync::mpsc::Receiver<Warmed>>>,
    /// AM's camera view (UserPreviewMode.cameraPreview): on, frames are seen through the active
    /// camera layer, as export always does; off, the editor's default, through AM's default camera.
    pub camera_view: Cell<bool>,
}

impl Renderer {
    pub fn new() -> Result<Renderer, String> {
        Renderer::with_pipeline_cache(None)
    }

    /// `new`, keeping the GPU driver's compiled pipelines in `dir` across runs where the GPU
    /// API allows: each AM effect took 15 to 35 ms to compile on the phone, on every open.
    pub fn with_pipeline_cache(dir: Option<&std::path::Path>) -> Result<Renderer, String> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions::default()))
            .map_err(|e| format!("no GPU adapter: {e}"))?;
        let required_features = adapter.features() & wgpu::Features::PIPELINE_CACHE;
        // The iOS Simulator's GPU is just below one of the defaults.
        let required_limits = wgpu::Limits::default().or_worse_values_from(&adapter.limits());
        let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor { required_features, required_limits, ..Default::default() }))
            .map_err(|e| format!("no GPU device: {e}"))?;
        let saved = dir.filter(|_| !required_features.is_empty()).and_then(|d| Some(d.join(wgpu::util::pipeline_cache_key(&adapter.get_info())?)));
        let pipeline_cache = saved.map(|file| {
            let data = std::fs::read(&file).ok();
            // SAFETY: the file is only written by `save_pipeline_cache` from `get_data`, whole
            // (renamed into place); wgpu checks its header and starts empty on anything else.
            let c = unsafe { device.create_pipeline_cache(&wgpu::PipelineCacheDescriptor { label: None, data: data.as_deref(), fallback: true }) };
            (c, file)
        });
        let cache = pipeline_cache.as_ref().map(|c| &c.0);
        let wgsl = |label, src: &str| {
            device.create_shader_module(wgpu::ShaderModuleDescriptor {
                label: Some(label),
                source: wgpu::ShaderSource::Wgsl(src.to_owned().into()),
            })
        };
        let fill_module = wgsl("fill", FILL_SHADER);
        let fullscreen = wgsl("fullscreen", FULLSCREEN_SHADER);
        let attributes = wgpu::vertex_attr_array![0 => Float32x2, 1 => Float32x4, 2 => Float32x2, 3 => Float32x3];
        let buffers = [Some(wgpu::VertexBufferLayout {
            array_stride: std::mem::size_of::<Vertex>() as u64,
            step_mode: wgpu::VertexStepMode::Vertex,
            attributes: &attributes,
        })];
        let fill = pipeline(&device, cache, None, (&fill_module, "vs", &buffers), (&fill_module, "fs"), PREMUL, SAMPLES);
        let gl = |src_factor, dst_factor| {
            let c = wgpu::BlendComponent { src_factor, dst_factor, operation: wgpu::BlendOperation::Add };
            Some(wgpu::BlendState { color: c, alpha: c })
        };
        use wgpu::BlendFactor as F;
        let dots = pipeline(&device, cache, None, (&fill_module, "vs", &buffers), (&fill_module, "fs"), PREMUL, 1);
        let erase = pipeline(&device, cache, None, (&fill_module, "vs", &buffers), (&fill_module, "fs"), gl(F::Zero, F::OneMinusSrcAlpha), SAMPLES);
        let composite = [
            gl(F::One, F::OneMinusSrcAlpha),
            gl(F::One, F::OneMinusSrc),
            gl(F::DstAlpha, F::OneMinusSrcAlpha),
            gl(F::Zero, F::SrcAlpha),
            gl(F::Zero, F::OneMinusSrcAlpha),
        ]
        .map(|blend| pipeline(&device, cache, None, (&fullscreen, "fullscreen", &[]), (&fullscreen, "composite"), blend, 1));
        let yuv_module = wgsl("yuv", &format!("{FULLSCREEN_SHADER}{YUV_SHADER}"));
        let yuv = pipeline(&device, cache, None, (&yuv_module, "fullscreen", &[]), (&yuv_module, "yuv"), None, 1);
        let to_yuv_module = wgsl("to_yuv", &format!("{FULLSCREEN_SHADER}{TO_YUV_SHADER}"));
        let to_yuv = pipeline_format(&device, cache, (&to_yuv_module, "fullscreen", &[]), (&to_yuv_module, "to_yuv"), wgpu::TextureFormat::R8Unorm);
        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });
        let repeat = device.create_sampler(&wgpu::SamplerDescriptor {
            address_mode_u: wgpu::AddressMode::Repeat,
            address_mode_v: wgpu::AddressMode::Repeat,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });
        let dummy = new_texture(&device, 1, 1, 1, wgpu::TextureUsages::TEXTURE_BINDING);
        let white = upload(&device, &queue, 1, 1, &[255; 4]);
        Ok(Renderer {
            instance,
            adapter,
            window: RefCell::new(None),
            window_error: RefCell::new(None),
            device,
            queue,
            fill,
            dots,
            erase,
            composite,
            yuv,
            to_yuv,
            fullscreen,
            sampler,
            repeat,
            dummy,
            white,
            media_dir: None,
            media_files: HashMap::new(),
            premultiplied: false,
            video_times: Default::default(),
            decoders: Default::default(),
            video_frames: Default::default(),
            images: Default::default(),
            programs: Default::default(),
            scale: Cell::new([1.0, 1.0]),
            pool: Default::default(),
            lent: Default::default(),
            readback: Default::default(),
            pending: Default::default(),
            pipeline_cache,
            warmed: Default::default(),
            camera_view: Cell::new(true),
        })
    }

    fn pipeline_cache(&self) -> Option<&wgpu::PipelineCache> {
        self.pipeline_cache.as_ref().map(|c| &c.0)
    }

    /// Writes the compiled pipelines for the next run, if they are kept (`with_pipeline_cache`).
    pub fn save_pipeline_cache(&self) {
        if let Some((c, file)) = &self.pipeline_cache
            && let Some(data) = c.get_data()
        {
            let temp = file.with_extension("temp");
            if std::fs::write(&temp, &data).is_ok() {
                let _ = std::fs::rename(&temp, file);
            }
        }
    }

    /// Renders the root scene at `time_ms` at its canvas size.
    pub fn render(&self, scene: &Scene, assets: &Assets, time_ms: i64) -> Result<Frame, String> {
        self.render_sized(scene, assets, time_ms, scene.width as u32, scene.height as u32)
    }

    /// Renders the root scene at `time_ms` into a `w` x `h` frame, as AM draws its preview at the
    /// size of the view rather than the scene's.
    fn draw(&self, scene: &Scene, assets: &Assets, time_ms: i64, w: u32, h: u32) -> Result<(wgpu::CommandEncoder, wgpu::Texture, Vec<String>), String> {
        if scene.width <= 0 || scene.height <= 0 || w == 0 || h == 0 {
            return Err(format!("scene size {}x{} at {w}x{h}", scene.width, scene.height));
        }
        self.scale.set([w as f32 / scene.width as f32, h as f32 / scene.height as f32]);
        // The last frame was read back, so the GPU is done with its textures; any it did not
        // take again are dropped.
        *self.pool.borrow_mut() = std::mem::take(&mut *self.lent.borrow_mut());
        let bg = scene.background;
        let clear = wgpu::Color { r: (bg.r * bg.a) as f64, g: (bg.g * bg.a) as f64, b: (bg.b * bg.a) as f64, a: bg.a as f64 };
        let mut enc = self.device.create_command_encoder(&Default::default());
        let mut skipped = Vec::new();
        let at = At { ms: time_ms, fphs: scene.fphs, root_fphs: scene.fphs, nested: false, cameras: self.camera_view.get() };
        let canvas = self.draw_scene(&mut enc, scene, assets, at, clear, &mut skipped)?;
        Ok((enc, canvas, skipped))
    }

    /// Draws `present`'s frames into `window` from now on, `w` x `h`, instead of handing back
    /// pixels: nothing is copied back from the GPU.
    ///
    /// # Safety
    /// `window` stays valid until `detach`, the next `attach` or the renderer's drop.
    pub unsafe fn attach(&self, window: wgpu::rwh::RawWindowHandle, w: u32, h: u32) -> Result<(), String> {
        self.detach();
        // SAFETY: guaranteed by the caller.
        // wgpu panics on an error no scope takes, and the reason would be lost.
        let scope = self.device.push_error_scope(wgpu::ErrorFilter::Validation);
        let r = unsafe { self.attach_inner(window, w, h) };
        let refused = pollster::block_on(scope.pop());
        let r = match refused {
            Some(e) if r.is_ok() => {
                self.detach();
                Err(e.to_string())
            }
            _ => r,
        };
        let r = r.map_err(|e| {
            let gpu = self.adapter.get_info();
            format!("{e} ({:?}, {})", gpu.backend, gpu.name)
        });
        *self.window_error.borrow_mut() = r.as_ref().err().cloned();
        r
    }

    unsafe fn attach_inner(&self, window: wgpu::rwh::RawWindowHandle, w: u32, h: u32) -> Result<(), String> {
        // SAFETY: guaranteed by the caller.
        let display = match window {
            wgpu::rwh::RawWindowHandle::AndroidNdk(_) => Some(wgpu::rwh::RawDisplayHandle::Android(wgpu::rwh::AndroidDisplayHandle::new())),
            _ => None,
        };
        let target = wgpu::SurfaceTargetUnsafe::RawHandle { raw_display_handle: display, raw_window_handle: window };
        let surface = unsafe { self.instance.create_surface_unsafe(target) }.map_err(|e| e.to_string())?;
        let mut config = surface.get_default_config(&self.adapter, w.max(1), h.max(1)).ok_or("the GPU cannot draw into this window")?;
        // AM blends in gamma space, so the frame goes in as it is: no sRGB encoding on the way.
        let formats = surface.get_capabilities(&self.adapter).formats;
        config.format = formats.iter().copied().find(|f| f.remove_srgb_suffix() == *f).unwrap_or(config.format);
        let view = config.format.remove_srgb_suffix();
        if view != config.format {
            config.view_formats = vec![view];
        }
        config.present_mode = wgpu::PresentMode::Fifo;
        config.desired_maximum_frame_latency = 2;
        surface.configure(&self.device, &config);
        let module = self.device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("blit"),
            source: wgpu::ShaderSource::Wgsl(format!("{FULLSCREEN_SHADER}{BLIT_SHADER}").into()),
        });
        let blit = pipeline_format(&self.device, self.pipeline_cache(), (&module, "fullscreen", &[]), (&module, "blit"), view);
        *self.window.borrow_mut() = Some(Window { surface, config, view, blit });
        Ok(())
    }

    /// Stops drawing into the attached window, if any.
    pub fn detach(&self) {
        self.window.borrow_mut().take();
    }

    /// Draws the root scene at `time_ms` into the attached window, at its size. A frame the
    /// window cannot take now (hidden, or changed under it) is skipped: draw again later.
    ///
    /// With `ahead` (playback) the frame drawn now is shown by the next call, and this call shows
    /// the one before it: the GPU draws one frame while the last is handed on, so it stays busy
    /// and the phone's governor keeps its clock up. Idle between frames, the GPU ran at about a
    /// third of its clock and Felicia's frames took three times as long.
    pub fn present(&self, scene: &Scene, assets: &Assets, time_ms: i64, ahead: bool) -> Result<Vec<String>, String> {
        let window = self.window.borrow();
        let win = window.as_ref().ok_or_else(|| self.window_error.borrow().clone().unwrap_or_else(|| "no window to draw into".into()))?;
        let (w, h) = (win.config.width, win.config.height);
        // A frame drawn ahead at another size (the play divisor changed) is dropped.
        let pending = self.pending.borrow_mut().take().filter(|(_, t)| ahead && (t.width(), t.height()) == (w, h));
        // Recorded first, so the CPU work overlaps the GPU finishing the frame drawn ahead.
        let (enc, canvas, skipped) = self.draw(scene, assets, time_ms, w, h)?;
        if !ahead {
            self.show(self.blit(win, Some(enc), &canvas)?)?;
            return Ok(skipped);
        }
        // The frame drawn ahead goes out before this one is submitted: Android signals a
        // presented image's fence in queue order, so it would wait for this frame too.
        if let Some((key, shown)) = pending {
            self.show(self.blit(win, None, &shown)?)?;
            // Free for the next frame; the GPU has copied it out.
            self.lent.borrow_mut().push((key, shown));
        }
        // Kept out of the pool, so the next frame does not draw over it before it is shown.
        let mut lent = self.lent.borrow_mut();
        *self.pending.borrow_mut() = lent.iter().position(|(_, t)| *t == canvas).map(|i| lent.swap_remove(i));
        self.queue.submit([enc.finish()]);
        Ok(skipped)
    }

    /// Waits for `shown`'s copy and hands the image to the window. Flutter's ImageReader waits
    /// for each image's fence on the app's main thread (Android 13+), which held the UI to 30 fps:
    /// the wait happens here, on the caller's thread, instead.
    fn show(&self, shown: Option<(wgpu::SurfaceTexture, Option<wgpu::SubmissionIndex>)>) -> Result<(), String> {
        if let Some((frame, done)) = shown {
            self.device.poll(wgpu::PollType::Wait { submission_index: done, timeout: None }).map_err(|e| e.to_string())?;
            self.queue.present(frame);
        }
        Ok(())
    }

    /// Copies `canvas` into the window's next image, after the work in `enc` if given, and submits
    /// it; None when the window has no image to give now.
    fn blit(&self, win: &Window, enc: Option<wgpu::CommandEncoder>, canvas: &wgpu::Texture) -> Result<Option<(wgpu::SurfaceTexture, Option<wgpu::SubmissionIndex>)>, String> {
        let frame = match win.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(t) | wgpu::CurrentSurfaceTexture::Suboptimal(t) => t,
            wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                win.surface.configure(&self.device, &win.config);
                return Ok(None);
            }
            _ => return Ok(None),
        };
        let mut enc = enc.unwrap_or_else(|| self.device.create_command_encoder(&Default::default()));
        let src = canvas.create_view(&Default::default());
        let bind = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &win.blit.get_bind_group_layout(0),
            entries: &[wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&src) }],
        });
        let out = frame.texture.create_view(&wgpu::TextureViewDescriptor { format: Some(win.view), ..Default::default() });
        render_pass(&mut enc, &out, None, wgpu::LoadOp::Clear(wgpu::Color::BLACK), |p| {
            p.set_pipeline(&win.blit);
            p.set_bind_group(0, &bind, &[]);
            p.draw(0..3, 0..1);
        });
        Ok(Some((frame, self.queue.submit([enc.finish()]))))
    }

    /// Renders the root scene at `time_ms` into a `w` x `h` frame, as AM draws its preview at the
    /// size of the view rather than the scene's.
    pub fn render_sized(&self, scene: &Scene, assets: &Assets, time_ms: i64, w: u32, h: u32) -> Result<Frame, String> {
        let (enc, canvas, skipped) = self.draw(scene, assets, time_ms, w, h)?;
        self.read(enc, &canvas, skipped)
    }

    /// The timeline header's picture of the layer at `path` (ids from the root), at most `max` px
    /// on its longer side, after `VTk.T` with `thumbBounds` "element", AM's default: the layer
    /// alone on transparent, its transform frozen at 30% of its time with full opacity, centred
    /// on its own bounds and scaled to 80%. None when it has no area.
    pub fn thumbnail(&self, scene: &Scene, assets: &Assets, path: &[i64], max: u32) -> Result<Option<Frame>, String> {
        let mut holder = scene;
        let mut e = None;
        for (n, id) in path.iter().enumerate() {
            let found = holder.elements.iter().find(|x| x.id == *id).ok_or(format!("no layer {id}"))?;
            if n + 1 < path.len() {
                let ElementKind::Nested { scene, .. } = &found.kind else { return Err(format!("layer {id} is not a group")) };
                holder = scene;
            }
            e = Some(found);
        }
        let Some(e) = e else { return Err("empty path".into()) };
        let time = match &e.kind {
            ElementKind::Nested { scene, .. } if scene.thumbnail_time >= 0 => scene.thumbnail_time,
            _ => 0,
        };
        let mut el = e.clone();
        el.start_time = 0;
        el.end_time = time + 1000;
        el.parent = None;
        let t = &e.transform;
        el.transform.location = Keyable::constant(t.location.value_at(0.3));
        el.transform.pivot = Keyable::constant(t.pivot.value_at(0.3));
        el.transform.scale = Keyable::constant(t.scale.value_at(0.3));
        el.transform.skew = Keyable::constant(t.skew.value_at(0.3));
        el.transform.rotation = Keyable::constant(t.rotation.value_at(0.3));
        el.transform.opacity = Keyable::constant(1.0);
        // Only effects that are pure shaders.
        el.effects.retain(|f| assets.effects.get(&f.id).is_some_and(|d| !d.groups.is_empty() && d.scripts.is_empty() && d.external.is_empty()));
        let mut alone = Scene { elements: vec![el], background: Color { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }, ..holder.clone() };
        let at = At { ms: 500, fphs: alone.fphs, root_fphs: alone.fphs, nested: false, cameras: false };
        let b = bounds_at(&alone, 0, assets, at);
        let (bw, bh) = (b[2] - b[0], b[3] - b[1]);
        let loc = &mut alone.elements[0].transform.location;
        let p = loc.value_at(0.0);
        *loc = Keyable::constant([p[0] + bw / 2.0 - (b[0] + b[2]) / 2.0, p[1] + bh / 2.0 - (b[1] + b[3]) / 2.0, p[2]]);
        let b = bounds_at(&alone, 0, assets, at);
        let (w, h) = ((b[2] - b[0]).round(), (b[3] - b[1]).round());
        if !(w >= 1.0 && h >= 1.0) {
            return Ok(None);
        }
        let scale = &mut alone.elements[0].transform.scale;
        let s = scale.value_at(0.0);
        *scale = Keyable::constant([s[0] * 0.8, s[1] * 0.8]);
        (alone.width, alone.height) = (w as i32, h as i32);
        (alone.export_width, alone.export_height) = (w as i32, h as i32);
        let k = max as f32 / w.max(h);
        let (pw, ph) = (((w * k).round() as u32).max(1), ((h * k).round() as u32).max(1));
        self.render_sized(&alone, assets, time as i64, pw, ph).map(Some)
    }

    /// `SceneElementKt.boundsAtTime` of the layer at `path` (ids from the root) at `time_ms` of the
    /// scene holding it: `[left, top, right, bottom]` in that scene.
    pub fn bounds(&self, scene: &Scene, assets: &Assets, path: &[i64], time_ms: i64) -> Result<[f32; 4], String> {
        let mut holder = scene;
        for (n, id) in path.iter().enumerate() {
            let i = holder.elements.iter().position(|x| x.id == *id).ok_or(format!("no layer {id}"))?;
            if n + 1 == path.len() {
                return Ok(bounds_at(holder, i, assets, At { ms: time_ms, fphs: holder.fphs, root_fphs: scene.fphs, nested: n > 0, cameras: true }));
            }
            let ElementKind::Nested { scene: inner, .. } = &holder.elements[i].kind else { return Err(format!("layer {id} is not a group")) };
            holder = inner;
        }
        Err("empty path".into())
    }

    /// For a layer whose own scale is nothing on an axis, a scale it can be sized from and its
    /// bounds' width and height at that scale: `[sx, sy, w, h]`. None while both axes show.
    pub fn unit_size(&self, scene: &Scene, assets: &Assets, path: &[i64], time_ms: i64) -> Result<Option<[f32; 4]>, String> {
        let (id, parent) = path.split_last().ok_or("empty path")?;
        let holder = scene_at(scene, parent)?;
        let i = holder.elements.iter().position(|x| x.id == *id).ok_or(format!("no layer {id}"))?;
        let t = &holder.elements[i].transform;
        let scale = t.scale.at(&Env::for_element(&holder.elements[i], time_ms, scene.fphs));
        // Below this the bounds, f32 around the layer's place, no longer tell the size.
        let gone = scale.map(|s| s.abs() < 1e-5);
        let larger = scale[0].abs().max(scale[1].abs());
        let unit = match gone {
            [false, false] => return Ok(None),
            [true, true] if larger > 0.0 => scale.map(|s| s / larger),
            _ => [0, 1].map(|n| if gone[n] { 1.0 } else { scale[n] }),
        };
        let mut holder = holder.clone();
        holder.elements[i].transform.scale = Keyable::constant(unit);
        let at = At { ms: time_ms, fphs: holder.fphs, root_fphs: scene.fphs, nested: !parent.is_empty(), cameras: true };
        let b = bounds_at(&holder, i, assets, at);
        Ok(Some([unit[0], unit[1], b[2] - b[0], b[3] - b[1]]))
    }

    /// `SceneElementKt.hitTestAtTime` over the layers of the scene at `parent` (group ids from the
    /// root; empty for the root): the ids, bottom first, of those running at `time_ms` whose
    /// shape outline (shapes) or bounds (other drawn layers) holds the point (`x`, `y`) of that
    /// scene. Audio, null and camera layers are never hit.
    // shortcut: the camera is left out, as in `handles`; add it with a camera hit fixture.
    pub fn hits(&self, scene: &Scene, assets: &Assets, parent: &[i64], x: f32, y: f32, time_ms: i64) -> Result<Vec<i64>, String> {
        let holder = scene_at(scene, parent)?;
        let at = At { ms: time_ms, fphs: holder.fphs, root_fphs: scene.fphs, nested: !parent.is_empty(), cameras: true };
        let mut out = Vec::new();
        for (i, e) in holder.elements.iter().enumerate() {
            if time_ms < e.start_time as i64 || time_ms >= e.end_time as i64 {
                continue;
            }
            if let Some((polys, _)) = selection_shape(holder, i, assets, at) {
                if winding(&polys, [x, y]) != 0 {
                    out.push(e.id);
                }
            }
        }
        Ok(out)
    }

    /// What AM draws for the selected layer at `path` (renderSelection): its outline in the scene
    /// holding it, as polygons (the transformed shape outline, or the transformed bounds box for
    /// other drawn layers), and its location dot (location + pivot, the motion path hint). Empty
    /// outside the layer's span or for audio, null and camera layers.
    // shortcut: cameras get no frustum box; the camera transform is left out as in `hits`.
    pub fn selection(&self, scene: &Scene, assets: &Assets, path: &[i64], time_ms: i64) -> Result<(Vec<Vec<[f32; 2]>>, Option<[f32; 2]>), String> {
        let (last, parent) = path.split_last().ok_or("empty path")?;
        let holder = scene_at(scene, parent)?;
        let i = holder.elements.iter().position(|e| e.id == *last).ok_or(format!("no layer {last}"))?;
        let e = &holder.elements[i];
        if time_ms < e.start_time as i64 || time_ms >= e.end_time as i64 {
            return Ok((Vec::new(), None));
        }
        let at = At { ms: time_ms, fphs: holder.fphs, root_fphs: scene.fphs, nested: !parent.is_empty(), cameras: true };
        Ok(selection_shape(holder, i, assets, at).map_or((Vec::new(), None), |(p, d)| (p, Some(d))))
    }


    /// What AM's live shape edit mode needs of the live shape at `path` at `time_ms`: its
    /// transform with parenting (camera left out), its outline in the scene and its handles in
    /// layer coordinates (`LiveShapeScriptKt.getShapeHandles`). Null for any other layer.
    pub fn handles(&self, scene: &Scene, assets: &Assets, path: &[i64], time_ms: i64) -> Result<serde_json::Value, String> {
        use serde_json::json;
        let mut holder = scene;
        for (n, id) in path.iter().enumerate() {
            let i = holder.elements.iter().position(|x| x.id == *id).ok_or(format!("no layer {id}"))?;
            if n + 1 < path.len() {
                let ElementKind::Nested { scene: inner, .. } = &holder.elements[i].kind else { return Err(format!("layer {id} is not a group")) };
                holder = inner;
                continue;
            }
            let e = &holder.elements[i];
            // A drawn path (Edit Points) or a drawing (Edit Drawing) gets only its transform.
            let (live, properties) = match &e.kind {
                ElementKind::Shape { live, properties, .. } => (live, properties.as_slice()),
                ElementKind::Drawing(_) => (&None, &[][..]),
                _ => return Ok(serde_json::Value::Null),
            };
            let at = At { ms: time_ms, fphs: holder.fphs, root_fphs: scene.fphs, nested: n > 0, cameras: true };
            let env = Env::for_element(e, at.ms, at.root_fphs);
            let mut st = ElState { tv: e.transform.at(&env), fill: e.fill_color.at(&env), disabled: HashMap::new(), text: content(e) };
            if has_scripts(e, assets) {
                let prev = e.transform.at(&Env { time: env.previous_time, ..env });
                let clock = Clock { time: env.time, prev_time: env.previous_time, frame: at.ms * at.fphs as i64 / 100_000, fphs: at.fphs };
                assets.run_scripts(holder, e, Group::All, &clock, &prev, [0.0; 2], &mut st, &mut |_| {});
            }
            let own = st.tv;
            let tv = parented(holder, e, own, assets, at, &mut Vec::new(), &mut |_| {}).unwrap_or(own);
            let m = tv.matrix();
            let Some(live) = live else {
                return Ok(json!({
                    "matrix": [m.a, m.b, m.c, m.d, m.tx, m.ty],
                    "location": [tv.location[0], tv.location[1]],
                    "scale": tv.scale,
                    "rotation": tv.rotation,
                    "own_scale": own.scale,
                    "handles": [],
                }));
            };
            let outline = assets.live_outline(live, properties, &env)?;
            let o = transformed(&outline, &m);
            let handles: Vec<_> = assets
                .live_handles(live, properties, &env)?
                .into_iter()
                .map(|h| {
                    json!({
                        "id": h.def.id, "param": h.def.param, "type": h.def.kind,
                        "invert": [h.def.invert_x, h.def.invert_y], "lock_ratio": h.def.lock_ratio,
                        "style": h.def.style, "icon": h.def.icon, "pos": h.pos, "axis": h.axis,
                    })
                })
                .collect();
            return Ok(json!({
                "matrix": [m.a, m.b, m.c, m.d, m.tx, m.ty],
                "location": [tv.location[0], tv.location[1]],
                "scale": tv.scale,
                "rotation": tv.rotation,
                "own_scale": own.scale,
                "outline": {
                    "closed": o.closed,
                    "knots": o.knots.iter().map(|k| json!([k.p, k.handle_in, k.handle_out])).collect::<Vec<_>>(),
                },
                "handles": handles,
            }));
        }
        Err("empty path".into())
    }

    /// [`Op::DragHandle`] as the edits it makes: the layer's move, if any, then every point
    /// param's value and the dragged param's, each keyed at the playhead's keyframe (within half
    /// a frame) or at `t` when the param is keyed.
    #[allow(clippy::too_many_arguments)]
    pub fn drag_handle(
        &self,
        scene: &Scene,
        assets: &Assets,
        path: &[i64],
        handle: usize,
        from: [f32; 2],
        to: [f32; 2],
        ms: i64,
        t: f32,
        lock: bool,
        from_center: bool,
    ) -> Result<Vec<am_core::model::ops::Op>, String> {
        use am_core::model::ops::{Op, Prop};
        let d = self.handles(scene, assets, path, ms)?;
        let h = d["handles"].get(handle).ok_or(format!("no handle {handle}"))?;
        let n = |v: &serde_json::Value| v.as_f64().unwrap_or(0.0) as f32;
        let pair = |v: &serde_json::Value| [n(&v[0]), n(&v[1])];
        let def = shapes::HandleDef {
            id: String::new(),
            param: h["param"].as_str().unwrap_or_default().to_owned(),
            kind: h["type"].as_str().unwrap_or_default().to_owned(),
            invert_x: h["invert"][0] == true,
            invert_y: h["invert"][1] == true,
            lock_ratio: h["lock_ratio"] == true,
            style: String::new(),
            icon: String::new(),
        };
        let frame = shapes::DragFrame {
            rotation: n(&d["rotation"]),
            own_scale: pair(&d["own_scale"]),
            scale: pair(&d["scale"]),
            location: pair(&d["location"]),
        };
        let e = am_core::model::ops::element_at(scene, path).ok_or("no layer")?;
        let ElementKind::Shape { live: Some(live), properties, .. } = &e.kind else { return Err("not a live shape".into()) };
        let params = assets.shape_params(live);
        let param = params.iter().find(|p| p.id == def.param).ok_or(format!("no parameter `{}`", def.param))?;
        // A param's value at `t` and whether it is keyed; none for a missing or fixed one.
        let read = |id: &str| -> Option<(Vec<f32>, bool, Vec<f32>)> {
            use am_core::model::PropValue;
            match &properties.iter().find(|p| p.name == id)?.value {
                PropValue::Vec2(k) => Some((k.value_at(t).to_vec(), k.keyed, k.keyframes.iter().map(|f| f.t).collect())),
                PropValue::Float(k) => Some((vec![k.value_at(t)], k.keyed, k.keyframes.iter().map(|f| f.t).collect())),
                _ => None,
            }
        };
        let points: Vec<&str> = params.iter().filter(|p| p.tag == "point").map(|p| p.id.as_str()).collect();
        let centred: Vec<String> = params
            .iter()
            .filter(|p| p.tag == "point" && !matches!(p.kind.as_deref(), Some("size" | "offset")))
            .map(|p| p.id.clone())
            .collect();
        let keyed = e.transform.location.keyed || centred.iter().any(|c| read(c).is_some_and(|r| r.1));
        let mut ids: Vec<&str> = points.clone();
        if !ids.contains(&def.param.as_str()) {
            ids.push(&def.param);
        }
        let mut values: Vec<(String, Vec<f32>)> = ids.iter().filter_map(|id| Some((id.to_string(), read(id)?.0))).collect();
        let recenter: &[String] = if keyed { &[] } else { &centred };
        let axis = pair(&h["axis"]);
        let moved = shapes::handle_step(&def, axis, param, &mut values, recenter, from, to, &frame, lock, from_center);
        // The keyframe the playhead is on (within half a frame), else `t` itself.
        let tolerance = (100_000.0 / scene.fphs.max(1) as f32).round() / 2.0 / (e.end_time - e.start_time).max(1) as f32;
        let mut ops = Vec::new();
        if moved != [0.0, 0.0] {
            ops.push(Op::Translate { path: path.to_vec(), by: [moved[0], moved[1], 0.0] });
        }
        for (id, value) in values {
            let at = read(&id).and_then(|r| r.2.into_iter().find(|k| r.1 && (k - t).abs() <= tolerance)).unwrap_or(t);
            ops.push(Op::SetValue { path: path.to_vec(), prop: Prop::Shape(id), value, at: Some(at) });
        }
        Ok(ops)
    }

    /// The frame at `time_ms`, `w` x `h` (both even), as the YUV 4:2:0 bytes a video encoder takes:
    /// NV12 when `interleaved`, else I420. Converted on the GPU, so only those bytes come back.
    pub fn render_yuv(&self, scene: &Scene, assets: &Assets, time_ms: i64, w: u32, h: u32, interleaved: bool) -> Result<Vec<u8>, String> {
        let r = self.render_yuv_begin(scene, assets, time_ms, w, h, interleaved)?;
        self.read_end(r)
    }

    /// `render_yuv` in two halves: this one hands the frame to the GPU and returns at once, so
    /// the next frame can be drawn while it runs; `read_yuv` waits for it.
    pub fn render_yuv_begin(&self, scene: &Scene, assets: &Assets, time_ms: i64, w: u32, h: u32, interleaved: bool) -> Result<Readback, String> {
        let (mut enc, canvas, _) = self.draw(scene, assets, time_ms, w, h)?;
        let out = self.yuv_planes(&mut enc, &canvas, interleaved);
        Ok(self.read_begin(enc, &out, 1))
    }

    pub fn read_yuv(&self, r: Readback) -> Result<Vec<u8>, String> {
        self.read_end(r)
    }

    fn yuv_planes(&self, enc: &mut wgpu::CommandEncoder, frame: &wgpu::Texture, interleaved: bool) -> wgpu::Texture {
        let (w, h) = (frame.width(), frame.height());
        let out = self.device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width: w, height: h + h / 2, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::R8Unorm,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let fmt = self.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: None,
            contents: &[interleaved as u32, 0, 0, 0].iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<_>>(),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let view = frame.create_view(&Default::default());
        let bind = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &self.to_yuv.get_bind_group_layout(0),
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&view) },
                wgpu::BindGroupEntry { binding: 1, resource: fmt.as_entire_binding() },
            ],
        });
        render_pass(enc, &out.create_view(&Default::default()), None, wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT), |p| {
            p.set_pipeline(&self.to_yuv);
            p.set_bind_group(0, &bind, &[]);
            p.draw(0..3, 0..1);
        });
        out
    }

    /// A texture for this frame only: one the last frame used, cleared, when one fits.
    fn scratch(&self, enc: &mut wgpu::CommandEncoder, w: u32, h: u32, samples: u32, usage: wgpu::TextureUsages) -> wgpu::Texture {
        let key = (w, h, samples, usage);
        let mut pool = self.pool.borrow_mut();
        let t = match pool.iter().position(|(k, _)| *k == key) {
            Some(i) => {
                let t = pool.swap_remove(i).1;
                // A new texture starts transparent. Ones that cannot be render targets are only
                // copied into whole.
                if usage.contains(wgpu::TextureUsages::RENDER_ATTACHMENT) {
                    render_pass(enc, &t.create_view(&Default::default()), None, wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT), |_| {});
                }
                t
            }
            None => new_texture(&self.device, w, h, samples, usage),
        };
        self.lent.borrow_mut().push((key, t.clone()));
        t
    }

    /// `scene`'s frame at `at` into a new texture of the scene's size, cleared to `clear` first.
    fn draw_scene(&self, enc: &mut wgpu::CommandEncoder, scene: &Scene, assets: &Assets, at: At, clear: wgpu::Color, skipped: &mut Vec<String>) -> Result<wgpu::Texture, String> {
        use wgpu::TextureUsages as U;
        let [sx, sy] = self.scale.get();
        let (w, h) = (((scene.width.max(1) as f32 * sx).round() as u32).max(1), ((scene.height.max(1) as f32 * sy).round() as u32).max(1));
        let [ax, ay] = overdraw(scene, assets, at);
        let [ax, ay] = [(ax as f32 * sx).round() as u32, (ay as f32 * sy).round() as u32];
        let usage = U::RENDER_ATTACHMENT | U::COPY_SRC | U::COPY_DST | U::TEXTURE_BINDING;
        let canvas = self.scratch(enc, w + 2 * ax, h + 2 * ay, 1, usage);
        render_pass(enc, &canvas.create_view(&Default::default()), None, wgpu::LoadOp::Clear(clear), |_| {});
        // `renderWithGpu`: clipping-mask layers are drawn by the layer they clip to, and the rest
        // sorted by z, farthest first, in a stable sort. A mask or exclude layer on top stays on top.
        let shown = |e: &SceneElement| !e.hidden && (e.start_time as i64) <= at.ms && at.ms < e.end_time as i64;
        let mut order: Vec<usize> = (0..scene.elements.len()).filter(|&i| !scene.elements[i].clipping_mask).collect();
        let top = scene.elements.last().filter(|e| matches!(e.blending.as_str(), "mask" | "exclude")).and_then(|_| order.pop());
        // Layers that draw nothing now keep no place, so their scripts need not run.
        let mut by_z: Vec<(f32, usize)> =
            order.into_iter().filter(|&i| shown(&scene.elements[i])).map(|i| (depth(scene, &scene.elements[i], assets, at), i)).collect();
        by_z.sort_by(|a, b| (-a.0).total_cmp(&-b.0));
        for i in by_z.into_iter().map(|(_, i)| i).chain(top) {
            self.draw_element(enc, scene, assets, at, i, [ax, ay], &canvas, &canvas, skipped)?;
        }
        if ax == 0 && ay == 0 {
            return Ok(canvas);
        }
        // `OT2.N` draws the frame from the middle of the larger target.
        let out = self.scratch(enc, w, h, 1, usage);
        let from = wgpu::TexelCopyTextureInfo { origin: wgpu::Origin3d { x: ax, y: ay, z: 0 }, ..canvas.as_image_copy() };
        enc.copy_texture_to_texture(from, out.as_image_copy(), wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 });
        Ok(out)
    }

    /// `renderWithEffectsInternal`: element `i`, clipped to it the clipping-mask layers right above
    /// it, composited into `dst`, which has `margin` pixels of overdraw around the frame on each side. Blend effects read the frame so far from `canvas`. Each of those layers clips the ones above it as well, so AM
    /// draws a chain of them more than once, and so does this.
    #[allow(clippy::too_many_arguments)]
    fn draw_element(
        &self,
        enc: &mut wgpu::CommandEncoder,
        scene: &Scene,
        assets: &Assets,
        at: At,
        i: usize,
        margin: [u32; 2],
        dst: &wgpu::Texture,
        canvas: &wgpu::Texture,
        skipped: &mut Vec<String>,
    ) -> Result<(), String> {
        let clips: Vec<usize> = (i + 1..scene.elements.len()).take_while(|&j| scene.elements[j].clipping_mask).collect();
        let Some(layer) = prepare(scene, i, assets, at, !clips.is_empty(), skipped)? else { return Ok(()) };
        let (w, h) = (canvas.width(), canvas.height());
        let off = [margin[0] as f32, margin[1] as f32];
        let image = match layer.image {
            Some((uri, video_ms, mode, aspect)) => match video_ms.map_or_else(|| self.image(uri), |ms| self.video(uri, ms)) {
                Some(t) => Some((t, mode, aspect)),
                // AM draws nothing when the media does not load.
                None => {
                    let what = if video_ms.is_some() { "video" } else { "image" };
                    skipped.push(format!("{}: {what} {uri} not found", layer.name));
                    return Ok(());
                }
            },
            None => match layer.group {
                Some(_) => None,
                // Android draws the glyphs black; `tex2d_solid` paints the fill color over them.
                None => match &layer.glyphs {
                    Some((glyphs, size)) => {
                        let mut geo = VertexBuffers::new();
                        fill(glyphs, &Affine::IDENTITY, [0.0, 0.0, 0.0, 1.0], &|_| [0.5, 0.5], Edge::Text, &mut geo)?;
                        let draws = [(geo.vertices, &geo.indices[..], &self.white, [0.0; 16], &self.fill)];
                        Some((Rc::new(self.draw_geos(enc, &draws, size[0], size[1], [0.0; 2], SAMPLES, [1.0; 2])), MediaFillMode::Stretch, 1.0))
                    }
                    None => None,
                },
            },
        };
        // `NestedSceneElementTypeImpl.render`: at depth > 1 AM clears to the background as stored,
        // not premultiplied. Repeat copies at other times each draw the group at their own frame.
        // shortcut: drawn at the group scene's own size, as `fixedResolution` does;
        // `dynamicResolution` draws at the size on screen, which is sharper when scaled up.
        let mut frames: Vec<(At, wgpu::Texture)> = Vec::new();
        if let Some((inner, _)) = layer.group {
            let bg = inner.background;
            let clear = wgpu::Color { r: bg.r as f64, g: bg.g as f64, b: bg.b as f64, a: bg.a as f64 };
            for gat in layer.parts.iter().filter_map(|p| p.group) {
                if !frames.iter().any(|f| f.0 == gat) {
                    frames.push((gat, self.draw_scene(enc, inner, assets, gat, clear, skipped)?));
                }
            }
        }
        let b = layer.bounds;
        let ba = (b[2] - b[0]) / (b[3] - b[1]);
        let content = match &layer.drawing {
            Some(copies) => {
                // Each copy of a drawing is its own `DrawingElementTypeImpl.render`, in order.
                let textures: Vec<_> = copies.iter().map(|(marks, o)| self.draw_marks(enc, marks, *o, w, h, off)).collect();
                let mut textures = textures.into_iter();
                let first = textures.next().unwrap_or_else(|| self.scratch(enc, w, h, 1, wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING));
                let view = first.create_view(&Default::default());
                for t in textures {
                    self.composite(enc, &t, &view, 1.0, NORMAL);
                }
                first
            }
            None => {
                let images = layer.parts.iter().map(|p| match p.group.and_then(|a| frames.iter().find(|f| f.0 == a)) {
                    Some((_, t)) => Some((t, MediaFillMode::Stretch, ba)),
                    None => image.as_ref().map(|(t, m, aspect)| (&**t, *m, *aspect)),
                });
                self.draw_fill(enc, &layer.parts, &images.collect::<Vec<_>>(), w, h, off)
            }
        };
        let out = self.run_effects(enc, &layer, scene, assets, at.ms, content, canvas, off, skipped);
        let out_view = out.create_view(&Default::default());
        for j in clips {
            let clip = self.scratch(enc, w, h, 1, wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING);
            self.draw_element(enc, scene, assets, at, j, margin, &clip, canvas, skipped)?;
            self.composite(enc, &clip, &out_view, 1.0, CLIP);
        }
        // `OT2.endLayer` draws mask and exclude at full opacity, after the layer's own effects.
        // shortcut: AM's targets here have alpha (PNG export, groups). An opaque target (video
        // export) paints the background over what mask and exclude remove instead.
        let (mode, opacity) = match layer.mode {
            m @ (MASK | EXCLUDE) => (m, 1.0),
            m => (m, layer.tv.opacity),
        };
        self.composite(enc, &out, &dst.create_view(&Default::default()), opacity, mode);
        Ok(())
    }

    /// The layer's fill, in scene pixels, into a new transparent texture; `images` holds each
    /// part's fill texture.
    #[allow(clippy::too_many_arguments)]
    fn draw_fill(
        &self,
        enc: &mut wgpu::CommandEncoder,
        parts: &[Part],
        images: &[Option<(&wgpu::Texture, MediaFillMode, f32)>],
        w: u32,
        h: u32,
        off: [f32; 2],
    ) -> wgpu::Texture {
        let draws: Vec<Draw> = parts
            .iter()
            .zip(images)
            .flat_map(|(p, image)| {
                let map = image.map(|(t, mode, ba)| (t.width() as f32 / t.height() as f32, ba, mode));
                let tex = image.map_or(&self.white, |(t, ..)| t);
                let fill = p.geo.vertices.iter().map(|v| Vertex { uv: map.map_or(v.uv, |(ta, ba, mode)| media_uv(v.uv, ta, ba, mode)), ..*v }).collect();
                [(fill, &p.geo.indices[..], tex, p.gradient, &self.fill), (p.stroke.vertices.clone(), &p.stroke.indices[..], &self.white, [0.0; 16], &self.fill)]
            })
            .collect();
        self.draw_geos(enc, &draws, w, h, off, SAMPLES, self.scale.get())
    }

    /// A drawing layer's strokes, in scene pixels, into a new transparent texture.
    fn draw_marks(&self, enc: &mut wgpu::CommandEncoder, marks: &[Mark], opacity: f32, w: u32, h: u32, off: [f32; 2]) -> wgpu::Texture {
        const QUAD: [u32; 6] = [0, 1, 2, 0, 2, 3];
        let corners = |c: [f32; 2], r: f32, color: [f32; 4]| {
            [[-r, -r], [r, -r], [r, r], [-r, r]].map(|d| Vertex { pos: [c[0] + d[0], c[1] + d[1]], color, uv: [(d[0] / r + 1.0) / 2.0, (d[1] / r + 1.0) / 2.0], aa: FULL })
        };
        let textures: Vec<_> = marks
            .iter()
            .map(|mark| match mark {
                Mark::Dots { dots, color, size, .. } => {
                    let verts: Vec<Vertex> = dots.iter().flat_map(|d| corners([d[0], d[1]], d[2] / 2.0, *color)).collect();
                    let idx: Vec<u32> = (0..dots.len() as u32).flat_map(|i| QUAD.map(|k| i * 4 + k)).collect();
                    let mut dot = [0.0; 16];
                    dot[0] = 8.0;
                    Some(self.draw_geos(enc, &[(verts, &idx, &self.white, dot, &self.dots)], size[0], size[1], [0.0; 2], 1, [1.0; 2]))
                }
                Mark::Fill(_) => None,
            })
            .collect();
        let draws: Vec<Draw> = marks
            .iter()
            .zip(&textures)
            .map(|(mark, tex)| match mark {
                Mark::Dots { quad, alpha, erase, .. } => {
                    let uv = [[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]];
                    let verts = (0..4).map(|i| Vertex { pos: quad[i], color: [*alpha; 4], uv: uv[i], aa: FULL }).collect();
                    (verts, &QUAD[..], tex.as_ref().unwrap_or(&self.white), [0.0; 16], if *erase { &self.erase } else { &self.fill })
                }
                Mark::Fill(geo) => (geo.vertices.clone(), &geo.indices[..], &self.white, [0.0; 16], &self.fill),
            })
            .collect();
        let out = self.draw_geos(enc, &draws, w, h, off, SAMPLES, self.scale.get());
        if opacity == 1.0 {
            return out;
        }
        // `DrawingElementTypeImpl.render` draws its strokes in a layer composited with this opacity.
        let faded = self.scratch(enc, w, h, 1, wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING);
        self.composite(enc, &out, &faded.create_view(&Default::default()), opacity, NORMAL);
        faded
    }

    /// Runs `draws` in order into a new transparent `w` x `h` texture, scaled by `scale` and then
    /// moved by `off` pixels.
    fn draw_geos(&self, enc: &mut wgpu::CommandEncoder, draws: &[Draw], w: u32, h: u32, off: [f32; 2], samples: u32, scale: [f32; 2]) -> wgpu::Texture {
        use wgpu::TextureUsages as U;
        let out = self.scratch(enc, w, h, 1, U::RENDER_ATTACHMENT | U::TEXTURE_BINDING);
        let ov = out.create_view(&Default::default());
        let msaa = (samples > 1).then(|| self.scratch(enc, w, h, samples, U::RENDER_ATTACHMENT).create_view(&Default::default()));
        let to_ndc = |v: &Vertex| Vertex { pos: [(v.pos[0] * scale[0] + off[0]) / w as f32 * 2.0 - 1.0, 1.0 - (v.pos[1] * scale[1] + off[1]) / h as f32 * 2.0], ..*v };
        let bufs: Vec<_> = draws
            .iter()
            .filter(|d| !d.1.is_empty())
            .map(|(verts, idx, tex, grad, pipe)| {
                let tex = tex.create_view(&Default::default());
                let ub = self.buffer(bytemuck::cast_slice(grad), wgpu::BufferUsages::UNIFORM);
                let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: None,
                    layout: &pipe.get_bind_group_layout(0),
                    entries: &[
                        wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&tex) },
                        wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::Sampler(&self.sampler) },
                        wgpu::BindGroupEntry { binding: 2, resource: ub.as_entire_binding() },
                    ],
                });
                let verts: Vec<Vertex> = verts.iter().map(to_ndc).collect();
                let vb = self.buffer(bytemuck::cast_slice(&verts), wgpu::BufferUsages::VERTEX);
                (*pipe, bg, vb, self.buffer(bytemuck::cast_slice(idx), wgpu::BufferUsages::INDEX), idx.len() as u32)
            })
            .collect();
        let (view, resolve) = match &msaa {
            Some(mv) => (mv, Some(&ov)),
            None => (&ov, None),
        };
        render_pass(enc, view, resolve, wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT), |p| {
            for (pipe, bg, vb, ib, n) in &bufs {
                p.set_pipeline(pipe);
                p.set_bind_group(0, bg, &[]);
                p.set_vertex_buffer(0, vb.slice(..));
                p.set_index_buffer(ib.slice(..), wgpu::IndexFormat::Uint32);
                p.draw_indexed(0..*n, 0, 0..1);
            }
        });
        out
    }

    fn composite(&self, enc: &mut wgpu::CommandEncoder, layer: &wgpu::Texture, canvas: &wgpu::TextureView, opacity: f32, mode: usize) {
        let ub = self.buffer(bytemuck::cast_slice(&[opacity, 0.0, 0.0, 0.0]), wgpu::BufferUsages::UNIFORM);
        let lv = layer.create_view(&Default::default());
        let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &self.composite[mode].get_bind_group_layout(0),
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&lv) },
                wgpu::BindGroupEntry { binding: 1, resource: ub.as_entire_binding() },
            ],
        });
        render_pass(enc, canvas, None, wgpu::LoadOp::Load, |p| {
            p.set_pipeline(&self.composite[mode]);
            p.set_bind_group(0, &bg, &[]);
            p.draw(0..3, 0..1);
        });
    }

    /// Runs the element's shader effects over `content` (spec 04 §B.6). Effects this renderer
    /// cannot run yet are reported and left out; the rest still run.
    #[allow(clippy::too_many_arguments)]
    fn run_effects(
        &self,
        enc: &mut wgpu::CommandEncoder,
        layer: &Layer,
        scene: &Scene,
        assets: &Assets,
        t_ms: i64,
        content: wgpu::Texture,
        canvas: &wgpu::Texture,
        margin: [f32; 2],
        skipped: &mut Vec<String>,
    ) -> wgpu::Texture {
        let mut entries = Vec::new();
        for (idx, fx) in layer.e.effects.iter().enumerate().filter(|(_, f)| !f.hidden) {
            let mut skip = |why: &str| skipped.push(format!("{}: effect {}: {why}", layer.name, fx.id));
            let Some(def) = assets.effects.get(&fx.id) else {
                skip("not in assets");
                continue;
            };
            let textures = || def.params.iter().filter_map(|p| match p.kind {
                ParamKind::Texture { src, .. } => Some(src),
                _ => None,
            });
            if let Some(x) = def.external.first() {
                if !MOVE_ALONG_PATH.contains(&x.as_str()) {
                    skip(&format!("built-in script {x}, not run yet"));
                }
                continue;
            } else if def.groups.is_empty() {
                // Script-only effects already ran in `prepare`; a drawing's own in `drawing_marks`.
                let drawn = match layer.e.kind {
                    ElementKind::Drawing(_) => [PROGRESS, TAPER, STROKE_COLOR].contains(&fx.id.as_str()),
                    ElementKind::Text(_) => [TEXT_SPACING, TEXT_TRANSFORM, PROGRESS].contains(&fx.id.as_str()),
                    ElementKind::Shape { .. } => fx.id == PROGRESS,
                    _ => false,
                } || fx.id.starts_with(repeat::REPEAT)
                    || fx.id == TIME_QUANT;
                if def.scripts.is_empty() && !drawn {
                    skip("app-code effect, not run yet");
                }
                continue;
            } else if textures().any(|s| s == TexSrc::User) {
                // `kU0` throws NotImplementedError for these.
                skip("user texture, which AM does not run either");
                continue;
            }
            for p in &def.params {
                if let ParamKind::Texture { src: TexSrc::Image, file: Some(f), .. } = &p.kind
                    && self.effect_image(f).is_none()
                {
                    skip(&format!("image {} could not be loaded", f.display()));
                }
            }
            let off = layer.disabled.get(&idx);
            let enabled = def.groups.keys().filter(|g| !off.is_some_and(|d| d.contains(g)));
            let progs: Result<Vec<_>, String> = enabled.map(|&g| Ok((g, self.program(def, g)?))).collect();
            let progs = match progs {
                Ok(p) => p,
                Err(e) => {
                    skip(&format!("shader failed: {e}"));
                    continue;
                }
            };
            let params = Rc::new(effects::param_values(def, &fx.properties, &layer.env));
            let (count, by_param) = match &def.iterations {
                Some(Iterations::Count(n)) => (*n, false),
                Some(Iterations::Param(p)) => match params.iter().find(|(n, _)| n == p).map(|(_, v)| v) {
                    Some(UValue::Int(i)) => (*i, true),
                    Some(UValue::F(f)) => (f[0].round() as i32, true),
                    None => (1, true),
                },
                None => (1, false),
            };
            // `OT2.Ub` runs a pass's own effect with the outer effect's render group and parameter
            // values, so the inner effect takes the outer values by name, the outer defaults
            // included (exp-031: grunge's blur takes grunge's default strength), and its own
            // defaults for the rest.
            let inner = |g: i32| -> Result<Rc<Vec<(usize, Entry)>>, String> {
                let runs = def.passes.iter().enumerate().filter_map(|(pi, p)| p.effect.as_ref().map(|id| (pi, id)));
                let runs = runs.map(|(pi, id)| {
                    let idef = assets.effects.get(id).ok_or(format!("pass effect {id} not in assets"))?;
                    if idef.passes.iter().any(|p| p.effect.is_some()) || idef.params.iter().any(|p| matches!(p.kind, ParamKind::Texture { src: TexSrc::User, .. })) {
                        return Err(format!("pass effect {id} runs another effect or takes a user texture, not run yet"));
                    }
                    let ig = if idef.groups.contains_key(&g) { g } else { *idef.groups.keys().next().ok_or(format!("pass effect {id} has no shader"))? };
                    let mut own = effects::param_values(idef, &[], &layer.env);
                    for (name, v) in &mut own {
                        if let Some((_, outer)) = params.iter().find(|(n, _)| n == name) {
                            *v = outer.clone();
                        }
                    }
                    let params = Rc::new(own);
                    Ok((pi, Entry { def: idef, prog: self.program(idef, ig)?, params, iter: -1, inner: Rc::default() }))
                });
                runs.collect::<Result<Vec<_>, String>>().map(Rc::new)
            };
            let inners: Result<Vec<_>, String> = progs.iter().map(|(g, _)| inner(*g)).collect();
            let inners = match inners {
                Ok(i) => i,
                Err(e) => {
                    skip(&e);
                    continue;
                }
            };
            for i in 0..count {
                for ((_, prog), inner) in progs.iter().zip(&inners) {
                    entries.push(Entry { def, prog: prog.clone(), params: params.clone(), iter: if by_param { i } else { -1 }, inner: inner.clone() });
                }
            }
        }
        // Borders and the drop shadow follow the layer's own effects (`OT2.endLayer`).
        // The camera's effects join the end of the layer's own list, before the edges.
        for (id, given) in layer.camera_fx.iter().cloned().chain(edge_effects(layer.e, &layer.env)) {
            let Some(def) = assets.effects.get(id) else {
                skipped.push(format!("{}: {id} not in assets", layer.name));
                continue;
            };
            match def.groups.keys().map(|&g| self.program(def, g)).collect::<Result<Vec<_>, _>>() {
                Ok(progs) => {
                    let mut params = effects::param_values(def, &[], &layer.env);
                    for (name, v) in given {
                        match params.iter_mut().find(|(n, _)| *n == name) {
                            Some(slot) => slot.1 = v,
                            None => params.push((name, v)),
                        }
                    }
                    let params = Rc::new(params);
                    entries.extend(progs.into_iter().map(|prog| Entry { def, prog, params: params.clone(), iter: -1, inner: Rc::default() }));
                }
                Err(e) => skipped.push(format!("{}: {id}: shader failed: {e}", layer.name)),
            }
        }
        // AM appends the blend effect to the layer's effect chain (`renderWithEffectsInternal`).
        if let Some(id) = &layer.blend_fx {
            let progs = assets.effects.get(id).map(|def| (def, def.groups.keys().map(|&g| self.program(def, g)).collect::<Result<Vec<_>, _>>()));
            match progs {
                Some((def, Ok(progs))) => {
                    let params = Rc::new(Vec::new());
                    entries.extend(progs.into_iter().map(|prog| Entry { def, prog, params: params.clone(), iter: -1, inner: Rc::default() }));
                }
                Some((_, Err(e))) => skipped.push(format!("{}: blending {}: shader failed: {e}", layer.name, layer.e.blending)),
                None => skipped.push(format!("{}: blending {}: {id} not in assets", layer.name, layer.e.blending)),
            }
        }
        if entries.is_empty() {
            return content;
        }
        let comp = entries.iter().any(|e| e.def.params.iter().any(|p| matches!(p.kind, ParamKind::Texture { src: TexSrc::Comp, .. }))).then(|| {
            let t = self.scratch(enc, canvas.width(), canvas.height(), 1, wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST);
            enc.copy_texture_to_texture(canvas.as_image_copy(), t.as_image_copy(), canvas.size());
            t
        });
        let space = LayerSpace {
            scene: [scene.width as f32, scene.height as f32],
            bounds: layer.bounds,
            location: [layer.tv.location[0], layer.tv.location[1]],
            pivot: layer.tv.pivot,
            scale: layer.tv.scale,
            skew: layer.tv.skew,
            rotation: layer.tv.rotation,
            margin,
        };
        let mut input = content;
        let n = entries.len();
        for (k, entry) in entries.iter().enumerate() {
            input = self.run_entry(enc, layer, &space, entry, &input, k + 1 == n, comp.as_ref(), t_ms);
        }
        input
    }

    /// One chain entry: every pass of the effect, into a new texture. The last entry blends its
    /// output passes as AM does into the parent target; the others overwrite.
    #[allow(clippy::too_many_arguments)]
    fn run_entry(
        &self,
        enc: &mut wgpu::CommandEncoder,
        layer: &Layer,
        space: &LayerSpace,
        entry: &Entry,
        input: &wgpu::Texture,
        last: bool,
        comp: Option<&wgpu::Texture>,
        t_ms: i64,
    ) -> wgpu::Texture {
        use wgpu::TextureUsages as U;
        let (w, h) = (input.width(), input.height());
        let usage = U::RENDER_ATTACHMENT | U::TEXTURE_BINDING;
        let out = self.scratch(enc, w, h, 1, usage);
        let mut buffers: HashMap<&str, wgpu::Texture> = HashMap::new();
        for name in entry.def.passes.iter().filter_map(|p| p.target.as_deref()) {
            let ds = entry.def.params.iter().find_map(|p| match p.kind {
                ParamKind::Texture { downsample, .. } if p.id == name => Some(downsample),
                _ => None,
            });
            let ds = ds.unwrap_or(1);
            buffers.entry(name).or_insert_with(|| self.scratch(enc, (w / ds).max(16), (h / ds).max(16), 1, usage));
        }
        let c = &entry.prog;
        for (pi, pass) in entry.def.passes.iter().enumerate() {
            let src = match pass.src.as_deref() {
                Some(name) => buffers.get(name),
                None => Some(input),
            };
            if let Some((_, inner)) = entry.inner.iter().find(|(i, _)| *i == pi) {
                // `Ub` draws the inner effect's passes blended into this pass's target.
                // shortcut: composite matches pixels one to one, so a downsampled target would
                // take only a corner; no shipped pass effect writes to one.
                let ran = self.run_entry(enc, layer, space, inner, src.unwrap_or(input), false, comp, t_ms);
                let dest = pass.target.as_deref().map_or(&out, |name| &buffers[name]);
                self.composite(enc, &ran, &dest.create_view(&Default::default()), 1.0, NORMAL);
                continue;
            }
            let mut ub = vec![0u8; c.prog.block_size as usize];
            let mut set = |name: &str, v: UValue| effects::write_uniform(&c.prog, &mut ub, name, &v);
            builtins(&mut set, layer, space, entry, pi, t_ms, [w as f32, h as f32]);
            for (name, v) in entry.params.iter() {
                set(name, v.clone());
            }
            let views: Vec<(wgpu::TextureView, &wgpu::Sampler)> = entry
                .def
                .params
                .iter()
                .filter_map(|p| match &p.kind {
                    ParamKind::Texture { src: kind, file, .. } => Some((p, *kind, file)),
                    _ => None,
                })
                .map(|(p, kind, file)| {
                    let image = file.as_ref().filter(|_| kind == TexSrc::Image).and_then(|f| self.effect_image(f));
                    let tex = match kind {
                        TexSrc::Content => src,
                        TexSrc::Buffer if pass.target.as_deref() != Some(p.id.as_str()) => buffers.get(p.id.as_str()),
                        TexSrc::Comp => comp,
                        TexSrc::Image => image.as_deref(),
                        _ => None,
                    };
                    let size = tex.map_or([0.0, 0.0], |t| [t.width() as f32, t.height() as f32]);
                    set(&format!("{}_size", p.id), UValue::F(size.to_vec()));
                    let sampler = if kind == TexSrc::Image { &self.repeat } else { &self.sampler };
                    (tex.unwrap_or(&self.dummy).create_view(&Default::default()), sampler)
                })
                .collect();
            let ub = self.buffer(&ub, wgpu::BufferUsages::UNIFORM);
            let bg0 = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: None,
                layout: &c.layouts[0],
                entries: &[wgpu::BindGroupEntry { binding: 0, resource: ub.as_entire_binding() }],
            });
            let tex_entries: Vec<wgpu::BindGroupEntry> = views
                .iter()
                .enumerate()
                .flat_map(|(i, (v, sampler))| {
                    [
                        wgpu::BindGroupEntry { binding: 2 * i as u32, resource: wgpu::BindingResource::TextureView(v) },
                        wgpu::BindGroupEntry { binding: 2 * i as u32 + 1, resource: wgpu::BindingResource::Sampler(sampler) },
                    ]
                })
                .collect();
            let bg1 = self.device.create_bind_group(&wgpu::BindGroupDescriptor { label: None, layout: &c.layouts[1], entries: &tex_entries });
            let dest = match pass.target.as_deref() {
                Some(name) => &buffers[name],
                None => &out,
            };
            let blend = last && pass.target.is_none();
            render_pass(enc, &dest.create_view(&Default::default()), None, wgpu::LoadOp::Load, |p| {
                p.set_pipeline(if blend {
                    &c.blended
                } else {
                    c.plain.get_or_init(|| pipeline(&self.device, self.pipeline_cache(), Some(&c.layout), (&self.fullscreen, "fullscreen", &[]), (&c.module, "main"), None, 1))
                });
                p.set_bind_group(0, &bg0, &[]);
                p.set_bind_group(1, &bg1, &[]);
                p.draw(0..3, 0..1);
            });
        }
        out
    }

    /// `am:` and `amproj:` name a file in the project's media; other URIs (`content://` on the
    /// phone) are found in `media_files`. Images upload premultiplied, as Android bitmaps do.
    pub fn media_file(&self, uri: &str) -> Option<std::path::PathBuf> {
        if let Some(f) = self.media_files.get(uri) {
            return Some(f.clone());
        }
        let name = uri.strip_prefix("am:").or_else(|| uri.strip_prefix("amproj:"));
        name.zip(self.media_dir.as_ref()).map(|(n, dir)| dir.join(n))
    }

    fn image(&self, uri: &str) -> Option<Rc<wgpu::Texture>> {
        // Guessed from the bytes: a file the app opened is /proc/self/fd/N, with no extension.
        let decode = |f| image::ImageReader::open(f).ok()?.with_guessed_format().ok()?.decode().ok();
        self.texture(uri, || decode(self.media_file(uri)?).map(|i| i.into_rgba8()))
    }

    /// The frame of video `uri` that AM shows at media time `ms`.
    fn video(&self, uri: &str, ms: i64) -> Option<Rc<wgpu::Texture>> {
        let file = self.media_file(uri)?;
        let times = self.video_times.borrow_mut().entry(uri.to_owned()).or_insert_with(|| video::frame_times(&file).map(Rc::from)).clone()?;
        let pts = video::pick(&times, ms);
        if let Some((p, t)) = self.video_frames.borrow().get(uri)
            && *p == pts
        {
            return t.clone();
        }
        let planes = self.decoders.borrow_mut().entry(uri.to_owned()).or_insert_with(|| video::Decoder::open(&file)).as_mut()?.frame(pts);
        let tex = planes.map(|p| Rc::new(self.yuv_texture(&p)));
        self.video_frames.borrow_mut().insert(uri.to_owned(), (pts, tex.clone()));
        tex
    }

    /// The RGBA picture of `p`, converted on the GPU. Video is opaque, so it needs no premultiplying.
    fn yuv_texture(&self, p: &video::Planes) -> wgpu::Texture {
        let r8 = |w: usize, h: usize, data: &[u8]| {
            let t = self.device.create_texture_with_data(
                &self.queue,
                &wgpu::TextureDescriptor {
                    label: None,
                    size: wgpu::Extent3d { width: w as u32, height: h as u32, depth_or_array_layers: 1 },
                    mip_level_count: 1,
                    sample_count: 1,
                    dimension: wgpu::TextureDimension::D2,
                    format: wgpu::TextureFormat::R8Unorm,
                    usage: wgpu::TextureUsages::TEXTURE_BINDING,
                    view_formats: &[],
                    texture_binding_view_dimension: None,
                },
                wgpu::util::TextureDataOrder::LayerMajor,
                data,
            );
            t.create_view(&Default::default())
        };
        let (cw, ch) = (p.width.div_ceil(2), p.height.div_ceil(2));
        let planes = [r8(p.width, p.height, &p.y), r8(cw, ch, &p.u), r8(cw, ch, &p.v)];
        let rot = p.rotation.rem_euclid(360) as u32;
        let (w, h) = if rot % 180 == 90 { (p.height, p.width) } else { (p.width, p.height) };
        let (kr, kb) = if p.bt709 { (0.2126f32, 0.0722f32) } else { (0.299, 0.114) };
        let (ys, cs, y0) = if p.full_range { (1.0 / 255.0, 1.0 / 255.0, 0.0) } else { (1.0 / 219.0, 1.0 / 224.0, 16.0) };
        let mut k = [kr, kb, y0, ys, cs, 0.0, 0.0, 0.0];
        k[5] = f32::from_bits(rot);
        let uniform = self.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: None,
            contents: &k.iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<_>>(),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let mut entries: Vec<_> = planes.iter().enumerate().map(|(i, v)| wgpu::BindGroupEntry { binding: i as u32, resource: wgpu::BindingResource::TextureView(v) }).collect();
        entries.push(wgpu::BindGroupEntry { binding: 3, resource: uniform.as_entire_binding() });
        let bind = self.device.create_bind_group(&wgpu::BindGroupDescriptor { label: None, layout: &self.yuv.get_bind_group_layout(0), entries: &entries });
        let out = new_texture(&self.device, w as u32, h as u32, 1, wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC);
        let mut enc = self.device.create_command_encoder(&Default::default());
        render_pass(&mut enc, &out.create_view(&Default::default()), None, wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT), |pass| {
            pass.set_pipeline(&self.yuv);
            pass.set_bind_group(0, &bind, &[]);
            pass.draw(0..3, 0..1);
        });
        self.queue.submit([enc.finish()]);
        out
    }

    /// An effect's `src` image. `loadImageFromUri(.., true)` mirrors it left to right first. GL
    /// uploads a bitmap's top row as row 0, which effect shaders here read as the bottom row, as
    /// they read the render targets, so it is turned upside down as well.
    fn effect_image(&self, file: &std::path::Path) -> Option<Rc<wgpu::Texture>> {
        self.texture(&effect_image_key(file), || load_effect_image(file))
    }

    /// Cached texture `key`, premultiplied from what `load` decodes.
    fn texture(&self, key: &str, load: impl FnOnce() -> Option<image::RgbaImage>) -> Option<Rc<wgpu::Texture>> {
        self.take_warmed();
        if let Some(t) = self.images.borrow().get(key) {
            return t.clone();
        }
        let tex = load().map(|px| Rc::new(premultiplied_upload(&self.device, &self.queue, px)));
        self.images.borrow_mut().insert(key.to_owned(), tex.clone());
        tex
    }

    fn program(&self, def: &EffectDef, group: i32) -> Result<Rc<Compiled>, String> {
        self.take_warmed();
        let key = (def.id.clone(), group);
        if let Some(r) = self.programs.borrow().get(&key) {
            return r.clone();
        }
        let r = self.build_program(def, group).map(Rc::new);
        self.programs.borrow_mut().insert(key, r.clone());
        r
    }

    fn build_program(&self, def: &EffectDef, group: i32) -> Result<Compiled, String> {
        build_program(&self.device, &self.fullscreen, self.pipeline_cache(), def, group)
    }

    /// Starts building, on another thread, the effect programs and effect images `scene` uses
    /// (nested scenes, blending, borders and shadows included), so the first frames that show
    /// them do not wait for the driver or for image decoding. The same code builds them as on
    /// first use, so frames are unchanged; whatever is not ready yet is built on first use.
    /// shortcut: effects added after this call, and camera effects, still build on first use.
    pub fn warm(&self, scene: &Scene, assets: &Assets) {
        let mut ids = Vec::new();
        warm_ids(scene, &mut ids);
        let mut groups = Vec::new();
        let mut files = Vec::new();
        for id in &ids {
            let Some(def) = assets.effects.get(id) else { continue };
            if !def.external.is_empty() || def.params.iter().any(|p| matches!(p.kind, ParamKind::Texture { src: TexSrc::User, .. })) {
                continue;
            }
            for &g in def.groups.keys() {
                groups.push((def.clone(), g));
                // A pass's own effect runs with the outer group when it has one (`run_effects`).
                for inner in def.passes.iter().filter_map(|p| p.effect.as_ref()).filter_map(|i| assets.effects.get(i)) {
                    let ig = if inner.groups.contains_key(&g) { Some(g) } else { inner.groups.keys().next().copied() };
                    groups.extend(ig.map(|ig| (inner.clone(), ig)));
                }
            }
            for p in &def.params {
                if let ParamKind::Texture { src: TexSrc::Image, file: Some(f), .. } = &p.kind {
                    files.push(f.clone());
                }
            }
        }
        let built = self.programs.borrow();
        groups.retain(|(d, g)| !built.contains_key(&(d.id.clone(), *g)));
        groups.dedup_by(|a, b| a.0.id == b.0.id && a.1 == b.1);
        drop(built);
        files.sort();
        files.dedup();
        files.retain(|f| !self.images.borrow().contains_key(&effect_image_key(f)));
        if groups.is_empty() && files.is_empty() {
            return;
        }
        let (tx, rx) = std::sync::mpsc::channel();
        *self.warmed.borrow_mut() = Some(rx);
        let (device, queue, fullscreen) = (self.device.clone(), self.queue.clone(), self.fullscreen.clone());
        let cache = self.pipeline_cache().cloned();
        std::thread::spawn(move || {
            // Images first: decoding grunge's two took 840 ms on the phone.
            for f in files {
                let tex = load_effect_image(&f).map(|px| premultiplied_upload(&device, &queue, px));
                if tx.send(Warmed::Image(effect_image_key(&f), tex)).is_err() {
                    return;
                }
            }
            for (def, g) in groups {
                let r = build_program(&device, &fullscreen, cache.as_ref(), &def, g).map(Box::new);
                // Every pass but a chain's last draws unblended, with the pipeline first use makes.
                if let Ok(c) = &r {
                    c.plain.get_or_init(|| pipeline(&device, cache.as_ref(), Some(&c.layout), (&fullscreen, "fullscreen", &[]), (&c.module, "main"), None, 1));
                }
                if tx.send(Warmed::Program((def.id.clone(), g), r)).is_err() {
                    return;
                }
            }
        });
    }

    /// Moves what `warm` has finished into the caches; what is already there stays.
    fn take_warmed(&self) {
        let Ok(mut slot) = self.warmed.try_borrow_mut() else { return };
        let Some(rx) = slot.as_ref() else { return };
        loop {
            match rx.try_recv() {
                Ok(Warmed::Program(key, r)) => {
                    self.programs.borrow_mut().entry(key).or_insert_with(|| r.map(Rc::from));
                }
                Ok(Warmed::Image(key, t)) => {
                    self.images.borrow_mut().entry(key).or_insert_with(|| t.map(Rc::new));
                }
                Err(std::sync::mpsc::TryRecvError::Empty) => return,
                Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                    *slot = None;
                    return;
                }
            }
        }
    }

    /// Whether `warm` has nothing left to build.
    pub fn warmed(&self) -> bool {
        self.take_warmed();
        self.warmed.borrow().is_none()
    }
}

/// What `Renderer::warm`'s thread sends back.
enum Warmed {
    Program((String, i32), Result<Box<Compiled>, String>),
    Image(String, Option<wgpu::Texture>),
}

/// Effect ids in `scene` and the scenes nested in it, as `run_effects` gathers them: the layer's
/// own, its blending effect, then borders and shadow.
fn warm_ids(scene: &Scene, ids: &mut Vec<String>) {
    let env = Env { time: 0.0, previous_time: 0.0, duration_s: 1.0 };
    for e in &scene.elements {
        ids.extend(e.effects.iter().filter(|f| !f.hidden).map(|f| f.id.clone()));
        match e.blending.as_str() {
            "normal" | "screen" | "mask" | "exclude" | "clipping-mask" => {}
            "multiply" => ids.push("com.alightcreative.blend.colormultiply".into()),
            m => ids.push(format!("com.alightcreative.blend.{}", m.replace('-', ""))),
        }
        ids.extend(edge_effects(e, &env).into_iter().map(|(id, _)| id.to_owned()));
        if let ElementKind::Nested { scene, .. } = &e.kind {
            warm_ids(scene, ids);
        }
    }
}

fn build_program(device: &wgpu::Device, fullscreen: &wgpu::ShaderModule, cache: Option<&wgpu::PipelineCache>, def: &EffectDef, group: i32) -> Result<Compiled, String> {
    let mut prog = effects::compile(def, group)?;
    let scope = device.push_error_scope(wgpu::ErrorFilter::Validation);
    let module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some(&def.id),
        source: wgpu::ShaderSource::Naga(std::borrow::Cow::Owned(std::mem::take(&mut prog.module))),
    });
    let frag = wgpu::ShaderStages::FRAGMENT;
    let l0 = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: None,
        entries: &[wgpu::BindGroupLayoutEntry {
            binding: 0,
            visibility: frag,
            ty: wgpu::BindingType::Buffer { ty: wgpu::BufferBindingType::Uniform, has_dynamic_offset: false, min_binding_size: None },
            count: None,
        }],
    });
    let tex_entries: Vec<wgpu::BindGroupLayoutEntry> = (0..prog.textures.len() as u32)
        .flat_map(|i| {
            [
                wgpu::BindGroupLayoutEntry {
                    binding: 2 * i,
                    visibility: frag,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2 * i + 1,
                    visibility: frag,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
            ]
        })
        .collect();
    let l1 = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor { label: None, entries: &tex_entries });
    let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
        label: None,
        bind_group_layouts: &[Some(&l0), Some(&l1)],
        immediate_size: 0,
    });
    let blended = pipeline(device, cache, Some(&layout), (fullscreen, "fullscreen", &[]), (&module, "main"), PREMUL, 1);
    if let Some(e) = pollster::block_on(scope.pop()) {
        return Err(e.to_string());
    }
    Ok(Compiled { prog, layouts: [l0, l1], module, layout, blended, plain: Default::default() })
}

impl Renderer {
    fn buffer(&self, contents: &[u8], usage: wgpu::BufferUsages) -> wgpu::Buffer {
        self.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: None, contents, usage })
    }

    fn read(&self, enc: wgpu::CommandEncoder, canvas: &wgpu::Texture, skipped: Vec<String>) -> Result<Frame, String> {
        let (w, h) = (canvas.width(), canvas.height());
        let data = self.read_bytes(enc, canvas, 4)?;
        if self.premultiplied {
            return Ok(Frame { width: w, height: h, rgba: data, skipped });
        }
        let mut rgba = Vec::with_capacity(data.len());
        for px in data.chunks(4) {
            let a = px[3] as u32;
            let un = |c: u8| ((c as u32 * 255 + a / 2).checked_div(a).unwrap_or(0)).min(255) as u8;
            rgba.extend_from_slice(&[un(px[0]), un(px[1]), un(px[2]), px[3]]);
        }
        Ok(Frame { width: w, height: h, rgba, skipped })
    }

    /// Submits `enc` with a copy of `tex` (`bpp` bytes a pixel) and returns its bytes, rows packed.
    fn read_bytes(&self, enc: wgpu::CommandEncoder, canvas: &wgpu::Texture, bpp: u32) -> Result<Vec<u8>, String> {
        let r = self.read_begin(enc, canvas, bpp);
        self.read_end(r)
    }

    /// Submits `enc` with a copy of `tex` into a readback buffer, without waiting for the GPU.
    fn read_begin(&self, mut enc: wgpu::CommandEncoder, canvas: &wgpu::Texture, bpp: u32) -> Readback {
        let (w, h) = (canvas.width(), canvas.height());
        let padded = (w * bpp).div_ceil(wgpu::COPY_BYTES_PER_ROW_ALIGNMENT) * wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
        let size = (padded * h) as u64;
        let mut kept = self.readback.borrow_mut();
        let buffer = match kept.iter().position(|b| b.size() == size) {
            Some(i) => kept.swap_remove(i),
            None => self.device.create_buffer(&wgpu::BufferDescriptor {
                label: None,
                size,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            }),
        };
        enc.copy_texture_to_buffer(
            canvas.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &buffer,
                layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(padded), rows_per_image: Some(h) },
            },
            canvas.size(),
        );
        let submission = self.queue.submit([enc.finish()]);
        let (tx, rx) = std::sync::mpsc::channel();
        buffer.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        Readback { buffer, submission, rx, row: w * bpp, padded }
    }

    /// Waits for `r`'s copy alone, not for work submitted after it, and returns its bytes.
    fn read_end(&self, r: Readback) -> Result<Vec<u8>, String> {
        self.device
            .poll(wgpu::PollType::Wait { submission_index: r.submission, timeout: None })
            .map_err(|e| e.to_string())?;
        r.rx.recv().map_err(|e| e.to_string())?.map_err(|e| e.to_string())?;
        let slice = r.buffer.slice(..);
        // Mapped memory can be uncached on phone GPUs, where reading it byte by byte is very slow:
        // copy it out in one go first.
        let data = slice.get_mapped_range().map_err(|e| e.to_string())?.to_vec();
        r.buffer.unmap();
        self.readback.borrow_mut().push(r.buffer);
        if r.padded == r.row {
            return Ok(data);
        }
        let mut out = Vec::with_capacity(data.len() / r.padded as usize * r.row as usize);
        for row in data.chunks(r.padded as usize) {
            out.extend_from_slice(&row[..r.row as usize]);
        }
        Ok(out)
    }
}

/// Built-in uniforms of spec 04 §B.4. `target` is the size of the textures, the frame and its
/// overdraw margin; `acTransform` takes their coordinates to the frame's and `acVtoRSpace` back,
/// as `SceneElementRenderingKt` builds them from the larger viewport.
fn builtins(set: &mut impl FnMut(&str, UValue), layer: &Layer, space: &LayerSpace, entry: &Entry, pass: usize, t_ms: i64, target: [f32; 2]) {
    let f = |v: &[f32]| UValue::F(v.to_vec());
    let [sw, sh] = space.scene;
    let (tv, prev) = (&layer.tv, &layer.prev);
    let size = [space.bounds[2] - space.bounds[0], space.bounds[3] - space.bounds[1]];
    let len = |s: [f32; 2]| (size[0] * s[0]).hypot(size[1] * s[1]);
    let m = tv.matrix();
    set("acProjectSize", f(&space.scene));
    set("acScreenSize", f(&space.scene));
    let [mx, my] = space.margin;
    set("acPreviewSize", f(&[target[0] - 2.0 * mx, target[1] - 2.0 * my]));
    set("ac_TargetSize", f(&target));
    // The frame's own pixels, which are fewer than the scene's in a smaller preview.
    let [fw, fh] = [target[0] - 2.0 * mx, target[1] - 2.0 * my];
    let to_frame = Affine { a: target[0] / fw, d: target[1] / fh, tx: -mx / fw, ty: -my / fh, ..Affine::IDENTITY };
    set("acTransform", UValue::F(effects::glsl_mat4(&to_frame)));
    set("acLayerScale", f(&tv.scale));
    set("acLayerCenter", f(&tv.location[..2]));
    set("acLayerCenterNorm", f(&[tv.location[0] / sw, (sh - tv.location[1]) / sh]));
    set("acLayerPivot", f(&tv.pivot));
    set("acLayerSize", f(&size));
    set("acLayerSizeNorm", f(&[size[0] / sw, size[1] / sh]));
    set("acVelocity", f(&[tv.location[0] - prev.location[0], -(tv.location[1] - prev.location[1])]));
    set("acAngularVelocity", f(&[tv.rotation - prev.rotation]));
    set("acScaleVelocity", f(&[len(tv.scale) - len(prev.scale)]));
    set("acTime", f(&[t_ms as f32 / 1000.0]));
    set("acStartTime", f(&[layer.e.start_time as f32 / 1000.0]));
    set("acEndTime", f(&[layer.e.end_time as f32 / 1000.0]));
    set("acPass", UValue::Int(pass as i32));
    set("acIter", UValue::Int(entry.iter));
    set("acLayerTransform", f(&[m.a, m.c, m.tx, m.b, m.d, m.ty, 0.0, 0.0, 1.0]));
    set("acScreenToLayer", UValue::F(effects::glsl_mat4(&space.screen_to_layer())));
    set("acLayerToScreen", UValue::F(effects::glsl_mat4(&space.layer_to_screen())));
    set("acVtoRSpace", UValue::F(effects::glsl_mat4(&effects::invert(&to_frame))));
    set("acShowGuides", UValue::Int(0));
}

type TexKey = (u32, u32, u32, wgpu::TextureUsages);

fn new_texture(device: &wgpu::Device, w: u32, h: u32, samples: u32, usage: wgpu::TextureUsages) -> wgpu::Texture {
    device.create_texture(&wgpu::TextureDescriptor {
        label: None,
        size: wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: samples,
        dimension: wgpu::TextureDimension::D2,
        format: FORMAT,
        usage,
        view_formats: &[],
        texture_binding_view_dimension: None,
    })
}

/// A pipeline with no blending into one target of `format`.
fn pipeline_format(device: &wgpu::Device, cache: Option<&wgpu::PipelineCache>, (vm, ve, buffers): VertexStage, (fm, fe): (&wgpu::ShaderModule, &str), format: wgpu::TextureFormat) -> wgpu::RenderPipeline {
    device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: None,
        layout: None,
        vertex: wgpu::VertexState { module: vm, entry_point: Some(ve), compilation_options: Default::default(), buffers },
        primitive: wgpu::PrimitiveState::default(),
        depth_stencil: None,
        multisample: Default::default(),
        fragment: Some(wgpu::FragmentState {
            module: fm,
            entry_point: Some(fe),
            compilation_options: Default::default(),
            targets: &[Some(wgpu::ColorTargetState { format, blend: None, write_mask: wgpu::ColorWrites::ALL })],
        }),
        multiview_mask: None,
        cache,
    })
}

type VertexStage<'a> = (&'a wgpu::ShaderModule, &'a str, &'a [Option<wgpu::VertexBufferLayout<'a>>]);

fn pipeline(
    device: &wgpu::Device,
    cache: Option<&wgpu::PipelineCache>,
    layout: Option<&wgpu::PipelineLayout>,
    (vm, ve, buffers): VertexStage,
    (fm, fe): (&wgpu::ShaderModule, &str),
    blend: Option<wgpu::BlendState>,
    samples: u32,
) -> wgpu::RenderPipeline {
    device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: None,
        layout,
        vertex: wgpu::VertexState { module: vm, entry_point: Some(ve), compilation_options: Default::default(), buffers },
        primitive: wgpu::PrimitiveState::default(),
        depth_stencil: None,
        multisample: wgpu::MultisampleState { count: samples, ..Default::default() },
        fragment: Some(wgpu::FragmentState {
            module: fm,
            entry_point: Some(fe),
            compilation_options: Default::default(),
            targets: &[Some(wgpu::ColorTargetState { format: FORMAT, blend, write_mask: wgpu::ColorWrites::ALL })],
        }),
        multiview_mask: None,
        cache,
    })
}

fn render_pass(
    enc: &mut wgpu::CommandEncoder,
    view: &wgpu::TextureView,
    resolve: Option<&wgpu::TextureView>,
    load: wgpu::LoadOp<wgpu::Color>,
    draw: impl FnOnce(&mut wgpu::RenderPass<'_>),
) {
    let store = if resolve.is_some() { wgpu::StoreOp::Discard } else { wgpu::StoreOp::Store };
    let mut pass = enc.begin_render_pass(&wgpu::RenderPassDescriptor {
        label: None,
        color_attachments: &[Some(wgpu::RenderPassColorAttachment {
            view,
            depth_slice: None,
            resolve_target: resolve,
            ops: wgpu::Operations { load, store },
        })],
        depth_stencil_attachment: None,
        timestamp_writes: None,
        occlusion_query_set: None,
        multiview_mask: None,
    });
    draw(&mut pass);
}

fn kind_name(k: &ElementKind) -> &'static str {
    match k {
        ElementKind::Shape { .. } => "shape",
        ElementKind::Drawing(_) => "drawing",
        ElementKind::Text(_) => "text",
        ElementKind::Nested { .. } => "group",
        ElementKind::Audio => "audio",
        ElementKind::Camera(_) => "camera",
        ElementKind::NullObject => "null",
    }
}

/// Element `i`'s fill geometry and transform at `at`, or `None` when it draws nothing here.
/// `clipped`: clipping-mask layers follow it.
fn prepare<'a>(scene: &'a Scene, i: usize, assets: &Assets, at: At, clipped: bool, skipped: &mut Vec<String>) -> Result<Option<Layer<'a>>, String> {
    let e = &scene.elements[i];
    let t_ms = at.ms;
    let visible = !e.hidden && (e.start_time as i64) <= t_ms && t_ms < e.end_time as i64;
    // Audio, null and camera layers draw nothing in AM either.
    if !visible || matches!(e.kind, ElementKind::Audio | ElementKind::NullObject | ElementKind::Camera(_)) {
        return Ok(None);
    }
    let name = format!("{} `{}`", kind_name(&e.kind), e.label);
    let raw = Env::for_element(e, t_ms, at.root_fphs);
    // `RenderEnvironmentTimeQuant`: timequant holds the layer at the middle of each 1/stepsPerSecond
    // s, counted from the layer's start, while the frame number steps the same way counted from the
    // scene's start. Scripts and the previous frame's transform keep the time as it is.
    let step = fx_param(e, assets, &raw, TIME_QUANT, "stepsPerSecond").map(|v| 1.0 / v[0] as f64);
    let hold = |s: f64, d: f64| s - s % d + d * 0.5;
    let (env, frame_q) = match step {
        Some(d) => {
            let q = |t: f32| (hold(t as f64 * raw.duration_s, d) / raw.duration_s) as f32;
            let s = frame_middle_ms(frame_number(t_ms as i32, at.fphs), at.fphs) as f64 / 1000.0;
            (Env { time: q(raw.time), previous_time: q(raw.previous_time), ..raw }, frame_number((hold(s, d) * 1000.0).round() as i32, at.fphs))
        }
        None => (raw, frame_number(t_ms as i32, at.fphs)),
    };
    // The parent and the camera see the held time too.
    let at_held = match step {
        Some(_) => At { ms: e.start_time as i64 + (env.time as f64 * (e.end_time - e.start_time) as f64).round() as i64, ..at },
        None => at,
    };
    // `NestedSceneElementTypeImpl.render` retimes a group from the environment's frame, which
    // timequant holds and a repeat copy at another time moves.
    let group_at = |frame: i32| match &e.kind {
        ElementKind::Nested { scene: inner, .. } => {
            let r = retime_nested(e, inner, frame_middle_ms(frame, at.fphs), at.fphs);
            r.render.then(|| At { ms: r.frame as i64 * 100_000 / r.fphs.max(1) as i64, fphs: r.fphs, root_fphs: at.root_fphs, nested: true, cameras: false })
        }
        _ => None,
    };
    let group = match &e.kind {
        ElementKind::Shape { .. } | ElementKind::Drawing(_) | ElementKind::Text(_) => None,
        ElementKind::Nested { scene: inner, .. } => {
            // It draws nothing for a scene shorter than half a frame.
            let total = inner.elements.iter().map(|c| c.end_time).max().unwrap_or(0);
            if total < 50_000 / at.fphs.max(1) {
                return Ok(None);
            }
            let Some(gat) = group_at(frame_q) else { return Ok(None) };
            Some((&**inner, gat))
        }
        _ => {
            skipped.push(format!("{name}: layer type not rendered yet"));
            return Ok(None);
        }
    };
    let mut skip = |what: String| skipped.push(format!("{name}: {what}"));
    let (mode, blend_fx) = match e.blending.as_str() {
        "normal" => (NORMAL, None),
        "screen" => (SCREEN, None),
        "multiply" => (NORMAL, Some("com.alightcreative.blend.colormultiply".to_owned())),
        "mask" => (MASK, None),
        "exclude" => (EXCLUDE, None),
        m @ "clipping-mask" => {
            skip(format!("blending {m}"));
            (NORMAL, None)
        }
        m => (NORMAL, Some(format!("com.alightcreative.blend.{}", m.replace('-', "")))),
    };
    // Only `ShapeElementTypeImpl` draws the path stroke and, in `renderOutline`, centered borders.
    let shape = matches!(e.kind, ElementKind::Shape { .. });
    let drawing = match &e.kind {
        ElementKind::Drawing(strokes) => Some(strokes.as_slice()),
        _ => None,
    };
    let text = match &e.kind {
        ElementKind::Text(t) => Some(t),
        _ => None,
    };
    // `TextElementTypeImpl` strokes its glyph outlines through `StrokeKt.drawStroke` too.
    let path_stroke = e.stroke.as_ref().filter(|s| s.enabled && (shape || text.is_some()));
    let centered: Vec<_> = e.borders.iter().filter(|b| b.enabled && b.direction == Direction::Centered && shape).collect();
    let color = e.fill_color.at(&env);
    // AM draws blank text, or text with neither fill nor stroke, as nothing.
    let blank = |s: &str| s.trim().is_empty() || (e.fill_type == FillType::None && path_stroke.is_none());
    let font = match text {
        Some(t) if blank(&t.content) => return Ok(None),
        Some(t) if t.align == Align::Justify => {
            skip("justified text, which AM's renderer throws on".into());
            return Ok(None);
        }
        Some(t) => {
            // A font not loaded (missing, or not downloaded yet) draws in Android's default, as
            // AM's renderer gets a null typeface then (fonts-spec 72).
            let file = text::font_file(&t.font);
            let (file, font) = match assets.fonts.get(&file) {
                Some(f) => (file, f),
                None => {
                    let roboto = text::font_file("");
                    let Some(f) = assets.fonts.get(&roboto) else {
                        skip(format!("font {file} not in the assets' fonts folder"));
                        return Ok(None);
                    };
                    (roboto, f)
                }
            };
            Some((t, file, font))
        }
        None => None,
    };
    // `StyleParams.forElement`: letter spacing in em and the line spacing multiplier.
    let spacing = |name, default| fx_param(e, assets, &env, TEXT_SPACING, name).map_or(default, |v| v[0]);
    let (letters, lines) = (spacing("letterspacing", 0.0), spacing("linespacing", 1.0));
    let lay = |content: &str| font.as_ref().and_then(|(t, _, f)| text::TextLayout::new(f, content, t.size * 3.0, letters, t.wrap_width, lines));
    let mut layout = match &font {
        Some((t, file, _)) => match lay(&t.content) {
            Some(l) => Some(l),
            None => {
                skip(format!("font {file} does not parse"));
                return Ok(None);
            }
        },
        None => None,
    };
    let image = match e.fill_type {
        // `DrawingElementTypeImpl.render` leaves the fill out.
        _ if drawing.is_some() => None,
        // AM throws on it.
        FillType::Intrinsic if text.is_some() => return Ok(None),
        _ if text.is_some() && e.fill_type != FillType::Media => None,
        _ if group.is_some() => match e.fill_type {
            // AM draws a group's frame only with these fills.
            FillType::Intrinsic | FillType::Color | FillType::Gradient => None,
            _ => return Ok(None),
        },
        FillType::Color => None,
        FillType::None if path_stroke.is_none() && centered.is_empty() => return Ok(None),
        FillType::None => None,
        // `renderMediaFill`: the image wins over the video.
        FillType::Media => match (&e.fill_image, &e.fill_video) {
            (Some(uri), _) => Some((uri.as_str(), None, e.media_fill_mode)),
            (None, Some(uri)) => Some((uri.as_str(), Some(video::media_ms(e, frame_number(t_ms as i32, at.fphs), at.fphs)), e.media_fill_mode)),
            (None, None) => return Ok(None),
        },
        FillType::Gradient => None,
        other => {
            skip(format!("{other:?} fill"));
            return Ok(None);
        }
    };
    // shortcut: AM takes a path shape's bounds at time 0; here they are taken at `t_ms`. Only
    // differs for animated path knots.
    let shape_outlines = |env: &Env| -> Result<Vec<Outline>, String> {
        match &e.kind {
            ElementKind::Shape { live: Some(id), properties, .. } => Ok(vec![assets.live_outline(id, properties, env)?]),
            ElementKind::Shape { path, .. } => Ok(shapes::path_outline(path, env)),
            _ => Ok(Vec::new()),
        }
    };
    let outlines = match &e.kind {
        // The group's quad: its scene's size, centered on the layer origin.
        ElementKind::Nested { scene: inner, .. } => {
            let (w, h) = (inner.width as f32 * 0.5, inner.height as f32 * 0.5);
            let k = |x, y| shapes::Knot { p: [x, y], handle_in: None, handle_out: None };
            vec![Outline { knots: vec![k(-w, -h), k(w, -h), k(w, h), k(-w, h)], closed: true, exclude: false }]
        }
        ElementKind::Shape { live: Some(id), .. } if !assets.has_shape(id) => {
            skip(format!("unknown live shape {id}"));
            return Ok(None);
        }
        ElementKind::Shape { .. } => shape_outlines(&env)?,
        ElementKind::Drawing(_) | ElementKind::Text(_) => Vec::new(),
        _ => unreachable!(),
    };
    // `getTextDimensions`: the wrap width by the layout's height, centered.
    let text_bounds = |l: &text::TextLayout| [-l.width as f32 / 2.0, -l.height as f32 / 2.0, l.width as f32 / 2.0, l.height as f32 / 2.0];
    let mut bounds = match (drawing, &layout) {
        (Some(strokes), _) => strokes.iter().map(stroke_bounds).fold([0.0; 4], union),
        (_, Some(l)) => text_bounds(l),
        _ => bounds(&outlines),
    };
    let size = [bounds[2] - bounds[0], bounds[3] - bounds[1]];
    let prev_env = Env { time: raw.previous_time, ..raw };
    let mut prev = e.transform.at(&prev_env);
    let mut state = ElState { tv: e.transform.at(&env), fill: color, disabled: HashMap::new(), text: content(e) };
    let scripted = has_scripts(e, assets);
    let at_prev = At { ms: t_ms - 100_000 / at.root_fphs.max(1) as i64, ..at };
    if scripted {
        // `renderWithEffectsNoReverseInterpolation`: the previous frame's scripted transform first,
        // then this frame's script-only effects (whose `prevFrameTime` is this frame, as in AM),
        // then the scripts of shader effects.
        let fphs = at.fphs;
        let frame = t_ms * fphs as i64 / 100_000;
        let mut before = ElState { tv: prev, fill: e.fill_color.at(&prev_env), disabled: HashMap::new(), text: content(e) };
        let clock_prev = Clock { time: raw.previous_time, prev_time: raw.previous_time, frame: frame - 1, fphs };
        assets.run_scripts(scene, e, Group::BeforeRepeat, &clock_prev, &prev, size, &mut before, &mut |_| {});
        // AM views the scripted previous frame through the parent and the camera; without scripts
        // only through the parent.
        prev = parented(scene, e, before.tv, assets, at_prev, &mut Vec::new(), &mut |_| {}).unwrap_or(before.tv);
        prev = through_camera(scene, assets, at_prev, prev, &mut |_| {}, None).unwrap_or(prev);
        let report = &mut |why: String| skipped.push(format!("{name}: {why}"));
        let now = Clock { time: raw.time, prev_time: raw.time, frame, fphs };
        assets.run_scripts(scene, e, Group::BeforeRepeat, &now, &prev, size, &mut state, report);
        let now = Clock { prev_time: raw.previous_time, ..now };
        assets.run_scripts(scene, e, Group::ShaderCoop, &now, &prev, size, &mut state, report);
    } else {
        prev = parented(scene, e, prev, assets, at_prev, &mut Vec::new(), &mut |_| {}).unwrap_or(prev);
    }
    // Scripts such as textprogress and textrand replace the text; AM lays out what they return.
    if let Some((t, _, _)) = &font
        && state.text != t.content
    {
        if blank(&state.text) {
            return Ok(None);
        }
        layout = lay(&state.text);
        if let Some(l) = &layout {
            bounds = text_bounds(l);
        }
    }
    // `renderWithRepeat`: after the scripts, the parent and then the camera; a layer not in front of
    // the camera is hidden.
    let report = &mut |why: String| skipped.push(format!("{name}: {why}"));
    let tv = parented(scene, e, state.tv, assets, at_held, &mut Vec::new(), report).unwrap_or(state.tv);
    let mut camera_fx = Vec::new();
    let Some(tv) = through_camera(scene, assets, at_held, tv, report, Some(&mut camera_fx)) else { return Ok(None) };
    // A copy the repeats drew at another time takes the layer's transform and fill there.
    let base = |t: Option<&repeat::Time>| match t {
        None => (state.tv, state.fill),
        Some(t) => (e.transform.at(&t.env), e.fill_color.at(&t.env)),
    };
    let mut below = |env: &Env| below_contour(scene, i, assets, env);
    let now = repeat::Time { env, ms: at_held.ms, frame: frame_q };
    let copies = repeat::copies(&mut repeat::Ctx { e, assets, fphs: at.fphs, now, base: &base, below: &mut below }, report);
    // A video fill stays at the time as is under timequant and in copies at other times: the
    // environments that move the time pass `textureForVideoTrack` to the one they wrap.
    if scripted && copies.iter().any(|c| c.time.is_some()) {
        // shortcut: these copies are drawn with the script results of now; AM runs the scripts at
        // the copy's time. Upgrade when a project needs it.
        report("repeat copies at another time of a layer with scripts, drawn as now".into());
    }
    // AM draws a blended or clipped layer into a buffer composited with the layer's opacity, and
    // the shape paints with its opacity too unless shader effects or edge decorations make it
    // render at full opacity (`renderWithEffectsInternal`). So the opacity can apply twice.
    // Hidden effects count, as in AM's `includesShaderEffects`.
    let shader_fx = e.effects.iter().enumerate().any(|(i, f)| {
        assets.effects.get(&f.id).is_some_and(|d| d.groups.keys().any(|g| !state.disabled.get(&i).is_some_and(|off| off.contains(g))))
    });
    let decorated = e.borders.iter().any(|b| b.enabled) || e.shadow.as_ref().is_some_and(|s| s.enabled);
    let o = if (e.blending != "normal" || clipped) && !shader_fx && !decorated { tv.opacity } else { 1.0 };
    // `TextElementTypeImpl.render` fills the glyph outlines when they are stroked, media filled,
    // scaled past 2 or transformed per letter; otherwise it draws Android's bitmap of the text over
    // the bounds.
    // shortcut: decided once from the layer's own scale; AM decides per repeat copy, so a copy
    // scaled past 2 would switch to outlines there.
    let shows = |id: &str| e.effects.iter().any(|f| !f.hidden && f.id == id);
    // drawing.progress cuts a shape's or text's outline to the part from start to end (in %), when
    // that is less than all of it.
    let progress = |env: &Env| {
        let at = |name, default| fx_param(e, assets, env, PROGRESS, name).map_or(default, |v| v[0]) / 100.0;
        let (from, to) = (at("start", 0.0), at("end", 100.0));
        ((from as f64) > 1e-5 || (to as f64) < 0.99999).then_some((from, to))
    };
    let (outlines, glyphs) = match &layout {
        Some(l) if tv.scale[0] > 2.0 || tv.scale[1] > 2.0 || path_stroke.is_some() || image.is_some() || shows(TEXT_TRANSFORM) || progress(&env).is_some() => {
            (l.path_outlines(text.expect("a text layer").align), None)
        }
        Some(l) => {
            let k = |x, y| shapes::Knot { p: [x, y], handle_in: None, handle_out: None };
            let quad = Outline { knots: vec![k(bounds[0], bounds[1]), k(bounds[2], bounds[1]), k(bounds[2], bounds[3]), k(bounds[0], bounds[3])], closed: true, exclude: false };
            (vec![quad], Some((l.bitmap_outlines(text.expect("a text layer").align), [l.width.max(1) as u32, l.height.max(1) as u32])))
        }
        None => (outlines, None),
    };
    // A group or a text bitmap: a texture painted by `tex2d_solid` or `tex2d_grad_*`.
    let textured = group.is_some() || glyphs.is_some();
    let cut = |o: &[Outline], env: &Env| match progress(env) {
        Some((from, to)) if shape || (text.is_some() && !textured) => trim(o, from, to),
        _ => o.to_vec(),
    };
    let drawn = cut(&outlines, &env);
    // `texttransform`: the glyph contours in components, each drawn on its own.
    let per_part = match (e.effects.iter().find(|f| !f.hidden && f.id == TEXT_TRANSFORM), &layout, assets.effects.get(TEXT_TRANSFORM)) {
        (Some(fx), Some(l), Some(def)) => {
            let component = repeat::Params(effects::param_values(def, &fx.properties, &env)).int("component");
            Some((fx, def, text::components(drawn.clone(), component, l.space_width())))
        }
        _ => None,
    };
    let mut parts = Vec::new();
    let mut marks = Vec::new();
    for copy in &copies {
        // Each copy through the parent and the camera, painted with its own fill color and with the
        // opacity the repeat gave it. Without repeat effects the one copy is the layer itself.
        // shortcut: when the layer is drawn straight onto the frame, AM paints each copy with its
        // full opacity; here they are painted into the layer and it is composited with its opacity,
        // which differs where copies overlap on a layer below opacity 1.
        // shortcut: with the layer at opacity 0 now, a copy from a time it showed stays hidden.
        let (cenv, cat) = copy.time.map_or((env, at_held), |t| (t.env, At { ms: t.ms, ..at }));
        // A copy whose group frame AM does not render draws nothing.
        let group_part = match (group, copy.time) {
            (Some((_, now)), None) => Some(now),
            (Some(_), Some(t)) => match group_at(t.frame) {
                Some(a) => Some(a),
                None => continue,
            },
            (None, _) => None,
        };
        let (btv, own_fill) = base(copy.time.as_ref());
        let own = copy.mods.apply(btv);
        let ctv = parented(scene, e, own, assets, cat, &mut Vec::new(), &mut |_| {}).unwrap_or(own);
        let Some(ctv) = through_camera(scene, assets, cat, ctv, &mut |_| {}, None) else { continue };
        let ratio = if tv.opacity > 0.0 { ctv.opacity / tv.opacity } else { copy.mods.opacity };
        let (c, o) = (copy.fill.unwrap_or(own_fill), o * ratio);
        let at_time;
        let (outlines, bounds) = match copy.time {
            Some(_) if shape => {
                let full = shape_outlines(&cenv)?;
                at_time = cut(&full, &cenv);
                (&at_time, crate::bounds(&full))
            }
            // Text drawn from its outlines takes a gradient over the glyphs' control point bounds
            // (`Path.computeBounds` before any trim), and texttransform's groups only clip it.
            _ if text.is_some() && !textured => (&drawn, text::hull_bounds(&outlines)),
            _ => (&drawn, bounds),
        };
        let span = [(bounds[2] - bounds[0]).max(f32::EPSILON), (bounds[3] - bounds[1]).max(f32::EPSILON)];
        let a = c.a * o;
        let m = ctv.matrix();
        // Only a plain color goes through NanoVG's antialiased fill; AM paints gradients, media and
        // bitmaps through a stencil clip, with hard edges.
        let edge = match (image.is_none() && !textured && e.fill_type != FillType::Gradient, text.is_some()) {
            (false, _) => Edge::Hard,
            (true, false) => Edge::Shape,
            (true, true) => Edge::Text,
        };
        let paint = match (image.is_some(), textured) {
            (true, _) => [a; 4],
            (_, true) => [o; 4],
            _ => [c.r * a, c.g * a, c.b * a, a],
        };
        let mut gradient = [0.0; 16];
        let pm = |c: Color| [c.r * c.a, c.g * c.a, c.b * c.a, c.a];
        if textured && e.fill_type != FillType::Intrinsic {
            // `tex2d_solid` / `tex2d_grad_*`: premultiplied colors, opacity applied after.
            let g = &e.gradient;
            gradient[0] = match (e.fill_type, g.kind) {
                (FillType::Color, _) => 4.0,
                (_, GradientType::Linear) => 5.0,
                (_, GradientType::Radial) => 6.0,
                (_, GradientType::Sweep) => 7.0,
            };
            gradient[1] = o;
            // `fillWithBitmap` builds the text quad top to bottom (`xM.T`), a group's bottom to top.
            gradient[2] = if glyphs.is_some() { 1.0 } else { 0.0 };
            gradient[4..8].copy_from_slice(&[g.start[0], g.start[1], g.end[0], g.end[1]]);
            let (c0, c1) = if e.fill_type == FillType::Color { (c, c) } else { (g.start_color, g.end_color) };
            gradient[8..12].copy_from_slice(&pm(c0));
            gradient[12..16].copy_from_slice(&pm(c1));
        } else if e.fill_type == FillType::Gradient {
            // `ShapeElementTypeImpl.render` -> `dO`: premultiplied colors times the paint opacity,
            // which leaves out the fill color's alpha.
            let g = &e.gradient;
            let pm = |c: Color| [c.r * c.a * o, c.g * c.a * o, c.b * c.a * o, c.a * o];
            let kind = match g.kind {
                GradientType::Linear => 1.0,
                GradientType::Radial => 2.0,
                GradientType::Sweep => 3.0,
            };
            gradient[0] = kind;
            gradient[4..8].copy_from_slice(&[g.start[0], g.start[1], g.end[0], g.end[1]]);
            gradient[8..12].copy_from_slice(&pm(g.start_color));
            gradient[12..16].copy_from_slice(&pm(g.end_color));
        }
        let to_local = effects::invert(&m);
        let uv = |p: [f32; 2]| match image.is_some() || textured || gradient[0] != 0.0 {
            true => {
                let q = to_local.apply(p);
                [(q[0] - bounds[0]) / span[0], (q[1] - bounds[1]) / span[1]]
            }
            false => [0.5, 0.5],
        };
        if let Some((fx, def, comps)) = &per_part {
            let p = repeat::Params(effects::param_values(def, &fx.properties, &cenv));
            let mut eased = Vec::new();
            repeat::with_easing(comps.len() as i32, &p, p.int("shape") + 1, |i, _, v| eased.push((i as usize, v)));
            let (angle, scale, stretch, alpha) = (p.f("angle", 0.0), p.f("scale", 0.0), p.f("stretch", 0.0), p.f("alpha", 0.0));
            let offset = p.v2("offset");
            let offset = [offset[0] * ctv.scale[0], offset[1] * ctv.scale[1]];
            for (i, v) in eased {
                let mut g = ctv;
                g.location[0] += offset[0] * v;
                g.location[1] += offset[1] * v;
                let gm = if p.int("anchor") == 0 {
                    g.rotation += angle * v;
                    g.scale = [g.scale[0] + scale * v, g.scale[1] + scale * v + stretch * v];
                    g.matrix()
                } else {
                    // About the component's own center. AM turns it by one degree more than the
                    // angle (`postRotate(angle * v + 1)`), even at rest.
                    let b = text::hull_bounds(&comps[i]);
                    let (cx, cy) = ((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0);
                    let s = scale * v + 1.0;
                    [Affine::translate(cx, cy), Affine::rotate(angle * v + 1.0), Affine::scale(s, s + stretch * v), Affine::translate(-cx, -cy)]
                        .iter()
                        .fold(g.matrix(), |m, x| m.then_inner(x))
                };
                let op = if alpha < 0.0 { ctv.opacity + alpha * v } else { ctv.opacity - (1.0 - v) * alpha }.clamp(0.0, 1.0);
                let og = if ctv.opacity > 0.0 { o * op / ctv.opacity } else { 0.0 };
                let c = if p.on("useFillColor") { repeat::mix_color(c, p.color("fillColor"), v) } else { c };
                let a = c.a * og;
                let mut geo = VertexBuffers::new();
                // A gradient or media fill paints with the layer's opacity, through each group's clip.
                if image.is_some() {
                    fill(&comps[i], &gm, [c.a * o; 4], &uv, Edge::Hard, &mut geo)?;
                } else if e.fill_type != FillType::None {
                    fill(&comps[i], &gm, [c.r * a, c.g * a, c.b * a, a], &uv, if gradient[0] == 0.0 { Edge::Text } else { Edge::Hard }, &mut geo)?;
                }
                let mut stroke_geo = VertexBuffers::new();
                if let Some(s) = path_stroke {
                    stroke(&comps[i], &gm, s, &cenv, og, &mut stroke_geo)?;
                }
                parts.push(Part { geo, stroke: stroke_geo, gradient, group: None });
            }
            continue;
        }
        let mut geo = VertexBuffers::new();
        if e.fill_type != FillType::None && drawing.is_none() {
            fill(outlines, &m, paint, &uv, edge, &mut geo)?;
        }
        if let Some(strokes) = drawing {
            marks.push((drawing_marks(e, strokes, assets, &cenv, &m)?, o));
        }
        let mut stroke_geo = VertexBuffers::new();
        if let Some(s) = path_stroke {
            stroke(outlines, &m, s, &cenv, o, &mut stroke_geo)?;
        }
        parts.push(Part { geo, stroke: stroke_geo, gradient, group: group_part });
    }
    // `renderOutline`: a round-capped stroke over the content, before the effects run, painted
    // with the layer's own opacity even where the fill is not. AM draws it once, for the layer
    // itself, after its repeat copies.
    let mut outline = VertexBuffers::new();
    let edge = match progress(&env) {
        Some((from, to)) if !centered.is_empty() => border_trim(&outlines, from, to),
        _ => outlines.clone(),
    };
    for b in centered {
        let b = EdgeDecoration { cap: "round".into(), join: "bevel".into(), start: "none".into(), end: "none".into(), ..b.clone() };
        stroke(&edge, &tv.matrix(), &b, &env, tv.opacity, &mut outline)?;
    }
    if !outline.vertices.is_empty() {
        parts.push(Part { geo: VertexBuffers::new(), stroke: outline, gradient: [0.0; 16], group: None });
    }
    let drawing = drawing.map(|_| marks);
    // `renderMediaFill` spans text's glyph path bounds (`computeBounds` for media and gradient fills).
    let span = if text.is_some() { text::hull_bounds(&outlines) } else { bounds };
    let image = image.map(|(uri, video, mode)| (uri, video, mode, (span[2] - span[0]) / (span[3] - span[1])));
    Ok(Some(Layer { e, name, parts, env, tv, prev, bounds, disabled: state.disabled, mode, blend_fx, image, group, drawing, glyphs, camera_fx }))
}

const PROGRESS: &str = "com.alightcreative.effects.drawing.progress";
const TIME_QUANT: &str = "com.alightcreative.effects.timequant";
const TAPER: &str = "com.alightcreative.effects.drawing.stroketaper";
const STROKE_COLOR: &str = "com.alightcreative.effects.drawing.strokecolor";
const TEXT_SPACING: &str = "com.alightcreative.effects.textspacing";
const TEXT_TRANSFORM: &str = "com.alightcreative.effects.texttransform";

/// The visible effect `id`'s float or color parameter `name` on `e` at `env`, or `None` without
/// that effect.
fn fx_param(e: &SceneElement, assets: &Assets, env: &Env, id: &str, name: &str) -> Option<Vec<f32>> {
    let fx = e.effects.iter().find(|f| f.id == id && !f.hidden)?;
    let values = effects::param_values(assets.effects.get(id)?, &fx.properties, env);
    values.into_iter().find_map(|(n, v)| match v {
        UValue::F(v) if n == name => Some(v),
        _ => None,
    })
}

/// `DrawingElementTypeImpl.render`: the strokes after the drawing effects, in order. `m` maps the
/// layer into the scene.
fn drawing_marks(e: &SceneElement, strokes: &[Stroke], assets: &Assets, env: &Env, m: &Affine) -> Result<Vec<Mark>, String> {
    let param = |id: &str, name: &str| fx_param(e, assets, env, id, name);
    // Without the effect AM falls back to these, not to the effect's defaults.
    let float = |id, name, default: f32| param(id, name).map_or(default, |v| v[0]);
    let picked = param(STROKE_COLOR, "color");
    let total = strokes.iter().map(|s| s.points.len()).sum::<usize>() as f32;
    // Kotlin's `roundToInt`.
    let round = |x: f32| (x + 0.5).floor() as i64;
    let first = round(float(PROGRESS, "start", 0.0) / 100.0 * total);
    let last = round(float(PROGRESS, "end", 100.0) / 100.0 * total);
    let (t0, t1) = (float(TAPER, "start", 100.0), float(TAPER, "end", 100.0));
    let squeeze = float(TAPER, "squeeze", 0.0) as f64 / 5.0 + 1.0;
    let taper = (t0 as f64) < 0.995 || (t1 as f64) < 0.995;
    let mut marks = Vec::new();
    let mut seen = 0;
    for s in strokes.iter().take_while(|_| last > first) {
        let (start, end) = (seen, seen + s.points.len() as i64);
        seen = end;
        let b = stroke_bounds(s);
        if first >= end || last <= start || b[2] - b[0] <= 0.0 || b[3] - b[1] <= 0.0 {
            continue;
        }
        let keep = s.points.len().saturating_sub((end - last).max(0) as usize);
        let pts = &s.points[((first - start).max(0) as usize).min(keep)..keep];
        let brush = s.tool == DrawingTool::Brush;
        let pressure = |i: usize, p: &[f32; 3]| match taper {
            true => {
                let k = (i as f64 / pts.len() as f64).powf(squeeze) as f32;
                (t0 * (1.0 - k) + t1 * k) * if brush { p[2] } else { 1.0 }
            }
            false => p[2],
        };
        let pts: Vec<[f32; 3]> = pts.iter().enumerate().map(|(i, p)| [p[0], p[1], pressure(i, p)]).collect();
        let c = picked.as_ref().map_or(s.color, |c| Color { r: c[0], g: c[1], b: c[2], a: c[3] });
        let opaque = [c.r, c.g, c.b, 1.0];
        if s.tool == DrawingTool::Fill {
            if pts.is_empty() {
                continue;
            }
            let k = |p: &[f32; 3]| shapes::Knot { p: [p[0], p[1]], handle_in: None, handle_out: None };
            let outline = Outline { knots: pts.iter().map(k).collect(), closed: true, exclude: false };
            let mut geo = VertexBuffers::new();
            fill(&[outline], m, opaque, &|_| [0.5, 0.5], Edge::Shape, &mut geo)?;
            marks.push(Mark::Fill(geo));
            continue;
        }
        let erase = s.tool == DrawingTool::Eraser;
        // A pen follows pressure only when tapered; an eraser never does.
        let dots = dots(&pts, s.width, brush || (taper && !erase), [b[0], b[1]]);
        let size = [(b[2] - b[0]).ceil().max(1.0) as u32, (b[3] - b[1]).ceil().max(1.0) as u32];
        let quad = [[b[0], b[1]], [b[2], b[1]], [b[2], b[3]], [b[0], b[3]]].map(|p| m.apply(p));
        let color = if erase { [0.0, 0.0, 0.0, 1.0] } else { opaque };
        marks.push(Mark::Dots { dots, color, size, quad, alpha: if erase { 1.0 } else { c.a }, erase });
    }
    Ok(marks)
}

/// `OT2.x`: a dot every quarter radius along the stroke, `[x, y, diameter]` relative to `origin`.
/// The radius runs from point to point, half the width times the pressure when `pressure`.
fn dots(points: &[[f32; 3]], width: f32, pressure: bool, origin: [f32; 2]) -> Vec<[f32; 3]> {
    let mut out = Vec::new();
    let mut d = 0.0;
    for pair in points.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        let v = [b[0] - a[0], b[1] - a[1]];
        let len = (v[0] * v[0] + v[1] * v[1]).sqrt();
        let r = |p: [f32; 3]| if pressure { p[2] } else { 1.0 } * width / 2.0;
        let (r0, dr) = (r(a), r(b) - r(a));
        while d < len {
            let f = d / len;
            let radius = (r0 + dr * f).max(0.01);
            out.push([a[0] + v[0] * f - origin[0], a[1] + v[1] * f - origin[1], radius * 2.0]);
            d += (radius * 0.25).max(0.01);
        }
        d -= len;
    }
    out
}

/// `SceneElementKt.getBounds(Stroke)`: each point grown by half the width, times the pressure for a
/// brush.
fn stroke_bounds(s: &Stroke) -> [f32; 4] {
    s.points.iter().fold([0.0; 4], |b, p| {
        let r = if s.tool == DrawingTool::Brush { p[2] } else { 1.0 } * s.width / 2.0;
        union(b, [p[0] - r, p[1] - r, p[0] + r, p[1] + r])
    })
}

/// `GeometryKt.union`: an empty rectangle adds nothing.
fn union(a: [f32; 4], b: [f32; 4]) -> [f32; 4] {
    let empty = |r: [f32; 4]| r[0] >= r[2] || r[1] >= r[3];
    match (empty(a), empty(b)) {
        (_, true) => a,
        (true, _) => b,
        _ => [a[0].min(b[0]), a[1].min(b[1]), a[2].max(b[2]), a[3].max(b[3])],
    }
}

/// `LayerParentingKt.applyParentingInternal`: `own`, element `e`'s transform at `at`, carried
/// through its parent's, or `None` when there is no parent to follow. The parent runs its scripts
/// and follows its own parent first; `chain` holds the ids below it, so a loop ends. The parent's
/// skew and opacity do not pass down.
// shortcut: transforms here include the first-frame extrapolation AM leaves out of parenting; it
// only differs when a first keyframe sits inside the first frame but not at its start.
fn parented(scene: &Scene, e: &SceneElement, own: TransformValue, assets: &Assets, at: At, chain: &mut Vec<i64>, report: &mut dyn FnMut(String)) -> Option<TransformValue> {
    let shows = |el: &SceneElement, id: &str| el.effects.iter().any(|f| !f.hidden && f.id == id);
    if chain.contains(&e.id) || shows(e, "com.alightcreative.effect.movealongpath3") {
        return None;
    }
    let p = scene.elements.iter().find(|p| Some(p.id) == e.parent)?;
    if shows(p, "com.alightcreative.effects.bendwarp") {
        report("bendwarp parenting, not done yet".into());
    }
    if shows(e, "com.alightcreative.effects.parenthelper") {
        report("parenthelper, not done yet".into());
    }
    let env = Env::for_element(p, at.ms, at.fphs);
    let mut st = ElState { tv: p.transform.at(&env), fill: p.fill_color.at(&env), disabled: HashMap::new(), text: content(p) };
    if has_scripts(p, assets) {
        let prev = p.transform.at(&Env { time: env.previous_time, ..env });
        let clock = Clock { time: env.time, prev_time: env.previous_time, frame: at.ms * at.fphs as i64 / 100_000, fphs: at.fphs };
        // shortcut: the parent's bounds are not worked out, so its scripts see `scaleVelocity` 0.
        assets.run_scripts(scene, p, Group::All, &clock, &prev, [0.0; 2], &mut st, report);
    }
    chain.push(e.id);
    let pt = parented(scene, p, st.tv, assets, at, chain, report).unwrap_or(st.tv);
    // The child's pivot point goes through the parent's matrix.
    let d = rot2d([(own.location[0] + own.pivot[0] - pt.pivot[0]) * pt.scale[0], (own.location[1] + own.pivot[1] - pt.pivot[1]) * pt.scale[1]], pt.rotation);
    let location = [
        pt.location[0] + d[0] - own.pivot[0] + pt.pivot[0],
        pt.location[1] + d[1] - own.pivot[1] + pt.pivot[1],
        pt.location[2] + own.location[2],
    ];
    let scale = match e.kind {
        ElementKind::Camera(_) => own.scale,
        _ => [pt.scale[0] * own.scale[0], pt.scale[1] * own.scale[1]],
    };
    Some(TransformValue { location, scale, rotation: pt.rotation + own.rotation, ..own })
}

/// `GeometryKt.rot2D`: `v` turned by `deg` degrees, clockwise on screen.
fn rot2d(v: [f32; 2], deg: f32) -> [f32; 2] {
    let (sin, cos) = (deg as f64 * 0.01745329252).sin_cos();
    let (sin, cos) = (sin as f32, cos as f32);
    [v[0] * cos - v[1] * sin, v[0] * sin + v[1] * cos]
}

/// What scripts see as `el.text`: a text layer's text, empty for other layers.
fn content(e: &SceneElement) -> String {
    match &e.kind {
        ElementKind::Text(t) => t.content.clone(),
        _ => String::new(),
    }
}

fn has_scripts(e: &SceneElement, assets: &Assets) -> bool {
    e.effects.iter().any(|f| !f.hidden && assets.effects.get(&f.id).is_some_and(|d| !d.scripts.is_empty() || !d.external.is_empty()))
}

/// `sortByZ`'s key: the layer's z after its parent and every script.
fn depth(scene: &Scene, e: &SceneElement, assets: &Assets, at: At) -> f32 {
    let env = Env::for_element(e, at.ms, at.root_fphs);
    let parent = parented(scene, e, e.transform.at(&env), assets, at, &mut Vec::new(), &mut |_| {});
    let mut st = ElState { tv: parent.unwrap_or_else(|| e.transform.at(&env)), fill: e.fill_color.at(&env), disabled: HashMap::new(), text: content(e) };
    if has_scripts(e, assets) {
        // A parented layer is baked to one value, so its previous frame is the same.
        let prev = parent.unwrap_or_else(|| e.transform.at(&Env { time: env.previous_time, ..env }));
        let clock = Clock { time: env.time, prev_time: env.previous_time, frame: at.ms * at.fphs as i64 / 100_000, fphs: at.fphs };
        // shortcut: size 0, so scripts see `scaleVelocity` 0 here; it only matters if one moves z by it.
        assets.run_scripts(scene, e, Group::All, &clock, &prev, [0.0; 2], &mut st, &mut |_| {});
    }
    st.tv.location[2]
}

/// `renderWithGpu`'s overdraw margin, in pixels on each side: how far the layers showing now that
/// carry an effect with `overdraw` (hidden or not) reach past the frame, from their
/// `boundsAtTime` grown by 2 px, as a fraction of the frame's size, up to the largest
/// `max-overdraw` among their effects. AM then draws the whole scene that much larger.
fn overdraw(scene: &Scene, assets: &Assets, at: At) -> [u32; 2] {
    let (w, h) = (scene.width as f32, scene.height as f32);
    let (mut most, mut reach) = (0.0f32, None::<[f32; 4]>);
    for (i, e) in scene.elements.iter().enumerate() {
        let defs: Vec<&EffectDef> = e.effects.iter().filter_map(|f| assets.effects.get(&f.id)).collect();
        if !(e.start_time as i64 <= at.ms && at.ms < e.end_time as i64) || !defs.iter().any(|d| d.overdraw) {
            continue;
        }
        most = most.max(defs.iter().map(|d| d.max_overdraw).fold(0.0, f32::max));
        let b = bounds_at(scene, i, assets, at);
        let b = [b[0] - 2.0, b[1] - 2.0, b[2] + 2.0, b[3] + 2.0];
        reach = Some(reach.map_or(b, |r| [r[0].min(b[0]), r[1].min(b[1]), r[2].max(b[2]), r[3].max(b[3])]));
    }
    let Some(r) = reach else { return [0, 0] };
    let past = ((-r[0]).max(r[2] - w).max(0.0) / w).max((-r[1]).max(r[3] - h).max(0.0) / h);
    let f = past.clamp(0.0, most);
    if f <= 1e-6 {
        return [0, 0];
    }
    // shortcut: the margin is whole pixels, so the frame's pixels stay put; AM scales the larger
    // viewport onto the rounded target, a fraction of a pixel off when w * f is not whole.
    [(w * f).round() as u32, (h * f).round() as u32]
}

/// `SceneElementKt.boundsAtTime`: layer `i`'s bounds in the scene after its scripts, through its
/// own transform without parent or camera. A shape takes its stored outline's control points, and
/// its border, stroke and shadow add their reach; for a live shape `unserializeElement` stores the
/// outline at time 0. Other layers take their bounds as drawn, transformed.
fn bounds_at(scene: &Scene, i: usize, assets: &Assets, at: At) -> [f32; 4] {
    let e = &scene.elements[i];
    let env = Env::for_element(e, at.ms, at.root_fphs);
    let mut st = ElState { tv: e.transform.at(&env), fill: e.fill_color.at(&env), disabled: HashMap::new(), text: content(e) };
    if has_scripts(e, assets) {
        let prev = e.transform.at(&Env { time: env.previous_time, ..env });
        let clock = Clock { time: env.time, prev_time: env.previous_time, frame: at.ms * at.fphs as i64 / 100_000, fphs: at.fphs };
        assets.run_scripts(scene, e, Group::All, &clock, &prev, [0.0; 2], &mut st, &mut |_| {});
    }
    let m = st.tv.matrix();
    let corners = |b: [f32; 4]| bounds(&[polyline(vec![[b[0], b[1]], [b[2], b[1]], [b[2], b[3]], [b[0], b[3]]], true)].map(|o| transformed(&o, &m)));
    match &e.kind {
        ElementKind::Shape { live, properties, path } => {
            let outlines = match live {
                Some(id) => assets.live_outline(id, properties, &Env { time: 0.0, previous_time: 0.0, ..env }).into_iter().collect(),
                None => shapes::path_outline(path, &env),
            };
            let b = bounds(&outlines.iter().map(|o| transformed(o, &m)).collect::<Vec<_>>());
            let mut grow = [0.0f32; 4];
            for d in e.borders.iter().chain(&e.stroke).chain(&e.shadow).filter(|d| d.enabled) {
                let o = d.offset.at(&env);
                let size = match d.direction {
                    Direction::Inside => 0.0,
                    Direction::Outside => d.size.at(&env),
                    Direction::Centered => d.size.at(&env) / 2.0,
                };
                grow = [grow[0].max(size - o[0]), grow[1].max(size - o[1]), grow[2].max(size + o[0]), grow[3].max(size + o[1])];
            }
            [b[0] - grow[0], b[1] - grow[1], b[2] + grow[2], b[3] + grow[3]]
        }
        // shortcut: a group's bounds are its scene's; AM takes those of what the group shows when
        // that is not empty.
        _ => match prepare(scene, i, assets, at, false, &mut Vec::new()) {
            Ok(Some(layer)) => corners(layer.bounds),
            _ => corners([0.0; 4]),
        },
    }
}

/// The scene a path of group ids leads to.
fn scene_at<'a>(scene: &'a Scene, parent: &[i64]) -> Result<&'a Scene, String> {
    let mut holder = scene;
    for id in parent {
        let e = holder.elements.iter().find(|e| e.id == *id).ok_or(format!("no layer {id}"))?;
        let ElementKind::Nested { scene: inner, .. } = &e.kind else { return Err(format!("layer {id} is not a group")) };
        holder = inner;
    }
    Ok(holder)
}

/// Layer `i`'s outline polygons in its scene (hitTestAtTime's region, renderSelection's path)
/// and its location dot; None for layers that draw nothing.
fn selection_shape(holder: &Scene, i: usize, assets: &Assets, at: At) -> Option<(Vec<Vec<[f32; 2]>>, [f32; 2])> {
    let e = &holder.elements[i];
    if matches!(e.kind, ElementKind::Audio | ElementKind::NullObject | ElementKind::Camera(_)) {
        return None;
    }
    let env = Env::for_element(e, at.ms, at.root_fphs);
    let mut st = ElState { tv: e.transform.at(&env), fill: e.fill_color.at(&env), disabled: HashMap::new(), text: content(e) };
    if has_scripts(e, assets) {
        let prev = e.transform.at(&Env { time: env.previous_time, ..env });
        let clock = Clock { time: env.time, prev_time: env.previous_time, frame: at.ms * at.fphs as i64 / 100_000, fphs: at.fphs };
        assets.run_scripts(holder, e, Group::All, &clock, &prev, [0.0; 2], &mut st, &mut |_| {});
    }
    let own = st.tv;
    let tv = parented(holder, e, own, assets, at, &mut Vec::new(), &mut |_| {}).unwrap_or(own);
    let m = tv.matrix();
    let outlines: Vec<Outline> = match &e.kind {
        ElementKind::Shape { live: Some(id), properties, .. } => assets.live_outline(id, properties, &env).into_iter().collect(),
        ElementKind::Shape { path, .. } => shapes::path_outline(path, &env),
        _ => match prepare(holder, i, assets, at, false, &mut Vec::new()) {
            Ok(Some(layer)) => {
                let b = layer.bounds;
                vec![polyline(vec![[b[0], b[1]], [b[2], b[1]], [b[2], b[3]], [b[0], b[3]]], true)]
            }
            _ => Vec::new(),
        },
    };
    let polys = outlines.iter().map(|o| flatten(&transformed(o, &m))).collect();
    Some((polys, [tv.location[0] + tv.pivot[0], tv.location[1] + tv.pivot[1]]))
}

/// `o` as a closed polygon (Android's Region closes open paths), each curve cut in 16 lines.
fn flatten(o: &Outline) -> Vec<[f32; 2]> {
    let n = o.knots.len();
    let mut pts = Vec::new();
    for i in 0..n {
        let (a, b) = (&o.knots[i], &o.knots[(i + 1) % n]);
        pts.push(a.p);
        if i + 1 == n && !o.closed {
            break;
        }
        let (c1, c2) = (a.handle_out.unwrap_or(a.p), b.handle_in.unwrap_or(b.p));
        if c1 == a.p && c2 == b.p {
            continue;
        }
        for s in 1..16 {
            let t = s as f32 / 16.0;
            let u = 1.0 - t;
            let w = [u * u * u, 3.0 * u * u * t, 3.0 * u * t * t, t * t * t];
            pts.push([0, 1].map(|k| w[0] * a.p[k] + w[1] * c1[k] + w[2] * c2[k] + w[3] * b.p[k]));
        }
    }
    pts
}

/// The nonzero winding number of `p` over `polys` (Path's default fill type).
fn winding(polys: &[Vec<[f32; 2]>], p: [f32; 2]) -> i32 {
    let mut w = 0;
    for poly in polys {
        for i in 0..poly.len() {
            let (a, b) = (poly[i], poly[(i + 1) % poly.len()]);
            if a[1] <= p[1] {
                if b[1] > p[1] && (b[0] - a[0]) * (p[1] - a[1]) - (p[0] - a[0]) * (b[1] - a[1]) > 0.0 {
                    w += 1;
                }
            } else if b[1] <= p[1] && (b[0] - a[0]) * (p[1] - a[1]) - (p[0] - a[0]) * (b[1] - a[1]) < 0.0 {
                w -= 1;
            }
        }
    }
    w
}

/// Every point of `o` through `m`.
fn transformed(o: &Outline, m: &Affine) -> Outline {
    let k = |k: &shapes::Knot| shapes::Knot { p: m.apply(k.p), handle_in: k.handle_in.map(|h| m.apply(h)), handle_out: k.handle_out.map(|h| m.apply(h)) };
    Outline { knots: o.knots.iter().map(k).collect(), ..o.clone() }
}

/// `CameraElementKt.calcCameraZoom`: the distance at which one unit of z shows at scale 1.
fn camera_zoom(scene: &Scene, fov: f32) -> f32 {
    // AM's float pi, 3.1415927f, is f32's PI.
    scene.width.max(scene.height) as f32 / ((fov / 2.0 * std::f32::consts::PI / 180.0) as f64).tan() as f32 / 2.0
}

/// `bakeCameraInternal`: `tv` as the active camera sees it at `at`, or `None` when the layer is not
/// in front of the camera. Without a camera layer, or inside a group, AM uses a default perspective
/// camera with a 60 degree field of view, which leaves layers at z = 0 as they are. `fx` gets the
/// camera's focus blur and fog for the layer.
fn through_camera(scene: &Scene, assets: &Assets, at: At, tv: TransformValue, report: &mut dyn FnMut(String), fx: Option<&mut Vec<InternalFx>>) -> Option<TransformValue> {
    let center = [scene.width as f32 / 2.0, scene.height as f32 / 2.0];
    // `getActiveCameraAtTime`: the first visible camera, replaced by any later one whose span holds the time.
    let mut active = None;
    for c in scene.elements.iter().filter(|c| matches!(c.kind, ElementKind::Camera(_)) && !c.hidden && !at.nested && at.cameras) {
        if active.is_none() || (c.start_time as i64 <= at.ms && at.ms <= c.end_time as i64) {
            active = Some(c);
        }
    }
    let mut looks = None;
    let (location, rotation, zoom) = match active {
        Some(c @ SceneElement { kind: ElementKind::Camera(props), .. }) => {
            let env = Env::for_element(c, at.ms, at.root_fphs);
            let mut st = ElState { tv: c.transform.at(&env), fill: c.fill_color.at(&env), disabled: HashMap::new(), text: content(c) };
            if has_scripts(c, assets) {
                let prev = c.transform.at(&Env { time: env.previous_time, ..env });
                let clock = Clock { time: env.time, prev_time: env.previous_time, frame: at.ms * at.fphs as i64 / 100_000, fphs: at.fphs };
                assets.run_scripts(scene, c, Group::BeforeRepeat, &clock, &prev, [0.0; 2], &mut st, report);
            }
            if c.effects.iter().any(|f| !f.hidden && f.id == "com.alightcreative.effects.motionblur4") {
                report("camera motion blur, not drawn yet".into());
            }
            looks = Some((props, env));
            let ct = parented(scene, c, st.tv, assets, at, &mut Vec::new(), report).unwrap_or(st.tv);
            (ct.location, ct.rotation, (!props.orthographic).then(|| camera_zoom(scene, props.fov.at(&env))))
        }
        _ => {
            let zoom = camera_zoom(scene, 60.0);
            ([center[0], center[1], -zoom], 0.0, Some(zoom))
        }
    };
    // The camera's transform is moved by minus the frame center first.
    let cam = [location[0] - center[0], location[1] - center[1], location[2]];
    if tv.location[2] <= cam[2] {
        return None;
    }
    let z = tv.location[2] - cam[2];
    if let (Some(fx), Some((c, env))) = (fx, looks) {
        let f = |v: f32| UValue::F(vec![v]);
        // CEK:130-152: blur grows with the distance from the focus plane beyond the depth of field.
        if c.focus_blur {
            let (dof, focus) = (c.depth_of_field.at(&env), c.focus_distance.at(&env));
            let blur = ((focus - z).abs() - dof).max(0.0) * c.blur_strength.at(&env) / (z + dof / 2.0);
            if blur > 0.0 {
                fx.push(("com.alightcreative.effects.gaussianblur", vec![("strength".into(), f(blur))]));
            }
        }
        // CEK:121-129: the solid color effect mixes toward the fog color, more with distance.
        if c.fog {
            let (col, near, far) = (c.fog_color.at(&env), c.fog_near.at(&env), c.fog_far.at(&env));
            let a = col.a * ((z - near) / (far - near)).clamp(0.0, 1.0);
            if a > 0.0 {
                let color = UValue::F(vec![col.r, col.g, col.b, 1.0]);
                fx.push(("com.alightcreative.solidcolor", vec![("color".into(), color), ("alpha".into(), f(a)), ("blendMode".into(), UValue::Int(0))]));
            }
        }
    }
    let k = zoom.map_or(1.0, |zoom| zoom / z);
    let d = rot2d([tv.location[0] + tv.pivot[0] - center[0] - cam[0], tv.location[1] + tv.pivot[1] - center[1] - cam[1]], -rotation);
    Some(TransformValue {
        location: [d[0] * k + center[0] - tv.pivot[0], d[1] * k + center[1] - tv.pivot[1], z * k],
        scale: [tv.scale[0] * k, tv.scale[1] * k],
        rotation: tv.rotation - rotation,
        ..tv
    })
}

/// `AbstractC3854p.R2g`: the internal effects that draw the element's enabled borders and its
/// outside drop shadow, with their parameters. `renderWithEffectsInternal` leaves out a shape's
/// centered borders, and AM draws no inside or centered shadow and no glow.
fn edge_effects(e: &SceneElement, env: &Env) -> Vec<(&'static str, Vec<(String, UValue)>)> {
    let shape = matches!(e.kind, ElementKind::Shape { .. });
    let borders: Vec<_> = e.borders.iter().filter(|b| b.enabled && !(shape && b.direction == Direction::Centered)).collect();
    let color = |c: Color| UValue::F(vec![c.r, c.g, c.b, c.a]);
    let f = |v: f32| UValue::F(vec![v]);
    let mut out = Vec::new();
    match borders.as_slice() {
        [] => {}
        [b] => {
            let id = match b.direction {
                Direction::Inside => "com.alightcreative.internal.border-inside",
                Direction::Outside => "com.alightcreative.internal.border-outside",
                Direction::Centered => "com.alightcreative.internal.border-center",
            };
            out.push((id, vec![("b0size".into(), f(b.size.at(env))), ("b0color".into(), color(b.color.at(env)))]));
        }
        many => {
            let id = match many.len() {
                2 => "com.alightcreative.internal.border-two",
                3 => "com.alightcreative.internal.border-three",
                _ => "com.alightcreative.internal.border",
            };
            let mut params = Vec::new();
            for (i, b) in many.iter().enumerate() {
                let dir = match b.direction {
                    Direction::Inside => -1,
                    Direction::Outside => 1,
                    Direction::Centered => 0,
                };
                params.push((format!("b{i}size"), f(b.size.at(env))));
                params.push((format!("b{i}color"), color(b.color.at(env))));
                params.push((format!("b{i}direction"), UValue::Int(dir)));
            }
            let max = many.iter().map(|b| b.size.at(env)).fold(f32::MIN, f32::max);
            params.push(("maxsize".into(), f(max)));
            out.push((id, params));
        }
    }
    if let Some(s) = e.shadow.as_ref().filter(|s| s.enabled && s.kind == EdgeKind::Shadow && s.direction == Direction::Outside) {
        let [dx, dy] = s.offset.at(env);
        out.push((
            "com.alightcreative.internal.shadow",
            vec![
                ("sigma".into(), f(s.size.at(env))),
                ("alpha".into(), f(s.opacity.at(env))),
                ("color".into(), color(s.color.at(env))),
                ("sdx".into(), f(dx)),
                ("sdy".into(), f(dy)),
            ],
        ));
    }
    out
}

/// Control-point bounds, as Android's `Path.computeBounds` gives them.
fn bounds(outlines: &[Outline]) -> [f32; 4] {
    let pts = outlines.iter().flat_map(|o| o.knots.iter()).flat_map(|k| [Some(k.p), k.handle_in, k.handle_out]).flatten();
    pts.fold(None, |b: Option<[f32; 4]>, [x, y]| {
        Some(b.map_or([x, y, x, y], |b| [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)]))
    })
    .unwrap_or([0.0; 4])
}

/// Bezier rules of spec 03 §2.4, transformed to scene pixels, tessellated with non-zero fill.
// shortcut: AM forces solids and holes (`exclude`) to opposite windings (NanoVG), as `fill_aa`
// does; with `Edge::Hard`, holes only work if the file already winds them opposite.
/// `uv` maps a scene point to its fill texture coordinates. With `Edge::Hard` the edges are hard,
/// as where AM paints through a stencil clip; otherwise they fade out as NanoVG's do (`fill_aa`).
fn fill(outlines: &[Outline], m: &Affine, color: [f32; 4], uv: &dyn Fn([f32; 2]) -> [f32; 2], edge: Edge, geo: &mut VertexBuffers<Vertex, u32>) -> Result<(), String> {
    let path = scene_path(outlines, m);
    if edge != Edge::Hard {
        let rings = outlines.iter().flat_map(|o| nanovg::flatten(&scene_path(std::slice::from_ref(o), m)).into_iter().map(|c| (c, (edge == Edge::Shape).then_some(o.exclude)))).collect();
        return fill_aa(rings, color, uv, geo);
    }
    if let Some(fan) = convex_fan(&path) {
        let base = geo.vertices.len() as u32;
        geo.vertices.extend(fan.iter().map(|&pos| Vertex { pos, color, uv: uv(pos), aa: FULL }));
        geo.indices.extend((1..fan.len() as u32 - 1).flat_map(|i| [base, base + i, base + i + 1]));
        return Ok(());
    }
    let opts = FillOptions::tolerance(0.1).with_fill_rule(FillRule::NonZero);
    FillTessellator::new()
        .tessellate_path(&path, &opts, &mut BuffersBuilder::new(geo, |v: FillVertex| {
            let pos = v.position().to_array();
            Vertex { pos, color, uv: uv(pos), aa: FULL }
        }))
        .map_err(|e| format!("tessellation failed: {e:?}"))
}

#[derive(Clone, Copy, PartialEq)]
enum Edge {
    /// Painted through a stencil clip: no fringe.
    Hard,
    /// `DK` closes each contour of a shape as solid, or as a hole when `exclude`.
    Shape,
    /// Text keeps its contours' own turning (`DK.Jz`), so the font's holes stay holes.
    Text,
}

/// NanoVG's antialiased `nvgFill` (`nvg__expandFill`). Each contour (`Some(exclude)`) is turned
/// counterclockwise when solid and clockwise when `exclude`; contours given `None` keep their
/// turning, all turned around if they sum to clockwise. The fill, pulled in half a pixel, is a fan
/// when NanoVG would draw it without the stencil and nonzero otherwise; the fringe strip around
/// each contour fades the color out half a pixel outside.
fn fill_aa(contours: Vec<(nanovg::Contour, Option<bool>)>, color: [f32; 4], uv: &dyn Fn([f32; 2]) -> [f32; 2], geo: &mut VertexBuffers<Vertex, u32>) -> Result<(), String> {
    let (mut paths, solid): (Vec<_>, Vec<_>) = contours.into_iter().unzip();
    let flip = paths.iter().zip(&solid).filter(|(_, s)| s.is_none()).map(|(c, _)| nanovg::signed_area(c)).sum::<f32>() < 0.0;
    for (c, s) in paths.iter_mut().zip(&solid) {
        if s.is_none() && flip {
            nanovg::reverse(c);
        }
        nanovg::wind(c, s.map(|exclude| !exclude));
    }
    let (rings, convex) = nanovg::expand_fill(&mut paths);
    let vertex = |p: nanovg::V| Vertex { pos: p.p, color, uv: uv(p.p), aa: [p.u, p.v, 1.0] };
    if convex {
        let fill = &rings[0].0;
        let base = geo.vertices.len() as u32;
        geo.vertices.extend(fill.iter().map(|&p| vertex(nanovg::V { p, u: 0.5, v: 1.0 })));
        geo.indices.extend((1..fill.len().max(2) as u32 - 1).flat_map(|i| [base, base + i, base + i + 1]));
    } else {
        let mut b = Path::builder();
        for (fill, _) in rings.iter().filter(|r| r.0.len() > 2) {
            b.begin(point(fill[0][0], fill[0][1]));
            for p in &fill[1..] {
                b.line_to(point(p[0], p[1]));
            }
            b.end(true);
        }
        let opts = FillOptions::tolerance(0.1).with_fill_rule(FillRule::NonZero);
        FillTessellator::new()
            .tessellate_path(&b.build(), &opts, &mut BuffersBuilder::new(geo, |v: FillVertex| vertex(nanovg::V { p: v.position().to_array(), u: 0.5, v: 1.0 })))
            .map_err(|e| format!("tessellation failed: {e:?}"))?;
    }
    for (_, strip) in &rings {
        strip_triangles(strip, &vertex, geo);
    }
    Ok(())
}

/// A NanoVG triangle strip as triangles.
fn strip_triangles(strip: &[nanovg::V], vertex: &dyn Fn(nanovg::V) -> Vertex, geo: &mut VertexBuffers<Vertex, u32>) {
    let base = geo.vertices.len() as u32;
    geo.vertices.extend(strip.iter().map(|&p| vertex(p)));
    geo.indices.extend((0..strip.len().saturating_sub(2) as u32).flat_map(|i| [base + i, base + i + 1, base + i + 2]));
}

/// NanoVG's `nvgFill` (`nvg__flattenPaths`, `nvg__calculateJoins`): a lone path that turns the
/// same way at every point is drawn as a triangle fan from its first point, with no fill rule. A
/// self-crossing path such as a pentagram then fills differently than with nonzero.
fn convex_fan(path: &Path) -> Option<Vec<[f32; 2]>> {
    use lyon_tessellation::path::{PathEvent, iterator::PathIterator};
    let mut pts: Vec<[f32; 2]> = Vec::new();
    let mut paths = 0;
    for ev in path.iter().flattened(0.1) {
        match ev {
            PathEvent::Begin { at } => {
                paths += 1;
                pts.push(at.to_array());
            }
            PathEvent::Line { to, .. } => pts.push(to.to_array()),
            _ => {}
        }
    }
    let near = |a: [f32; 2], b: [f32; 2]| (a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2) < 0.01 * 0.01;
    pts.dedup_by(|b, a| near(*a, *b));
    if pts.len() > 1 && near(pts[0], pts[pts.len() - 1]) {
        pts.pop();
    }
    if paths != 1 || pts.len() < 3 {
        return None;
    }
    // `nvg__polyArea`; NanoVG turns a negative path around before it looks at the turns.
    let tri = |a: [f32; 2], b: [f32; 2], c: [f32; 2]| (c[0] - a[0]) * (b[1] - a[1]) - (b[0] - a[0]) * (c[1] - a[1]);
    if (2..pts.len()).map(|i| tri(pts[0], pts[i - 1], pts[i])).sum::<f32>() < 0.0 {
        pts.reverse();
    }
    let n = pts.len();
    let dir = |i: usize| {
        let (a, b) = (pts[i], pts[(i + 1) % n]);
        let l = ((b[0] - a[0]).powi(2) + (b[1] - a[1]).powi(2)).sqrt();
        [(b[0] - a[0]) / l, (b[1] - a[1]) / l]
    };
    let left = (0..n).all(|i| {
        let (d0, d1) = (dir((i + n - 1) % n), dir(i));
        d1[0] * d0[1] - d0[0] * d1[1] > 0.0
    });
    left.then_some(pts)
}

/// For `repeat.path`: the first contour of the layer right below layer `i`, after that layer's own
/// transform and flattened, as `PathMeasure` measures it. `None` for the bottom layer; empty when
/// that layer has no outline. As in AM, that layer is evaluated at `env`, the repeated layer's
/// time, which differs from its own when the two layers start or end at different times.
fn below_contour(scene: &Scene, i: usize, assets: &Assets, env: &Env) -> Option<Vec<[f32; 2]>> {
    let b = &scene.elements[i.checked_sub(1)?];
    Some(first_contour(b, &b.transform.at(env).matrix(), assets, env))
}

/// `PathMeasure` over layer `b`'s outline at `env` through `m`: its first contour, flattened.
fn first_contour(b: &SceneElement, m: &Affine, assets: &Assets, env: &Env) -> Vec<[f32; 2]> {
    use lyon_tessellation::path::PathEvent;
    use lyon_tessellation::path::iterator::PathIterator;
    let outlines = match &b.kind {
        ElementKind::Shape { live: Some(id), properties, .. } => assets.live_outline(id, properties, env).map(|o| vec![o]).unwrap_or_default(),
        ElementKind::Shape { path, .. } => shapes::path_outline(path, env),
        _ => Vec::new(),
    };
    let first: Vec<Outline> = outlines.into_iter().filter(|o| !o.knots.is_empty()).take(1).collect();
    let mut line = Vec::new();
    for ev in scene_path(&first, m).iter().flattened(0.01) {
        match ev {
            PathEvent::Begin { at } => line.push([at.x, at.y]),
            PathEvent::Line { to, .. } => line.push([to.x, to.y]),
            PathEvent::End { first, close: true, .. } => line.push([first.x, first.y]),
            _ => {}
        }
    }
    line
}

const MOVE_ALONG_PATH: [&str; 3] = ["com.alightcreative.script.movealongpath", "com.alightcreative.script.movealongpath2", "com.alightcreative.script.movealongpath3"];

/// `MoveAlongPathKt`: AM's built-in scripts `script` (one of `MOVE_ALONG_PATH`). They move the
/// layer to `progress` along the first contour of the layer right below it, or of its parent for
/// movealongpath3, at the layer's own fractional time. The location becomes that point in scene
/// pixels, pushed `inset` along the path's left normal and by `offset`, with z 0; movealongpath3
/// also takes the pivot off. `tangent` turns the layer along the path (movealongpath) or along
/// that normal (the other two), on top of `angle`.
// shortcut: a path of no length leaves the layer as it is; AM's normal is NaN there.
#[allow(clippy::too_many_arguments)]
fn move_along_path(scene: &Scene, e: &SceneElement, assets: &Assets, script: &str, def: &EffectDef, fx: &am_core::model::Effect, clock: &Clock, st: &mut ElState) {
    let scene_ms = e.start_time as i64 + (clock.time as f64 * (e.end_time - e.start_time) as f64) as i64;
    let env = Env { time: clock.time, previous_time: clock.prev_time, ..Env::for_element(e, scene_ms, clock.fphs) };
    let p = repeat::Params(effects::param_values(def, &fx.properties, &env));
    let v3 = script == MOVE_ALONG_PATH[2];
    let line = if v3 {
        let Some(pi) = scene.elements.iter().position(|x| Some(x.id) == e.parent) else { return };
        let parent = &scene.elements[pi];
        // `indirectParent`: a parent that hangs from this layer leaves it as it is.
        let mut up = parent.parent;
        while let Some(id) = up {
            if id == e.id {
                return;
            }
            up = scene.elements.iter().find(|x| x.id == id).and_then(|x| x.parent);
        }
        let penv = Env::for_element(parent, scene_ms, clock.fphs);
        let at = At { ms: scene_ms, fphs: clock.fphs, root_fphs: clock.fphs, nested: false, cameras: true };
        let own = parent.transform.at(&penv);
        let ptv = parented(scene, parent, own, assets, at, &mut Vec::new(), &mut |_| {}).unwrap_or(own);
        first_contour(parent, &ptv.matrix(), assets, &penv)
    } else {
        let Some(i) = scene.elements.iter().position(|x| x.id == e.id).filter(|&i| i >= 1) else { return };
        let b = &scene.elements[i - 1];
        let benv = Env { time: clock.time, previous_time: clock.prev_time, ..Env::for_element(b, scene_ms, clock.fphs) };
        first_contour(b, &b.transform.at(&benv).matrix(), assets, &benv)
    };
    let length = repeat::path_length(&line);
    if length <= 0.0 {
        return;
    }
    let (pos, tan) = repeat::pos_tan(&line, length * p.f("progress", 0.0));
    let perp = [tan[1], -tan[0]];
    let (inset, offset) = (p.f("inset", 0.0), p.v2("offset"));
    let pivot = if v3 { st.tv.pivot } else { [0.0; 2] };
    st.tv.location = [pos[0] + perp[0] * inset + offset[0] - pivot[0], pos[1] + perp[1] * inset + offset[1] - pivot[1], 0.0];
    let along = if script == MOVE_ALONG_PATH[0] { tan } else { perp };
    let turn = if p.on("tangent") { -along[0].atan2(along[1]) * 57.2958 } else { 0.0 };
    st.tv.rotation += turn + p.f("angle", 0.0);
}

/// The outlines' contours flattened finely, each with whether it is closed, as `PathMeasure` walks
/// them. Contours of no length are left out, as `nextContour` skips them.
fn contours(outlines: &[Outline]) -> Vec<(Vec<[f32; 2]>, bool)> {
    use lyon_tessellation::path::PathEvent;
    use lyon_tessellation::path::iterator::PathIterator;
    let mut out: Vec<(Vec<[f32; 2]>, bool)> = Vec::new();
    for ev in scene_path(outlines, &Affine::IDENTITY).iter().flattened(0.01) {
        match ev {
            PathEvent::Begin { at } => out.push((vec![at.to_array()], false)),
            PathEvent::Line { to, .. } => out.last_mut().expect("begin first").0.push(to.to_array()),
            PathEvent::End { first, close: true, .. } => {
                let c = out.last_mut().expect("begin first");
                c.0.push(first.to_array());
                c.1 = true;
            }
            _ => {}
        }
    }
    out.retain(|(line, _)| repeat::path_length(line) > 0.0);
    out
}

fn polyline(points: Vec<[f32; 2]>, closed: bool) -> Outline {
    Outline { knots: points.into_iter().map(|p| shapes::Knot { p, handle_in: None, handle_out: None }).collect(), closed, exclude: false }
}

/// `X4r.cC`: the part of the outlines from `from` to `to`, as fractions of their length over all
/// contours in order. A closed contour stays closed only when all of it is kept.
// shortcut: measures a polyline flattened to 0.01 px; Skia's PathMeasure measures curves more
// coarsely, which can move the cut by a fraction of a pixel.
fn trim(outlines: &[Outline], from: f32, to: f32) -> Vec<Outline> {
    let cs = contours(outlines);
    let total: f32 = cs.iter().map(|(l, _)| repeat::path_length(l)).sum();
    let (from, to) = (from * total, to * total);
    let mut out = Vec::new();
    let mut start = 0.0;
    for (line, closed) in cs {
        let len = repeat::path_length(&line);
        let end = start + len;
        if to > from && end >= from && start <= to {
            let (a, b) = ((from - start).max(0.0), (to - start).min(len));
            let mut pts = vec![repeat::pos_tan(&line, a).0];
            let mut walked = 0.0;
            for w in line.windows(2) {
                walked += (w[1][0] - w[0][0]).hypot(w[1][1] - w[0][1]);
                if walked > a && walked < b {
                    pts.push(w[1]);
                }
            }
            pts.push(repeat::pos_tan(&line, b).0);
            out.push(polyline(pts, closed && from <= start && to >= end));
        }
        start = end;
    }
    out
}

/// `ShapeElementTypeImpl.renderOutline` under drawing.progress: the first contour only, sampled at
/// `from` and then every 5 px of length on a 5 px grid while short of `to`. The end itself is not
/// sampled.
fn border_trim(outlines: &[Outline], from: f32, to: f32) -> Vec<Outline> {
    let Some((line, _)) = contours(outlines).into_iter().next() else { return Vec::new() };
    let len = repeat::path_length(&line);
    let (from, to) = (from * len, to * len);
    let mut pts = vec![repeat::pos_tan(&line, from).0];
    let mut d = from + (5.0 - from % 5.0);
    while d < to {
        pts.push(repeat::pos_tan(&line, d).0);
        d += 5.0;
    }
    vec![polyline(pts, false)]
}

/// The outlines as one path in scene pixels.
fn scene_path(outlines: &[Outline], m: &Affine) -> Path {
    let mut b = Path::builder();
    let pt = |p: [f32; 2]| {
        let q = m.apply(p);
        point(q[0], q[1])
    };
    for o in outlines.iter().filter(|o| !o.knots.is_empty()) {
        let k = &o.knots;
        b.begin(pt(k[0].p));
        for i in 0..k.len() {
            let next = match k.get(i + 1) {
                Some(n) => n,
                None if o.closed => &k[0],
                None => break,
            };
            match (k[i].handle_out, next.handle_in) {
                (None, None) => {
                    b.line_to(pt(next.p));
                }
                (a, c) => {
                    b.cubic_bezier_to(pt(a.unwrap_or(k[i].p)), pt(c.unwrap_or(next.p)), pt(next.p));
                }
            }
        }
        b.end(o.closed);
    }
    b.build()
}

/// `StrokeKt.drawStroke`: AM strokes the outline after the layer transform, with NanoVG (miter
/// limit 10), so the width does not follow the layer's scale. The paint opacity is the fill's.
/// Then the end shapes: at the start only if no contour is closed (`DK.lUA`), at the end only if
/// the last contour is open. Each is `stroke size * end size` big.
/// NanoVG antialiases it (`nvg__expandStroke`): half a pixel wider on each side, fading out over
/// the outer pixel, at most 200 px wide, and a stroke thinner than a pixel is drawn one pixel
/// wide with its alpha times the width squared.
// shortcut: NanoVG's stencil keeps overlapping parts of one stroke from painting twice; here they
// do, which only shows on a stroke with alpha.
fn stroke(outlines: &[Outline], m: &Affine, s: &EdgeDecoration, env: &Env, o: f32, geo: &mut VertexBuffers<Vertex, u32>) -> Result<(), String> {
    let c = s.color.at(env);
    let width = s.size.at(env);
    let a = c.a * o * width.clamp(0.0, 1.0).powi(2).max((width >= 1.0) as u8 as f32);
    let color = [c.r * a, c.g * a, c.b * a, a];
    let width = width.clamp(1.0, 200.0);
    let cap = match s.cap.as_str() {
        "butt" => nanovg::Cap::Butt,
        "square" => nanovg::Cap::Square,
        _ => nanovg::Cap::Round,
    };
    let join = match s.join.as_str() {
        "miter" => nanovg::Join::Miter,
        "round" => nanovg::Join::Round,
        _ => nanovg::Join::Bevel,
    };
    let mult = width * 0.5 + 0.5;
    let vertex = |p: nanovg::V| Vertex { pos: p.p, color, uv: [0.5, 0.5], aa: [p.u, p.v, mult] };
    let mut put = |path: &Path, filled: bool| {
        let mut paths = nanovg::flatten(path);
        if filled {
            return fill_aa(paths.into_iter().map(|c| (c, Some(false))).collect(), color, &|_| [0.5, 0.5], geo);
        }
        paths.iter_mut().for_each(|c| nanovg::wind(c, None));
        for strip in nanovg::expand_stroke(&mut paths, width, cap, join, 10.0) {
            strip_triangles(&strip, &vertex, geo);
        }
        Ok::<(), String>(())
    };
    put(&scene_path(outlines, m), false)?;
    let contours: Vec<_> = outlines.iter().filter(|o| o.knots.len() > 1).collect();
    let f = width * s.end_size;
    let p = |k: &shapes::Knot| m.apply(k.p);
    // Travel direction leaving the first knot, and arriving at the last one.
    let dir = |from: [f32; 2], to: [f32; 2]| {
        let (x, y) = (to[0] - from[0], to[1] - from[1]);
        let l = (x * x + y * y).sqrt();
        (l > 1e-6).then(|| [x / l, y / l])
    };
    if let (Some(first), false) = (contours.first(), contours.iter().any(|o| o.closed)) {
        let (k0, k1) = (&first.knots[0], &first.knots[1]);
        let towards = [k0.handle_out.map(|h| m.apply(h)), k1.handle_in.map(|h| m.apply(h)), Some(p(k1))];
        if let Some(d) = towards.into_iter().flatten().find_map(|q| dir(p(k0), q))
            && let Some((path, filled)) = end_shape(&s.start, p(k0), [-d[0], -d[1]], f)
        {
            put(&path, filled)?;
        }
    }
    if let Some(last) = contours.last().filter(|o| !o.closed) {
        let n = last.knots.len();
        let (ka, kb) = (&last.knots[n - 2], &last.knots[n - 1]);
        let from = [kb.handle_in.map(|h| m.apply(h)), ka.handle_out.map(|h| m.apply(h)), Some(p(ka))];
        if let Some(d) = from.into_iter().flatten().find_map(|q| dir(q, p(kb)))
            && let Some((path, filled)) = end_shape(&s.end, p(kb), d, f)
        {
            put(&path, filled)?;
        }
    }
    Ok(())
}

/// `StrokeKt.drawStrokeEnd`: the shape at point `p` whose outward direction is `d`, and whether it
/// is filled rather than stroked.
fn end_shape(style: &str, p: [f32; 2], d: [f32; 2], f: f32) -> Option<(Path, bool)> {
    const C: f32 = 0.551_915_05;
    let at = |a: f32, b: f32| {
        // `a` along `d`, `b` along `perpCw(d)` = (-dy, dx).
        point(p[0] + d[0] * a - d[1] * b, p[1] + d[1] * a + d[0] * b)
    };
    let mut b = Path::builder();
    let poly = |b: &mut lyon_tessellation::path::path::Builder, pts: &[(f32, f32)], close: bool| {
        b.begin(at(pts[0].0, pts[0].1));
        for &(x, y) in &pts[1..] {
            b.line_to(at(x, y));
        }
        b.end(close);
    };
    let filled = style.ends_with("-filled");
    match style {
        "arrow" => poly(&mut b, &[(-f, -f), (0.0, 0.0), (-f, f)], false),
        "t-line" => poly(&mut b, &[(0.0, -f), (0.0, f)], false),
        "square" | "square-filled" => poly(&mut b, &[(0.0, 0.0), (0.0, f), (2.0 * f, f), (2.0 * f, -f), (0.0, -f)], true),
        "diamond" | "diamond-filled" => poly(&mut b, &[(0.0, 0.0), (f, f), (2.0 * f, 0.0), (f, -f)], true),
        "arrow-hollow" | "arrow-filled" => poly(&mut b, &[(0.0, 0.0), (0.0, f), (2.0 * f, 0.0), (0.0, -f)], true),
        "circle-hollow" | "circle-filled" => {
            b.add_circle(at(f, 0.0), f, lyon_tessellation::path::Winding::Positive);
        }
        "teardrop-hollow" | "teardrop-filled" => {
            let k = f * C;
            b.begin(at(0.0, 0.0));
            b.cubic_bezier_to(at(0.0, 0.0), at(2.0 * f - k, f), at(2.0 * f, f));
            b.cubic_bezier_to(at(2.0 * f + k, f), at(3.0 * f, k), at(3.0 * f, 0.0));
            b.cubic_bezier_to(at(3.0 * f, -k), at(2.0 * f + k, -f), at(2.0 * f, -f));
            b.cubic_bezier_to(at(2.0 * f - k, -f), at(0.0, 0.0), at(0.0, 0.0));
            b.end(true);
        }
        _ => return None,
    }
    Some((b.build(), filled))
}

/// `mediaFillMode` (`F/TQ`): maps `n`, 0..1 over the layer bounds, to image coordinates for an
/// image of aspect `ta` (width / height) in bounds of aspect `ba`. `fit` shrinks the
/// drawn area to the image's aspect, so coordinates outside 0..1 are left empty; `fill` crops the
/// image around its center.
fn media_uv(n: [f32; 2], ta: f32, ba: f32, mode: MediaFillMode) -> [f32; 2] {
    match mode {
        MediaFillMode::Stretch => n,
        MediaFillMode::Fit => {
            let (qw, qh) = if ta > ba { (1.0, ba / ta) } else { (ta / ba, 1.0) };
            [(n[0] - 0.5) / qw + 0.5, (n[1] - 0.5) / qh + 0.5]
        }
        MediaFillMode::Fill => {
            let (hu, hv) = if ta >= ba { (ba * 0.5 / ta, 0.5) } else { (0.5, ta * 0.5 / ba) };
            [0.5 - hu + n[0] * 2.0 * hu, 0.5 - hv + n[1] * 2.0 * hv]
        }
    }
}

fn effect_image_key(file: &std::path::Path) -> String {
    format!("effect:{}", file.display())
}

fn load_effect_image(file: &std::path::Path) -> Option<image::RgbaImage> {
    let mut px = image::open(file).ok()?.to_rgba8();
    image::imageops::rotate180_in_place(&mut px);
    Some(px)
}

fn premultiplied_upload(device: &wgpu::Device, queue: &wgpu::Queue, mut px: image::RgbaImage) -> wgpu::Texture {
    for p in px.pixels_mut() {
        let a = p[3] as u32;
        for c in 0..3 {
            p[c] = ((p[c] as u32 * a + 127) / 255) as u8;
        }
    }
    upload(device, queue, px.width(), px.height(), px.as_raw())
}

fn upload(device: &wgpu::Device, queue: &wgpu::Queue, w: u32, h: u32, rgba: &[u8]) -> wgpu::Texture {
    device.create_texture_with_data(
        queue,
        &wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: FORMAT,
            usage: wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
            texture_binding_view_dimension: None,
        },
        wgpu::util::TextureDataOrder::LayerMajor,
        rgba,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gpu_yuv_matches_the_cpu_reference() {
        let r = Renderer::new().unwrap();
        // 5 x 3: odd sizes, so the last chroma column and row are shared by one luma pixel.
        let y: Vec<u8> = (0..15).map(|i| (i * 37 % 256) as u8).collect();
        let uv: Vec<u8> = (0..12).map(|i| (60 + i * 29 % 140) as u8).collect();
        for (bt709, full_range, step, rotation) in [(false, false, 1, 0), (true, true, 2, 90), (false, true, 1, 180), (true, false, 2, 270)] {
            let (u, v) = if step == 1 { (&uv[..6], &uv[6..]) } else { (&uv[..], &uv[1..]) };
            let p = video::Yuv { width: 5, height: 3, y: &y, y_stride: 5, u, v, chroma_stride: 3 * step, chroma_step: step, bt709, full_range };
            let cpu = video::to_rgba(&p, rotation);
            let tex = r.yuv_texture(&p.planes(rotation));
            let gpu = r.read(r.device.create_command_encoder(&Default::default()), &tex, Vec::new()).unwrap();
            assert_eq!((gpu.width, gpu.height), (cpu.width(), cpu.height()));
            for (a, b) in gpu.rgba.iter().zip(cpu.as_raw()) {
                assert!(a.abs_diff(*b) <= 1, "{bt709} {full_range} {step} {rotation}: {:?} vs {:?}", gpu.rgba, cpu.as_raw());
            }
        }
    }

    #[test]
    fn gpu_export_yuv_matches_the_cpu_reference() {
        let r = Renderer::new().unwrap();
        let (w, h) = (6u32, 4u32);
        let rgba: Vec<u8> = (0..w * h * 4).map(|i| if i % 4 == 3 { 255 } else { (i * 53 % 256) as u8 }).collect();
        let tex = upload(&r.device, &r.queue, w, h, &rgba);
        for interleaved in [true, false] {
            let mut enc = r.device.create_command_encoder(&Default::default());
            let out = r.yuv_planes(&mut enc, &tex, interleaved);
            let gpu = r.read_bytes(enc, &out, 1).unwrap();
            let mut cpu = Vec::new();
            export::yuv420(&rgba, w as usize, h as usize, interleaved, &mut cpu);
            assert_eq!(gpu.len(), cpu.len());
            for (a, b) in gpu.iter().zip(&cpu) {
                assert!(a.abs_diff(*b) <= 1, "{interleaved}: {gpu:?} vs {cpu:?}");
            }
        }
    }

    fn points(o: &Outline) -> Vec<[f32; 2]> {
        o.knots.iter().map(|k| k.p.map(|v| (v * 1000.0).round() / 1000.0)).collect()
    }

    #[test]
    fn progress_trims_outlines() {
        // A 10 px square, 40 px around, starting at its top left corner.
        let sq = [polyline(vec![[0.0, 0.0], [10.0, 0.0], [10.0, 10.0], [0.0, 10.0]], true)];
        let mid = trim(&sq, 0.25, 0.75);
        assert_eq!(mid.len(), 1);
        assert!(!mid[0].closed);
        assert_eq!(points(&mid[0]), [[10.0, 0.0], [10.0, 10.0], [0.0, 10.0]]);
        let all = trim(&sq, 0.0, 1.0);
        assert!(all[0].closed);
        assert!(trim(&sq, 0.6, 0.4).is_empty());
        // The border samples every 5 px from the start and stops short of the end (20 px).
        assert_eq!(points(&border_trim(&sq, 0.0, 0.5)[0]), [[0.0, 0.0], [5.0, 0.0], [10.0, 0.0], [10.0, 5.0]]);
    }
}
