#!/usr/bin/env python3
"""Convert Alight Motion's Android drawables (decoded by apktool) into files Flutter can draw.

Usage: am_icons.py [--only NAME,NAME,...] RES_DIR [RES_DIR ...] OUT_DIR

Vector drawables become SVG. A selector or layer-list that only points at one drawable becomes a
copy of that drawable's SVG, taken from the item without state (the normal look). Bitmaps are
copied from the densest folder. Everything else is skipped and listed on stderr.
"""
import os
import re
import sys
import xml.etree.ElementTree as ET

A = '{http://schemas.android.com/apk/res/android}'
AAPT = '{http://schemas.android.com/aapt}'
DENSITY = ['xxxhdpi', 'xxhdpi', 'xhdpi', 'hdpi', 'mdpi', 'nodpi', '']


def load_colors(res_dirs):
    colors = {}
    for res in res_dirs:
        path = os.path.join(res, 'values', 'colors.xml')
        if os.path.exists(path):
            for c in ET.parse(path).getroot():
                if c.tag == 'color' and c.text:
                    colors[c.get('name')] = c.text.strip()
    return colors


def parse_color(value, colors, depth=0):
    """Returns (#rrggbb, alpha 0..1) or None."""
    if value is None:
        return None
    value = value.strip()
    if value.startswith('@color/') and depth < 8:
        return parse_color(colors.get(value[7:]), colors, depth + 1)
    if value.startswith('@android:color/'):
        return {'white': ('#ffffff', 1.0), 'black': ('#000000', 1.0),
                'transparent': ('#000000', 0.0)}.get(value[15:])
    if not value.startswith('#'):
        return None  # ?attr references: no theme here
    h = value[1:]
    if len(h) in (3, 4):
        h = ''.join(c * 2 for c in h)
    if len(h) == 6:
        return '#' + h.lower(), 1.0
    if len(h) == 8:
        return '#' + h[2:].lower(), int(h[:2], 16) / 255
    return None


def num(el, name, default):
    v = el.get(A + name)
    if v is None:
        return default
    return float(re.sub(r'(dp|dip|px|sp)$', '', v))


class Converter:
    def __init__(self, colors, found=None):
        self.colors = colors
        self.found = found or {}  # drawable name -> (density rank, path)
        self.defs = []
        self.ids = 0

    def new_id(self, prefix):
        self.ids += 1
        return f'{prefix}{self.ids}'

    def gradient(self, g):
        gid = self.new_id('g')
        stops = []
        items = g.findall('item')
        if items:
            for it in items:
                c = parse_color(it.get(A + 'color'), self.colors) or ('#000000', 0)
                stops.append((num(it, 'offset', 0), c))
        else:
            ends = [('startColor', 0.0), ('centerColor', 0.5), ('endColor', 1.0)]
            for name, off in ends:
                c = parse_color(g.get(A + name), self.colors)
                if c:
                    stops.append((off, c))
        stop_xml = ''.join(
            f'<stop offset="{o}" stop-color="{c}" stop-opacity="{a:.4f}"/>' for o, (c, a) in stops)
        kind = g.get(A + 'type', 'linear')
        if kind == 'radial':
            self.defs.append(
                f'<radialGradient id="{gid}" gradientUnits="userSpaceOnUse" '
                f'cx="{num(g, "centerX", 0)}" cy="{num(g, "centerY", 0)}" '
                f'r="{num(g, "gradientRadius", 0)}">{stop_xml}</radialGradient>')
        else:
            self.defs.append(
                f'<linearGradient id="{gid}" gradientUnits="userSpaceOnUse" '
                f'x1="{num(g, "startX", 0)}" y1="{num(g, "startY", 0)}" '
                f'x2="{num(g, "endX", 0)}" y2="{num(g, "endY", 0)}">{stop_xml}</linearGradient>')
        return f'url(#{gid})'

    def paint(self, el, attr, alpha_attr):
        """SVG paint and opacity for fillColor or strokeColor, inline or as an aapt gradient."""
        alpha = num(el, alpha_attr, 1.0)
        for child in el:
            if child.tag == AAPT + 'attr' and child.get('name') == 'android:' + attr:
                g = child.find('gradient')
                if g is not None:
                    return self.gradient(g), alpha
        value = el.get(A + attr) or ''
        if value.startswith('@drawable/'):
            # aapt moves inline gradients into drawables of their own, named like $icon__0.
            ref = self.found.get(value[len('@drawable/'):])
            if ref and ref[1].endswith('.xml'):
                g = ET.parse(ref[1]).getroot()
                if g.tag == 'gradient':
                    return self.gradient(g), alpha
        c = parse_color(value, self.colors)
        if c is None or c[1] == 0:
            return 'none', 0
        return c[0], c[1] * alpha

    def path(self, el):
        d = el.get(A + 'pathData')
        if not d:
            return ''
        fill, fill_a = self.paint(el, 'fillColor', 'fillAlpha')
        stroke, stroke_a = self.paint(el, 'strokeColor', 'strokeAlpha')
        width = num(el, 'strokeWidth', 0)
        attrs = [f'd="{d}"', f'fill="{fill}"']
        if fill != 'none' and fill_a < 1:
            attrs.append(f'fill-opacity="{fill_a:.4f}"')
        if el.get(A + 'fillType') == 'evenOdd':
            attrs.append('fill-rule="evenodd"')
        if stroke != 'none' and width > 0:
            attrs.append(f'stroke="{stroke}" stroke-width="{width}"')
            if stroke_a < 1:
                attrs.append(f'stroke-opacity="{stroke_a:.4f}"')
            attrs.append(f'stroke-linecap="{el.get(A + "strokeLineCap", "butt")}"')
            attrs.append(f'stroke-linejoin="{el.get(A + "strokeLineJoin", "miter")}"')
            attrs.append(f'stroke-miterlimit="{num(el, "strokeMiterLimit", 4)}"')
        return f'<path {" ".join(attrs)}/>'

    def children(self, parent):
        out = []
        clips = 0
        for el in parent:
            if el.tag == 'path':
                out.append(self.path(el))
            elif el.tag == 'group':
                out.append(self.group(el))
            elif el.tag == 'clip-path':
                # A clip-path clips the siblings after it in the same group.
                cid = self.new_id('c')
                self.defs.append(f'<clipPath id="{cid}"><path d="{el.get(A + "pathData")}"/></clipPath>')
                clips += 1
                out.append(f'<g clip-path="url(#{cid})">')
        return ''.join(out) + '</g>' * clips

    def group(self, el):
        px, py = num(el, 'pivotX', 0), num(el, 'pivotY', 0)
        tx, ty = num(el, 'translateX', 0), num(el, 'translateY', 0)
        r = num(el, 'rotation', 0)
        sx, sy = num(el, 'scaleX', 1), num(el, 'scaleY', 1)
        t = (f'translate({tx + px} {ty + py}) rotate({r}) scale({sx} {sy}) '
             f'translate({-px} {-py})')
        return f'<g transform="{t}">{self.children(el)}</g>'

    def vector(self, root):
        vw, vh = num(root, 'viewportWidth', 24), num(root, 'viewportHeight', 24)
        w, h = num(root, 'width', vw), num(root, 'height', vh)
        body = self.children(root)
        alpha = num(root, 'alpha', 1)
        if alpha < 1:
            body = f'<g opacity="{alpha}">{body}</g>'
        tint = parse_color(root.get(A + 'tint'), self.colors)
        if tint:
            # Android tints vectors with SRC_IN: every painted pixel takes the tint color.
            body = re.sub(r'(fill|stroke|stop-color)="#[0-9a-f]{6}"', rf'\1="{tint[0]}"', body)
        defs = f'<defs>{"".join(self.defs)}</defs>' if self.defs else ''
        # flutter_svg sizes a picture by its viewBox, so the viewBox is the size in dp and the
        # viewport is scaled into it.
        return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
                f'viewBox="0 0 {w} {h}">{defs}'
                f'<g transform="scale({w / vw} {h / vh})">{body}</g></svg>')


