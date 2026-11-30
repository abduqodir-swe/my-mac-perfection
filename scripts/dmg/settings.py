# Настройки окна DMG для dmgbuild (scripts/dmg/make-dmg.sh передаёт -D app=… -D icon=…).
# dmgbuild сам пишет .DS_Store: Finder в macOS 27 не сохраняет фон, заданный через AppleScript.
import os.path

app = defines["app"]  # noqa: F821 — переменную даёт dmgbuild
name = os.path.basename(app)
here = os.path.dirname(os.path.abspath(defines["settings"]))  # noqa: F821

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = defines.get("icon") or None  # noqa: F821 — значок самого диска

background = os.path.join(here, "background.tiff")
window_rect = ((200, 120), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
arrange_by = None
icon_size = 128
text_size = 13
icon_locations = {
    name: (165, 190),
    "Applications": (495, 190),
}
