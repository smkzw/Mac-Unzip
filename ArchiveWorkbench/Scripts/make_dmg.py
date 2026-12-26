#!/usr/bin/env python3
"""The disk image of Mac 解霸: its window is the short installation guide, and it holds the app, the full
guide and, in a build macOS stops, the way to 「仍要打开」.

It is the family's installer, the one MedDRA Browser and WHO Drug ship with. The two pages in dmg/
beside this script are the family's template, and headless Chrome or Edge renders them, so the pages are
drawn with the fonts of macOS and nothing of the build machine is in them.

    python3 Scripts/make_dmg.py --app <MacUnzip.app> --target <MacUnzip-2.0.dmg> --version 2.0 [--notarized]

The image stays unsigned: without notarization a signature only makes macOS stop the image itself before
anyone can read it. The app inside carries its own signature, and a browser download is stopped the
first time whatever the package looks like, which is what the steps in the window are about.
"""

from __future__ import annotations

import argparse
import base64
import contextlib
import os
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
PAGES, ICON_PICTURE = SCRIPTS / "dmg", SCRIPTS.parent / "Assets" / "logo-v2.png"
VOLUME, MINIMUM = "MacUnzip", "macOS 26 及以上"
GUIDE, UNBLOCK = "安装与配置指引.pdf", "放行入口.inetloc"
SECURITY_PANE = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security"  # where 「仍要打开」 appears
WINDOW, PICTURE, ICON = (752, 580), ".background/background.png", 80  # window content in points; what Finder draws there
# 752 wide, not 780: a Finder set to open folders in tabs draws the picture in a tab, beside the sidebar of the window that hosts it.
# A 920-point window with a 166-point sidebar leaves 754. A window of its own takes exactly this size.
PAPER = (251, 252, 253)  # Visual KV v1.0 cold-white canvas (#FBFCFD)
ICONS = {  # item: Finder position. Measured on macOS 27 at this icon size: the 80-point tile is centred on x and runs from y - 36 to y + 44
    "app": (100, 176), "Applications": (572, 176), GUIDE: (472, 395), UNBLOCK: (612, 395),
}
OUT_OF_SIGHT = {PICTURE.rpartition("/")[0]: (940, 480)}  # a Mac set to show hidden files lists the picture's folder: not over the guide


