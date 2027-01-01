"""Inventory of tags, attributes, effects and properties found in Alight Motion XML exports.

Usage:
  python3 -I tools/am_inventory.py OUT.json FILE_OR_DIR...
  python3 -I tools/am_inventory.py --selftest

Input files are untrusted: DOCTYPE/ENTITY declarations, oversize files and deep nesting are rejected.
Output never contains values of attributes that can hold names, paths or media references.
"""
import collections
import json
import pathlib
import re
import sys
import tempfile
import xml.etree.ElementTree as ET

MAX_BYTES = 20 * 1024 * 1024
MAX_DEPTH = 64
MAX_SAMPLES = 12
# Attributes whose values may identify people, devices or media; counted, never sampled.
PRIVATE_ATTRS = {"title", "label", "filename", "uri", "src", "fillImage", "fillVideo", "text", "font"}
HEADER_RE = re.compile(rb"<!--(.*?)-->", re.S)


class Rejected(Exception):
    pass


def safe_parse(data: bytes) -> ET.Element:
    if len(data) > MAX_BYTES:
        raise Rejected(f"file larger than {MAX_BYTES} bytes")
    if b"<!DOCTYPE" in data or b"<!ENTITY" in data:
        raise Rejected("DOCTYPE/ENTITY not allowed")
    root = ET.fromstring(data)
    stack = [(root, 1)]
    while stack:
        el, depth = stack.pop()
        if depth > MAX_DEPTH:
            raise Rejected(f"nesting deeper than {MAX_DEPTH}")
        stack.extend((c, depth + 1) for c in el)
    return root


def header(data: bytes) -> list:
    m = HEADER_RE.search(data[:1024])
    if not m:
        return []
    lines = [l.strip() for l in m.group(1).decode("utf-8", "replace").splitlines() if l.strip()]
    return [l for l in lines if not l.startswith("Exported:")]


def inventory(files):
    tags = collections.Counter()
    tag_files = collections.defaultdict(set)
    parents = collections.defaultdict(collections.Counter)
    attrs = collections.defaultdict(collections.Counter)
    samples = collections.defaultdict(set)
    effects = collections.defaultdict(lambda: {"count": 0, "files": set(), "properties": collections.Counter()})
    props = collections.Counter()
    per_file, rejected = [], []

    def sample(key, value):
        s = samples[key]
        if len(s) < MAX_SAMPLES:
            s.add(value)

    for path in files:
        data = path.read_bytes()
        try:
            root = safe_parse(data)
        except (Rejected, ET.ParseError) as e:
            rejected.append({"file": path.name, "reason": str(e)})
            continue
        per_file.append({"file": path.name, "header": header(data),
                         "amver": root.get("amver"), "amplatform": root.get("amplatform"),
                         "am": root.get("am"), "elements": sum(1 for _ in root.iter())})
        stack = [(root, None)]
        while stack:
            el, parent = stack.pop()
            tags[el.tag] += 1
            tag_files[el.tag].add(path.name)
            parents[el.tag][parent or "(root)"] += 1
            for k, v in el.attrib.items():
                attrs[el.tag][k] += 1
                if k not in PRIVATE_ATTRS:
                    sample(f"{el.tag}@{k}", v if len(v) <= 60 else v[:60] + "...")
            if el.tag == "effect":
                e = effects[el.get("id", "(no id)")]
                e["count"] += 1
                e["files"].add(path.name)
                for p in el.findall("property"):
                    e["properties"][f'{p.get("name")}:{p.get("type")}'] += 1
            if el.tag == "property":
                props[f'{parent}/{el.get("name")}:{el.get("type")}'] += 1
            stack.extend((c, el.tag) for c in el)

    return {
        "files": per_file,
        "rejected": rejected,
        "tags": {t: {"count": n, "files": len(tag_files[t]), "parents": dict(parents[t]),
                     "attributes": {a: {"count": c, "samples": sorted(samples.get(f"{t}@{a}", []))}
                                    for a, c in sorted(attrs[t].items())}}
                 for t, n in sorted(tags.items())},
        "effects": {i: {"count": e["count"], "files": len(e["files"]), "properties": dict(sorted(e["properties"].items()))}
                    for i, e in sorted(effects.items())},
        "properties": dict(sorted(props.items())),
    }


def collect(args):
    out = []
    for a in args:
        p = pathlib.Path(a)
        out.extend(sorted(p.rglob("*.xml")) if p.is_dir() else [p])
    return out


def selftest():
    for bad in (b'<!DOCTYPE x [<!ENTITY a "a">]><scene/>', b"<a>" * 70 + b"</a>" * 70):
        try:
            safe_parse(bad)
            raise AssertionError("should reject")
        except Rejected:
            pass
    data = b"<?xml version='1.0' ?><!--\nCreated by X\nExported: now\n1.0\n-->\n<scene title='secret' amver='1'><shape label='me.jpg' s='.rect'><effect id='e1'><property name='p' type='int' value='1'/></effect></shape></scene>"
    with tempfile.TemporaryDirectory() as d:
        tmp = pathlib.Path(d, "t.xml")
        tmp.write_bytes(data)
        inv = inventory([tmp])
    assert inv["files"][0]["header"] == ["Created by X", "1.0"]
    assert inv["effects"]["e1"]["properties"] == {"p:int": 1}
    assert inv["tags"]["scene"]["attributes"]["title"]["samples"] == []
    assert "me.jpg" not in json.dumps(inv)
    print("selftest ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        selftest()
    elif len(sys.argv) >= 3:
        inv = inventory(collect(sys.argv[2:]))
        pathlib.Path(sys.argv[1]).write_text(json.dumps(inv, indent=1, ensure_ascii=False), encoding="utf-8")
        print(f'{len(inv["files"])} parsed, {len(inv["rejected"])} rejected, {len(inv["tags"])} tags, {len(inv["effects"])} effects')
    else:
        sys.exit(__doc__)
