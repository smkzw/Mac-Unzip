#!/usr/bin/env python3
"""Generate Xcode sRGB color sets from the unified Visual KV v1.1 JSON tokens.

Default token source:
  1. /Users/smkzw/.orca/bots/app/memory/design-tokens.json (family master)
  2. ArchiveWorkbench/Config/design-tokens.json (local fallback mirror)

Pass --tokens <path> to read from an explicit token file.

Usage:
  python3 ArchiveWorkbench/Scripts/make_theme.py [--tokens /path/to/design-tokens.json]
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "App/Resources/Assets.xcassets"
MASTER_TOKENS = Path.home() / ".orca/bots/app/memory/design-tokens.json"
MIRROR_TOKENS = ROOT / "Config/design-tokens.json"

OBSOLETE_COLORSETS = (
    "paper",
    "paper2",
    "surface",
    "surface2",
    "surface3",
    "accentFillTop",
    "accentFillBottom",
    "focus",
    "wash",
)


def parse_color(value: Any) -> dict[str, str]:
    """Convert #RGB, #RRGGBB, rgba(r,g,b,a), or [r,g,b] into Xcode sRGB components."""
    if isinstance(value, list) and len(value) == 3:
        r, g, b = (int(channel) for channel in value)
        return {
            "red": f"0x{r:02X}",
            "green": f"0x{g:02X}",
            "blue": f"0x{b:02X}",
            "alpha": "1.000",
        }

    if not isinstance(value, str):
        raise SystemExit(f"make_theme: unsupported color value: {value!r}")

    text = value.strip()
    short = re.fullmatch(r"#([0-9a-fA-F])([0-9a-fA-F])([0-9a-fA-F])", text)
    if short:
        text = "#" + "".join(digit * 2 for digit in short.groups())

    hex6 = re.fullmatch(r"#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})", text)
    if hex6:
        r, g, b = (channel.upper() for channel in hex6.groups())
        return {
            "red": f"0x{r}",
            "green": f"0x{g}",
            "blue": f"0x{b}",
            "alpha": "1.000",
        }

    rgba = re.fullmatch(
        r"rgba\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*([\d.]+)\s*\)", text
    )
    if rgba:
        r, g, b = (int(channel) for channel in rgba.groups()[:3])
        alpha = float(rgba.group(4))
        return {
            "red": f"0x{r:02X}",
            "green": f"0x{g:02X}",
            "blue": f"0x{b:02X}",
            "alpha": f"{alpha:.3f}",
        }

    raise SystemExit(f"make_theme: could not parse color string: {value!r}")


