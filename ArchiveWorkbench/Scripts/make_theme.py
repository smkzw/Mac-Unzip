#!/usr/bin/env python3
"""Write the app's colour sets from the family's design tokens.

Mac 解霸 is one of a family of apps that share one look: a paper background,
white surfaces on it, one warm gray for text, and a single amber accent. The
tokens live in the stylesheet of the reference app (MedDRA Browser), in its
`:root` block for light and its dark block beside it. This reads both and
writes one colour set per colour into the app's asset catalog, with the dark
look as the set's dark appearance, so the app follows the system's appearance
on its own.

The interface then names colours by meaning (`Theme.paper`, `Theme.accent`),
and no value is written anywhere else in the app.

usage: python3 Scripts/make_theme.py /path/to/frontend/src/styles.css
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

CATALOG = Path(__file__).resolve().parents[1] / "App/Resources/Assets.xcassets"
# A colour only the reference app has (the levels of its hierarchy).
LEFT_OUT = ("lv-", "scrim")


def blocks(css: str) -> tuple[dict[str, str], dict[str, str]]:
    def tokens(selector: str) -> dict[str, str]:
        found = re.search(re.escape(selector) + r"\s*\{(.*?)\n\}", css, re.S)
        if not found:
            raise SystemExit(f"make_theme: no `{selector} {{ … }}` block in the stylesheet")
        return dict(re.findall(r"--([a-z0-9-]+)\s*:\s*([^;]+);", found.group(1)))

    return tokens(":root"), tokens(':root[data-theme="dark"]')


def components(value: str) -> dict[str, str] | None:
    """An sRGB colour as the components of a colour set; None for anything else."""
    value = value.strip()
    short = re.fullmatch(r"#([0-9a-fA-F])([0-9a-fA-F])([0-9a-fA-F])", value)
    if short:
        value = "#" + "".join(digit * 2 for digit in short.groups())
    hex6 = re.fullmatch(r"#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})", value)
    rgba = re.fullmatch(r"rgba\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*([\d.]+)\s*\)", value)
    # The way a color set writes a channel: `0xF3`. Written `F3`, the compiler
    # takes the digits for something else, and the app is drawn in the wrong color.
    if hex6:
        channels, alpha = ["0x" + channel.upper() for channel in hex6.groups()], "1.000"
    elif rgba:
        channels = [f"0x{int(channel):02X}" for channel in rgba.groups()[:3]]
        alpha = f"{float(rgba.group(4)):.3f}"
    else:
        return None
    return dict(zip(("red", "green", "blue"), channels)) | {"alpha": alpha}


def name_of(token: str) -> str:
    """`paper-2` as one word: `paper2`."""
    head, *rest = token.split("-")
    return head + "".join(part.capitalize() for part in rest)


def write(name: str, light: dict[str, str], dark: dict[str, str] | None = None) -> None:
    def entry(colors: dict[str, str], dark_look: bool) -> dict:
        entry = {"idiom": "universal", "color": {"color-space": "srgb", "components": colors}}
        if dark_look:
            entry["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
        return entry

    # Without a dark look the colour is the same in both.
    looks = [entry(light, False)] + ([entry(dark, True)] if dark else [])
    contents = {"colors": looks, "info": {"author": "xcode", "version": 1}}
    folder = CATALOG / f"{name}.colorset"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "Contents.json").write_text(json.dumps(contents, indent=2, separators=(",", " : ")) + "\n", encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    light, dark = blocks(Path(sys.argv[1]).read_text(encoding="utf-8"))

    def looks(token: str) -> list[dict[str, str] | None]:
        return [components(look[token]) if token in look else None for look in (light, dark)]

    written = []
    for token, value in light.items():
        # What is not one colour (a font, a duration, a shadow) is passed over.
        if token.startswith(LEFT_OUT) or components(value) is None:
            continue
        pair = looks(token)
        if None in pair:
            raise SystemExit(f"make_theme: --{token} has no dark value")
        write(name_of(token), *pair)
        written.append(token)

    # The accent's fill is a gradient, which a colour set cannot hold: its two
    # stops become two colours of their own.
    stops = []
    for look in (light, dark):
        gradient = re.fullmatch(r"linear-gradient\(\s*180deg\s*,\s*(.+?)\s*,\s*(.+?)\s*\)", look["accent-fill"])
        if not gradient:
            raise SystemExit("make_theme: --accent-fill is not a top-to-bottom gradient of two colours")
        stops.append([components(stop) for stop in gradient.groups()])
    if None in stops[0] + stops[1]:
        raise SystemExit("make_theme: --accent-fill is not a gradient of two colours")
    for index, side in enumerate(("Top", "Bottom")):
        write("accentFill" + side, stops[0][index], stops[1][index])
    # System controls take the accent from this one, by its name.
    write("AccentColor", *looks("accent"))

    # What is read on the accent's fill, and what floats over the content is
    # shaded with: both taken from the rules that use them.
    css = Path(sys.argv[1]).read_text(encoding="utf-8")
    on_accent = re.search(r"\.btn\.primary\s*\{[^}]*?color:\s*(#[0-9a-fA-F]{3,6})", css)
    shade = re.search(r"--shadow-2:[^;]*?rgba\([^)]*\)", css)
    # The wash of the accent at the top left of the window, where the reference app's rule for its shell has it.
    wash = re.search(r"radial-gradient\([^;]*?(rgba\([^)]*\))", css)
    if not on_accent or not shade or not wash:
        raise SystemExit("make_theme: the stylesheet has no .btn.primary text color, no --shadow-2 or no radial-gradient wash")
    write("inkOnAccent", components(on_accent.group(1)))
    # Opaque: how faint the shade is, is left to the view that casts it.
    write("shadow", components(shade.group(0)[shade.group(0).index("rgba"):]) | {"alpha": "1.000"})
    write("wash", components(wash.group(1)))

    print(f"wrote {len(written) + 6} colour sets to {CATALOG.name}")


if __name__ == "__main__":
    main()
