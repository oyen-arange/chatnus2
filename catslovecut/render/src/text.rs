//! Text layers as AM lays them out (`TextElementKt`): Android's `StaticLayout` over Minikin, which
//! shapes with HarfBuzz, at `size * 3` px. Glyphs come out as outlines in the layer's units.

use crate::shapes::{Knot, Outline};
use am_core::model::Align;
use rustybuzz::ttf_parser::{GlyphId, OutlineBuilder, Tag};
use rustybuzz::{Face, Feature, UnicodeBuffer};

/// `fonts.cv.Hf9`: the file in the assets' `fonts` folder for AM's font spec. An empty spec is
/// AM's default, Roboto 400: the Roboto 2.137 AM ships as `res/font/roboto_regular.ttf`. Its
/// letters are single contours, unlike Google Fonts' Roboto 3, which texttransform's letter
/// groups depend on.
pub fn font_file(spec: &str) -> String {
    let Some((kind, query)) = spec.split_once('?') else { return "Roboto-400.ttf".into() };
    let get = |k: &str| query.split('&').find_map(|kv| kv.strip_prefix(k)?.strip_prefix('='));
    let name = get("name").unwrap_or("Roboto");
    match kind {
        "imported" => name.to_owned(),
        _ => format!("{name}-{}{}.ttf", get("weight").unwrap_or("400"), if get("italic") == Some("1") { "-italic" } else { "" }),
    }
}

/// One line of a `StaticLayout`: its text, trailing spaces and the paragraph's newline included,
/// and its baseline from the layout's top.
struct Line {
    text: String,
    baseline: i32,
}

pub struct TextLayout<'a> {
    face: Face<'a>,
    size: f32,
    /// Letter spacing in px, half before and half after each cluster.
    spacing: f32,
    /// `StaticLayout`'s width: the layer's wrap width.
    pub width: i32,
    /// `StaticLayout.getHeight`.
    pub height: i32,
    lines: Vec<Line>,
}

/// Java's `Math.round`.
fn round(x: f32) -> i32 {
    (x + 0.5).floor() as i32
}

impl<'a> TextLayout<'a> {
    /// `new StaticLayout(text, paint, wrap, align, lineSpacing, 0, true)` with the paint's text size
    /// `size` px and letter spacing `letter` em (`StyleParams.applyTo`).
    pub fn new(font: &'a [u8], text: &str, size: f32, letter: f32, wrap: i32, line_spacing: f32) -> Option<Self> {
        let face = Face::from_slice(font, 0)?;
        let mut layout = TextLayout { face, size, spacing: letter * size, width: wrap, height: 0, lines: Vec::new() };
        let paragraphs: Vec<&str> = text.split('\n').collect();
        let mut texts = Vec::new();
        for (i, p) in paragraphs.iter().enumerate() {
            let newline = if i + 1 < paragraphs.len() { "\n" } else { "" };
            let mut lines = layout.break_paragraph(p);
            if let Some(last) = lines.last_mut() {
                last.push_str(newline);
            }
            texts.extend(lines);
        }
        // `StaticLayout.out` with `includepad`: the first line reaches up to the font's top and the
        // last down to its bottom; spacing goes between lines only.
        let (top, ascent, descent, bottom) = layout.metrics();
        let n = texts.len();
        let mut v = 0;
        for (i, text) in texts.into_iter().enumerate() {
            let above = if i == 0 { top } else { ascent };
            let below = if i + 1 == n { bottom } else { descent };
            let extra = match line_spacing != 1.0 && i + 1 < n {
                true => {
                    let ex = (below - above) as f32 * (line_spacing - 1.0);
                    if ex >= 0.0 { (ex + 0.5) as i32 } else { -((-ex + 0.5) as i32) }
                }
                false => 0,
            };
            layout.lines.push(Line { text, baseline: v - above });
            v += below - above + extra;
        }
        layout.height = v;
        Some(layout)
    }

    /// `Paint.getFontMetricsInt` as Skia gives it from FreeType: top, ascent, descent, bottom.
    fn metrics(&self) -> (i32, i32, i32, i32) {
        let s = self.size / self.face.units_per_em() as f32;
        let hhea = self.face.tables().hhea;
        let bbox = self.face.global_bounding_box();
        let top = (-(bbox.y_max as f32) * s).floor() as i32;
        let bottom = (-(bbox.y_min as f32) * s).ceil() as i32;
        (top, round(-(hhea.ascender as f32) * s), round(-(hhea.descender as f32) * s), bottom)
    }

