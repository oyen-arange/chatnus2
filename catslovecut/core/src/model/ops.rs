//! Edits to a scene, with undo and redo. An [`Op`] is plain data, so the app can send it as
//! JSON (`{"op": "set_value", "path": [12], "prop": "opacity", "value": [0.5]}`).
//!
//! A `path` names a layer: the ids of the groups that hold it, then its own id.
//! Keyframe times (`at`) are fractions of the layer's duration, as in the file.

use super::eval::Lerp;
use super::*;
use serde::Deserialize;
use serde_json::{Value, json};

/// The animatable layer values an [`Op`] can change, named as in JSON: `location`, …,
/// `fill_color`, then `stroke.color`, `shadow.offset` or `border.0.size` for the edges, and
/// `effect.0.amount` for the parameter `amount` of the layer's first effect, and `shape.size`
/// for a live shape's parameter.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(try_from = "String")]
pub enum Prop {
    /// `[x, y, z]`
    Location,
    /// `[x, y]`
    Pivot,
    /// `[x, y]`
    Scale,
    /// `[x, y]`, radians
    Skew,
    /// `[degrees]`
    Rotation,
    /// `[0..1]`
    Opacity,
    /// `[r, g, b, a]`, each 0..1
    FillColor,
    /// `[speed]`, 1 is normal.
    Speed,
    /// `[volume]`, 1 is 100%.
    Gain,
    /// Color and size on every edge; opacity and offset on the shadow only, as AM writes them.
    Edge(Edge, EdgeField),
    /// A camera's `camera.fov` (degrees), `camera.focus_distance`, `camera.depth_of_field`,
    /// `camera.blur_strength`, `camera.fog_color` (`[r, g, b, a]`), `camera.fog_near` or
    /// `camera.fog_far`.
    Camera(String),
    /// An animatable parameter of the effect at an index.
    Effect(usize, String),
    /// An animatable parameter of a live shape.
    Shape(String),
    /// `knot.C.K.p`, `.in` or `.out` of a drawn path: knot K of contour C, `[x, y]` in layer
    /// coordinates; handles are offsets from the knot. Setting a missing handle adds it.
    Knot(usize, usize, KnotPart),
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum KnotPart {
    P,
    In,
    Out,
}

/// One contour for [`Op::SetPath`].
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PathContour {
    pub closed: bool,
    #[serde(default)]
    pub exclude: bool,
    pub knots: Vec<PathKnot>,
}

/// A knot for [`Op::SetPath`]: knot `from` (`[contour, knot]` of the old path, keyframes and
/// all) or a new one, then `p`, `in` and `out` given here replace it with a static value;
/// `[]` for a handle takes it away.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PathKnot {
    #[serde(default)]
    pub from: Option<[usize; 2]>,
    #[serde(default)]
    pub p: Option<[f32; 2]>,
    #[serde(default, rename = "in")]
    pub handle_in: Option<Vec<f32>>,
    #[serde(default)]
    pub out: Option<Vec<f32>>,
}

/// An effect or live shape parameter's value: `kind` is `float`, `color` (`[r, g, b, a]`), `vec2`, `vec3`,
/// `vec4`, `quat`, `int` or `bool` (`[0]` or `[1]`).
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EffectParam {
    pub name: String,
    pub kind: String,
    pub value: Vec<f32>,
}

impl EffectParam {
    fn to_property(&self) -> R<Property> {
        let bad = || format!("param `{}`: bad {} value {:?}", self.name, self.kind, self.value);
        let v = &self.value;
        let value = match (self.kind.as_str(), v.as_slice()) {
            ("float", _) => PropValue::Float(Keyable::constant(f32::from_floats(v).ok_or_else(bad)?)),
            ("color", _) => PropValue::Color(Keyable::constant(Color::from_floats(v).ok_or_else(bad)?)),
            ("vec2", _) => PropValue::Vec2(Keyable::constant(Vec2::from_floats(v).ok_or_else(bad)?)),
            ("vec3", _) => PropValue::Vec3(Keyable::constant(Vec3::from_floats(v).ok_or_else(bad)?)),
            ("vec4", _) => PropValue::Vec4(Keyable::constant(Vec4::from_floats(v).ok_or_else(bad)?)),
            ("quat", _) => PropValue::Quat(Keyable::constant(Vec4::from_floats(v).ok_or_else(bad)?)),
            ("int", [n]) => PropValue::Int(*n as i32),
            ("bool", [n]) => PropValue::Bool(*n != 0.0),
            _ => return Err(bad()),
        };
        Ok(Property { name: self.name.clone(), value })
    }
}

/// A layer's stroke, shadow or border (by index), the parts of AM's Border & Shadow panel.
#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
#[serde(try_from = "String")]
pub enum Edge {
    Stroke,
    Shadow,
    Border(usize),
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum EdgeField {
    Color,
    Size,
    Opacity,
    Offset,
}

impl TryFrom<String> for Edge {
    type Error = String;
    fn try_from(s: String) -> R<Edge> {
        match s.split_once('.') {
            None if s == "stroke" => Ok(Edge::Stroke),
            None if s == "shadow" => Ok(Edge::Shadow),
            Some(("border", n)) => n.parse().map(Edge::Border).map_err(|_| format!("bad border `{s}`")),
            _ => Err(format!("unknown edge `{s}`")),
        }
    }
}

impl TryFrom<String> for Prop {
    type Error = String;
    fn try_from(s: String) -> R<Prop> {
        Ok(match s.as_str() {
            "location" => Prop::Location,
            "pivot" => Prop::Pivot,
            "scale" => Prop::Scale,
            "skew" => Prop::Skew,
            "rotation" => Prop::Rotation,
            "opacity" => Prop::Opacity,
            "fill_color" => Prop::FillColor,
            "speed" => Prop::Speed,
            "gain" => Prop::Gain,
            _ if s.starts_with("shape.") => Prop::Shape(s["shape.".len()..].to_owned()),
            _ if s.starts_with("camera.") => Prop::Camera(s["camera.".len()..].to_owned()),
            _ if s.starts_with("knot.") => {
                let bad = || format!("bad knot `{s}`");
                let mut it = s["knot.".len()..].split('.');
                let mut n = || it.next().and_then(|x| x.parse().ok()).ok_or_else(bad);
                let (c, k) = (n()?, n()?);
                let part = match it.next() {
                    Some("p") => KnotPart::P,
                    Some("in") => KnotPart::In,
                    Some("out") => KnotPart::Out,
                    _ => return Err(bad()),
                };
                Prop::Knot(c, k, part)
            }
            _ if s.starts_with("effect.") => {
                let (i, name) = s["effect.".len()..].split_once('.').ok_or(format!("unknown prop `{s}`"))?;
                Prop::Effect(i.parse().map_err(|_| format!("bad effect `{s}`"))?, name.to_owned())
            }
            _ => {
                let (edge, field) = s.rsplit_once('.').ok_or(format!("unknown prop `{s}`"))?;
                let edge = Edge::try_from(edge.to_owned())?;
                let field = match field {
                    "color" => EdgeField::Color,
                    "size" => EdgeField::Size,
                    "opacity" if edge == Edge::Shadow => EdgeField::Opacity,
                    "offset" if edge == Edge::Shadow => EdgeField::Offset,
                    _ => return Err(format!("unknown prop `{s}`")),
                };
                Prop::Edge(edge, field)
            }
        })
    }
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Op {
    /// A live shape such as `rect` or `ellipse`, on top of the layers in `parent` (group ids;
    /// empty for the main scene). It is centered and runs from `start_ms` to `end_ms` (AM adds
    /// a layer at the playhead for the default layer duration); without them it lasts as long
    /// as the longest layer there.
    AddShape {
        parent: Vec<i64>,
        shape: String,
        label: String,
        #[serde(default)]
        start_ms: Option<i32>,
        #[serde(default)]
        end_ms: Option<i32>,
    },
    /// An image, video or sound (by the `mime` type) from `uri`, listed in the project's media.
    /// Images and videos are rects that fill with the media, as large as fits the scene, as in
    /// AM's 02-image fixture; video and sound last `duration_ms` from `start_ms`, and an
    /// image ends at `end_ms` (both timed as [`Op::AddShape`] when absent).
    AddMedia {
        parent: Vec<i64>,
        uri: String,
        filename: String,
        mime: String,
        width: i32,
        height: i32,
        duration_ms: Option<i32>,
        size: i64,
        #[serde(default)]
        start_ms: Option<i32>,
        #[serde(default)]
        end_ms: Option<i32>,
    },
    /// A text layer as AM adds one: 18 pt Roboto, left aligned, wrapping at 512, white and
    /// centered, timed as [`Op::AddShape`] times a shape; `size`, `align` and `color`
    /// (`[r, g, b, a]`) change those.
    AddText {
        parent: Vec<i64>,
        content: String,
        size: Option<f32>,
        align: Option<String>,
        color: Option<Vec<f32>>,
        #[serde(default)]
        start_ms: Option<i32>,
        #[serde(default)]
        end_ms: Option<i32>,
        #[serde(default)]
        font: Option<String>,
    },
    /// A text layer's content, size (AM points) and alignment (`left`, `center`, `right`).
    /// `font` is AM's font id (`googlefonts?name=Roboto&weight=400`, `imported?name=a.ttf`).
    SetText {
        path: Vec<i64>,
        content: Option<String>,
        size: Option<f32>,
        align: Option<String>,
        #[serde(default)]
        font: Option<String>,
    },
    /// Multiplies every scale keyframe by `by` (Flip: -1 on one axis; Fit and Fill; a pinch,
    /// TransformKt.scaledBy). With `about`, every location keyframe also scales about that
    /// point by the same factors, as a pinch scales about its focus. A camera's field of view
    /// is multiplied instead (KeyableKt.scaleBy on fov).
    ScaleBy {
        path: Vec<i64>,
        by: [f32; 2],
        #[serde(default)]
        about: Option<[f32; 2]>,
    },
    /// The layer's color tag (`+red` and the rest; null for none).
    SetTag { path: Vec<i64>, tag: Option<String> },
    /// Create or Release Clipping Mask: the layer is clipped by the one below it.
    SetClippingMask { path: Vec<i64>, on: bool },
    /// AM's Ungroup (ik:1158-1228): the group's layers take its place with new ids, times
    /// moved by its start, and the group's location, pivot and scale at `ms` (its parent's
    /// clock) applied to those with no parent. Its rotation, opacity and effects are dropped.
    Ungroup { path: Vec<i64>, ms: i32 },
    /// AM's Extract Audio (ik:1648-1662): a sound layer playing the video fill's file, the
    /// same span and name, on top; the video is muted.
    ExtractAudio { path: Vec<i64> },
    /// AM's Vector Drawing (pT.G): "`label` N" with one empty open path, filled with `color`
    /// (`[r, g, b, a]`), centered, timed as [`Op::AddShape`].
    AddPath {
        parent: Vec<i64>,
        label: String,
        color: Vec<f32>,
        #[serde(default)]
        start_ms: Option<i32>,
        #[serde(default)]
        end_ms: Option<i32>,
    },
    /// A drawn path's contours, as Edit Points changes them; see [`PathKnot`].
    SetPath { path: Vec<i64>, contours: Vec<PathContour> },
    /// AM's Freehand Drawing (pT.sP): "`label` N" with no strokes, centered, timed as
    /// [`Op::AddShape`].
    AddDrawing {
        parent: Vec<i64>,
        label: String,
        #[serde(default)]
        start_ms: Option<i32>,
        #[serde(default)]
        end_ms: Option<i32>,
    },
    /// Edit Drawing: sets stroke `index` of a drawing, or adds it when `index` is the stroke
    /// count, so a stroke can grow while the finger moves. `tool` is pen, brush, fill or eraser;
    /// `points` are `[x, y, pressure]` in layer units.
    DrawStroke { path: Vec<i64>, index: usize, color: Vec<f32>, width: f32, tool: String, points: Vec<[f32; 3]> },
    /// AM's Object tab Null (pT.bd): "Null N" at the scene's middle, from `start_ms` to `end_ms`.
    AddNull { parent: Vec<i64>, start_ms: i32, end_ms: i32 },
    /// AM's Object tab Camera (pT.NLH): "Camera N" looking at the scene from the distance where
    /// one unit shows at scale 1 for a 60 degree view, focus and fog set from that distance.
    AddCamera { parent: Vec<i64>, start_ms: i32, end_ms: i32 },
    /// Camera Options' switches, which are not keyable: the view tab's perspective button
    /// (lq:1772) and the Focus Blur and Fog switches. A missing one stays as it is.
    SetCamera { path: Vec<i64>, orthographic: Option<bool>, focus_blur: Option<bool>, fog: Option<bool> },
    /// AM's Object tab Empty Group (pT.EPL): "Group N" holding an empty scene the size of the
    /// one it is added to, transparent, at its middle.
    AddEmptyGroup { parent: Vec<i64>, start_ms: i32, end_ms: i32 },
    /// AM's Group, Group & Mask and Group & Exclude (ElementGroupingKt.groupElements): the
    /// layers `ids` of the scene at `parent` move into a new group named "`label` N" at the
    /// bottom-most one's place. `frame` is the group's scene in the parent (`[left, top, right,
    /// bottom]`, the union of the layers' bounds and the parent scene) and `actual` the layers'
    /// own union; `blending` (`mask`, `exclude`) goes to the topmost grouped layer.
    Group {
        parent: Vec<i64>,
        ids: Vec<i64>,
        label: String,
        #[serde(default)]
        blending: Option<String>,
        frame: [f32; 4],
        actual: [f32; 4],
    },
    /// A trim grip on AM's timeline (gLa/Vb): the layer's start (or, with `end`, its end) moves
    /// to `ms`, shorter or longer, at least 1 ms long. Keyframes and media keep their timeline
    /// place, as with the trim tools.
    DragTrim { path: Vec<i64>, end: bool, ms: i32 },
    Remove { path: Vec<i64> },
    /// Moves a layer to `index` among its siblings; 0 is the bottom.
    Move { path: Vec<i64>, index: usize },
    /// Puts a copy with a new id directly above the layer.
    Duplicate { path: Vec<i64> },
    SetLabel { path: Vec<i64>, label: String },
    SetHidden { path: Vec<i64>, hidden: bool },
    /// Milliseconds on the parent timeline; `end_ms` is exclusive.
    SetTiming { path: Vec<i64>, start_ms: i32, end_ms: i32 },
    /// AM's trim (`TrimmingKt.trimStart`): the layer starts at `ms`, its keyframes keep their
    /// place on the timeline and its media start further in.
    TrimStart { path: Vec<i64>, ms: i32 },
    /// `TrimmingKt.trimEnd`: the layer ends at `ms`; keyframes keep their place on the timeline.
    TrimEnd { path: Vec<i64>, ms: i32 },
    /// AM's split: the layer ends at `ms` and a copy with a new id, directly above it, starts there.
    Split { path: Vec<i64>, ms: i32 },
    /// Switches the stroke, shadow or a border on or off, or changes its direction (`inside`,
    /// `centered`, `outside`; borders only), cap (`butt`, `round`, `square`) or join (`miter`,
    /// `round`, `bevel`; both stroke only), start and end shapes (StrokeEnd ids such as `arrow`)
    /// and their size, a share of the stroke width (stroke only). A missing stroke or shadow
    /// starts from AM's defaults.
    SetEdge {
        path: Vec<i64>,
        edge: Edge,
        enabled: Option<bool>,
        direction: Option<String>,
        cap: Option<String>,
        join: Option<String>,
        start: Option<String>,
        end: Option<String>,
        end_size: Option<f32>,
    },
    /// A new border after the others: AM's white 6 px inside border, switched on.
    AddBorder { path: Vec<i64> },
    RemoveBorder { path: Vec<i64>, index: usize },
    /// Takes border `index` out and puts it back at `to`, as AM's border list drag does.
    MoveBorder { path: Vec<i64>, index: usize, to: usize },
    /// Color & Fill's tabs: `none`, `color`, `gradient`, `media` or `intrinsic`.
    SetFillType { path: Vec<i64>, fill: String },
    /// The gradient fill's type (`linear`, `radial`, `sweep`), colors (`[r, g, b, a]`) and end
    /// points (fractions of the outline's bounds); fields left out stay.
    SetGradient {
        path: Vec<i64>,
        kind: Option<String>,
        start_color: Option<Vec<f32>>,
        end_color: Option<Vec<f32>>,
        start: Option<[f32; 2]>,
        end: Option<[f32; 2]>,
    },
    /// The media fill: how it fits (`fill`, `fit`, `stretch`) and, with `uri`, which image or
    /// video fills the layer (listed in the project's media as [`Op::AddMedia`] lists it). A
    /// `uri` also switches the fill to media, for layers filled together with this one.
    SetMediaFill {
        path: Vec<i64>,
        mode: Option<String>,
        uri: Option<String>,
        filename: Option<String>,
        mime: Option<String>,
        width: Option<i32>,
        height: Option<i32>,
        duration_ms: Option<i32>,
        size: Option<i64>,
        /// A video's in and out points on the media's clock (the template editor sets them).
        in_ms: Option<i32>,
        out_ms: Option<i32>,
    },
    /// AM's playhead tap: adds a bookmark at `ms` to the scene of the group at `parent` (empty
    /// for the main scene), or removes the bookmarks there.
    ToggleBookmark { parent: Vec<i64>, ms: i32 },
    /// Motive's Bookmark Beats and Clear Bookmarks (not in AM): the scene of the group at
    /// `parent` gets exactly these bookmarks, at 0 ms or later, each once.
    SetBookmarks { parent: Vec<i64>, ms: Vec<i32> },
    /// Set Thumbnail Frame (`ms`), or Clear Thumbnail Frame (-1), for the scene at `parent`.
    SetThumbnailTime { parent: Vec<i64>, ms: i32 },
    /// A group scene's retiming marks (Set Retiming In / Out Mark), in ms; 0 clears either.
    SetRetimeMarks { parent: Vec<i64>, in_ms: i32, out_ms: i32 },
    /// Project settings. `background` is `[r, g, b, a]`; the export size follows the size.
    SetScene {
        title: Option<String>,
        width: Option<i32>,
        height: Option<i32>,
        fps: Option<f32>,
        background: Option<Vec<f32>>,
    },
    /// Links a layer to another layer in the same list, or unlinks it (`parent` null).
    SetParent { path: Vec<i64>, parent: Option<i64> },
    /// Layers copied with [`copy_xml`], on top of the layers in `parent`, with new ids. With
    /// `at_ms` they move in time so the earliest one starts there (ik action_paste_element).
    Paste {
        parent: Vec<i64>,
        xml: String,
        #[serde(default)]
        at_ms: Option<i32>,
    },
    /// AM's Paste Style: copies `parts` of the first layer in `xml` onto the layer at `path`.
    /// Parts: `color_fill`, `border_shadow`, `blending_opacity`, `transform`, `text`, `volume`,
    /// `effects`, `speed`.
    PasteStyle { path: Vec<i64>, xml: String, parts: Vec<String> },
    /// An effect after the layer's others, with every parameter (AM writes them all).
    AddEffect { path: Vec<i64>, id: String, params: Vec<EffectParam> },
    /// Hides or shows an effect, and sets `params`: each one the effect lacks, and the selectors and
    /// switches (`int`, `bool`). Animatable values already there change with `set_value`.
    SetEffect { path: Vec<i64>, index: usize, hidden: Option<bool>, params: Vec<EffectParam> },
    RemoveEffect { path: Vec<i64>, index: usize },
    /// AM's Paste Effects and Duplicate: copies of effects `from` of the first layer in `xml`
    /// (see [`copy_xml`]), keyframes and hidden state included, after the layer's others.
    PasteEffects { path: Vec<i64>, xml: String, from: Vec<usize> },
    /// AM's Paste Effect Settings: effect `index` takes the parameters of effect `from` of the
    /// first layer in `xml`.
    PasteEffectSettings { path: Vec<i64>, index: usize, xml: String, from: usize },
    /// AM's Reset to Defaults: effect `index` keeps only `params`, keyframes dropped.
    ResetEffect { path: Vec<i64>, index: usize, params: Vec<EffectParam> },
    /// A live shape's `params`, as `set_effect` sets them.
    SetShape { path: Vec<i64>, params: Vec<EffectParam> },
    /// Moves an effect to `to` in the layer's list; effects run in list order.
    MoveEffect { path: Vec<i64>, index: usize, to: usize },
    /// Several ops as one undo step, such as keying every value of a shadow at once.
    Batch { ops: Vec<Op> },
    /// A button of AM's multi-select time bar (ik `action_multi_*`, `action_trim_*`,
    /// `action_split`, `action_align_*`) on the layers `paths` names, with the playhead at
    /// `now` ms in the frame `frame_start`..`frame_end`: see [`time_ops`].
    TimeAction { paths: Vec<Vec<i64>>, action: String, now: i32, frame_start: i32, frame_end: i32 },
    /// The Time Remapping slider (xz.Zw, BC.BIh): one constant `speed`, and the layer's end
    /// moved so it plays the source span it played at `from` (speed, length in ms), the state
    /// at touch-down, as AM rebuilds every step from that.
    SetSpeed { path: Vec<i64>, speed: f32, from: (f32, i32) },
    /// A Time Remapping retime button (xz k, H31, Wu, qvw): the start, or the end with `end`,
    /// moves to `ms` and every speed value scales by old length / new length, so the same
    /// source span fills the new length.
    Retime { path: Vec<i64>, end: bool, ms: i32 },
    /// One step of a live shape handle drag (gLa.X.S on MOVE): handle `handle` of the layer
    /// moves from `from` to `to` in scene pixels, with the handles read at `ms` on the main
    /// timeline and the playhead at `t` in the layer; `lock` and `from_center` are the top bar's
    /// preferences. The renderer turns it into a [`Op::Translate`] and [`Op::SetValue`]s.
    DragHandle { path: Vec<i64>, handle: usize, from: [f32; 2], to: [f32; 2], ms: i64, t: f32, lock: bool, from_center: bool },
    /// A button of AM's multi-select align page at `ms` (scope time): the renderer turns it
    /// into [`Op::Translate`]s with [`align_ops`], as only it knows the layers' bounds.
    Align { paths: Vec<Vec<i64>>, action: String, ms: i32 },
    /// An AM blend mode id such as `normal` or `soft-light`.
    SetBlending { path: Vec<i64>, mode: String },
    /// Move & Transform's link button: whether width and height scale together.
    SetLockAspect { path: Vec<i64>, lock: bool },
    /// Move & Transform's More menu: `part` is `location` (to the middle of the scene holding
    /// the layer), `pivot`, `rotation`, `scale`, `skew`, each as one static value with its
    /// keyframes dropped, or `transform`: every default but the location, as AM's Reset
    /// Transform builds a new KeyableTransform around it.
    ResetTransform { path: Vec<i64>, part: String },
    /// Shifts the location by `by` (x, y, z) at every keyframe, as AM's pivot drag does to keep
    /// the layer in place.
    Translate { path: Vec<i64>, by: [f32; 3] },
    /// On a keyframed value, sets the keyframe at `at` (adding one if none is there) and needs
    /// `at`. On a static value, sets the value and ignores `at`.
    SetValue { path: Vec<i64>, prop: Prop, value: Vec<f32>, at: Option<f32> },
    /// Turning keyframes on keeps the static value as one keyframe at `at`. Turning them off
    /// keeps the value at `at` as the static value.
    SetKeyed { path: Vec<i64>, prop: Prop, keyed: bool, at: f32 },
    /// Removing the last keyframe leaves its value as the static value.
    RemoveKeyframe { path: Vec<i64>, prop: Prop, index: usize },
    /// `easing` in AM's text form, such as `cubicBezier 0.42 0.0 0.58 1.0` or `linear`.
    SetEasing { path: Vec<i64>, prop: Prop, index: usize, easing: String },
}

type R<T> = std::result::Result<T, String>;

/// Two keyframes closer than this (a fraction of the layer's duration) are the same keyframe.
const SAME_TIME: f32 = 1e-4;

/// A scene being edited.
pub struct Project {
    pub scene: Scene,
    undo: Vec<Scene>,
    redo: Vec<Scene>,
    /// While open, edits share one undo step, as AM's undo batches during a drag do; true once
    /// that step is pushed.
    batch: Option<bool>,
}

/// shortcut: each undo step keeps a whole copy of the scene; cap it, and move to stored
/// inverse ops if big projects use too much memory.
const HISTORY: usize = 100;

impl Project {
    pub fn new(scene: Scene) -> Self {
        Project { scene, undo: Vec::new(), redo: Vec::new(), batch: None }
    }