def colorset(
    name: str, light: dict[str, str], dark: dict[str, str] | None = None
) -> dict[str, Any]:
    def entry(components: dict[str, str], is_dark: bool) -> dict[str, Any]:
        item: dict[str, Any] = {
            "idiom": "universal",
            "color": {
                "color-space": "srgb",
                "components": components,
            },
        }
        if is_dark:
            item["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
        return item

    colors = [entry(light, False)]
    if dark is not None:
        colors.append(entry(dark, True))

    return {"colors": colors, "info": {"author": "xcode", "version": 1}}


def get_path(obj: dict[str, Any], path: str) -> Any:
    current: Any = obj
    for part in path.split("."):
        if isinstance(current, list):
            current = current[int(part)]
        else:
            current = current[part]
    return current


def resolve_token_file(explicit: str | None) -> Path:
    if explicit:
        path = Path(explicit).expanduser().resolve()
        if not path.is_file():
            raise SystemExit(f"make_theme: token file not found: {path}")
        return path
    if MASTER_TOKENS.is_file():
        return MASTER_TOKENS
    if MIRROR_TOKENS.is_file():
        return MIRROR_TOKENS
    raise SystemExit(
        f"make_theme: neither {MASTER_TOKENS} nor {MIRROR_TOKENS} exists"
    )


def build_mapping(tokens: dict[str, Any]) -> tuple[dict[str, tuple[Any, Any]], dict[str, Any]]:
    light = tokens["themes"]["light"]
    dark = tokens["themes"]["dark"]
    brand = tokens["brandFamily"]

    def pair(path: str) -> tuple[Any, Any]:
        return get_path(light, path), get_path(dark, path)

    dual: dict[str, tuple[Any, Any]] = {
        # Surfaces
        "canvas": pair("bg.canvas"),
        "dataSurface": pair("bg.dataSurface"),
        "dataSubtle": pair("bg.dataSubtle"),
        "elevated": pair("bg.elevated"),
        # Glass
        "chromeBg": pair("glass.chromeBg"),
        "glassCardTop": pair("glass.cardGradient.0"),
        "glassCardMid": pair("glass.cardGradient.1"),
        "glassCardBottom": pair("glass.cardGradient.2"),
        "glassThin": pair("glass.thinBg"),
        "rimBorder": pair("glass.rimBorder"),
        "specularHighlight": pair("glass.specularHighlight"),
        # Borders
        "line": pair("border.subtle"),
        "lineStrong": pair("border.strong"),
        "divider": pair("border.divider"),
        # Ink
        "ink": pair("ink.primary"),
        "ink2": pair("ink.body"),
        "ink3": pair("ink.muted"),
        "ink4": pair("ink.tertiary"),
        # Interactive (amber)
        "accent": pair("interactive.primary"),
        "AccentColor": pair("interactive.primary"),
        "accentGradientStart": pair("interactive.primaryGradientStart"),
        "accentGradientEnd": pair("interactive.primaryGradientEnd"),
        "textAccent": pair("interactive.textAccent"),
        "textAccentHover": pair("interactive.textAccentHover"),
        # KV has no onRisk key. Use the light surface and dark canvas.
        "inkOnRisk": (light["bg"]["dataSurface"], dark["bg"]["canvas"]),
        "accentHover": pair("interactive.primaryHover"),
        "accentActive": pair("interactive.primaryActive"),
        "inkOnAccent": pair("interactive.onPrimary"),
        "accentSoft": pair("interactive.tint"),
        "accentLine": pair("interactive.focusRing"),
        "focusRing": pair("interactive.focusRing"),
        "rowHover": pair("interactive.rowHover"),
        "rowSelected": pair("interactive.rowSelected"),
        # Semantic alerts (warm red/orange reserved)
        "risk": pair("semantic.p0.fg"),
        "riskSoft": pair("semantic.p0.bg"),
        "riskLine": pair("semantic.p0.border"),
        "high": pair("semantic.p1.fg"),
        "highSoft": pair("semantic.p1.bg"),
        "highLine": pair("semantic.p1.border"),
        "warn": pair("semantic.p2.fg"),
        "warnSoft": pair("semantic.p2.bg"),
        "warnLine": pair("semantic.p2.border"),
        "info": pair("semantic.p3.fg"),
        "infoSoft": pair("semantic.p3.bg"),
        "infoLine": pair("semantic.p3.border"),
        "ok": pair("semantic.ok.fg"),
        "okSoft": pair("semantic.ok.bg"),
        "okLine": pair("semantic.ok.border"),
        # Ambient & track
        "shadow": pair("shadow.rgb"),
        "well": pair("border.subtle"),
    }

    universal: dict[str, Any] = {
        "brandAnchor": brand["brandAnchor"],
    }
    return dual, universal


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Generate Assets.xcassets color sets from design-tokens.json"
    )
    parser.add_argument(
        "--tokens",
        default=None,
        help="Optional explicit path to design-tokens.json",
    )
    parser.add_argument("--check", action="store_true", help="Report mirror and catalog drift without writing")
    args = parser.parse_args()

    token_path = resolve_token_file(args.tokens)
    tokens = json.loads(token_path.read_text(encoding="utf-8"))

    if tokens.get("version") != "1.1.0":
        raise SystemExit("make_theme: expected KV 1.1.0")
    dual, universal = build_mapping(tokens)
    expected = {name: colorset(name, parse_color(a), parse_color(b)) for name, (a, b) in dual.items()}
    expected.update({name: colorset(name, parse_color(value)) for name, value in universal.items()})
    if args.check:
        drift = sorted(path.stem for path in CATALOG.glob("*.colorset") if path.stem not in expected)
        if not MIRROR_TOKENS.is_file() or MIRROR_TOKENS.read_bytes() != token_path.read_bytes():
            drift.append(str(MIRROR_TOKENS))
        for name, contents in expected.items():
            path = CATALOG / f"{name}.colorset/Contents.json"
            if not path.is_file() or json.loads(path.read_text(encoding="utf-8")) != contents:
                drift.append(name)
        if drift:
            raise SystemExit("make_theme: drift: " + ", ".join(drift))
        print(f"KV {tokens['version']}: mirror and {len(expected)} color sets match {token_path}")
        return

    if token_path.resolve() != MIRROR_TOKENS.resolve():
        shutil.copyfile(token_path, MIRROR_TOKENS)
    for name in OBSOLETE_COLORSETS:
        obsolete = CATALOG / f"{name}.colorset"
        if obsolete.is_dir():
            shutil.rmtree(obsolete)
    for name, contents in expected.items():
        folder = CATALOG / f"{name}.colorset"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "Contents.json").write_text(
            json.dumps(contents, indent=2, separators=(",", " : ")) + "\n", encoding="utf-8"
        )
    print(f"wrote {len(expected)} color sets from {token_path}")


if __name__ == "__main__":
    main()