    /// Glyphs of `s` on one line: id, pen x and y offset in px, and the advance. As AM's frames show
    /// (exp-018), each glyph advance is rounded to whole pixels, the letter spacing is not, and the
    /// advance leaves out the half spacing after the last letter. Minikin leaves ligatures out when
    /// letters are spaced.
    // shortcut: rounds the outline advance; Android takes Skia's hinted advance, which is 1 px off
    // for a few glyphs. Needs a TrueType hinting interpreter to match.
    fn run(&self, s: &str) -> (Vec<(GlyphId, f32, f32)>, f32) {
        let mut buf = UnicodeBuffer::new();
        buf.push_str(s);
        let off = |tag: &[u8; 4]| Feature::new(Tag::from_bytes(tag), 0, ..);
        let features = if self.spacing != 0.0 { vec![off(b"liga"), off(b"clig")] } else { Vec::new() };
        let out = rustybuzz::shape(&self.face, &features, buf);
        let scale = self.size / self.face.units_per_em() as f32;
        let half = self.spacing * 0.5;
        let mut pen = 0.0;
        let mut glyphs = Vec::new();
        let mut cluster = None;
        for (info, pos) in out.glyph_infos().iter().zip(out.glyph_positions()) {
            if cluster != Some(info.cluster) {
                pen += if cluster.is_some() { 2.0 * half } else { half };
                cluster = Some(info.cluster);
            }
            glyphs.push((GlyphId(info.glyph_id as u16), pen + pos.x_offset as f32 * scale, -(pos.y_offset as f32) * scale));
            pen += (pos.x_advance as f32 * scale).round();
        }
        (glyphs, pen)
    }

    fn advance(&self, s: &str) -> f32 {
        self.run(s).1
    }

    /// Greedy breaks after spaces, as `BREAK_STRATEGY_SIMPLE` does: a line takes words while they
    /// fit, trailing spaces not counted.
    // shortcut: breaks only after spaces, not at every UAX #14 opportunity (hyphens, CJK).
    fn break_paragraph(&self, p: &str) -> Vec<String> {
        let visible = |s: &str| self.advance(s.trim_end_matches([' ', '\t'])) <= self.width as f32;
        let chars: Vec<(usize, char)> = p.char_indices().collect();
        let mut ends: Vec<usize> = (0..chars.len())
            .filter(|&i| chars[i].1 == ' ' && chars.get(i + 1).is_none_or(|c| c.1 != ' '))
            .map(|i| chars[i].0 + 1)
            .collect();
        ends.push(p.len());
        ends.dedup();
        let mut lines = Vec::new();
        let (mut start, mut fit) = (0, None);
        for &end in &ends {
            if visible(&p[start..end]) {
                fit = Some(end);
                continue;
            }
            if let Some(f) = fit.filter(|&f| f > start) {
                lines.push(p[start..f].to_owned());
                start = f;
            }
            fit = Some(end);
            // A word wider than the line breaks between letters (exp-033); its rest stays open for
            // the words after it.
            while !visible(&p[start..end]) {
                let first = start + p[start..].chars().next().map_or(0, char::len_utf8);
                let cut = p[first..end].char_indices().map(|(i, _)| first + i).take_while(|&i| visible(&p[start..i])).last();
                let cut = cut.unwrap_or(first);
                lines.push(p[start..cut].to_owned());
                start = cut;
            }
        }
        if start < p.len() || lines.is_empty() {
            lines.push(p[start..].to_owned());
        }
        lines
    }

    /// `StaticLayout.draw` into a `width` x `height` bitmap (`getTextBitmap`): each line placed as
    /// `Layout.drawText` does, with whole-pixel offsets.
    pub fn bitmap_outlines(&self, align: Align) -> Vec<Outline> {
        let mut out = Vec::new();
        for line in &self.lines {
            let visible = line.text.trim_end_matches([' ', '\t', '\n']);
            let (glyphs, extent) = self.run(visible);
            let max = extent as i32;
            let x = match align {
                Align::Center => (self.width - (max & !1)) >> 1,
                Align::Right => self.width - max,
                _ => 0,
            };
            self.outlines(&glyphs, [x as f32, line.baseline as f32], &mut out);
        }
        out
    }

    /// `TextElementKt.getSpaceWidth`: what a space measures at this size and spacing.
    pub fn space_width(&self) -> f32 {
        self.run(" ").1
    }

    /// `getTextPath`: each line as `Paint.getTextPath` places it, anchored at the layout's left
    /// edge, middle or right edge per `align`, centered on the layer's origin.
    pub fn path_outlines(&self, align: Align) -> Vec<Outline> {
        let mut out = Vec::new();
        let w = self.width as f32;
        for line in &self.lines {
            // AM drops one trailing whitespace character, not all of them.
            let mut text = line.text.as_str();
            if let Some(c) = text.chars().last().filter(|c| c.is_whitespace()) {
                text = &text[..text.len() - c.len_utf8()];
            }
            let (glyphs, advance) = self.run(text);
            let x = match align {
                Align::Center => -advance / 2.0,
                Align::Right => w / 2.0 - advance,
                _ => -w / 2.0,
            };
            self.outlines(&glyphs, [x, line.baseline as f32 - self.height as f32 / 2.0], &mut out);
        }
        out
    }