    /// Opens (`open`) or closes an undo batch: the edits between share one undo step.
    pub fn batch(&mut self, open: bool) {
        self.batch = open.then_some(false);
    }

    /// Applies `op` as one undo step, or into the open batch's. On error the scene is unchanged.
    pub fn apply(&mut self, op: &Op) -> R<()> {
        // A time bar button with nothing to change is no edit, and no undo step.
        if matches!(op, Op::TimeAction { .. }) && time_action_ops(&self.scene, op)?.is_empty() {
            return Ok(());
        }
        let mut next = self.scene.clone();
        apply(&mut next, op)?;
        if self.batch == Some(true) {
            self.scene = next;
            return Ok(());
        }
        if self.batch.is_some() {
            self.batch = Some(true);
        }
        self.undo.push(std::mem::replace(&mut self.scene, next));
        if self.undo.len() > HISTORY {
            self.undo.remove(0);
        }
        self.redo.clear();
        Ok(())
    }

    pub fn undo(&mut self) -> bool {
        self.batch = None;
        let Some(prev) = self.undo.pop() else { return false };
        self.redo.push(std::mem::replace(&mut self.scene, prev));
        true
    }

    pub fn redo(&mut self) -> bool {
        self.batch = None;
        let Some(next) = self.redo.pop() else { return false };
        self.undo.push(std::mem::replace(&mut self.scene, next));
        true
    }

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }
}

/// The layer list `parent` names (group ids from the main scene down) and that scene's size.
fn layers<'a>(scene: &'a mut Scene, parent: &[i64]) -> R<&'a mut Scene> {
    let Some((id, rest)) = parent.split_first() else { return Ok(scene) };
    match scene.elements.iter_mut().find(|e| e.id == *id).map(|e| &mut e.kind) {
        Some(ElementKind::Nested { scene, .. }) => layers(scene, rest),
        Some(_) => Err(format!("layer {id} is not a group")),
        None => Err(format!("no layer {id}")),
    }
}

/// The layer `path` names (group ids, then its own), read only.
pub fn element_at<'a>(scene: &'a Scene, path: &[i64]) -> Option<&'a SceneElement> {
    let (id, parent) = path.split_last()?;
    let mut list = &scene.elements;
    for g in parent {
        match &list.iter().find(|e| e.id == *g)?.kind {
            ElementKind::Nested { scene, .. } => list = &scene.elements,
            _ => return None,
        }
    }
    list.iter().find(|e| e.id == *id)
}

/// The sibling list holding the layer `path` names, and its index there.
fn find<'a>(scene: &'a mut Scene, path: &[i64]) -> R<(&'a mut Vec<SceneElement>, usize)> {
    let Some((id, parent)) = path.split_last() else { return Err("empty path".into()) };
    let list = &mut layers(scene, parent)?.elements;
    let i = list.iter().position(|e| e.id == *id).ok_or(format!("no layer {id}"))?;
    Ok((list, i))
}

fn element<'a>(scene: &'a mut Scene, path: &[i64]) -> R<&'a mut SceneElement> {
    let (list, i) = find(scene, path)?;
    Ok(&mut list[i])
}

/// Largest id anywhere in the project, so a new id is unique at every level.
/// `SceneKt.makeNumberedLabel`: "`base` N" with the first N from 1 no layer uses yet.
fn numbered(elements: &[SceneElement], base: &str) -> String {
    (1..).map(|n| format!("{base} {n}")).find(|l| !elements.iter().any(|e| &e.label == l)).unwrap()
}

fn max_id(scene: &Scene) -> i64 {
    scene
        .elements
        .iter()
        .map(|e| match &e.kind {
            ElementKind::Nested { scene, .. } => e.id.max(max_id(scene)),
            _ => e.id,
        })
        .max()
        .unwrap_or(0)
}

trait Floats: Lerp {
    fn from_floats(v: &[f32]) -> Option<Self>;
    fn to_floats(&self) -> Vec<f32>;
}

impl Floats for f32 {
    fn from_floats(v: &[f32]) -> Option<Self> {
        match v {
            [x] => Some(*x),
            _ => None,
        }
    }

    fn to_floats(&self) -> Vec<f32> {
        vec![*self]
    }
}

impl Floats for Vec2 {
    fn from_floats(v: &[f32]) -> Option<Self> {
        v.try_into().ok()
    }

    fn to_floats(&self) -> Vec<f32> {
        self.to_vec()
    }
}

impl Floats for Vec3 {
    fn from_floats(v: &[f32]) -> Option<Self> {
        v.try_into().ok()
    }

    fn to_floats(&self) -> Vec<f32> {
        self.to_vec()
    }
}

impl Floats for Vec4 {
    fn from_floats(v: &[f32]) -> Option<Self> {
        v.try_into().ok()
    }

    fn to_floats(&self) -> Vec<f32> {
        self.to_vec()
    }
}

impl Floats for Color {
    fn from_floats(v: &[f32]) -> Option<Self> {
        match v {
            [r, g, b, a] if v.iter().all(|c| (0.0..=1.0).contains(c)) => Some(Color { r: *r, g: *g, b: *b, a: *a }),
            _ => None,
        }
    }

    fn to_floats(&self) -> Vec<f32> {
        vec![self.r, self.g, self.b, self.a]
    }
}

/// Runs `$body` with `$k` bound to the keyable `$prop` names on layer `$e`.
macro_rules! on_prop {
    ($e:expr, $prop:expr, $k:ident => $body:expr) => {
        match $prop {
            Prop::Location => { let $k = &mut $e.transform.location; $body }
            Prop::Pivot => { let $k = &mut $e.transform.pivot; $body }
            Prop::Scale => { let $k = &mut $e.transform.scale; $body }
            Prop::Skew => { let $k = &mut $e.transform.skew; $body }
            Prop::Rotation => { let $k = &mut $e.transform.rotation; $body }
            Prop::Opacity => { let $k = &mut $e.transform.opacity; $body }
            Prop::FillColor => { let $k = &mut $e.fill_color; $body }
            Prop::Speed => { let $k = &mut $e.speed_map; $body }
            Prop::Gain => { let $k = &mut $e.gain; $body }
            Prop::Camera(name) => {
                let ElementKind::Camera(c) = &mut $e.kind else { return Err("not a camera".into()) };
                match name.as_str() {
                    "fog_color" => { let $k = &mut c.fog_color; $body }
                    _ => {
                        let $k = match name.as_str() {
                            "fov" => &mut c.fov,
                            "focus_distance" => &mut c.focus_distance,
                            "depth_of_field" => &mut c.depth_of_field,
                            "blur_strength" => &mut c.blur_strength,
                            "fog_near" => &mut c.fog_near,
                            "fog_far" => &mut c.fog_far,
                            _ => return Err(format!("no camera value `{name}`")),
                        };
                        $body
                    }
                }
            }
            Prop::Edge(edge, field) => {
                let d = edge_mut($e, *edge)?;
                match field {
                    EdgeField::Color => { let $k = &mut d.color; $body }
                    EdgeField::Size => { let $k = &mut d.size; $body }
                    EdgeField::Opacity => { let $k = &mut d.opacity; $body }
                    EdgeField::Offset => { let $k = &mut d.offset; $body }
                }
            }
            Prop::Knot(c, i, part) => {
                let ElementKind::Shape { live: None, path, .. } = &mut $e.kind else { return Err("not a drawn path".into()) };
                let kn = path.get_mut(*c).and_then(|x| x.knots.get_mut(*i)).ok_or(format!("no knot {c}.{i}"))?;
                let $k = match part {
                    KnotPart::P => &mut kn.p,
                    KnotPart::In => kn.handle_in.get_or_insert_with(|| Keyable::constant([0.0, 0.0])),
                    KnotPart::Out => kn.handle_out.get_or_insert_with(|| Keyable::constant([0.0, 0.0])),
                };
                $body
            }
            Prop::Effect(_, name) | Prop::Shape(name) => {
                let props = match $prop {
                    Prop::Effect(i, _) => &mut $e.effects.get_mut(*i).ok_or(format!("no effect {i}"))?.properties,
                    _ => match &mut $e.kind {
                        ElementKind::Shape { live: Some(_), properties, .. } => properties,
                        _ => return Err("not a live shape".into()),
                    },
                };
                let p = props.iter_mut().find(|p| p.name == *name).ok_or(format!("no parameter `{name}`"))?;
                match &mut p.value {
                    PropValue::Float($k) => $body,
                    PropValue::Color($k) => $body,
                    PropValue::Vec2($k) => $body,
                    PropValue::Vec3($k) => $body,
                    PropValue::Vec4($k) | PropValue::Quat($k) => $body,
                    _ => Err(format!("`{name}` is not animatable; set it with set_effect")),
                }
            }
        }
    };
}

/// The edge to change. A missing stroke or shadow is added, switched off, as AM shows its
/// settings before it is on.
fn edge_mut(e: &mut SceneElement, edge: Edge) -> R<&mut EdgeDecoration> {
    let (kind, takes_stroke, takes_edges) = match &e.kind {
        ElementKind::Shape { .. } => ("shape", true, true),
        ElementKind::Text(_) | ElementKind::Drawing(_) | ElementKind::Nested { .. } => ("layer", false, true),
        _ => ("layer", false, false),
    };
    let missing = || format!("{edge:?} is not on this {kind}");
    match edge {
        Edge::Stroke if takes_stroke => {
            Ok(e.stroke.get_or_insert_with(|| EdgeDecoration::default_for(EdgeKind::PathStroke, Direction::Centered)))
        }
        Edge::Shadow if takes_edges => {
            Ok(e.shadow.get_or_insert_with(|| EdgeDecoration::default_for(EdgeKind::Shadow, Direction::Outside)))
        }
        Edge::Border(i) => e.borders.get_mut(i).ok_or_else(missing),
        _ => Err(missing()),
    }
}

fn check_time(at: f32) -> R<f32> {
    if at.is_finite() { Ok(at) } else { Err(format!("bad keyframe time {at}")) }
}

fn set_value<T: Floats>(k: &mut Keyable<T>, prop: &Prop, value: &[f32], at: Option<f32>) -> R<()> {
    let value = T::from_floats(value)
        .filter(|_| value.iter().all(|v| v.is_finite()))
        .ok_or(format!("{prop:?} takes a different value than {value:?}"))?;
    if !k.keyed {
        k.keyframes[0].value = value;
        return Ok(());
    }
    let at = check_time(at.ok_or(format!("{prop:?} has keyframes; give the time `at`"))?)?;
    match k.keyframes.iter_mut().find(|f| (f.t - at).abs() < SAME_TIME) {
        Some(f) => f.value = value,
        None => {
            let i = k.keyframes.iter().position(|f| f.t > at).unwrap_or(k.keyframes.len());
            k.keyframes.insert(i, Keyframe { t: at, value, easing: Easing::Linear, smoothing_auto: false });
        }
    }
    Ok(())
}

fn set_keyed<T: Floats>(k: &mut Keyable<T>, keyed: bool, at: f32) -> R<()> {
    let at = check_time(at)?;
    if k.keyed == keyed {
        return Ok(());
    }
    let value = k.value_at(at);
    let animators = std::mem::take(&mut k.animators);
    *k = Keyable { animators, ..Keyable::constant(value) };
    if keyed {
        k.keyed = true;
        k.keyframes[0].t = at;
    }
    Ok(())
}

fn remove_keyframe<T: Floats>(k: &mut Keyable<T>, index: usize) -> R<()> {
    if !k.keyed || index >= k.keyframes.len() {
        return Err(format!("no keyframe {index}"));
    }
    let f = k.keyframes.remove(index);
    if k.keyframes.is_empty() {
        let animators = std::mem::take(&mut k.animators);
        *k = Keyable { animators, ..Keyable::constant(f.value) };
    }
    Ok(())
}

fn set_easing<T>(k: &mut Keyable<T>, index: usize, easing: &str) -> R<()> {
    let e = Easing::parse(easing)?.ok_or(format!("unknown easing `{easing}`"))?;
    match k.keyframes.get_mut(index).filter(|_| k.keyed) {
        Some(f) => {
            f.easing = e;
            Ok(())
        }
        None => Err(format!("no keyframe {index}")),
    }
}