def default_ref(root):
    """The drawable a selector or single-item layer-list shows in its normal state."""
    items = [i for i in root if i.tag == 'item']
    if root.tag == 'selector':
        plain = [i for i in items if not any(k.startswith(A + 'state_') for k in i.attrib)]
        items = plain[-1:] or items[-1:]
    elif root.tag != 'layer-list' or len(items) != 1:
        return None
    ref = items[0].get(A + 'drawable') if items else None
    return ref[10:] if ref and ref.startswith('@drawable/') else None


def main():
    args = sys.argv[1:]
    only = None
    if args[:1] == ['--only']:
        only = set(filter(None, args[1].split(',')))
        args = args[2:]
    *res_dirs, out = args
    if not res_dirs:
        sys.exit(__doc__)
    colors = load_colors(res_dirs)
    found = {}  # name -> (density rank, path)
    for res in res_dirs:
        for d in os.listdir(res):
            if not d.startswith('drawable'):
                continue
            quals = d.split('-')[1:]
            if any(q not in DENSITY + ['anydpi', 'v21', 'v23', 'v24', 'v26', 'v31'] for q in quals):
                continue  # night, ldrtl, watch, sw600dp and the like
            dens = next((q for q in quals if q in DENSITY), '')
            rank = DENSITY.index(dens)
            for f in os.listdir(os.path.join(res, d)):
                name, ext = os.path.splitext(f)
                if name not in found or rank < found[name][0]:
                    found[name] = (rank, os.path.join(res, d, f))
    os.makedirs(out, exist_ok=True)
    skipped = []
    svgs = {}

    def convert(name, seen=()):
        if name in svgs:
            return svgs[name]
        if name not in found or name in seen:
            return None
        path = found[name][1]
        if not path.endswith('.xml'):
            return None
        root = ET.parse(path).getroot()
        if root.tag == 'vector':
            try:
                svgs[name] = Converter(colors, found).vector(root)
            except ValueError:  # sizes from @integer or @dimen references
                svgs[name] = None
        elif (ref := default_ref(root)) is not None:
            svgs[name] = convert(ref, seen + (name,))
        else:
            svgs[name] = None
        return svgs[name]

    count = 0
    for name, (_, path) in sorted(found.items()):
        if only is not None and name not in only:
            continue
        if path.endswith('.xml'):
            svg = convert(name)
            if svg is None:
                skipped.append(name)
                continue
            with open(os.path.join(out, name + '.svg'), 'w') as f:
                f.write(svg)
        else:
            with open(path, 'rb') as src, open(os.path.join(out, os.path.basename(path)), 'wb') as dst:
                dst.write(src.read())
        count += 1
    missing = sorted((only or set()) - set(found))
    print(f'{count} drawables written, skipped: {skipped}, not found: {missing}', file=sys.stderr)
    if only is not None and (skipped or missing):
        sys.exit(1)


if __name__ == '__main__':
    main()
