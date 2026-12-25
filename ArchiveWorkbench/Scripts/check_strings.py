#!/usr/bin/env python3
"""Fails when a string the app shows has no English translation.

The interface is written in Chinese and shown in English through
App/Resources/Localizable.xcstrings: L("…") looks the catalog up, and so does
SwiftUI for a literal title such as Button("…"). A string missing there would
show up in Chinese in the English interface, so every Chinese string literal
in App/Sources has to be in the catalog, translated, and nothing else is.
Usage: Scripts/check_strings.py
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
catalog = json.loads((ROOT / "App/Resources/Localizable.xcstrings").read_text())["strings"]
literal = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
chinese = re.compile(r"[\u4e00-\u9fff]")
escapes = {'"': '"', "\\": "\\", "n": "\n", "t": "\t"}


def unescape(text):
    out, i = [], 0
    while i < len(text):
        if text[i] == "\\" and i + 1 < len(text) and text[i + 1] in escapes:
            out.append(escapes[text[i + 1]])
            i += 2
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def translated(text):
    english = catalog.get(text, {}).get("localizations", {}).get("en", {})
    return english.get("stringUnit", {}).get("state") == "translated"


shown = set()
for source in sorted((ROOT / "App/Sources").glob("*.swift")):
    for found in literal.findall(source.read_text()):
        text = unescape(found)
        if chinese.search(text):
            shown.add(text)

missing = sorted(text for text in shown if not translated(text))
stale = sorted(text for text in catalog if text not in shown)
for text in missing:
    print(f"no English translation: {text}")
for text in stale:
    print(f"in the catalog, not shown anywhere: {text}")
print(f"{len(shown)} strings shown, {len(shown) - len(missing)} translated, {len(stale)} stale")
finder = ROOT / "FinderExtension"
keys = {key for key in literal.findall((finder / "FinderSync.swift").read_text()) if chinese.search(key)}
for lang in ("zh-Hans", "en"):
    folder = finder / f"{lang}.lproj"
    strings = dict(re.findall(r'"(.+?)" = "(.+?)";', (folder / "Localizable.strings").read_text()))
    available = {key for key, value in strings.items() if value.strip() and (lang != "en" or not chinese.search(value))}
    missing.extend(keys - available)
    stale.extend(strings.keys() - keys)
    if not re.search(r'"CFBundleDisplayName" = ".+?";', (folder / "InfoPlist.strings").read_text()):
        missing.append(f"{lang} CFBundleDisplayName")
    print(f"Finder {lang}: {len(keys)} keys, missing {sorted(keys - available)}, stale {sorted(strings.keys() - keys)}")
sys.exit(1 if missing or stale else 0)