/// Applies `op` to `scene`. On error `scene` may be partly changed; [`Project::apply`] works on a copy.
pub fn apply(scene: &mut Scene, op: &Op) -> R<()> {
    match op {
        Op::AddShape { parent, shape, label, start_ms, end_ms } => {
            // Dots only between parts, as in `callout.roundrect`.
            let part = |p: &str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-');
            if !shape.split('.').all(part) {
                return Err(format!("bad shape name `{shape}`"));
            }
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let end_time = target.elements.iter().map(|e| e.end_time).max().filter(|t| *t > 0).unwrap_or(5000);
            let mut e = new_layer(id, label, end_time);
            timed(&mut e, *start_ms, *end_ms)?;
            e.transform.location = Keyable::constant([target.width as f32 / 2.0, target.height as f32 / 2.0, 0.0]);
            e.kind = ElementKind::Shape {
                live: Some(format!("com.alightcreative.shapes.{shape}")),
                properties: Vec::new(),
                path: Vec::new(),
            };
            target.elements.push(e);
        }
        Op::AddPath { parent, label, color, start_ms, end_ms } => {
            let fill = Color::from_floats(color).ok_or(format!("bad color {color:?}"))?;
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let end_time = target.elements.iter().map(|e| e.end_time).max().filter(|t| *t > 0).unwrap_or(5000);
            let mut e = new_layer(id, &numbered(&target.elements, label), end_time);
            timed(&mut e, *start_ms, *end_ms)?;
            e.transform.location = Keyable::constant([target.width as f32 / 2.0, target.height as f32 / 2.0, 0.0]);
            e.fill_color = Keyable::constant(fill);
            e.kind = ElementKind::Shape { live: None, properties: Vec::new(), path: vec![Contour::default()] };
            target.elements.push(e);
        }
        Op::AddDrawing { parent, label, start_ms, end_ms } => {
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let end_time = target.elements.iter().map(|e| e.end_time).max().filter(|t| *t > 0).unwrap_or(5000);
            let mut e = new_layer(id, &numbered(&target.elements, label), end_time);
            timed(&mut e, *start_ms, *end_ms)?;
            e.transform.location = Keyable::constant([target.width as f32 / 2.0, target.height as f32 / 2.0, 0.0]);
            e.fill_type = FillType::Intrinsic;
            e.kind = ElementKind::Drawing(Vec::new());
            target.elements.push(e);
        }
        Op::DrawStroke { path, index, color, width, tool, points } => {
            let color = Color::from_floats(color).ok_or(format!("bad color {color:?}"))?;
            let tool = match tool.as_str() {
                "pen" => DrawingTool::Pen,
                "brush" => DrawingTool::Brush,
                "fill" => DrawingTool::Fill,
                "eraser" => DrawingTool::Eraser,
                t => return Err(format!("bad tool {t}")),
            };
            let ElementKind::Drawing(strokes) = &mut element(scene, path)?.kind else { return Err("not a drawing".into()) };
            let stroke = Stroke { color, width: *width, tool, points: points.clone() };
            match strokes.len().cmp(index) {
                std::cmp::Ordering::Greater => strokes[*index] = stroke,
                std::cmp::Ordering::Equal => strokes.push(stroke),
                std::cmp::Ordering::Less => return Err(format!("no stroke {index}")),
            }
        }
        Op::SetPath { path, contours } => {
            let e = element(scene, path)?;
            let ElementKind::Shape { live: None, path: old, .. } = &mut e.kind else { return Err("not a drawn path".into()) };
            let handle = |v: &Option<Vec<f32>>, was: Option<Keyable<Vec2>>| -> R<Option<Keyable<Vec2>>> {
                Ok(match v.as_deref() {
                    None => was,
                    Some([]) => None,
                    Some(v) => Some(Keyable::constant(Vec2::from_floats(v).ok_or(format!("bad handle {v:?}"))?)),
                })
            };
            let mut next = Vec::new();
            for c in contours {
                let mut knots = Vec::new();
                for k in &c.knots {
                    let mut kn = match k.from {
                        Some([ci, ki]) => old.get(ci).and_then(|x| x.knots.get(ki)).cloned().ok_or(format!("no knot {ci}.{ki}"))?,
                        None if k.p.is_some() => Knot { p: Keyable::constant([0.0, 0.0]), handle_in: None, handle_out: None },
                        None => return Err("a new knot needs `p`".into()),
                    };
                    if let Some(p) = k.p {
                        kn.p = Keyable::constant(p);
                    }
                    kn.handle_in = handle(&k.handle_in, kn.handle_in)?;
                    kn.handle_out = handle(&k.out, kn.handle_out)?;
                    knots.push(kn);
                }
                next.push(Contour { knots, closed: c.closed, exclude: c.exclude });
            }
            if next.is_empty() {
                return Err("a path needs a contour".into());
            }
            *old = next;
        }
        Op::AddMedia { parent, uri, filename, mime, width, height, duration_ms, size, start_ms, end_ms } => {
            let kind = mime.split('/').next().unwrap_or("");
            if !matches!(kind, "image" | "video" | "audio") {
                return Err(format!("unknown media type `{mime}`"));
            }
            let duration = match (kind, duration_ms) {
                ("image", _) => None,
                (_, Some(d)) if *d > 0 => Some(*d),
                _ => return Err("video and sound need their duration".into()),
            };
            if kind != "audio" && (*width <= 0 || *height <= 0) {
                return Err("images and videos need their size".into());
            }
            list_media(scene, uri, filename, mime, *width, *height, duration, *size);
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let end_time = duration
                .or(target.elements.iter().map(|e| e.end_time).max().filter(|t| *t > 0))
                .unwrap_or(5000);
            let mut e = new_layer(id, filename, end_time);
            let start = start_ms.unwrap_or(0);
            timed(&mut e, *start_ms, duration.map(|d| start + d).or(*end_ms))?;
            if kind == "audio" {
                e.kind = ElementKind::Audio;
                e.src = Some(uri.clone());
            } else {
                let (sw, sh) = (target.width as f32, target.height as f32);
                let k = (sw / *width as f32).min(sh / *height as f32);
                let half = [(*width as f32 * k / 2.0).round(), (*height as f32 * k / 2.0).round()];
                e.transform.location = Keyable::constant([sw / 2.0, sh / 2.0, 0.0]);
                e.fill_type = FillType::Media;
                if kind == "image" {
                    e.fill_image = Some(uri.clone());
                } else {
                    e.fill_video = Some(uri.clone());
                }
                e.kind = ElementKind::Shape {
                    live: Some("com.alightcreative.shapes.rect".into()),
                    properties: vec![Property { name: "size".into(), value: PropValue::Vec2(Keyable::constant(half)) }],
                    path: Vec::new(),
                };
            }
            if let Some(d) = duration {
                e.out_time = d;
            }
            target.elements.push(e);
        }
        Op::AddText { parent, content, size, align, color, start_ms, end_ms, font } => {
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let end_time = target.elements.iter().map(|e| e.end_time).max().filter(|t| *t > 0).unwrap_or(5000);
            let mut e = new_layer(id, "", end_time);
            timed(&mut e, *start_ms, *end_ms)?;
            e.transform.location = Keyable::constant([target.width as f32 / 2.0, target.height as f32 / 2.0, 0.0]);
            e.fill_color = Keyable::constant(Color::WHITE);
            e.kind = ElementKind::Text(Text {
                size: 18.0,
                font: "googlefonts?name=Roboto&weight=400".into(),
                wrap_width: 512,
                align: Align::Left,
                content: content.clone(),
            });
            if let Some(c) = color {
                e.fill_color = Keyable::constant(Color::from_floats(c).ok_or(format!("bad color {c:?}"))?);
            }
            target.elements.push(e);
            let path: Vec<i64> = parent.iter().copied().chain([id]).collect();
            apply(scene, &Op::SetText { path, content: None, size: *size, align: align.clone(), font: font.clone() })?;
        }
        Op::SetText { path, content, size, align, font } => {
            let ElementKind::Text(t) = &mut element(scene, path)?.kind else { return Err("not a text layer".into()) };
            if let Some(f) = font {
                t.font = f.clone();
            }
            if let Some(c) = content {
                t.content = c.clone();
            }
            if let Some(s) = size {
                if !(s.is_finite() && *s > 0.0) {
                    return Err(format!("bad text size {s}"));
                }
                t.size = *s;
            }
            if let Some(a) = align {
                t.align = match a.as_str() {
                    "left" => Align::Left,
                    "center" => Align::Center,
                    "right" => Align::Right,
                    _ => return Err(format!("bad align `{a}`")),
                };
            }
        }
        Op::Remove { path } => {
            let (list, i) = find(scene, path)?;
            let id = list.remove(i).id;
            // shortcut: children of a removed parent lose the link without keeping their on-screen
            // place; AM's behavior here is not traced.
            for e in list.iter_mut().filter(|e| e.parent == Some(id)) {
                e.parent = None;
            }
        }
        Op::Move { path, index } => {
            let (list, i) = find(scene, path)?;
            if *index >= list.len() {
                return Err(format!("index {index} is past the last layer"));
            }
            let e = list.remove(i);
            list.insert(*index, e);
        }
        Op::Duplicate { path } => {
            let id = max_id(scene) + 1;
            let (list, i) = find(scene, path)?;
            let mut copy = list[i].clone();
            reid(std::slice::from_mut(&mut copy), &mut (id - 1));
            list.insert(i + 1, copy);
        }
        Op::SetLabel { path, label } => element(scene, path)?.label = label.clone(),
        Op::SetHidden { path, hidden } => element(scene, path)?.hidden = *hidden,
        Op::SetTiming { path, start_ms, end_ms } => {
            if end_ms <= start_ms {
                return Err("end must be after start".into());
            }
            let e = element(scene, path)?;
            (e.start_time, e.end_time) = (*start_ms, *end_ms);
        }
        Op::SetSpeed { path, speed, from: (s0, d0) } => {
            if !(speed.is_finite() && *speed > 0.0) {
                return Err("speed must be above 0".into());
            }
            let e = element(scene, path)?;
            let len = (*d0 as f64 * *s0 as f64 / *speed as f64).round();
            e.speed_map = Keyable::constant(*speed);
            if len >= 1.0 && len < i32::MAX as f64 {
                e.end_time = e.start_time + len as i32;
            }
        }
        Op::Retime { path, end, ms } => {
            let e = element(scene, path)?;
            let (old, new) = (e.end_time - e.start_time, if *end { ms - e.start_time } else { e.end_time - ms });
            let ratio = old as f32 / new as f32;
            if new >= 1 && ratio.is_finite() {
                for k in &mut e.speed_map.keyframes {
                    k.value *= ratio;
                }
                if *end { e.end_time = *ms } else { e.start_time = *ms }
            }
        }
        Op::TrimStart { path, ms } => trim_start(element(scene, path)?, *ms)?,
        Op::TrimEnd { path, ms } => trim_end(element(scene, path)?, *ms)?,
        Op::ScaleBy { path, by, about } => {
            if !by.iter().all(|v| v.is_finite()) {
                return Err("scale needs finite numbers".into());
            }
            let e = element(scene, path)?;
            if let ElementKind::Camera(c) = &mut e.kind {
                for k in &mut c.fov.keyframes {
                    k.value *= by[0];
                }
            } else {
                for k in &mut e.transform.scale.keyframes {
                    k.value = [k.value[0] * by[0], k.value[1] * by[1]];
                }
                if let Some(a) = about {
                    for k in &mut e.transform.location.keyframes {
                        k.value[0] = (k.value[0] - a[0]) * by[0] + a[0];
                        k.value[1] = (k.value[1] - a[1]) * by[1] + a[1];
                    }
                }
            }
        }
        Op::SetTag { path, tag } => {
            element(scene, path)?.tag = tag.clone().filter(|t| !t.trim().is_empty());
        }
        Op::SetClippingMask { path, on } => element(scene, path)?.clipping_mask = *on,
        Op::Ungroup { path, ms } => {
            let mut next = max_id(scene);
            let (list, i) = find(scene, path)?;
            let g = list[i].clone();
            let ElementKind::Nested { scene: inner, .. } = &g.kind else { return Err("not a group".into()) };
            let span = (g.end_time - g.start_time).max(1) as f32;
            let t = (*ms - g.start_time) as f32 / span;
            let (gl, gp, gs) = (g.transform.location.value_at(t), g.transform.pivot.value_at(t), g.transform.scale.value_at(t));
            let half = [inner.width as f32 / 2.0, inner.height as f32 / 2.0];
            let mut kids = inner.elements.clone();
            reid(&mut kids, &mut next);
            for c in &mut kids {
                c.start_time += g.start_time;
                c.end_time += g.start_time;
                if c.parent.is_some() {
                    continue;
                }
                let cp = c.transform.pivot.value_at(0.0);
                for k in &mut c.transform.location.keyframes {
                    for a in 0..2 {
                        k.value[a] = (k.value[a] - gp[a] - half[a] + cp[a]) * gs[a] - cp[a] + gp[a] + gl[a];
                    }
                }
                for k in &mut c.transform.scale.keyframes {
                    k.value = [k.value[0] * gs[0], k.value[1] * gs[1]];
                }
            }
            list.splice(i..=i, kids);
        }
        Op::ExtractAudio { path } => {
            let id = max_id(scene) + 1;
            let (list, i) = find(scene, path)?;
            let v = &mut list[i];
            let video = v.fill_video.clone().ok_or("the layer plays no video")?;
            let mut sound = v.clone();
            v.gain = Keyable::constant(0.0);
            sound.id = id;
            sound.kind = ElementKind::Audio;
            sound.fill_video = None;
            sound.src = Some(video);
            sound.parent = None;
            list.push(sound);
        }
        Op::AddNull { parent, start_ms, end_ms } => {
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let mut e = new_layer(id, &numbered(&target.elements, "Null"), *end_ms);
            timed(&mut e, Some(*start_ms), Some(*end_ms))?;
            e.transform.location = Keyable::constant([target.width as f32 / 2.0, target.height as f32 / 2.0, 0.0]);
            e.kind = ElementKind::NullObject;
            target.elements.push(e);
        }
        Op::SetCamera { path, orthographic, focus_blur, fog } => {
            let ElementKind::Camera(c) = &mut element(scene, path)?.kind else { return Err("not a camera".into()) };
            for (to, v) in [(&mut c.orthographic, orthographic), (&mut c.focus_blur, focus_blur), (&mut c.fog, fog)] {
                if let Some(v) = v {
                    *to = *v;
                }
            }
        }
        Op::AddCamera { parent, start_ms, end_ms } => {
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let (w, h) = (target.width as f32, target.height as f32);
            // CameraElementKt.calcCameraZoom with AM's default 60 degree field of view.
            let zoom = w.max(h) / (30.0f32.to_radians()).tan() / 2.0;
            let mut e = new_layer(id, &numbered(&target.elements, "Camera"), *end_ms);
            timed(&mut e, Some(*start_ms), Some(*end_ms))?;
            e.transform.location = Keyable::constant([w / 2.0, h / 2.0, -zoom]);
            e.kind = ElementKind::Camera(Box::new(Camera {
                orthographic: false,
                fov: Keyable::constant(60.0),
                focus_blur: false,
                blur_strength: Keyable::constant(0.5),
                depth_of_field: Keyable::constant(zoom / 10.0),
                focus_distance: Keyable::constant(zoom),
                fog: false,
                fog_color: Keyable::constant(Color::WHITE),
                fog_near: Keyable::constant(zoom),
                fog_far: Keyable::constant(zoom * 2.0),
            }));
            target.elements.push(e);
        }
        Op::AddEmptyGroup { parent, start_ms, end_ms } => {
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let (w, h) = (target.width, target.height);
            let nested = Scene {
                width: w,
                height: h,
                export_width: target.export_width,
                export_height: target.export_height,
                fphs: target.fphs,
                background: Color { r: 0.0, g: 0.0, b: 0.0, a: 0.0 },
                retime: Retime::Off,
                ..Scene::default()
            };
            let mut g = new_layer(id, &numbered(&target.elements, "Group"), *end_ms);
            timed(&mut g, Some(*start_ms), Some(*end_ms))?;
            g.transform.location = Keyable::constant([w as f32 / 2.0, h as f32 / 2.0, 0.0]);
            g.fill_type = FillType::Intrinsic;
            g.kind = ElementKind::Nested { link: None, properties: Vec::new(), scene: Box::new(nested) };
            target.elements.push(g);
        }
        Op::Group { parent, ids, label, blending, frame, actual } => {
            let id = max_id(scene) + 1;
            let target = layers(scene, parent)?;
            let at = target.elements.iter().position(|e| ids.contains(&e.id)).ok_or("none of those layers is here")?;
            let name = numbered(&target.elements, label);
            let (fw, fh) = (frame[2] - frame[0], frame[3] - frame[1]);
            if !(fw >= 1.0 && fh >= 1.0) {
                return Err("the group needs a size".into());
            }
            let (inside, outside): (Vec<SceneElement>, Vec<SceneElement>) =
                std::mem::take(&mut target.elements).into_iter().partition(|e| ids.contains(&e.id));
            let mut inside = inside;
            if let (Some(b), Some(top)) = (blending, inside.last_mut()) {
                top.blending = b.clone();
            }
            // Parent links across the group's edge are cut; those inside it stay.
            // shortcut: AM's updateParent(null) also bakes the old parent's transform in.
            let mut outside = outside;
            for e in &mut outside {
                if e.parent.is_some_and(|p| ids.contains(&p)) {
                    e.parent = None;
                }
            }
            let kept: Vec<i64> = inside.iter().map(|e| e.id).collect();
            for e in &mut inside {
                if e.parent.is_some_and(|p| !kept.contains(&p)) {
                    e.parent = None;
                }
            }
            let start = inside.iter().map(|e| e.start_time).min().unwrap_or(0);
            let end = inside.iter().map(|e| e.end_time).max().unwrap_or(1);
            for e in &mut inside {
                e.start_time -= start;
                e.end_time -= start;
                if e.parent.is_none() {
                    for k in &mut e.transform.location.keyframes {
                        k.value[0] -= frame[0];
                        k.value[1] -= frame[1];
                    }
                }
            }
            let (w, h) = (fw as i32, fh as i32);
            let nested = Scene {
                width: w,
                height: h,
                export_width: w,
                export_height: h,
                fphs: target.fphs,
                background: Color { r: 0.0, g: 0.0, b: 0.0, a: 0.0 },
                retime: Retime::Off,
                elements: inside,
                ..Scene::default()
            };
            let mut g = new_layer(id, &name, end);
            g.start_time = start;
            let (cx, cy) = ((frame[0] + frame[2]) / 2.0, (frame[1] + frame[3]) / 2.0);
            g.transform.location = Keyable::constant([cx, cy, 0.0]);
            g.transform.pivot = Keyable::constant([(actual[0] + actual[2]) / 2.0 - cx, (actual[1] + actual[3]) / 2.0 - cy]);
            g.fill_type = FillType::Intrinsic;
            g.kind = ElementKind::Nested { link: None, properties: Vec::new(), scene: Box::new(nested) };
            let mut list = outside;
            list.insert(at.min(list.len()), g);
            target.elements = list;
        }
        Op::DragTrim { path, end, ms } => {
            let e = element(scene, path)?;
            match end {
                false => drag_start(e, *ms)?,
                true => drag_end(e, *ms)?,
            }
        }
        Op::Split { path, ms } => {
            let id = max_id(scene) + 1;
            let (list, i) = find(scene, path)?;
            let mut second = SceneElement { id, ..list[i].clone() };
            trim_start(&mut second, *ms)?;
            trim_end(&mut list[i], *ms)?;
            list.insert(i + 1, second);
        }
        Op::SetEdge { path, edge, enabled, direction, cap, join, start, end, end_size } => {
            let d = edge_mut(element(scene, path)?, *edge)?;
            if let Some(on) = enabled {
                d.enabled = *on;
            }
            if let Some(dir) = direction {
                if !matches!(edge, Edge::Border(_)) {
                    return Err(format!("{edge:?} has a fixed direction"));
                }
                d.direction = match dir.as_str() {
                    "inside" => Direction::Inside,
                    "centered" => Direction::Centered,
                    "outside" => Direction::Outside,
                    _ => return Err(format!("unknown direction `{dir}`")),
                };
            }
            for (value, allowed, field) in
                [(cap, CAPS, &mut d.cap), (join, JOINS, &mut d.join), (start, STROKE_ENDS, &mut d.start), (end, STROKE_ENDS, &mut d.end)]
            {
                if let Some(v) = value {
                    if *edge != Edge::Stroke || !allowed.contains(&v.as_str()) {
                        return Err(format!("{edge:?} cannot take `{v}`"));
                    }
                    *field = v.clone();
                }
            }
            if let Some(size) = end_size {
                if *edge != Edge::Stroke || !size.is_finite() || *size < 0.0 {
                    return Err(format!("{edge:?} cannot take end size {size}"));
                }
                d.end_size = *size;
            }
        }
        Op::AddBorder { path } => {
            let e = element(scene, path)?;
            if matches!(e.kind, ElementKind::Audio | ElementKind::Camera(_) | ElementKind::NullObject) {
                return Err("this layer has no borders".into());
            }
            let id = e.borders.iter().map(|b| b.id).max().unwrap_or(0) + 1;
            let border = EdgeDecoration { enabled: true, id, ..EdgeDecoration::default_for(EdgeKind::Border, Direction::Inside) };
            e.borders.push(border);
        }
        Op::RemoveBorder { path, index } => {
            let e = element(scene, path)?;
            if *index >= e.borders.len() {
                return Err(format!("no border {index}"));
            }
            e.borders.remove(*index);
        }
        Op::MoveBorder { path, index, to } => {
            let e = element(scene, path)?;
            if *index >= e.borders.len() || *to >= e.borders.len() {
                return Err(format!("no border {index} or {to}"));
            }
            let b = e.borders.remove(*index);
            e.borders.insert(*to, b);
        }
        Op::AddEffect { path, id, params } => {
            let e = element(scene, path)?;
            if matches!(e.kind, ElementKind::Audio) {
                return Err("sound layers take no effects".into());
            }
            if id.trim().is_empty() {
                return Err("empty effect id".into());
            }
            let properties = params.iter().map(EffectParam::to_property).collect::<R<_>>()?;
            e.effects.push(Effect { id: id.clone(), hidden: false, locally_applied: false, properties });
        }
        Op::SetEffect { path, index, hidden, params } => {
            let e = element(scene, path)?;
            let fx = e.effects.get_mut(*index).ok_or(format!("no effect {index}"))?;
            if let Some(h) = hidden {
                fx.hidden = *h;
            }
            set_params(&mut fx.properties, params)?;
        }
        Op::SetShape { path, params } => match &mut element(scene, path)?.kind {
            ElementKind::Shape { live: Some(_), properties, .. } => set_params(properties, params)?,
            _ => return Err("not a live shape".into()),
        },
        Op::RemoveEffect { path, index } => {
            let e = element(scene, path)?;
            if *index >= e.effects.len() {
                return Err(format!("no effect {index}"));
            }
            e.effects.remove(*index);
        }
        Op::PasteEffects { path, xml, from } => {
            let src = read_clip(xml)?.elements.into_iter().next().ok_or("nothing copied")?;
            let e = element(scene, path)?;
            if matches!(e.kind, ElementKind::Audio) {
                return Err("sound layers take no effects".into());
            }
            for &i in from {
                e.effects.push(src.effects.get(i).ok_or(format!("no copied effect {i}"))?.clone());
            }
        }
        Op::PasteEffectSettings { path, index, xml, from } => {
            let src = read_clip(xml)?.elements.into_iter().next().ok_or("nothing copied")?;
            let props = src.effects.get(*from).ok_or(format!("no copied effect {from}"))?.properties.clone();
            let e = element(scene, path)?;
            e.effects.get_mut(*index).ok_or(format!("no effect {index}"))?.properties = props;
        }
        Op::ResetEffect { path, index, params } => {
            let properties = params.iter().map(EffectParam::to_property).collect::<R<_>>()?;
            let e = element(scene, path)?;
            e.effects.get_mut(*index).ok_or(format!("no effect {index}"))?.properties = properties;
        }
        Op::MoveEffect { path, index, to } => {
            let e = element(scene, path)?;
            if *index >= e.effects.len() || *to >= e.effects.len() {
                return Err(format!("no effect {index} or {to}"));
            }
            let fx = e.effects.remove(*index);
            e.effects.insert(*to, fx);
        }
        Op::Batch { ops } => {
            for op in ops {
                apply(scene, op)?;
            }
        }
        Op::TimeAction { .. } => {
            for op in time_action_ops(scene, op)? {
                apply(scene, &op)?;
            }
        }
        Op::Align { .. } => return Err("align needs the renderer's bounds".into()),
        Op::DragHandle { .. } => return Err("drag_handle needs the renderer's handles".into()),
        Op::SetScene { title, width, height, fps, background } => {
            if let Some(t) = title {
                scene.title = t.clone();
            }
            for (v, field, export) in
                [(width, &mut scene.width, &mut scene.export_width), (height, &mut scene.height, &mut scene.export_height)]
            {
                if let Some(v) = v {
                    if !(16..=8192).contains(v) {
                        return Err(format!("size {v} is out of range"));
                    }
                    (*field, *export) = (*v, *v);
                }
            }
            if let Some(fps) = fps {
                if !(1.0..=120.0).contains(fps) {
                    return Err(format!("{fps} fps is out of range"));
                }
                scene.fphs = (fps * 100.0).round() as i32;
            }
            if let Some(c) = background {
                scene.background = Color::from_floats(c).ok_or("background takes [r, g, b, a]")?;
            }
        }
        Op::SetFillType { path, fill } => {
            let (list, i) = find(scene, path)?;
            list[i].fill_type = match fill.as_str() {
                "none" => FillType::None,
                "color" => FillType::Color,
                "gradient" => FillType::Gradient,
                "media" => FillType::Media,
                "intrinsic" => FillType::Intrinsic,
                _ => return Err(format!("unknown fill `{fill}`")),
            };
        }
        Op::SetGradient { path, kind, start_color, end_color, start, end } => {
            let (list, i) = find(scene, path)?;
            let g = &mut list[i].gradient;
            if let Some(k) = kind {
                g.kind = match k.as_str() {
                    "linear" => GradientType::Linear,
                    "radial" => GradientType::Radial,
                    "sweep" => GradientType::Sweep,
                    _ => return Err(format!("unknown gradient `{k}`")),
                };
            }
            for (v, field) in [(start_color, &mut g.start_color), (end_color, &mut g.end_color)] {
                if let Some(v) = v {
                    *field = Color::from_floats(v).ok_or("gradient colors take [r, g, b, a]")?;
                }
            }
            if let Some(p) = start {
                g.start = *p;
            }
            if let Some(p) = end {
                g.end = *p;
            }
        }
        Op::SetMediaFill { path, mode, uri, filename, mime, width, height, duration_ms, size, in_ms, out_ms } => {
            let mode = match mode.as_deref() {
                None => None,
                Some("fill") => Some(MediaFillMode::Fill),
                Some("fit") => Some(MediaFillMode::Fit),
                Some("stretch") => Some(MediaFillMode::Stretch),
                Some(m) => return Err(format!("unknown media fill mode `{m}`")),
            };
            if let Some(uri) = uri {
                let mime = mime.as_deref().ok_or("media needs its mime type")?;
                let video = match mime.split('/').next() {
                    Some("image") => false,
                    Some("video") => true,
                    _ => return Err(format!("`{mime}` cannot fill a layer")),
                };
                let (w, h) = (width.unwrap_or(0), height.unwrap_or(0));
                if w <= 0 || h <= 0 {
                    return Err("media needs its size".into());
                }
                let duration = if video { Some(duration_ms.filter(|d| *d > 0).ok_or("a video needs its duration")?) } else { None };
                let name = filename.clone().unwrap_or_else(|| uri.clone());
                list_media(scene, uri, &name, mime, w, h, duration, size.unwrap_or(0));
                // MediaOrientationUpdaterKt.withUpdatedMediaFill: one of image or video, never both.
                // shortcut: AM also turns the layer when the new media's orientation differs from the
                // old one's; Motive reads no orientation yet, so it never turns.
                let (list, i) = find(scene, path)?;
                (list[i].fill_image, list[i].fill_video) =
                    if video { (None, Some(uri.clone())) } else { (Some(uri.clone()), None) };
                list[i].fill_type = FillType::Media;
            }
            if let Some(m) = mode {
                let (list, i) = find(scene, path)?;
                list[i].media_fill_mode = m;
            }
            if in_ms.is_some() || out_ms.is_some() {
                let (list, i) = find(scene, path)?;
                list[i].in_time = in_ms.unwrap_or(list[i].in_time).max(0);
                list[i].out_time = out_ms.unwrap_or(list[i].out_time).max(0);
            }
        }
        Op::ToggleBookmark { parent, ms } => {
            let s = layers(scene, parent)?;
            let had = s.bookmarks.len();
            s.bookmarks.retain(|b| b.0 != *ms);
            if s.bookmarks.len() == had {
                s.bookmarks.push((*ms, 0));
            }
        }
        Op::SetBookmarks { parent, ms } => {
            let mut t: Vec<i32> = ms.iter().map(|m| (*m).max(0)).collect();
            t.sort_unstable();
            t.dedup();
            layers(scene, parent)?.bookmarks = t.into_iter().map(|m| (m, 0)).collect();
        }
        Op::SetThumbnailTime { parent, ms } => layers(scene, parent)?.thumbnail_time = (*ms).max(-1),
        Op::SetRetimeMarks { parent, in_ms, out_ms } => {
            let s = layers(scene, parent)?;
            (s.retime_in, s.retime_out) = ((*in_ms).max(0), (*out_ms).max(0));
        }
        Op::SetParent { path, parent } => {
            let (list, i) = find(scene, path)?;
            if let Some(p) = parent {
                // Walks up from the new parent; meeting the layer itself would make a loop.
                let mut at = Some(*p);
                while let Some(id) = at {
                    if id == list[i].id {
                        return Err("a layer cannot be its own parent".into());
                    }
                    at = list.iter().find(|e| e.id == id).ok_or(format!("no layer {id} here"))?.parent;
                }
            }
            list[i].parent = *parent;
        }
        Op::Paste { parent, xml, at_ms } => {
            let clip = read_clip(xml)?;
            let mut next = max_id(scene);
            let target = layers(scene, parent)?;
            let mut pasted = clip.elements;
            reid(&mut pasted, &mut next);
            if let (Some(at), Some(first)) = (at_ms, pasted.iter().map(|e| e.start_time).min()) {
                for e in &mut pasted {
                    e.start_time += at - first;
                    e.end_time += at - first;
                }
            }
            let ids: Vec<i64> = pasted.iter().map(|e| e.id).collect();
            for e in &mut pasted {
                // A parent left behind in the other project is not here.
                e.parent = e.parent.filter(|p| ids.contains(p));
            }
            for m in clip.media {
                if !target.media.iter().any(|t| t.uri == m.uri) {
                    target.media.push(m);
                }
            }
            target.elements.extend(pasted);
        }
        Op::PasteStyle { path, xml, parts } => {
            let from = read_clip(xml)?.elements.into_iter().next().ok_or("nothing copied")?;
            let e = element(scene, path)?;
            for part in parts {
                match part.as_str() {
                    // Jry/nfj:209-233: a media fill (an image or video layer) carries its
                    // file to shapes and text; an intrinsic fill only goes to drawings and groups.
                    "color_fill" if has_fill(&e.kind) => {
                        let media = |k: &ElementKind| matches!(k, ElementKind::Shape { .. } | ElementKind::Text(_));
                        let intrinsic = |k: &ElementKind| matches!(k, ElementKind::Drawing(_) | ElementKind::Nested { .. });
                        let (to_media, from_media) = (media(&e.kind), media(&from.kind));
                        let (copy, with_media) = match from.fill_type {
                            FillType::Media => (to_media, true),
                            FillType::Intrinsic => (intrinsic(&e.kind), false),
                            _ => (true, to_media && from_media),
                        };
                        if copy {
                            (e.fill_color, e.gradient, e.fill_type) =
                                (from.fill_color.clone(), from.gradient.clone(), from.fill_type);
                            if with_media {
                                (e.fill_image, e.fill_video) = (from.fill_image.clone(), from.fill_video.clone());
                            }
                        }
                    }
                    "color_fill" => {}
                    "border_shadow" => {
                        (e.borders, e.stroke, e.shadow) = (from.borders.clone(), from.stroke.clone(), from.shadow.clone());
                    }
                    "blending_opacity" => {
                        (e.blending, e.transform.opacity) = (from.blending.clone(), from.transform.opacity.clone());
                    }
                    "transform" => {
                        let opacity = e.transform.opacity.clone();
                        e.transform = Transform { opacity, ..from.transform.clone() };
                    }
                    "text" => {
                        if let (ElementKind::Text(to), ElementKind::Text(t)) = (&mut e.kind, &from.kind) {
                            // Style only: the words stay.
                            let content = std::mem::take(&mut to.content);
                            *to = Text { content, ..t.clone() };
                        }
                    }
                    "volume" => e.gain = from.gain.clone(),
                    "effects" => e.effects = from.effects.clone(),
                    "speed" => e.speed_map = from.speed_map.clone(),
                    other => return Err(format!("unknown style part `{other}`")),
                }
            }
        }
        Op::SetBlending { path, mode } => {
            if !scene::BLEND_MODES.contains(&mode.as_str()) {
                return Err(format!("unknown blend mode `{mode}`"));
            }
            element(scene, path)?.blending = mode.clone();
        }
        Op::SetLockAspect { path, lock } => element(scene, path)?.transform.lock_aspect_ratio = *lock,
        Op::ResetTransform { path, part } => {
            let parent = &path[..path.len().saturating_sub(1)];
            let middle = {
                let holder = layers(scene, parent)?;
                [holder.width as f32 / 2.0, holder.height as f32 / 2.0, 0.0]
            };
            let t = &mut element(scene, path)?.transform;
            match part.as_str() {
                "location" => t.location = Keyable::constant(middle),
                "pivot" => t.pivot = Keyable::constant([0.0; 2]),
                "rotation" => t.rotation = Keyable::constant(0.0),
                "scale" => t.scale = Keyable::constant([1.0; 2]),
                "skew" => t.skew = Keyable::constant([0.0; 2]),
                "transform" => *t = Transform { location: t.location.clone(), ..Transform::default() },
                _ => return Err(format!("unknown transform part `{part}`")),
            }
        }
        Op::Translate { path, by } => {
            if !by.iter().all(|v| v.is_finite()) {
                return Err("translate needs finite numbers".into());
            }
            for k in &mut element(scene, path)?.transform.location.keyframes {
                for (v, d) in k.value.iter_mut().zip(by) {
                    *v += d;
                }
            }
        }
        Op::SetValue { path, prop, value, at } => {
            let e = element(scene, path)?;
            on_prop!(e, prop, k => set_value(k, prop, value, *at))?;
        }
        Op::SetKeyed { path, prop, keyed, at } => {
            let e = element(scene, path)?;
            on_prop!(e, prop, k => set_keyed(k, *keyed, *at))?;
        }
        Op::RemoveKeyframe { path, prop, index } => {
            let e = element(scene, path)?;
            on_prop!(e, prop, k => remove_keyframe(k, *index))?;
        }
        Op::SetEasing { path, prop, index, easing } => {
            let e = element(scene, path)?;
            on_prop!(e, prop, k => set_easing(k, *index, easing))?;
        }
    }
    Ok(())
}