def run(*command: object) -> str:
    result = subprocess.run([str(item) for item in command], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(f"{Path(str(command[0])).name} failed ({result.returncode}):\n{result.stdout}{result.stderr}")
    return result.stdout


def chrome() -> Path:
    """Headless Chrome or Edge: what renders the pages of the installation guide."""
    for name in ("Google Chrome", "Microsoft Edge"):
        for folder in (Path("/Applications"), Path.home() / "Applications"):
            binary = folder / f"{name}.app/Contents/MacOS/{name}"
            if binary.is_file():
                return binary
    raise SystemExit("Rendering the guide needs Google Chrome or Microsoft Edge; neither is in Applications.")


def render(page: str, target: Path, kind: str, *options: str) -> None:
    """Have headless Chrome write one page into a file: ``screenshot`` for a picture, ``print-to-pdf`` for a PDF."""
    with tempfile.TemporaryDirectory(prefix="macunzip-render-") as name:
        source = Path(name) / "page.html"
        source.write_text(page, encoding="utf-8")
        run(chrome(), "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
            f"--user-data-dir={name}/profile", f"--{kind}={target}", *options, source.as_uri())


def picture(path: Path, side: int | None = None) -> str:
    """A PNG to embed in a page, shrunk to a square first when the page shows it small."""
    with tempfile.TemporaryDirectory(prefix="macunzip-picture-") as name:
        if side:
            run("sips", "-z", side, side, path, "--out", Path(name) / path.name)
            path = Path(name) / path.name
        return "data:image/png;base64," + base64.b64encode(path.read_bytes()).decode()


def gatekeeper(page: str, notarized: bool) -> str:
    """Keep what a build needs of what stands between two markers: ``stopped`` is read when macOS stops the app
    the first time, ``signed`` when it does not. ``{{last}}`` is the number of the step that comes after."""
    for name, keep in (("stopped", not notarized), ("signed", notarized)):
        block = re.compile(rf" *<!-- {name} -->.*?<!-- /{name} -->\n?", re.S)
        page = block.sub(lambda found: found.group(0) if keep else "", page)
    return page.replace("{{last}}", "④" if not notarized else "②")


def window_page(version: str, notarized: bool) -> str:
    """The window as a page: the icon positions go in as style variables; Finder draws the icon names itself."""
    app, applications, guide = (ICONS[name] for name in ("app", "Applications", GUIDE))
    lengths = {"width": WINDOW[0], "height": WINDOW[1], "app-x": app[0], "app-y": app[1], "apps-x": applications[0], "guide-x": guide[0]}
    css = ":root{" + "".join(f"--{key}:{value}px;" for key, value in lengths.items())
    css += "--paper:" + " ".join(str(value) for value in PAPER) + ";}"
    page = (PAGES / "background.html").read_text(encoding="utf-8").replace("/*{{layout}}*/", css).replace("{{meta}}", f"{MINIMUM} · {version}")
    return gatekeeper(page, notarized)


def guide_page(window_picture: Path, image_name: str, notarized: bool) -> str:
    """The installation and set-up guide as a page, its pictures inside."""
    page = (PAGES / "guide.html").read_text(encoding="utf-8")
    for key, value in ({"{{background}}": picture(window_picture), "{{icon}}": picture(ICON_PICTURE, 160), "{{dmg}}": image_name}.items()):
        page = page.replace(key, value)
    return gatekeeper(page, notarized)


def window(version: str, notarized: bool, target: Path) -> None:
    """Render the window at twice its size and tag it 144 dpi, so that Finder shows it at the size of the window.
    Headless Chrome once in a while captures a page with one tile left unpainted. Two renders of one page come out
    byte for byte the same, so a second one that differs means one of the two is broken: render again, and stop
    after three tries."""
    options = ("--hide-scrollbars", "--force-device-scale-factor=2", f"--window-size={WINDOW[0]},{WINDOW[1]}")
    page = window_page(version, notarized)
    with tempfile.TemporaryDirectory(prefix="macunzip-picture-") as name:
        render(page, target, "screenshot", *options)
        for _ in (1, 2):
            again = Path(name) / "again.png"
            render(page, again, "screenshot", *options)
            if again.read_bytes() == target.read_bytes():
                break
        else:
            raise SystemExit("Two renders of the window differ: Chrome did not paint the whole page. Build again.")
    run("sips", "--setProperty", "dpiWidth", "144", "--setProperty", "dpiHeight", "144", target)


def guide(window_picture: Path, image_name: str, notarized: bool) -> bytes:
    """Render the guide into the PDF that lies next to the app in the disk image."""
    with tempfile.TemporaryDirectory(prefix="macunzip-guide-") as name:
        target = Path(name) / GUIDE
        render(guide_page(window_picture, image_name, notarized), target, "print-to-pdf", "--no-pdf-header-footer")
        return target.read_bytes()


def alias(volume: str, path: str) -> bytes:
    """A version-3 Finder alias that names one file by volume and path alone, so nothing of the build machine is in it."""
    folder, _, name = path.rpartition("/")

    def tagged(number: int, data: bytes) -> bytes:
        return struct.pack(">hh", number, len(data)) + data + b"\0" * (len(data) & 1)  # each tag starts on an even offset

    def wide(number: int, text: str) -> bytes:
        data = text.encode("utf-16be")
        return struct.pack(">hhh", number, len(data) + 2, len(data) // 2) + data

    body = b"".join([
        struct.pack(">hQ4shIIQI14s", 0, 0, b"H+\0\0", 0, 16, 17, 0, 0, b"\0" * 14),  # a file, with no dates or ids for Finder to match
        tagged(0, folder.encode()), struct.pack(">hhQhhQ", 16, 8, 0, 17, 8, 0), tagged(1, struct.pack(">I", 16)),  # parent, dates, folder ids
        tagged(2, f"{volume}:{folder}:{name}".encode()), wide(14, name), wide(15, volume),
        tagged(18, f"/{path}".encode()), tagged(19, f"/Volumes/{volume}".encode()), struct.pack(">hh", -1, 0),
    ])
    record = struct.pack(">4shh", b"\0\0\0\0", 0, 3) + body
    return record[:4] + struct.pack(">h", len(record)) + record[6:]  # the record carries its own length


def layout(volume: str, picture_path: str, icons: dict[str, tuple[int, int]], bounds: tuple[int, int, int, int]) -> bytes:
    """A whole ``.DS_Store``: the Finder window of a disk image, as one leaf node inside the buddy allocator Finder
    expects. The format is the one ``ds_store`` writes (github.com/al45tair/ds_store); its reader and Finder both read
    this output."""
    x, y, width, height = bounds
    paper = {f"backgroundColor{channel}": value / 255 for channel, value in zip(("Red", "Green", "Blue"), PAPER)}
    records = [
        (".", b"vSrn", b"long", struct.pack(">I", 1)),
        (".", b"bwsp", b"blob", plistlib.dumps({
            "ShowStatusBar": False, "WindowBounds": f"{{{{{x}, {y}}}, {{{width}, {height}}}}}", "ContainerShowSidebar": False,
            "PreviewPaneVisibility": False, "SidebarWidth": 135, "ShowTabView": False, "ShowToolbar": False, "ShowPathbar": False, "ShowSidebar": False,
        }, fmt=plistlib.FMT_BINARY)),
        (".", b"icvp", b"blob", plistlib.dumps({
            "viewOptionsVersion": 1, "backgroundType": 2, **paper,  # Finder 27 drops the whole record, picture included, when the colour keys are missing
            "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "arrangeBy": "none",
            "showIconPreview": False, "showItemInfo": False, "labelOnBottom": True, "textSize": 13.0, "iconSize": float(ICON),
            "scrollPositionX": 0.0, "scrollPositionY": 0.0, "backgroundImageAlias": alias(volume, picture_path),
        }, fmt=plistlib.FMT_BINARY)),
        (".", b"icvl", b"type", b"icnv"),
    ]
    records += [(name, b"Iloc", b"blob", struct.pack(">IIII", *point, 0xFFFFFFFF, 0xFFFF0000)) for name, point in icons.items()]

    def entry(name: str, code: bytes, kind: bytes, value: bytes) -> bytes:
        text = name.encode("utf-16be")
        return (struct.pack(">I", len(text) // 2) + text + code + kind
                + (struct.pack(">I", len(value)) if kind == b"blob" else b"") + value)

    node = struct.pack(">II", 0, len(records)) + b"".join(entry(*record) for record in sorted(records, key=lambda record: (record[0].lower(), record[1])))
    if len(node) > 4096:
        raise RuntimeError("The window's layout is too large")
    data = bytearray(8192 + 8192 + 4)
    data[:36] = struct.pack(">I4sIII16s", 1, b"Bud1", 2048, 2048, 2048, bytes.fromhex("0000100c000000870000200b00000000"))
    data[36:56] = struct.pack(">IIIII", 2, 0, len(records), 1, 4096)  # root node (block number), levels, records, nodes, page size
    free = {width: [1 << width] for width in (*range(6, 11), 12, *range(14, 31))}  # widths 5 and 13 are the two blocks in use
    root = struct.pack(">II", 3, 0) + struct.pack(">256I", 2048 | 11, 32 | 5, 8192 | 13, *([0] * 253))  # block addresses: offset OR width
    root += struct.pack(">IB4sI", 1, 4, b"DSDB", 1)  # the table of contents: one name, which is block 1
    for width in range(32):
        blocks = free.get(width, [])
        root += struct.pack(">I", len(blocks)) + struct.pack(f">{len(blocks)}I", *blocks)
    data[2052:2052 + len(root)] = root  # a block's content starts four bytes into it
    data[8196:8196 + len(node)] = node
    return bytes(data)


def shortcut() -> bytes:
    """The file that opens System Settings at 「安全性」. Gatekeeper lets it through, where it stops any script in the image."""
    return plistlib.dumps({"URL": SECURITY_PANE})


def unregister(app: Path) -> None:
    if app.is_dir():
        subprocess.run(["/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                        "LaunchServices.framework/Support/lsregister", "-u", app], check=False)


@contextlib.contextmanager
def mounted(image: Path, app_name: str):
    """A disk image attached read-only where nothing browses it, for the length of the block."""
    with tempfile.TemporaryDirectory(prefix="macunzip-mount-") as name:
        run("hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", name, image)
        try:
            yield Path(name)
        finally:
            unregister(Path(name) / app_name)
            run("hdiutil", "detach", "-quiet", name)


def make(app: Path, target: Path, version: str, notarized: bool) -> None:
    """Build the image from the app, and read it back: the app's signature has to survive inside, and nothing may be
    in it besides the app, the way to Applications, the guide, the picture and, when there is one, the way in."""
    with tempfile.TemporaryDirectory(prefix="macunzip-dmg-") as name:
        try:
            build_image(app, target, version, notarized, Path(name))
        finally:
            unregister(Path(name) / "staging" / app.name)


def build_image(app: Path, target: Path, version: str, notarized: bool, work: Path) -> None:
    volume, staging = f"{VOLUME} {version}", work / "staging"
    unpacked = work / "unpacked.dmg"
    (staging / ".background").mkdir(parents=True)
    shutil.copytree(app, staging / app.name, symlinks=True)
    os.symlink("/Applications", staging / "Applications")
    if not notarized:
        (staging / UNBLOCK).write_bytes(shortcut())
    window(version, notarized, staging / PICTURE)
    (staging / GUIDE).write_bytes(guide(staging / PICTURE, target.name, notarized))
    items = {app.name if name == "app" else name: ICONS[name] for name in ICONS if not (notarized and name == UNBLOCK)}
    (staging / ".DS_Store").write_bytes(layout(volume, PICTURE, {**items, **OUT_OF_SIGHT}, (240, 160, WINDOW[0], WINDOW[1] + 28)))
    run("hdiutil", "create", "-quiet", "-volname", volume, "-srcfolder", staging, "-format", "UDZO", unpacked)
    # Converted, not created: LZFSE is a quarter smaller than zlib. hdiutil convert crashes on macOS 27
    # when the file is there already, so it is never written over one.
    target.unlink(missing_ok=True)
    run("hdiutil", "convert", "-quiet", unpacked, "-format", "ULFO", "-o", target)
    run("hdiutil", "verify", "-quiet", target)
    with mounted(target, app.name) as disc:
        run("codesign", "--verify", "--deep", "--strict", disc / app.name)
        found = sorted(item.name for item in disc.iterdir())  # rglob would descend into the link to the real Applications folder
        if found != sorted([*items, ".DS_Store", ".background"]):
            raise SystemExit(f"The image holds {found} instead of {sorted([*items, '.DS_Store', '.background'])}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--app", required=True, type=Path, help="the built and signed MacUnzip.app")
    parser.add_argument("--target", required=True, type=Path, help="the .dmg to write")
    parser.add_argument("--version", required=True)
    parser.add_argument("--notarized", action="store_true", help="a build Apple notarized: nothing to let through, so no way in")
    arguments = parser.parse_args()
    if not (arguments.app / "Contents" / "MacOS").is_dir():
        raise SystemExit(f"{arguments.app} is not an app bundle")
    arguments.target.parent.mkdir(parents=True, exist_ok=True)
    make(arguments.app.resolve(), arguments.target.resolve(), arguments.version, arguments.notarized)


if __name__ == "__main__":
    main()
