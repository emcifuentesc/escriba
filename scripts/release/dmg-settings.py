# dmgbuild settings for Escriba's .dmg: the app and an Applications link on the background from
# dmg-background.swift, with large icons. dmgbuild writes the window layout itself, without scripting Finder.
# Used by make-dmg.sh, which passes app and background with -D.
import os.path

app = defines["app"]
background = defines["background"]

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
badge_icon = None

# The icon centers must match dmg-background.swift.
icon_locations = {
    os.path.basename(app): (170, 190),
    "Applications": (470, 190),
}

window_rect = ((200, 200), (640, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
arrange_by = None