/// Adds the `params` missing from `props` and sets the selectors and switches; see `SetEffect`.
fn set_params(props: &mut Vec<Property>, params: &[EffectParam]) -> R<()> {
    for p in params {
        let new = p.to_property()?;
        match props.iter_mut().find(|q| q.name == p.name) {
            None => props.push(new),
            Some(q) if matches!(q.value, PropValue::Int(_) | PropValue::Bool(_)) => *q = new,
            Some(_) => {}
        }
    }
    Ok(())
}

/// AM's hasFillColor: every type but audio, camera and null objects.
fn has_fill(k: &ElementKind) -> bool {
    !matches!(k, ElementKind::Audio | ElementKind::Camera(_) | ElementKind::NullObject)
}

/// The layer at `path` as a small project of its own, for [`Op::Paste`] and [`Op::PasteStyle`];
/// it keeps the media list, so pasting into another project finds the files.
pub fn copy_xml(scene: &Scene, path: &[i64]) -> R<String> {
    copy_layers_xml(scene, &[path.to_vec()])
}

/// AM's Copy Layers (ik action_copy_element): the layers at `paths`, in the order of the list
/// holding them, as one clip; a parent link to a layer not copied is dropped on paste.
pub fn copy_layers_xml(scene: &Scene, paths: &[Vec<i64>]) -> R<String> {
    let mut copy = scene.clone();
    let mut picked = Vec::new();
    for path in paths {
        let (list, i) = find(&mut copy, path)?;
        picked.push((i, list[i].clone()));
    }
    if picked.is_empty() {
        return Err("nothing to copy".into());
    }
    picked.sort_by_key(|(i, _)| *i);
    let media = copy.media.clone();
    let elements = picked.into_iter().map(|(_, e)| e).collect();
    Ok(write::write_project(&Scene { elements, media, ..Scene { title: "clip".into(), ..scene.clone() } }))
}

fn read_clip(xml: &str) -> R<Scene> {
    let doc = crate::Document::parse(xml.as_bytes()).map_err(|e| format!("not a copied layer: {e}"))?;
    Ok(read_project(&doc).map_err(|e| format!("not a copied layer: {}", e.message))?.0)
}

