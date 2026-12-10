# The window the disk image opens to. package_release.sh runs dmgbuild with
# this file and passes the paths in with -D; the picture, the guide and the
# way in to Privacy & Security come from Scripts/dmg_guide.swift. Positions
# are where the centre of an icon goes, counted from the top-left of the
# window's content, and are the ones dmg_guide.swift draws around.
import os

assets = defines["assets"]
guide = "安装与配置指引.pdf"
way_in = "放行入口.inetloc"
legal = "许可与声明 · Legal"

files = [
    (defines["app"], "MacUnzip.app"),
    (os.path.join(assets, guide), guide),
    (os.path.join(assets, "legal"), legal),
]
# The way in is only of use where there is something to let through: a
# notarized build does not ship it.
if os.path.exists(os.path.join(assets, way_in)):
    files.append((os.path.join(assets, way_in), way_in))
symlinks = {"Applications": "/Applications"}
# Only loose files: hiding an extension writes a Finder attribute onto the
# file, and the signature of the app is verified without one.
hide_extensions = [guide, way_in]
icon_locations = {
    "MacUnzip.app": (128, 142),
    "Applications": (330, 142),
    way_in: (512, 142),
    guide: (632, 142),
    legal: (640, 410),
    # The picture and the volume icon, out of the window as it opens; Finder
    # would put them over the text on a Mac that shows hidden files.
    ".background.tiff": (880, 600),
    ".VolumeIcon.icns": (1000, 600),
}
background = os.path.join(assets, "background.tiff")
icon = os.path.join(assets, "VolumeIcon.icns")
window_rect = ((200, 220), (720, 520))
icon_size = 80.0
text_size = 12.0
show_status_bar = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_tab_view = False
arrange_by = None
format = "UDZO"
filesystem = "HFS+"
