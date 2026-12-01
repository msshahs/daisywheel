# dmgbuild settings (MIT tool, pinned in scripts/release.sh). Writes the Finder layout directly; Finder is never driven.
# dmgbuild -s release/dmg/settings.py -D app=<path/App.app> -D background=<background.tiff> "<Volume>" <out.dmg>
import os.path

app = defines["app"]
name = os.path.basename(app)

format = "UDZO"                      # zlib: opens on every macOS; smaller formats save little on a ~10 MB app
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")   # volume icon
background = defines["background"]   # 660 × 400 pt, 1x + 2x TIFF made from background.svg

window_rect = ((200, 140), (660, 400))
default_view = "icon-view"
show_status_bar = show_tab_view = show_toolbar = show_pathbar = show_sidebar = False
icon_size = 128
text_size = 13
icon_locations = {name: (170, 200), "Applications": (490, 200)}   # match the slots drawn in background.svg
hide_extension = [name]
