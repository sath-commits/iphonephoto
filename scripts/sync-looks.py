#!/usr/bin/env python3
"""Copies every film's constants from src/film/looks.ts into ios/Engine/Look.swift.

The web app is where films are tuned, so the Swift file is written from it:

    python3 scripts/sync-looks.py

Only the `static let <id> = Look(...)` bodies are rewritten. Comments and everything else stay.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
ts = (root / 'src/film/looks.ts').read_text()
swift_path = root / 'ios/Engine/Look.swift'
swift = swift_path.read_text()


def field(body, name):
    m = re.search(r"\n  %s: (.*?),\n" % name, body)
    if not m:
        sys.exit(f'missing {name}')
    return m.group(1).strip()


def inner(body, name):
    """The fields of a one-line object such as `grain: { amount: 1, cells: 2 }`."""
    text = field(body, name)
    return re.sub(r"^\{\s*|\s*\}$", '', text)


count = 0
for m in re.finditer(r"\nconst (\w+): Look = \{(.*?)\n\};", ts, re.S):
    look_id, body = m.group(1), m.group(2) + '\n'
    bands = re.findall(r"B\(([^)]*)\)", re.search(r"  bands: \[\n(.*?)\n  \],", body, re.S).group(1))
    if len(bands) != 8:
        sys.exit(f'{look_id}: expected 8 bands')
    b = [f"Band({', '.join(x.strip() for x in band.split(','))})" for band in bands]
    text = f"""    static let {look_id} = Look(
        id: "{look_id}", name: {field(body, 'name').replace("'", '"')}, blurb: {field(body, 'blurb').replace("'", '"')},
        soften: {field(body, 'soften')}, exposure: {field(body, 'exposure')}, wb: {field(body, 'wb')},
        contrast: {field(body, 'contrast')}, pivot: {field(body, 'pivot')}, knee: {field(body, 'knee')}, white: {field(body, 'white')}, keep: {field(body, 'keep')},
        black: {field(body, 'black')}, vignette: {field(body, 'vignette')},
        shadowTint: {field(body, 'shadowTint')}, shadowRange: {field(body, 'shadowRange')},
        highlightTint: {field(body, 'highlightTint')},
        saturation: {field(body, 'saturation')}, density: {field(body, 'density')},
        bands: [
            {', '.join(b[:4])},
            {', '.join(b[4:])},
        ],
        bloom: .init({inner(body, 'bloom')}),
        halation: .init({inner(body, 'halation')}),
        grain: .init({inner(body, 'grain')}))
"""
    pattern = re.compile(r"    static let %s = Look\(\n.*?\)\)\n" % look_id, re.S)
    if not pattern.search(swift):
        sys.exit(f'{look_id} is not in Look.swift')
    swift = pattern.sub(lambda _: text, swift, count=1)
    count += 1

swift_path.write_text(swift)
print(f'wrote {count} films to {swift_path.relative_to(root)}')