    fn outlines(&self, glyphs: &[(GlyphId, f32, f32)], origin: [f32; 2], out: &mut Vec<Outline>) {
        let s = self.size / self.face.units_per_em() as f32;
        for &(id, x, dy) in glyphs {
            let mut b = Glyph { at: [origin[0] + x, origin[1] + dy], s, out: Vec::new() };
            self.face.outline_glyph(id, &mut b);
            out.extend(b.out);
        }
    }
}

/// Collects one glyph's contours in px, y down, quadratic curves raised to cubic.
struct Glyph {
    at: [f32; 2],
    s: f32,
    out: Vec<Outline>,
}

impl Glyph {
    fn p(&self, x: f32, y: f32) -> [f32; 2] {
        [self.at[0] + x * self.s, self.at[1] - y * self.s]
    }
    fn knots(&mut self) -> &mut Vec<Knot> {
        &mut self.out.last_mut().expect("move_to first").knots
    }
}

impl OutlineBuilder for Glyph {
    fn move_to(&mut self, x: f32, y: f32) {
        let p = self.p(x, y);
        self.out.push(Outline { knots: vec![Knot { p, handle_in: None, handle_out: None }], closed: false, exclude: false });
    }
    fn line_to(&mut self, x: f32, y: f32) {
        let p = self.p(x, y);
        self.knots().push(Knot { p, handle_in: None, handle_out: None });
    }
    fn quad_to(&mut self, x1: f32, y1: f32, x: f32, y: f32) {
        let (c, p) = (self.p(x1, y1), self.p(x, y));
        let k = self.knots();
        let a = k.last().expect("a start point").p;
        let third = |from: [f32; 2]| [from[0] + (c[0] - from[0]) * 2.0 / 3.0, from[1] + (c[1] - from[1]) * 2.0 / 3.0];
        k.last_mut().expect("a start point").handle_out = Some(third(a));
        k.push(Knot { p, handle_in: Some(third(p)), handle_out: None });
    }
    fn curve_to(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) {
        let (c1, c2, p) = (self.p(x1, y1), self.p(x2, y2), self.p(x, y));
        let k = self.knots();
        k.last_mut().expect("a start point").handle_out = Some(c1);
        k.push(Knot { p, handle_in: Some(c2), handle_out: None });
    }
    fn close(&mut self) {
        let k = self.knots();
        // A contour that ends on its start point closes there.
        if k.len() > 1 && k[0].p == k[k.len() - 1].p {
            let last = k.pop().expect("two knots");
            k[0].handle_in = last.handle_in;
        }
        self.out.last_mut().expect("move_to first").closed = true;
    }
}

/// `Path.computeBounds` of glyph contours: their points and control points. A quadratic curve the
/// glyph reader raised to a cubic is measured by its one quadratic control point, as Android has it.
pub fn hull_bounds(outlines: &[Outline]) -> [f32; 4] {
    let mut pts = Vec::new();
    for o in outlines {
        let k = &o.knots;
        for i in 0..k.len() {
            pts.push(k[i].p);
            let Some(next) = k.get(i + 1).or(if o.closed { k.first() } else { None }) else { break };
            let (p0, p3) = (k[i].p, next.p);
            match (k[i].handle_out, next.handle_in) {
                (Some(c1), Some(c2)) => {
                    let q1 = [p0[0] + 1.5 * (c1[0] - p0[0]), p0[1] + 1.5 * (c1[1] - p0[1])];
                    let q2 = [p3[0] + 1.5 * (c2[0] - p3[0]), p3[1] + 1.5 * (c2[1] - p3[1])];
                    if (q1[0] - q2[0]).abs() < 1e-3 && (q1[1] - q2[1]).abs() < 1e-3 {
                        pts.push(q1);
                    } else {
                        pts.extend([c1, c2]);
                    }
                }
                (c1, c2) => pts.extend(c1.into_iter().chain(c2)),
            }
        }
    }
    pts.iter().fold(None, |b: Option<[f32; 4]>, &[x, y]| Some(b.map_or([x, y, x, y], |b| [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)]))).unwrap_or([0.0; 4])
}