/// Gives `list` and every layer inside it new ids after `next`, and moves parent links along.
fn reid(list: &mut [SceneElement], next: &mut i64) {
    let mut map = std::collections::HashMap::new();
    for e in list.iter_mut() {
        *next += 1;
        map.insert(e.id, *next);
        e.id = *next;
        if let ElementKind::Nested { scene, .. } = &mut e.kind {
            reid(&mut scene.elements, next);
        }
    }
    for e in list.iter_mut() {
        e.parent = e.parent.map(|p| map.get(&p).copied().unwrap_or(p));
    }
}

/// `TrimmingKt.trimStart`: keyframe times are fractions of the layer's span, so they are
/// rescaled to stay where they were on the timeline.
fn trim_start(e: &mut SceneElement, ms: i32) -> R<()> {
    if ms <= e.start_time || ((e.end_time - ms) as f32) < 1.0 {
        return Err(format!("{ms} ms is not inside the layer"));
    }
    retrim_start(e, ms);
    Ok(())
}

fn retrim_start(e: &mut SceneElement, ms: i32) {
    let (span, rest) = ((e.end_time - e.start_time) as f32, (e.end_time - ms) as f32);
    let shift = (e.start_time - ms) as f32 / rest;
    retime(e, &|t| t * span / rest + shift);
    if has_media(e) {
        e.in_time = media_ms(e, ms);
    }
    e.start_time = ms;
}

/// The start grip: [`trim_start`]'s math, which AM's timeline also applies to a longer layer.
fn drag_start(e: &mut SceneElement, ms: i32) -> R<()> {
    if ms >= e.end_time {
        return Err("the layer must stay at least 1 ms long".into());
    }
    if ms != e.start_time {
        retrim_start(e, ms);
    }
    Ok(())
}

/// The end grip: [`trim_end`]'s math, for a shorter or longer layer.
fn drag_end(e: &mut SceneElement, ms: i32) -> R<()> {
    if ms <= e.start_time {
        return Err("the layer must stay at least 1 ms long".into());
    }
    if ms != e.end_time {
        retrim_end(e, ms);
    }
    Ok(())
}

/// `TrimmingKt.trimEnd`.
fn trim_end(e: &mut SceneElement, ms: i32) -> R<()> {
    if ms >= e.end_time || ((ms - e.start_time) as f32) < 1.0 {
        return Err(format!("{ms} ms is not inside the layer"));
    }
    retrim_end(e, ms);
    Ok(())
}

fn retrim_end(e: &mut SceneElement, ms: i32) {
    let (span, kept) = ((e.end_time - e.start_time) as f32, (ms - e.start_time) as f32);
    retime(e, &|t| t * span / kept);
    if has_media(e) {
        e.out_time = media_ms(e, ms);
    }
    e.end_time = ms;
}

/// `recomputeInTime` and `recomputeOutTime`: the media time at timeline time `ms`. AM integrates
/// the speed map; a constant speed is that product.
// shortcut: uses the first speed value; integrate the map if keyframed speed is ever edited.
fn media_ms(e: &SceneElement, ms: i32) -> i32 {
    let speed = e.speed_map.keyframes.first().map_or(1.0, |k| k.value);
    e.in_time + ((ms - e.start_time) as f32 * speed).round() as i32
}

/// Layers that play media, the only ones exports show with `inTime` and `outTime`.
// shortcut: AM recomputes them on every layer; whether it writes them for plain shapes is untested.
fn has_media(e: &SceneElement) -> bool {
    e.fill_video.is_some() || e.src.is_some() || matches!(e.kind, ElementKind::Audio)
}

/// `copyAdjustingKeyframeTiming`: maps the time of every keyframe the layer itself holds.
fn retime(e: &mut SceneElement, f: &dyn Fn(f32) -> f32) {
    fn k<T>(k: &mut Keyable<T>, f: &dyn Fn(f32) -> f32) {
        if k.keyed {
            for kf in &mut k.keyframes {
                kf.t = f(kf.t);
            }
        }
    }
    fn props(ps: &mut [Property], f: &dyn Fn(f32) -> f32) {
        for p in ps {
            match &mut p.value {
                PropValue::Float(v) => k(v, f),
                PropValue::Color(v) => k(v, f),
                PropValue::Vec2(v) => k(v, f),
                PropValue::Vec3(v) => k(v, f),
                PropValue::Vec4(v) | PropValue::Quat(v) => k(v, f),
                PropValue::Int(_) | PropValue::Bool(_) | PropValue::Uri(_) | PropValue::String(_) => {}
            }
        }
    }
    let t = &mut e.transform;
    k(&mut t.location, f);
    k(&mut t.pivot, f);
    k(&mut t.scale, f);
    k(&mut t.skew, f);
    k(&mut t.rotation, f);
    k(&mut t.opacity, f);
    k(&mut e.fill_color, f);
    k(&mut e.gain, f);
    k(&mut e.speed_map, f);
    for fx in &mut e.effects {
        props(&mut fx.properties, f);
    }
    for d in e.borders.iter_mut().chain(e.stroke.as_mut()).chain(e.shadow.as_mut()) {
        k(&mut d.color, f);
        k(&mut d.opacity, f);
        k(&mut d.size, f);
        k(&mut d.hardness, f);
        k(&mut d.offset, f);
    }
    match &mut e.kind {
        ElementKind::Shape { properties, path, .. } => {
            props(properties, f);
            for knot in path.iter_mut().flat_map(|c| &mut c.knots) {
                k(&mut knot.p, f);
                knot.handle_in.as_mut().map(|h| k(h, f));
                knot.handle_out.as_mut().map(|h| k(h, f));
            }
        }
        ElementKind::Nested { properties, .. } => props(properties, f),
        ElementKind::Camera(c) => {
            for v in [&mut c.fov, &mut c.blur_strength, &mut c.depth_of_field, &mut c.focus_distance, &mut c.fog_near, &mut c.fog_far] {
                k(v, f);
            }
            k(&mut c.fog_color, f);
        }
        ElementKind::Drawing(_) | ElementKind::Text(_) | ElementKind::Audio | ElementKind::NullObject => {}
    }
}

/// Adds `uri` to the project's media list unless it is there already.
#[allow(clippy::too_many_arguments)]
fn list_media(scene: &mut Scene, uri: &str, filename: &str, mime: &str, width: i32, height: i32, duration: Option<i32>, size: i64) {
    if scene.media.iter().any(|m| m.uri == uri) {
        return;
    }
    scene.media.push(Media {
        uri: uri.to_string(),
        filename: Some(filename.to_string()),
        title: Some(filename.to_string()),
        mime: Some(mime.to_string()),
        duration_us: duration.map_or(-1, |d| d as i64 * 1000),
        size,
        fphs: -1,
        sig: None,
        orientation: 0,
        info_updated: 0,
        width,
        height,
    });
}

/// The ops one multi-select time bar button makes for layers given as (path, start, end) ms,
/// bottom first, with the playhead at `now` in the frame `frame_start`..`frame_end`.
pub fn time_ops(sel: &[(Vec<i64>, i32, i32)], action: &str, now: i32, frame_start: i32, frame_end: i32) -> Vec<Op> {
    let span = |p: &Vec<i64>, start: i32, s: i32, e: i32| Op::SetTiming { path: p.clone(), start_ms: start, end_ms: start + e - s };
    let mut ops = Vec::new();
    match action {
        "expand_start" => ops.extend(
            sel.iter().filter(|(_, s, e)| e - frame_start > 1 && *s != frame_start).map(|(p, ..)| Op::DragTrim {
                path: p.clone(),
                end: false,
                ms: frame_start,
            }),
        ),
        "expand_end" => ops.extend(
            sel.iter().filter(|(_, s, e)| frame_end - s > 1 && *e != frame_end).map(|(p, ..)| Op::DragTrim {
                path: p.clone(),
                end: true,
                ms: frame_end,
            }),
        ),
        "move_left" => ops.extend(sel.iter().filter(|(_, s, _)| *s != now).map(|(p, s, e)| span(p, now, *s, *e))),
        "move_right" => ops.extend(sel.iter().filter(|(_, _, e)| *e != now).map(|(p, s, e)| span(p, now - (e - s), *s, *e))),
        "trim_start" => ops.extend(
            sel.iter().filter(|(_, s, e)| *s < frame_start && *e > frame_start).map(|(p, ..)| Op::TrimStart { path: p.clone(), ms: frame_start }),
        ),
        "trim_end" => ops.extend(
            sel.iter().filter(|(_, s, e)| *e > frame_end && *s < frame_end).map(|(p, ..)| Op::TrimEnd { path: p.clone(), ms: frame_end }),
        ),
        "split" => ops.extend(
            sel.iter().filter(|(_, s, e)| *s < frame_start && *e > frame_end).map(|(p, ..)| Op::Split { path: p.clone(), ms: frame_start }),
        ),
        "align_start" if sel.len() >= 2 => {
            let first = sel.iter().map(|l| l.1).min().unwrap_or(0);
            ops.extend(sel.iter().filter(|(_, s, _)| *s != first).map(|(p, s, e)| span(p, first, *s, *e)));
        }
        "align_end" if sel.len() >= 2 => {
            let last = sel.iter().map(|l| l.2).max().unwrap_or(0);
            ops.extend(sel.iter().filter(|(_, _, e)| *e != last).map(|(p, s, e)| span(p, last - (e - s), *s, *e)));
        }
        "distribute_time" if sel.len() >= 3 => {
            let mut sorted: Vec<_> = sel.iter().collect();
            sorted.sort_by_key(|l| l.1);
            let (from, to, n) = (sorted[0].1, sorted[sorted.len() - 1].1, sorted.len() as i32 - 1);
            for (i, (p, s, e)) in sorted.iter().enumerate().take(sorted.len() - 1).skip(1) {
                let at = from + (to - from) * i as i32 / n;
                if at != *s {
                    ops.push(span(p, at, *s, *e));
                }
            }
        }
        _ => {}
    }
    ops
}

/// [`Op::TimeAction`]'s ops, from the layers' spans in `scene`; empty for any other op.
fn time_action_ops(scene: &Scene, op: &Op) -> R<Vec<Op>> {
    let Op::TimeAction { paths, action, now, frame_start, frame_end } = op else { return Ok(Vec::new()) };
    let spans = paths
        .iter()
        .map(|p| element_at(scene, p).map(|e| (p.clone(), e.start_time, e.end_time)).ok_or(format!("no layer {p:?}")))
        .collect::<R<Vec<_>>>()?;
    Ok(time_ops(&spans, action, *now, *frame_start, *frame_end))
}

/// One layer for [`align_ops`]: its bounds (none for audio, nulls and cameras) and location.
pub struct AlignItem {
    pub path: Vec<i64>,
    pub bounds: Option<[f32; 4]>,
    pub location: [f32; 2],
}

/// The ops one align page button makes (ik `action_align_*` and `action_distribute_*`): every
/// location keyframe moves by the same delta. Layers without bounds are left out; too few
/// layers make no ops.
pub fn align_ops(all: &[AlignItem], action: &str) -> Vec<Op> {
    let sel: Vec<(&AlignItem, [f32; 4])> = all.iter().filter_map(|a| Some((a, a.bounds?))).collect();
    if sel.len() < 2 {
        return Vec::new();
    }
    let min = |i: usize| sel.iter().map(|s| s.1[i]).fold(f32::INFINITY, f32::min);
    let max = |i: usize| sel.iter().map(|s| s.1[i]).fold(f32::NEG_INFINITY, f32::max);
    let mut moves: Vec<(&AlignItem, f32, f32)> = Vec::new();
    match action {
        "left" => moves.extend(sel.iter().map(|(a, b)| (*a, min(0) - b[0], 0.0))),
        "right" => moves.extend(sel.iter().map(|(a, b)| (*a, max(2) - b[2], 0.0))),
        "top" => moves.extend(sel.iter().map(|(a, b)| (*a, 0.0, min(1) - b[1]))),
        "bottom" => moves.extend(sel.iter().map(|(a, b)| (*a, 0.0, max(3) - b[3]))),
        "hcenter" => {
            let c = (min(0) + max(2)) / 2.0;
            moves.extend(sel.iter().map(|(a, b)| (*a, c - (b[0] + b[2]) / 2.0, 0.0)));
        }
        // AM's quirk (ik:738-765): the left-most location is the anchor, and the others take
        // its location's y, not a bounds middle.
        "vcenter" => {
            let anchor = sel.iter().map(|s| s.0).reduce(|a, b| if b.location[0] < a.location[0] { b } else { a }).unwrap();
            moves.extend(sel.iter().map(|(a, _)| (*a, 0.0, anchor.location[1] - a.location[1])));
        }
        "hdistribute" | "vdistribute" if sel.len() >= 3 => {
            let k = usize::from(action == "vdistribute");
            let mut sorted: Vec<&AlignItem> = sel.iter().map(|s| s.0).collect();
            sorted.sort_by(|a, b| a.location[k].total_cmp(&b.location[k]));
            let (from, to, n) = (sorted[0].location[k], sorted[sorted.len() - 1].location[k], (sorted.len() - 1) as f32);
            for (i, a) in sorted.iter().enumerate().take(sorted.len() - 1).skip(1) {
                let d = from + (to - from) * i as f32 / n - a.location[k];
                moves.push((a, if k == 0 { d } else { 0.0 }, if k == 1 { d } else { 0.0 }));
            }
        }
        _ => {}
    }
    moves
        .into_iter()
        .filter(|(_, dx, dy)| *dx != 0.0 || *dy != 0.0)
        .map(|(a, dx, dy)| Op::Translate { path: a.path.clone(), by: [dx, dy, 0.0] })
        .collect()
}

/// A scene's bookmark times in ms, ascending, each once.
pub fn bookmarks(scene: &Scene) -> Vec<i32> {
    let mut t: Vec<i32> = scene.bookmarks.iter().map(|b| b.0).collect();
    t.sort_unstable();
    t.dedup();
    t
}

/// The layer tree for the app's editor, top layer first in each list, with the editable values
/// as they are at `t_ms` on the main timeline. Each layer has `path`, `id`, `label`, `kind`,
/// `hidden`, `start_ms`, `end_ms`, `blending`, `children` (groups only) and `props`: for each
/// [`Prop`] it has, `value`, `keyed` and `keys` (`t`, `easing` and `value` of every keyframe).
pub fn outline(scene: &Scene, t_ms: f64) -> Value {
    fn prop<T: Floats>(k: &Keyable<T>, t: f32) -> Value {
        let keys: Vec<Value> =
            k.keyframes.iter().map(|f| json!({ "t": f.t, "easing": write::easing(&f.easing), "value": f.value.to_floats() })).collect();
        json!({ "value": k.value_at(t).to_floats(), "keyed": k.keyed, "keys": if k.keyed { keys } else { Vec::new() } })
    }
    fn layers(scene: &Scene, parent: &[i64], t_ms: f64) -> Vec<Value> {
        scene
            .elements
            .iter()
            .rev()
            .map(|e| {
                let path: Vec<i64> = parent.iter().copied().chain([e.id]).collect();
                let span = (e.end_time - e.start_time).max(1) as f64;
                let t = ((t_ms - e.start_time as f64) / span) as f32;
                let (kind, visual) = match &e.kind {
                    ElementKind::Shape { .. } => ("shape", true),
                    ElementKind::Drawing(_) => ("drawing", true),
                    ElementKind::Text(_) => ("text", true),
                    ElementKind::Nested { .. } => ("group", true),
                    ElementKind::Audio => ("audio", false),
                    ElementKind::Camera(_) => ("camera", false),
                    ElementKind::NullObject => ("null", false),
                };
                let mut props = serde_json::Map::new();
                if kind != "audio" {
                    let tr = &e.transform;
                    props.insert("location".into(), prop(&tr.location, t));
                    props.insert("pivot".into(), prop(&tr.pivot, t));
                    props.insert("scale".into(), prop(&tr.scale, t));
                    props.insert("skew".into(), prop(&tr.skew, t));
                    props.insert("rotation".into(), prop(&tr.rotation, t));
                    props.insert("opacity".into(), prop(&tr.opacity, t));
                }
                if visual {
                    props.insert("fill_color".into(), prop(&e.fill_color, t));
                }
                let g = &e.gradient;
                let fill = json!({
                    "type": match e.fill_type {
                        FillType::None => "none",
                        FillType::Color => "color",
                        FillType::Gradient => "gradient",
                        FillType::Media => "media",
                        FillType::Intrinsic => "intrinsic",
                    },
                    "gradient": {
                        "kind": match g.kind {
                            GradientType::Linear => "linear",
                            GradientType::Radial => "radial",
                            GradientType::Sweep => "sweep",
                        },
                        "start_color": g.start_color.to_floats(),
                        "end_color": g.end_color.to_floats(),
                        "start": g.start,
                        "end": g.end,
                    },
                    "media_mode": match e.media_fill_mode {
                        MediaFillMode::Fill => "fill",
                        MediaFillMode::Fit => "fit",
                        MediaFillMode::Stretch => "stretch",
                    },
                    "media": e.fill_image.as_ref().or(e.fill_video.as_ref()),
                    // `renderMediaFill`: the image wins over the video.
                    "media_video": e.fill_image.is_none() && e.fill_video.is_some(),
                });
                props.insert("speed".into(), prop(&e.speed_map, t));
                if kind == "audio" || e.fill_video.is_some() {
                    props.insert("gain".into(), prop(&e.gain, t));
                }
                let mut edges = serde_json::Map::new();
                if matches!(e.kind, ElementKind::Shape { .. }) {
                    let d = e.stroke.clone().unwrap_or_else(|| EdgeDecoration::default_for(EdgeKind::PathStroke, Direction::Centered));
                    props.insert("stroke.color".into(), prop(&d.color, t));
                    props.insert("stroke.size".into(), prop(&d.size, t));
                    edges.insert(
                        "stroke".into(),
                        json!({ "enabled": d.enabled, "cap": d.cap, "join": d.join, "start": d.start, "end": d.end, "end_size": d.end_size }),
                    );
                }
                if visual {
                    let d = e.shadow.clone().unwrap_or_else(|| EdgeDecoration::default_for(EdgeKind::Shadow, Direction::Outside));
                    props.insert("shadow.color".into(), prop(&d.color, t));
                    props.insert("shadow.size".into(), prop(&d.size, t));
                    props.insert("shadow.opacity".into(), prop(&d.opacity, t));
                    props.insert("shadow.offset".into(), prop(&d.offset, t));
                    edges.insert("shadow".into(), json!({ "enabled": d.enabled }));
                    let mut borders = Vec::new();
                    for (i, b) in e.borders.iter().enumerate() {
                        props.insert(format!("border.{i}.color"), prop(&b.color, t));
                        props.insert(format!("border.{i}.size"), prop(&b.size, t));
                        let direction = match b.direction {
                            Direction::Inside => "inside",
                            Direction::Centered => "centered",
                            Direction::Outside => "outside",
                        };
                        borders.push(json!({ "enabled": b.enabled, "direction": direction }));
                    }
                    edges.insert("borders".into(), borders.into());
                }
                let params = |list: &[Property], prefix: &str| -> serde_json::Map<String, Value> {
                    list.iter()
                        .filter_map(|p| {
                            let fixed = |n: f32| json!({ "value": [n], "keyed": false, "keys": [] });
                            let v = match &p.value {
                                PropValue::Float(k) => prop(k, t),
                                PropValue::Color(k) => prop(k, t),
                                PropValue::Vec2(k) => prop(k, t),
                                PropValue::Vec3(k) => prop(k, t),
                                PropValue::Vec4(k) | PropValue::Quat(k) => prop(k, t),
                                PropValue::Int(n) => fixed(*n as f32),
                                PropValue::Bool(b) => fixed(if *b { 1.0 } else { 0.0 }),
                                PropValue::Uri(_) | PropValue::String(_) => return None,
                            };
                            Some((format!("{prefix}{}", p.name), v))
                        })
                        .collect()
                };
                let effects: Vec<Value> = e
                    .effects
                    .iter()
                    .map(|fx| json!({ "id": fx.id, "hidden": fx.hidden, "props": params(&fx.properties, "") }))
                    .collect();
                if let ElementKind::Shape { live: Some(_), properties, .. } = &e.kind {
                    props.extend(params(properties, "shape."));
                }
                let mut v = json!({
                    "path": path,
                    "id": e.id,
                    "label": e.label,
                    "kind": kind,
                    "hidden": e.hidden,
                    "start_ms": e.start_time,
                    "end_ms": e.end_time,
                    "blending": e.blending,
                    "lock_aspect": e.transform.lock_aspect_ratio,
                    "props": props,
                    "edges": edges,
                    "fill": fill,
                    "effects": effects,
                    "parent": e.parent,
                    "tag": e.tag,
                    "clipping_mask": e.clipping_mask,
                    "src": e.src,
                    "in_ms": e.in_time,
                    "out_ms": e.out_time,
                });
                if let ElementKind::Camera(c) = &e.kind {
                    for (k, kf) in [
                        ("fov", &c.fov),
                        ("focus_distance", &c.focus_distance),
                        ("depth_of_field", &c.depth_of_field),
                        ("blur_strength", &c.blur_strength),
                        ("fog_near", &c.fog_near),
                        ("fog_far", &c.fog_far),
                    ] {
                        v["props"][format!("camera.{k}")] = prop(kf, t);
                    }
                    v["props"]["camera.fog_color"] = prop(&c.fog_color, t);
                    v["camera"] = json!({ "orthographic": c.orthographic, "focus_blur": c.focus_blur, "fog": c.fog });
                }
                if let ElementKind::Shape { live, path, .. } = &e.kind {
                    v["live"] = live.is_some().into();
                    v["shape"] = live.clone().into();
                    if live.is_none() {
                        let side = |h: &Option<Keyable<Vec2>>| h.as_ref().map_or(Value::Null, |h| prop(h, t));
                        v["outline"] = path
                            .iter()
                            .map(|c| {
                                let knots: Vec<Value> =
                                    c.knots.iter().map(|k| json!({ "p": prop(&k.p, t), "in": side(&k.handle_in), "out": side(&k.handle_out) })).collect();
                                json!({ "closed": c.closed, "exclude": c.exclude, "knots": knots })
                            })
                            .collect::<Vec<_>>()
                            .into();
                    }
                }
                if let ElementKind::Drawing(strokes) = &e.kind {
                    v["strokes"] = strokes.len().into();
                }
                if let ElementKind::Text(t) = &e.kind {
                    let align = match t.align {
                        Align::Left | Align::Justify => "left",
                        Align::Center => "center",
                        Align::Right => "right",
                    };
                    v["text"] = json!({ "content": t.content, "size": t.size, "align": align, "font": t.font });
                }
                if let ElementKind::Nested { scene, .. } = &e.kind {
                    // shortcut: group children are timed as if the group starts its scene at its start
                    // time; retiming (stretch, loop) is ignored for these displayed values.
                    v["children"] = layers(scene, &path, t_ms - e.start_time as f64).into();
                    v["bookmarks"] = bookmarks(scene).into();
                    v["thumbnail_ms"] = scene.thumbnail_time.into();
                    v["retime"] = json!([scene.retime_in, scene.retime_out]);
                    v["scene_size"] = json!([scene.width, scene.height]);
                }
                v
            })
            .collect()
    }
    json!(layers(scene, &[], t_ms))
}