/// The texttransform components of glyph contours, in order (`TextElementTypeImpl.render`). Each
/// contour joins the group before it when the test for `component` holds between that group's
/// bounds and its own: 0 contours that overlap, 1 letters (overlap in x by more than a third of
/// the contour's width), 2 words (letters, then letters closer than 2/3 of `space`), 3 lines.
pub fn components(outlines: Vec<Outline>, component: i32, space: f32) -> Vec<Vec<Outline>> {
    // `GeometryKt.expand` and `intersects`: rectangles as left, top, right, bottom.
    let expand = |r: [f32; 4], dx: f32, dy: f32| [r[0] - dx, r[1] - dy, r[2] + dx, r[3] + dy];
    let meet = |a: [f32; 4], b: [f32; 4]| a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3];
    let group = |items: Vec<Vec<Outline>>, joins: &dyn Fn([f32; 4], [f32; 4]) -> bool| {
        let mut out: Vec<Vec<Outline>> = Vec::new();
        for item in items {
            match out.last_mut() {
                Some(last) if joins(hull_bounds(last), hull_bounds(&item)) => last.extend(item),
                _ => out.push(item),
            }
        }
        out
    };
    let items: Vec<Vec<Outline>> = outlines.into_iter().map(|o| vec![o]).collect();
    let letters = |a: [f32; 4], b: [f32; 4]| meet(expand(a, 0.0, 16000.0), expand(b, -(b[2] - b[0]) / 3.0, 0.0));
    match component {
        0 => group(items, &|a, b| meet(a, b)),
        1 => group(items, &letters),
        2 => group(group(items, &letters), &|a, b| meet(a, expand(b, space * 2.0 / 3.0, 0.0))),
        3 => group(items, &|a, b| meet(expand(a, 0.0, (a[3] - a[1]) / 4.0), expand(b, 16000.0, 0.0))),
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn components_group_contours() {
        let rect = |l: f32, t: f32, r: f32, b: f32| Outline {
            knots: [[l, t], [r, t], [r, b], [l, b]].into_iter().map(|p| Knot { p, handle_in: None, handle_out: None }).collect(),
            closed: true,
            exclude: false,
        };
        // "i" (dot over stem), "t" 2 px after it, a space, "o" with its hole; a second line below.
        let line = |y: f32| vec![rect(0.0, y, 4.0, y + 3.0), rect(0.0, y + 5.0, 4.0, y + 20.0), rect(6.0, y + 2.0, 10.0, y + 20.0), rect(20.0, y + 8.0, 30.0, y + 20.0), rect(23.0, y + 11.0, 27.0, y + 17.0)];
        let text = [line(0.0), line(40.0)].concat();
        let sizes = |c: i32| components(text.clone(), c, 9.0).iter().map(Vec::len).collect::<Vec<_>>();
        assert_eq!(sizes(0), [1, 1, 1, 2, 1, 1, 1, 2]);
        assert_eq!(sizes(1), [2, 1, 2, 2, 1, 2]);
        assert_eq!(sizes(2), [3, 2, 3, 2]);
        // A line grows from its first contour by a quarter of its height: the short dot first
        // stays alone.
        assert_eq!(sizes(3), [1, 4, 1, 4]);
    }

    #[test]
    fn hull_bounds_measure_quadratic_control_points() {
        // A quadratic from (0,0) over (10,20) to (20,0), raised to a cubic: handles at 2/3.
        let k = |p: [f32; 2], i: Option<[f32; 2]>, o: Option<[f32; 2]>| Knot { p, handle_in: i, handle_out: o };
        let o = Outline { knots: vec![k([0.0, 0.0], None, Some([20.0 / 3.0, 40.0 / 3.0])), k([20.0, 0.0], Some([40.0 / 3.0, 40.0 / 3.0]), None)], closed: false, exclude: false };
        let b = hull_bounds(&[o]);
        assert!((b[3] - 20.0).abs() < 1e-4, "{b:?}");
    }

    #[test]
    fn words_wider_than_the_line_break_between_letters() {
        let Ok(font) = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../re/extracted/assets/fonts/Roboto-400.ttf")) else { return };
        // exp-033: a size 30 layer (90 px paint) with wrap width 170, as AM's frame shows them.
        let lines = |s: &str| TextLayout::new(&font, s, 90.0, 0.0, 170, 1.0).unwrap().lines.into_iter().map(|l| l.text).collect::<Vec<_>>();
        assert_eq!(lines("Text"), ["Tex", "t"]);
        assert_eq!(lines("00:01:15"), ["00:", "01:", "15"]);
        // The rest of a broken word takes the next word when it fits.
        assert_eq!(lines("Texts a"), ["Tex", "ts a"]);
    }

    #[test]
    fn font_specs_name_files() {
        assert_eq!(font_file(""), "Roboto-400.ttf");
        assert_eq!(font_file("googlefonts?name=Fira Sans&weight=700&italic=1"), "Fira Sans-700-italic.ttf");
        assert_eq!(font_file("imported?name=mine.otf"), "mine.otf");
    }
}