/// A layer with AM's defaults for every common part.
/// A new layer's span when the caller gives one; the end must come after the start.
fn timed(e: &mut SceneElement, start: Option<i32>, end: Option<i32>) -> R<()> {
    let (s, t) = (start.unwrap_or(e.start_time), end.unwrap_or(e.end_time));
    if s < 0 || t <= s {
        return Err(format!("bad span {s}..{t}"));
    }
    (e.start_time, e.end_time) = (s, t);
    Ok(())
}

fn new_layer(id: i64, label: &str, end_time: i32) -> SceneElement {
    SceneElement {
        id,
        tag: None,
        label: label.to_owned(),
        hidden: false,
        start_time: 0,
        end_time,
        clipping_mask: false,
        fill_type: FillType::Color,
        blending: "normal".into(),
        fill_image: None,
        fill_video: None,
        src: None,
        in_time: 0,
        out_time: i32::MAX,
        looped: false,
        media_fill_mode: MediaFillMode::Fill,
        parent: None,
        template_pp_id: None,
        preset_id: None,
        transform: Transform::default(),
        fill_color: Keyable::constant(Color::WHITE),
        gradient: Gradient::default(),
        effects: Vec::new(),
        gain: Keyable::constant(1.0),
        speed_map: Keyable::constant(1.0),
        borders: Vec::new(),
        stroke: None,
        shadow: None,
        kind: ElementKind::NullObject,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn moves(ops: Vec<Op>) -> Vec<(i64, [f32; 3])> {
        ops.into_iter()
            .map(|o| match o {
                Op::Translate { path, by } => (path[0], by),
                o => panic!("{o:?}"),
            })
            .collect()
    }

    fn item(id: i64, bounds: [f32; 4], location: [f32; 2]) -> AlignItem {
        AlignItem { path: vec![id], bounds: Some(bounds), location }
    }

    #[test]
    fn align_ops_follow_the_selection_and_ams_quirks() {
        let a = || item(1, [0.0, 0.0, 10.0, 10.0], [5.0, 5.0]);
        let b = || item(2, [20.0, 40.0, 40.0, 60.0], [30.0, 50.0]);
        let c = || item(3, [100.0, 10.0, 110.0, 20.0], [105.0, 15.0]);
        assert_eq!(moves(align_ops(&[a(), b()], "left")), [(2, [-20.0, 0.0, 0.0])]);
        assert_eq!(moves(align_ops(&[a(), b()], "bottom")), [(1, [0.0, 50.0, 0.0])]);
        // Centers move every layer to the middle of the selection's span: 0..40 -> 20.
        assert_eq!(moves(align_ops(&[a(), b()], "hcenter")), [(1, [15.0, 0.0, 0.0]), (2, [-10.0, 0.0, 0.0])]);
        assert!(align_ops(&[a()], "left").is_empty(), "needs two");
        // vcenter: the left-most location is the anchor.
        assert_eq!(moves(align_ops(&[b(), c(), a()], "vcenter")), [(2, [0.0, -45.0, 0.0]), (3, [0.0, -10.0, 0.0])]);
        assert_eq!(moves(align_ops(&[c(), a(), b()], "hdistribute")), [(2, [25.0, 0.0, 0.0])]);
        assert!(align_ops(&[a(), b()], "hdistribute").is_empty(), "needs three");
        // A layer without bounds (audio, null, camera) is left out.
        let audio = AlignItem { path: vec![4], bounds: None, location: [0.0, 0.0] };
        assert!(align_ops(&[a(), audio], "left").is_empty());
    }

    #[test]
    fn time_ops_align_distribute_move_and_trim() {
        let (x, y, z) = ((vec![1], 1000, 2000), (vec![2], 3000, 5000), (vec![3], 2500, 3000));
        let timing = |p: i64, s: i32, e: i32| Op::SetTiming { path: vec![p], start_ms: s, end_ms: e };
        let sel = [x.clone(), y.clone()];
        assert_eq!(time_ops(&sel, "align_start", 0, 0, 0), [timing(2, 1000, 3000)]);
        assert_eq!(time_ops(&sel, "align_end", 0, 0, 0), [timing(1, 4000, 5000)]);
        assert_eq!(time_ops(&sel, "move_left", 600, 600, 632), [timing(1, 600, 1600), timing(2, 600, 2600)]);
        assert_eq!(time_ops(&sel, "trim_start", 1500, 1500, 1532), [Op::TrimStart { path: vec![1], ms: 1500 }]);
        assert_eq!(
            time_ops(&sel, "expand_start", 500, 500, 532),
            [Op::DragTrim { path: vec![1], end: false, ms: 500 }, Op::DragTrim { path: vec![2], end: false, ms: 500 }]
        );
        assert_eq!(time_ops(&[y, x, z], "distribute_time", 0, 0, 0), [timing(3, 2000, 2500)]);
    }

    #[test]
    fn time_action_applies_its_ops_as_one_edit() {
        let mut p = project();
        p.apply(&op(r#"{"op":"time_action","paths":[[7]],"action":"move_left","now":500,"frame_start":500,"frame_end":532}"#)).unwrap();
        let g = &p.scene.elements[0];
        assert_eq!((g.start_time, g.end_time), (500, 2500));
        // Moving it where it already is changes nothing and leaves no undo step.
        let undo = p.undo.len();
        p.apply(&op(r#"{"op":"time_action","paths":[[7]],"action":"move_left","now":500,"frame_start":500,"frame_end":532}"#)).unwrap();
        assert_eq!(p.undo.len(), undo);
        assert!(p.apply(&op(r#"{"op":"align","paths":[[7]],"action":"left","ms":0}"#)).is_err());
    }

    fn op(json: &str) -> Op {
        serde_json::from_str(json).unwrap()
    }

    fn project() -> Project {
        let mut scene = Scene { width: 1000, height: 500, ..Scene::default() };
        let mut group = new_layer(7, "group", 2000);
        let mut inner = Scene::default();
        inner.elements.push(new_layer(3, "inner", 1000));
        group.kind = ElementKind::Nested { link: None, properties: Vec::new(), scene: Box::new(inner) };
        scene.elements.push(group);
        Project::new(scene)
    }

    #[test]
    fn speed_sets_the_length_and_retime_scales_the_speed() {
        let mut p = project();
        let span = |p: &Project| (p.scene.elements[0].start_time, p.scene.elements[0].end_time, p.scene.elements[0].speed_map.keyframes[0].value);
        // Each drag step starts from the touch-down state, 1x over 2000 ms.
        p.apply(&op(r#"{"op":"set_speed","path":[7],"speed":4,"from":[1,2000]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_speed","path":[7],"speed":0.5,"from":[1,2000]}"#)).unwrap();
        assert_eq!(span(&p), (0, 4000, 0.5));
        p.apply(&op(r#"{"op":"retime","path":[7],"end":true,"ms":2000}"#)).unwrap();
        assert_eq!(span(&p), (0, 2000, 1.0));
        p.apply(&op(r#"{"op":"retime","path":[7],"end":false,"ms":1000}"#)).unwrap();
        assert_eq!(span(&p), (1000, 2000, 2.0));
        p.apply(&op(r#"{"op":"retime","path":[7],"end":false,"ms":2000}"#)).unwrap();
        assert_eq!(span(&p), (1000, 2000, 2.0), "no length left");
        assert!(p.apply(&op(r#"{"op":"set_speed","path":[7],"speed":0,"from":[1,2000]}"#)).is_err());
    }

    #[test]
    fn transform_resets_translate_and_batches_share_one_undo_step() {
        let mut p = project();
        let loc = |p: &Project| p.scene.elements[0].transform.location.keyframes.iter().map(|k| k.value).collect::<Vec<_>>();
        p.apply(&op(r#"{"op":"set_keyed","path":[7],"prop":"location","keyed":true,"at":0.0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"location","value":[10,20,0],"at":0.5}"#)).unwrap();
        p.apply(&op(r#"{"op":"translate","path":[7],"by":[1,2,3]}"#)).unwrap();
        assert_eq!(loc(&p), [[1.0, 2.0, 3.0], [11.0, 22.0, 3.0]]);
        p.apply(&op(r#"{"op":"reset_transform","path":[7],"part":"location"}"#)).unwrap();
        assert_eq!((loc(&p), p.scene.elements[0].transform.location.keyed), (vec![[500.0, 250.0, 0.0]], false));
        p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"rotation","value":[30]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_lock_aspect","path":[7],"lock":false}"#)).unwrap();
        assert_eq!(outline(&p.scene, 0.0)[0]["lock_aspect"], json!(false));
        p.apply(&op(r#"{"op":"reset_transform","path":[7],"part":"transform"}"#)).unwrap();
        let t = &p.scene.elements[0].transform;
        assert_eq!((t.rotation.keyframes[0].value, t.lock_aspect_ratio, t.location.keyframes[0].value), (0.0, true, [500.0, 250.0, 0.0]));
        assert!(p.apply(&op(r#"{"op":"reset_transform","path":[7],"part":"nope"}"#)).is_err());
        // Three edits in a batch are one undo step.
        let before = p.scene.clone();
        p.batch(true);
        for x in [1, 2, 3] {
            p.apply(&op(&format!(r#"{{"op":"set_value","path":[7],"prop":"rotation","value":[{x}]}}"#))).unwrap();
        }
        p.batch(false);
        assert_eq!(p.scene.elements[0].transform.rotation.keyframes[0].value, 3.0);
        p.undo();
        assert_eq!(p.scene, before);
    }

    #[test]
    fn freehand_strokes_grow_while_drawn_and_round_trip() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_drawing","parent":[],"label":"Drawing","start_ms":100,"end_ms":2100}"#)).unwrap();
        let stroke = |i: usize, pts: &str| op(&format!(r#"{{"op":"draw_stroke","path":[8],"index":{i},"color":[0,0,1,1],"width":5,"tool":"brush","points":{pts}}}"#));
        p.apply(&stroke(0, "[[0,0,1]]")).unwrap();
        p.apply(&stroke(0, "[[0,0,1],[4,2,0.5]]")).unwrap();
        assert!(p.apply(&stroke(2, "[]")).is_err());
        assert_eq!(outline(&p.scene, 0.0)[0]["label"], "Drawing 1");
        assert_eq!(outline(&p.scene, 0.0)[0]["strokes"], 1);
        let xml = crate::model::write::write_project(&p.scene);
        let (back, _) = crate::model::read_project(&crate::Document::parse(xml.as_bytes()).unwrap()).unwrap();
        let ElementKind::Drawing(s) = &back.elements[1].kind else { panic!() };
        assert_eq!((s[0].tool, s[0].points.clone()), (DrawingTool::Brush, vec![[0.0, 0.0, 1.0], [4.0, 2.0, 0.5]]));
    }

    #[test]
    fn paths_are_drawn_knot_by_knot_and_keep_keyframes() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_path","parent":[],"label":"Shape","color":[0.5,0.5,0.5,1]}"#)).unwrap();
        assert_eq!(p.scene.elements[1].label, "Shape 1");
        let o = |p: &Project| outline(&p.scene, 0.0)[0]["outline"].clone();
        assert_eq!(o(&p), json!([{ "closed": false, "exclude": false, "knots": [] }]));
        let set = r#"{"op":"set_path","path":[8],"contours":[{"closed":true,"knots":[{"p":[0,0]},{"p":[10,0],"out":[1,1]},{"p":[10,10]}]}]}"#;
        p.apply(&op(set)).unwrap();
        p.apply(&op(r#"{"op":"set_keyed","path":[8],"prop":"knot.0.1.p","keyed":true,"at":0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"knot.0.1.p","value":[20,0],"at":1}"#)).unwrap();
        // Knot 1 keeps its keyframes through a restructure; the new knot is static, its handle gone.
        p.apply(&op(r#"{"op":"set_path","path":[8],"contours":[{"closed":false,"knots":[{"from":[0,1],"out":[]},{"from":[0,2]},{"p":[5,5]}]}]}"#)).unwrap();
        let k = &o(&p)[0]["knots"];
        assert_eq!((k[0]["p"]["keyed"].clone(), k[0]["out"].clone()), (json!(true), Value::Null));
        assert_eq!(outline(&p.scene, 1000.0)[0]["outline"][0]["knots"][0]["p"]["value"], json!([15.0, 0.0]));
        assert_eq!(k[2]["p"]["value"], json!([5.0, 5.0]));
        assert!(p.apply(&op(r#"{"op":"set_path","path":[8],"contours":[{"closed":false,"knots":[{}]}]}"#)).is_err());
        // An open static path survives a save and a read.
        p.apply(&op(r#"{"op":"set_path","path":[8],"contours":[{"closed":false,"knots":[{"p":[0,0]},{"p":[10,0]},{"p":[10,10]}]}]}"#)).unwrap();
        let xml = crate::model::write::write_project(&p.scene);
        let (back, _) = crate::model::read_project(&crate::Document::parse(xml.as_bytes()).unwrap()).unwrap();
        assert_eq!(outline(&back, 0.0)[0]["outline"], o(&p), "{xml}");
    }

    #[test]
    fn layers_are_added_moved_copied_and_removed_with_undo() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"box"}"#)).unwrap();
        let e = &p.scene.elements[1];
        assert_eq!((e.id, e.end_time, e.transform.location.keyframes[0].value), (8, 2000, [500.0, 250.0, 0.0]));
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"callout.roundrect","label":""}"#)).unwrap();
        assert_eq!(outline(&p.scene, 0.0)[0]["live"], json!(true));
        p.undo();
        p.apply(&op(r#"{"op":"duplicate","path":[8]}"#)).unwrap();
        p.apply(&op(r#"{"op":"move","path":[9],"index":0}"#)).unwrap();
        let ids: Vec<i64> = p.scene.elements.iter().map(|e| e.id).collect();
        assert_eq!(ids, [9, 7, 8]);
        p.apply(&op(r#"{"op":"set_label","path":[7,3],"label":"renamed"}"#)).unwrap();
        let ElementKind::Nested { scene, .. } = &p.scene.elements[1].kind else { panic!() };
        assert_eq!(scene.elements[0].label, "renamed");
        p.apply(&op(r#"{"op":"remove","path":[7]}"#)).unwrap();
        assert_eq!(p.scene.elements.len(), 2);

        for _ in 0..5 {
            assert!(p.undo());
        }
        assert!(!p.undo());
        assert_eq!(p.scene, project().scene);
        assert!(p.redo() && p.can_redo());
        assert_eq!(p.scene.elements.len(), 2);
        p.apply(&op(r#"{"op":"set_hidden","path":[8],"hidden":true}"#)).unwrap();
        assert!(!p.can_redo());
    }

    #[test]
    fn keyframes_are_set_toggled_removed_and_eased() {
        let mut p = project();
        let path = r#""path":[7],"prop":"opacity""#;
        p.apply(&op(&format!(r#"{{"op":"set_value",{path},"value":[0.5],"at":0.3}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_keyed",{path},"keyed":true,"at":0.0}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_value",{path},"value":[1.0],"at":1.0}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_value",{path},"value":[0.0],"at":0.5}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_value",{path},"value":[0.2],"at":0.50001}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_easing",{path},"index":1,"easing":"cubicBezier 0.42 0.0 0.58 1.0"}}"#)))
            .unwrap();
        let k = &p.scene.elements[0].transform.opacity;
        let keys: Vec<(f32, f32)> = k.keyframes.iter().map(|f| (f.t, f.value)).collect();
        assert_eq!(keys, [(0.0, 0.5), (0.5, 0.2), (1.0, 1.0)]);
        assert!(matches!(k.keyframes[1].easing, Easing::CubicBezier { .. }));

        p.apply(&op(&format!(r#"{{"op":"set_keyed",{path},"keyed":false,"at":0.5}}"#))).unwrap();
        let k = &p.scene.elements[0].transform.opacity;
        assert_eq!((k.keyed, k.keyframes.len(), k.keyframes[0].value), (false, 1, 0.2));

        p.undo();
        for i in [2, 1, 0] {
            p.apply(&op(&format!(r#"{{"op":"remove_keyframe",{path},"index":{i}}}"#))).unwrap();
        }
        let k = &p.scene.elements[0].transform.opacity;
        assert_eq!((k.keyed, k.keyframes[0].value), (false, 0.5));
    }

    #[test]
    fn outline_lists_layers_top_first_with_values_at_a_time() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"box"}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_keyed","path":[8],"prop":"rotation","keyed":true,"at":0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"rotation","value":[90],"at":1}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_easing","path":[8],"prop":"rotation","index":1,"easing":"step 1.0 0.0"}"#)).unwrap();
        let o = outline(&p.scene, 1000.0);
        assert_eq!(o[0]["label"], "box");
        assert_eq!(o[0]["props"]["fill_color"]["value"], json!([1.0, 1.0, 1.0, 1.0]));
        let rot = &o[0]["props"]["rotation"];
        assert_eq!((rot["keyed"].clone(), rot["keys"][1]["easing"].clone()), (json!(true), json!("step 1.0 0.0")));
        assert_eq!(o[1]["kind"], "group");
        assert_eq!(o[1]["children"][0]["path"], json!([7, 3]));
        assert_eq!(o[1]["props"]["opacity"], json!({ "value": [1.0], "keyed": false, "keys": [] }));
        let at_end = outline(&p.scene, 2000.0);
        assert_eq!(at_end[0]["props"]["rotation"]["value"], json!([90.0]));
    }

    #[test]
    fn trims_and_splits_keep_keyframes_on_the_timeline() {
        let mut p = project();
        // Layer 7 runs 0..2000 ms with opacity keyframes at 0 ms (0.0) and 2000 ms (1.0).
        p.apply(&op(r#"{"op":"set_keyed","path":[7],"prop":"opacity","keyed":true,"at":0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"opacity","value":[0],"at":0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"opacity","value":[1],"at":1}"#)).unwrap();
        let at = |p: &Project, i: usize, ms: f64| outline(&p.scene, ms)[i]["props"]["opacity"]["value"][0].as_f64().unwrap();
        let before = at(&p, 0, 1500.0);

        p.apply(&op(r#"{"op":"split","path":[7],"ms":1000}"#)).unwrap();
        let ids: Vec<(i64, i32, i32)> = p.scene.elements.iter().map(|e| (e.id, e.start_time, e.end_time)).collect();
        assert_eq!(ids, [(7, 0, 1000), (8, 1000, 2000)]);
        // Top first in the outline: the copy, then the first half.
        assert!((at(&p, 0, 1500.0) - before).abs() < 1e-5);
        assert!((at(&p, 1, 500.0) - 0.25).abs() < 1e-5);

        p.apply(&op(r#"{"op":"trim_start","path":[8],"ms":1500}"#)).unwrap();
        p.apply(&op(r#"{"op":"trim_end","path":[8],"ms":1800}"#)).unwrap();
        assert!((at(&p, 0, 1600.0) - 0.8).abs() < 1e-5);
        let e = &p.scene.elements[1];
        assert_eq!((e.start_time, e.end_time, e.in_time, e.out_time), (1500, 1800, 0, i32::MAX));

        for bad in [r#"{"op":"split","path":[7],"ms":0}"#, r#"{"op":"trim_end","path":[7],"ms":1000}"#] {
            assert!(p.apply(&op(bad)).is_err(), "{bad}");
        }
    }

    #[test]
    fn trimming_media_moves_its_in_and_out_times() {
        let mut e = new_layer(1, "clip", 4000);
        e.fill_video = Some("content://v".into());
        e.in_time = 200;
        e.speed_map = Keyable::constant(2.0);
        trim_start(&mut e, 1000).unwrap();
        trim_end(&mut e, 3000).unwrap();
        assert_eq!((e.in_time, e.out_time), (2200, 6200));
    }

    #[test]
    fn edges_are_switched_added_animated_and_removed() {
        let mut p = project();
        let at = |p: &Project, prop: &str| outline(&p.scene, 0.0)[0]["props"][prop]["value"].clone();
        let group = |p: &Project, ms: f64| outline(&p.scene, ms).as_array().unwrap().last().unwrap().clone();
        // Unset edges show AM's defaults.
        assert_eq!(at(&p, "shadow.offset"), json!([3.0, 3.0]));
        // Layer 7 is a group: no stroke. A rect, id 8, has one.
        assert_eq!(outline(&p.scene, 0.0)[0]["edges"].get("stroke"), None);
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"r"}"#)).unwrap();
        assert_eq!(outline(&p.scene, 0.0)[0]["edges"]["stroke"], json!({"enabled": false, "cap": "round", "join": "bevel", "start": "none", "end": "none", "end_size": 1.5}));

        p.apply(&op(r#"{"op":"set_edge","path":[7],"edge":"shadow","enabled":true}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"shadow.opacity","value":[0.5]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_edge","path":[8],"edge":"stroke","enabled":true,"cap":"square"}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_edge","path":[8],"edge":"stroke","end":"arrow","end_size":3}"#)).unwrap();
        assert!(p.apply(&op(r#"{"op":"set_edge","path":[8],"edge":"stroke","start":"x"}"#)).is_err());
        assert!(p.apply(&op(r#"{"op":"set_edge","path":[7],"edge":"shadow","end":"arrow"}"#)).is_err());
        p.apply(&op(r#"{"op":"add_border","path":[7]}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_border","path":[7]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_edge","path":[7],"edge":"border.1","direction":"outside"}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_keyed","path":[7],"prop":"border.1.size","keyed":true,"at":0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"border.1.size","value":[10],"at":1}"#)).unwrap();
        p.apply(&op(r#"{"op":"move_border","path":[7],"index":1,"to":0}"#)).unwrap();
        assert!(p.apply(&op(r#"{"op":"move_border","path":[7],"index":0,"to":2}"#)).is_err());
        p.apply(&op(r#"{"op":"move_border","path":[7],"index":0,"to":1}"#)).unwrap();
        p.apply(&op(r#"{"op":"remove_border","path":[7],"index":0}"#)).unwrap();

        assert_eq!(p.scene.elements[1].stroke.as_ref().unwrap().cap, "square");
        assert_eq!((p.scene.elements[1].stroke.as_ref().unwrap().end.as_str(), p.scene.elements[1].stroke.as_ref().unwrap().end_size), ("arrow", 3.0));
        let e = &p.scene.elements[0];
        let shadow = e.shadow.as_ref().unwrap();
        assert!(shadow.enabled && shadow.opacity.keyframes[0].value == 0.5);
        assert_eq!(e.borders.len(), 1);
        assert_eq!((e.borders[0].id, e.borders[0].direction), (2, Direction::Outside));
        assert_eq!(group(&p, 1000.0)["props"]["border.0.size"]["value"], json!([8.0]));
        let xml = write_project(&p.scene);
        assert!(xml.contains(r#"<border direction="outside" id="2">"#), "{xml}");
        assert!(xml.contains(r#"<shadow direction="outside">"#), "{xml}");

        for bad in [
            r#"{"op":"set_value","path":[7],"prop":"border.3.size","value":[1]}"#,
            r#"{"op":"set_value","path":[8],"prop":"stroke.offset","value":[1,1]}"#,
            r#"{"op":"set_edge","path":[7],"edge":"stroke","enabled":true}"#,
            r#"{"op":"set_edge","path":[7],"edge":"shadow","direction":"inside"}"#,
            r#"{"op":"set_edge","path":[8],"edge":"stroke","join":"blob"}"#,
        ] {
            let failed = serde_json::from_str::<Op>(bad).map_or(true, |o| p.apply(&o).is_err());
            assert!(failed, "{bad}");
        }
    }

    #[test]
    fn effects_are_added_edited_moved_and_removed() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a"}"#)).unwrap();
        let add = |id: &str| {
            op(&format!(
                r#"{{"op":"add_effect","path":[8],"id":"{id}","params":[
                {{"name":"amount","kind":"float","value":[0]}},{{"name":"originType","kind":"int","value":[3]}}]}}"#
            ))
        };
        p.apply(&add("com.alightcreative.effects.bendwarp")).unwrap();
        p.apply(&add("com.alightcreative.effects.curl")).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"effect.0.amount","value":[45]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_keyed","path":[8],"prop":"effect.0.amount","keyed":true,"at":0}"#)).unwrap();
        assert!(p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"effect.0.originType","value":[1]}"#)).is_err());
        p.apply(&op(r#"{"op":"set_effect","path":[8],"index":0,"hidden":true,"params":[
            {"name":"originType","kind":"int","value":[1]},{"name":"amount","kind":"float","value":[9]},
            {"name":"offset","kind":"float","value":[0.5]}]}"#))
            .unwrap();
        let fx = &outline(&p.scene, 0.0)[0]["effects"][0];
        assert_eq!(fx["hidden"], json!(true));
        assert_eq!(fx["props"]["originType"]["value"], json!([1.0]));
        assert_eq!((fx["props"]["amount"]["value"].clone(), fx["props"]["amount"]["keyed"].clone()), (json!([45.0]), json!(true)), "kept");
        assert_eq!(fx["props"]["offset"]["value"], json!([0.5]), "filled in");
        let xml = write::write_project(&p.scene);
        assert!(xml.contains(r#"<effect id="com.alightcreative.effects.bendwarp" hidden="true""#), "{xml}");

        p.apply(&op(r#"{"op":"set_shape","path":[8],"params":[{"name":"size","kind":"vec2","value":[100,100]}]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"shape.size","value":[150,60]}"#)).unwrap();
        let l = &outline(&p.scene, 0.0)[0];
        assert_eq!((l["props"]["shape.size"]["value"].clone(), l["shape"].clone()), (json!([150.0, 60.0]), json!("com.alightcreative.shapes.rect")));
        assert!(p.apply(&op(r#"{"op":"set_shape","path":[7],"params":[]}"#)).is_err(), "a group");

        p.apply(&op(r#"{"op":"add_text","parent":[],"content":"hi","align":"right","color":[1,0,0,1]}"#)).unwrap();
        assert_eq!(outline(&p.scene, 0.0)[0]["text"]["align"], "right");
        assert_eq!(outline(&p.scene, 0.0)[0]["props"]["fill_color"]["value"], json!([1.0, 0.0, 0.0, 1.0]));
        p.apply(&op(r#"{"op":"set_text","path":[9],"content":"hello\nthere","size":30,"align":"center"}"#)).unwrap();
        let text = &outline(&p.scene, 0.0)[0]["text"];
        assert_eq!(text, &json!({ "content": "hello\nthere", "size": 30.0, "align": "center", "font": "googlefonts?name=Roboto&weight=400" }));
        assert!(p.apply(&op(r#"{"op":"set_text","path":[8],"content":"x"}"#)).is_err(), "a shape");
        assert!(p.apply(&op(r#"{"op":"set_text","path":[9],"size":0}"#)).is_err());
        p.apply(&op(r#"{"op":"remove","path":[9]}"#)).unwrap();

        // AM's 02-image fixture: a 735 × 587 image in a 1080 × 1920 scene gets size 540, 431.
        let mut q = project();
        q.apply(&op(r#"{"op":"set_scene","width":1080,"height":1920}"#)).unwrap();
        let add = |mime: &str, d: &str| {
            op(&format!(
                r#"{{"op":"add_media","parent":[],"uri":"amproj:a","filename":"a","mime":"{mime}","width":735,"height":587,"duration_ms":{d},"size":1}}"#
            ))
        };
        q.apply(&add("image/jpeg", "null")).unwrap();
        let xml = write::write_project(&q.scene);
        assert!(xml.contains(r#"fillType="media" fillImage="amproj:a""#), "{xml}");
        assert!(xml.contains(r#"value="540.000000,431.000000""#), "{xml}");
        q.apply(&add("video/mp4", "2000")).unwrap();
        q.apply(&add("audio/mpeg", "1500")).unwrap();
        assert_eq!(q.scene.media.len(), 1, "one entry per file");
        let sound = q.scene.elements.last().unwrap();
        assert_eq!((sound.end_time, sound.src.as_deref()), (1500, Some("amproj:a")));
        assert!(q.apply(&add("video/mp4", "null")).is_err());
        assert!(q.apply(&add("text/plain", "1")).is_err());

        p.apply(&op(r#"{"op":"move_effect","path":[8],"index":1,"to":0}"#)).unwrap();
        assert_eq!(p.scene.elements.last().unwrap().effects[0].id, "com.alightcreative.effects.curl");
        p.apply(&op(r#"{"op":"remove_effect","path":[8],"index":0}"#)).unwrap();
        assert_eq!(p.scene.elements.last().unwrap().effects.len(), 1);
        assert!(p.apply(&op(r#"{"op":"remove_effect","path":[8],"index":1}"#)).is_err());
        assert!(serde_json::from_str::<Op>(r#"{"op":"add_effect","path":[8],"id":"x","params":[{"name":"a","kind":"int","value":[1,2]}]}"#)
            .map_or(true, |o| p.apply(&o).is_err()));
    }

    #[test]
    fn trim_grips_shorten_and_lengthen_keeping_keyframes_in_place() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a","start_ms":1000,"end_ms":3000}"#)).unwrap();
        let id = p.scene.elements.last().unwrap().id;
        // A keyframe at 2000 ms on the timeline: halfway through the layer.
        p.apply(&op(&format!(r#"{{"op":"set_keyed","path":[{id}],"prop":"opacity","keyed":true,"at":0.5}}"#))).unwrap();
        let key = |p: &Project| {
            let e = p.scene.elements.last().unwrap();
            let t = e.transform.opacity.keyframes[0].t;
            (e.start_time, e.end_time, (e.start_time as f32 + t * (e.end_time - e.start_time) as f32).round())
        };
        assert_eq!(key(&p), (1000, 3000, 2000.0));
        p.apply(&op(&format!(r#"{{"op":"drag_trim","path":[{id}],"end":false,"ms":0}}"#))).unwrap();
        assert_eq!(key(&p), (0, 3000, 2000.0), "a longer start keeps the keyframe at 2000 ms");
        p.apply(&op(&format!(r#"{{"op":"drag_trim","path":[{id}],"end":true,"ms":6000}}"#))).unwrap();
        assert_eq!(key(&p), (0, 6000, 2000.0));
        p.apply(&op(&format!(r#"{{"op":"drag_trim","path":[{id}],"end":true,"ms":2500}}"#))).unwrap();
        assert_eq!(key(&p), (0, 2500, 2000.0));
        assert!(p.apply(&op(&format!(r#"{{"op":"drag_trim","path":[{id}],"end":false,"ms":2500}}"#))).is_err());
    }

    #[test]
    fn adds_nulls_and_cameras_like_am() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_null","parent":[],"start_ms":100,"end_ms":2133}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_null","parent":[],"start_ms":0,"end_ms":10}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_camera","parent":[],"start_ms":0,"end_ms":2000}"#)).unwrap();
        let n = p.scene.elements.len();
        let labels: Vec<_> = p.scene.elements[n - 3..].iter().map(|e| e.label.as_str()).collect();
        assert_eq!(labels, ["Null 1", "Null 2", "Camera 1"]);
        let cam = &p.scene.elements[n - 1];
        let (w, h) = (p.scene.width as f32, p.scene.height as f32);
        let zoom = w.max(h) / 30f32.to_radians().tan() / 2.0;
        assert_eq!(cam.transform.location.keyframes[0].value, [w / 2.0, h / 2.0, -zoom]);
        let ElementKind::Camera(c) = &cam.kind else { panic!("not a camera") };
        assert_eq!(c.fog_far.keyframes[0].value, zoom * 2.0);
        assert!(matches!(p.scene.elements[n - 3].kind, ElementKind::NullObject));
        // Camera Options: keyable values through set_value, the switches through set_camera.
        let id = cam.id as i64;
        p.apply(&op(&format!(r#"{{"op":"set_value","path":[{id}],"prop":"camera.fov","value":[45]}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_value","path":[{id}],"prop":"camera.fog_color","value":[1,0,0,1]}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_camera","path":[{id}],"fog":true}}"#))).unwrap();
        let o = outline(&p.scene, 0.0);
        let o = o.as_array().unwrap().iter().find(|l| l["id"] == id).unwrap();
        assert_eq!((o["props"]["camera.fov"]["value"].clone(), o["props"]["camera.fog_color"]["value"].clone()), (json!([45.0]), json!([1.0, 0.0, 0.0, 1.0])));
        assert_eq!(o["camera"], json!({ "orthographic": false, "focus_blur": false, "fog": true }));
        assert!(p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"camera.fov","value":[45]}"#)).is_err());
        p.apply(&op(r#"{"op":"add_empty_group","parent":[],"start_ms":0,"end_ms":2000}"#)).unwrap();
        let g = p.scene.elements.last().unwrap();
        assert_eq!(g.label, "Group 1");
        let ElementKind::Nested { scene, .. } = &g.kind else { panic!("not a group") };
        assert_eq!((scene.width, scene.height, scene.elements.len()), (p.scene.width, p.scene.height, 0));
    }

    #[test]
    fn copies_several_layers_and_pastes_them_at_the_playhead() {
        let mut p = project();
        let add = |p: &mut Project, l: &str, s: i32, e: i32| {
            p.apply(&op(&format!(r#"{{"op":"add_shape","parent":[],"shape":"rect","label":"{l}","start_ms":{s},"end_ms":{e}}}"#))).unwrap();
            p.scene.elements.last().unwrap().id
        };
        let (a, b) = (add(&mut p, "a", 1000, 2000), add(&mut p, "b", 1500, 3000));
        // Asked top first; copied in list order.
        let xml = copy_layers_xml(&p.scene, &[vec![b], vec![a]]).unwrap();
        let before = p.scene.elements.len();
        p.apply(&Op::Paste { parent: vec![], xml, at_ms: Some(4000) }).unwrap();
        let got: Vec<_> = p.scene.elements[before..].iter().map(|e| (e.label.as_str(), e.start_time, e.end_time)).collect();
        assert_eq!(got, [("a", 4000, 5000), ("b", 4500, 6000)]);
    }

    #[test]
    fn flips_scales_tags_and_ungroups() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a","start_ms":1000,"end_ms":3000}"#)).unwrap();
        let a = p.scene.elements.last().unwrap().id;
        let get = |p: &Project| p.scene.elements.iter().find(|e| e.id == a).unwrap().clone();
        let loc = get(&p).transform.location.keyframes[0].value;
        p.apply(&op(&format!(r#"{{"op":"scale_by","path":[{a}],"by":[-1,1]}}"#))).unwrap();
        assert_eq!(get(&p).transform.scale.keyframes[0].value, [-1.0, 1.0]);
        // A pinch about a point moves the location away from it too.
        p.apply(&op(&format!(r#"{{"op":"scale_by","path":[{a}],"by":[2,2],"about":[0,0]}}"#))).unwrap();
        assert_eq!(get(&p).transform.location.keyframes[0].value, [loc[0] * 2.0, loc[1] * 2.0, loc[2]]);
        p.apply(&op(&format!(r#"{{"op":"set_tag","path":[{a}],"tag":"+red"}}"#))).unwrap();
        p.apply(&op(&format!(r#"{{"op":"set_clipping_mask","path":[{a}],"on":true}}"#))).unwrap();
        assert_eq!((get(&p).tag.as_deref(), get(&p).clipping_mask), (Some("+red"), true));

        // Group it, move the group, then ungroup: the layer lands where it was shown.
        let (w, h) = (p.scene.width as f32, p.scene.height as f32);
        p.apply(&op(&format!(r#"{{"op":"group","parent":[],"ids":[{a}],"label":"Group","frame":[0,0,{w},{h}],"actual":[0,0,{w},{h}]}}"#))).unwrap();
        let g = p.scene.elements.last().unwrap().id;
        p.apply(&op(&format!(r#"{{"op":"translate","path":[{g}],"by":[10,20,0]}}"#))).unwrap();
        let before = get_loc_in_group(&p, g);
        p.apply(&op(&format!(r#"{{"op":"ungroup","path":[{g}],"ms":1000}}"#))).unwrap();
        let e = p.scene.elements.last().unwrap();
        assert_eq!((e.label.as_str(), e.start_time, e.end_time), ("a", 1000, 3000));
        assert_eq!(e.transform.location.keyframes[0].value, [before[0] + 10.0, before[1] + 20.0, before[2]]);
    }

    fn get_loc_in_group(p: &Project, g: i64) -> [f32; 3] {
        let ElementKind::Nested { scene, .. } = &p.scene.elements.iter().find(|e| e.id == g).unwrap().kind else { panic!() };
        scene.elements[0].transform.location.keyframes[0].value
    }

    #[test]
    fn groups_like_am() {
        let mut p = project();
        let add = |p: &mut Project, l: &str, s: i32, e: i32| {
            p.apply(&op(&format!(r#"{{"op":"add_shape","parent":[],"shape":"rect","label":"{l}","start_ms":{s},"end_ms":{e}}}"#))).unwrap();
            p.scene.elements.last().unwrap().id
        };
        let (a, b, c) = (add(&mut p, "a", 1000, 3000), add(&mut p, "b", 2000, 5000), add(&mut p, "c", 0, 100));
        let before = p.scene.elements.len();
        let loc = p.scene.elements.iter().find(|e| e.id == a).unwrap().transform.location.keyframes[0].value;
        p.apply(&op(&format!(
            r#"{{"op":"group","parent":[],"ids":[{b},{a}],"label":"Group and Mask","blending":"mask","frame":[-10,0,500,250],"actual":[0,0,100,50]}}"#
        )))
        .unwrap();
        assert_eq!(p.scene.elements.len(), before - 1);
        let gi = p.scene.elements.iter().position(|e| e.label == "Group and Mask 1").unwrap();
        // At the bottom-most grouped layer's place, under c.
        assert!(gi < p.scene.elements.iter().position(|e| e.id == c).unwrap());
        let g = &p.scene.elements[gi];
        assert_eq!((g.start_time, g.end_time), (1000, 5000));
        assert_eq!(g.transform.location.keyframes[0].value, [245.0, 125.0, 0.0]);
        assert_eq!(g.transform.pivot.keyframes[0].value, [-195.0, -100.0]);
        let ElementKind::Nested { scene, .. } = &g.kind else { panic!("not a group") };
        assert_eq!((scene.width, scene.height, scene.retime), (510, 250, Retime::Off));
        let inner: Vec<_> = scene.elements.iter().map(|e| (e.label.as_str(), e.start_time, e.end_time, e.blending.as_str())).collect();
        assert_eq!(inner, [("a", 0, 2000, "normal"), ("b", 1000, 4000, "mask")]);
        assert_eq!(scene.elements[0].transform.location.keyframes[0].value, [loc[0] + 10.0, loc[1], loc[2]]);
        p.undo();
        assert_eq!(p.scene.elements.len(), before, "one undo step");
    }

    #[test]
    fn new_layers_take_the_span_they_are_given() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a","start_ms":8000,"end_ms":10033}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_text","parent":[],"content":"t","start_ms":100,"end_ms":2133}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_media","parent":[],"uri":"amproj:v","filename":"v","mime":"video/mp4","width":2,"height":2,"duration_ms":900,"size":1,"start_ms":500}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_media","parent":[],"uri":"amproj:i","filename":"i","mime":"image/png","width":2,"height":2,"size":1,"start_ms":40,"end_ms":2073}"#)).unwrap();
        let spans: Vec<_> = p.scene.elements.iter().rev().take(4).map(|e| (e.start_time, e.end_time)).collect();
        assert_eq!(spans, [(40, 2073), (500, 1400), (100, 2133), (8000, 10033)]);
        assert!(p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"b","start_ms":5,"end_ms":5}"#)).is_err());
    }

    #[test]
    fn effects_are_pasted_duplicated_and_reset() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a"}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"b"}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_effect","path":[8],"id":"com.alightcreative.effects.bendwarp","params":[{"name":"amount","kind":"float","value":[0]}]}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_effect","path":[8],"id":"com.alightcreative.effects.curl","params":[{"name":"amount","kind":"float","value":[0]}]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_keyed","path":[8],"prop":"effect.0.amount","keyed":true,"at":0}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_effect","path":[8],"index":0,"hidden":true,"params":[]}"#)).unwrap();
        let xml = copy_xml(&p.scene, &[8]).unwrap();
        // Duplicate: a copy of effect 0 after the others, keyframes and hidden state kept.
        p.apply(&Op::PasteEffects { path: vec![8], xml: xml.clone(), from: vec![0] }).unwrap();
        let fx = |p: &Project, id: i64| {
            outline(&p.scene, 0.0).as_array().unwrap().iter().find(|l| l["path"] == json!([id])).unwrap()["effects"].clone()
        };
        let a = fx(&p, 8);
        assert_eq!(a.as_array().unwrap().len(), 3);
        assert_eq!((a[2]["hidden"].clone(), a[2]["props"]["amount"]["keyed"].clone()), (json!(true), json!(true)));
        p.undo();
        assert_eq!(fx(&p, 8).as_array().unwrap().len(), 2, "one undo step");
        // Paste Effects onto another layer, in clipboard order.
        p.apply(&Op::PasteEffects { path: vec![9], xml: xml.clone(), from: vec![1, 0] }).unwrap();
        assert_eq!(fx(&p, 9)[0]["id"], json!("com.alightcreative.effects.curl"));
        // Paste Effect Settings and Reset to Defaults replace the parameters only.
        p.apply(&Op::PasteEffectSettings { path: vec![9], index: 0, xml, from: 0 }).unwrap();
        let b = fx(&p, 9);
        assert_eq!((b[0]["id"].clone(), b[0]["hidden"].clone(), b[0]["props"]["amount"]["keyed"].clone()),
            (json!("com.alightcreative.effects.curl"), json!(false), json!(true)));
        p.apply(&op(r#"{"op":"reset_effect","path":[9],"index":0,"params":[{"name":"amount","kind":"float","value":[5]}]}"#)).unwrap();
        let b = fx(&p, 9);
        assert_eq!((b[0]["props"]["amount"]["value"].clone(), b[0]["props"]["amount"]["keyed"].clone()), (json!([5.0]), json!(false)));
        assert!(p.apply(&Op::PasteEffects { path: vec![9], xml: "x".into(), from: vec![0] }).is_err());
    }

    #[test]
    fn fill_types_gradients_and_media() {
        let mut p = project();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a"}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_fill_type","path":[8],"fill":"gradient"}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_gradient","path":[8],"kind":"radial","end_color":[1,0,0,1],"end":[0.5,0.25]}"#)).unwrap();
        let fill = &outline(&p.scene, 0.0)[0]["fill"];
        assert_eq!(fill["type"], "gradient");
        assert_eq!(fill["gradient"]["kind"], "radial");
        assert_eq!(fill["gradient"]["end_color"], json!([1.0, 0.0, 0.0, 1.0]));
        assert_eq!(fill["gradient"]["end"], json!([0.5, 0.25]));
        assert_eq!(fill["gradient"]["start_color"], json!([0.0, 0.0, 0.0, 1.0]), "untouched");
        assert!(p.apply(&op(r#"{"op":"set_fill_type","path":[8],"fill":"x"}"#)).is_err());

        p.apply(&op(r#"{"op":"set_media_fill","path":[8],"uri":"amproj:a.png","filename":"a.png","mime":"image/png","width":4,"height":2}"#)).unwrap();
        assert_eq!(p.scene.elements.last().unwrap().fill_type, FillType::Media, "a gradient layer filled with a picture shows it");
        p.apply(&op(r#"{"op":"set_media_fill","path":[8],"uri":"amproj:b.mp4","filename":"b.mp4","mime":"video/mp4","width":4,"height":2,"duration_ms":900,"mode":"fit"}"#)).unwrap();
        let e = p.scene.elements.last().unwrap();
        assert_eq!((e.fill_image.as_deref(), e.fill_video.as_deref()), (None, Some("amproj:b.mp4")), "one or the other");
        assert_eq!(e.media_fill_mode, MediaFillMode::Fit);
        p.apply(&op(r#"{"op":"set_media_fill","path":[8],"in_ms":200,"out_ms":700}"#)).unwrap();
        let e = p.scene.elements.last().unwrap();
        assert_eq!((e.in_time, e.out_time), (200, 700), "the template editor's trim");
        assert!(p.scene.media.iter().any(|m| m.uri == "amproj:a.png"));
        assert!(p.apply(&op(r#"{"op":"set_media_fill","path":[8],"uri":"x","mime":"audio/mp3","width":1,"height":1}"#)).is_err());
    }

    #[test]
    fn bookmarks_and_thumbnail_frame() {
        let mut p = project();
        p.apply(&op(r#"{"op":"toggle_bookmark","parent":[],"ms":500}"#)).unwrap();
        p.apply(&op(r#"{"op":"toggle_bookmark","parent":[],"ms":100}"#)).unwrap();
        assert_eq!(bookmarks(&p.scene), vec![100, 500]);
        p.apply(&op(r#"{"op":"toggle_bookmark","parent":[],"ms":500}"#)).unwrap();
        assert_eq!(bookmarks(&p.scene), vec![100], "a second tap removes it");
        p.apply(&op(r#"{"op":"set_bookmarks","parent":[],"ms":[900,-5,300,900]}"#)).unwrap();
        assert_eq!(bookmarks(&p.scene), vec![0, 300, 900], "replaced, kept at 0 or later, each once");
        p.undo();
        assert_eq!(bookmarks(&p.scene), vec![100]);
        p.undo();
        assert_eq!(bookmarks(&p.scene), vec![100, 500], "one undo step each");
        p.apply(&op(r#"{"op":"set_thumbnail_time","parent":[],"ms":250}"#)).unwrap();
        assert_eq!(p.scene.thumbnail_time, 250);
        p.apply(&op(r#"{"op":"set_thumbnail_time","parent":[],"ms":-1}"#)).unwrap();
        assert_eq!(p.scene.thumbnail_time, -1);
        assert!(p.apply(&op(r#"{"op":"toggle_bookmark","parent":[99],"ms":0}"#)).is_err());
        p.apply(&op(r#"{"op":"set_retime_marks","parent":[],"in_ms":100,"out_ms":900}"#)).unwrap();
        assert_eq!((p.scene.retime_in, p.scene.retime_out), (100, 900));
    }

    #[test]
    fn settings_parents_and_paste() {
        let mut p = project();
        p.apply(&op(r#"{"op":"set_scene","width":720,"height":1280,"fps":24,"background":[1,0,0,1]}"#)).unwrap();
        assert_eq!((p.scene.width, p.scene.export_height, p.scene.fphs), (720, 1280, 2400));
        assert!(p.apply(&op(r#"{"op":"set_scene","width":0}"#)).is_err());

        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"a"}"#)).unwrap();
        p.apply(&op(r#"{"op":"add_shape","parent":[],"shape":"rect","label":"b"}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_parent","path":[9],"parent":8}"#)).unwrap();
        assert!(p.apply(&op(r#"{"op":"set_parent","path":[8],"parent":9}"#)).is_err(), "a loop");
        assert!(p.apply(&op(r#"{"op":"set_parent","path":[8],"parent":3}"#)).is_err(), "not a sibling");
        assert_eq!(outline(&p.scene, 0.0)[0]["parent"], json!(8));

        // The group (7, holding 3) is copied and pasted: every id is new, inside too.
        let xml = copy_xml(&p.scene, &[7]).unwrap();
        p.apply(&Op::Paste { parent: vec![], xml: xml.clone(), at_ms: None }).unwrap();
        let top = p.scene.elements.last().unwrap();
        assert_eq!(top.id, 10);
        let ElementKind::Nested { scene, .. } = &top.kind else { panic!() };
        assert_eq!(scene.elements[0].id, 11);
        p.apply(&op(r#"{"op":"duplicate","path":[10]}"#)).unwrap();
        let ElementKind::Nested { scene, .. } = &p.scene.elements.last().unwrap().kind else { panic!() };
        assert_eq!(scene.elements[0].id, 13);

        p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"opacity","value":[0.3]}"#)).unwrap();
        p.apply(&op(r#"{"op":"set_value","path":[8],"prop":"speed","value":[2]}"#)).unwrap();
        let style = copy_xml(&p.scene, &[8]).unwrap();
        p.apply(&Op::PasteStyle { path: vec![9], xml: style, parts: vec!["blending_opacity".into(), "speed".into()] })
            .unwrap();
        // An image layer's Color & Fill carries the picture to another shape.
        element(&mut p.scene, &[8]).unwrap().fill_image = Some("amproj:a.jpg".into());
        element(&mut p.scene, &[8]).unwrap().fill_type = FillType::Media;
        let style = copy_xml(&p.scene, &[8]).unwrap();
        p.apply(&Op::PasteStyle { path: vec![9], xml: style, parts: vec!["color_fill".into()] }).unwrap();
        let b = element(&mut p.scene, &[9]).unwrap();
        assert_eq!((b.fill_type, b.fill_image.as_deref()), (FillType::Media, Some("amproj:a.jpg")));
        p.apply(&op(r#"{"op":"batch","ops":[{"op":"set_hidden","path":[8],"hidden":true},{"op":"remove","path":[9]}]}"#))
            .unwrap();
        assert!(p.apply(&op(r#"{"op":"batch","ops":[{"op":"remove","path":[8]},{"op":"remove","path":[99]}]}"#)).is_err());
        assert!(p.scene.elements.iter().any(|e| e.id == 8), "a failed batch changes nothing");
        p.undo();
        let b = &p.scene.elements.iter().find(|e| e.id == 9).unwrap();
        assert_eq!((b.transform.opacity.keyframes[0].value, b.speed_map.keyframes[0].value), (0.3, 2.0));
    }

    #[test]
    fn bad_ops_fail_and_change_nothing() {
        let mut p = project();
        for bad in [
            r#"{"op":"set_value","path":[7],"prop":"location","value":[1,2]}"#,
            r#"{"op":"set_value","path":[7],"prop":"fill_color","value":[1,0,0,2]}"#,
            r#"{"op":"set_value","path":[99],"prop":"opacity","value":[1]}"#,
            r#"{"op":"set_label","path":[3],"label":"x"}"#,
            r#"{"op":"set_label","path":[7,3,1],"label":"x"}"#,
            r#"{"op":"set_timing","path":[7],"start_ms":500,"end_ms":500}"#,
            r#"{"op":"set_blending","path":[7],"mode":"glow"}"#,
            r#"{"op":"remove_keyframe","path":[7],"prop":"scale","index":0}"#,
            r#"{"op":"set_easing","path":[7],"prop":"scale","index":0,"easing":"linear"}"#,
            r#"{"op":"move","path":[7],"index":1}"#,
            r#"{"op":"add_shape","parent":[],"shape":"../x","label":""}"#,
            r#"{"op":"add_shape","parent":[],"shape":"callout..x","label":""}"#,
        ] {
            assert!(p.apply(&op(bad)).is_err(), "{bad}");
        }
        p.apply(&op(r#"{"op":"set_keyed","path":[7],"prop":"scale","keyed":true,"at":0}"#)).unwrap();
        assert!(p.apply(&op(r#"{"op":"set_value","path":[7],"prop":"scale","value":[2,2]}"#)).is_err());
        assert!(p.apply(&op(r#"{"op":"set_easing","path":[7],"prop":"scale","index":0,"easing":"wobble"}"#)).is_err());
        assert!(serde_json::from_str::<Op>(r#"{"op":"set_hidden","path":[7],"hidden":true,"x":1}"#).is_err());
        p.undo();
        assert_eq!(p.scene, project().scene);
    }
}
