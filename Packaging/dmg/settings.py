import os

app_path = defines.get("app", "dist/Rig.app")
icon_path = defines.get("icon", os.path.join(app_path, "Contents/Resources/AppIcon.icns"))
bg_path = defines.get("background", "Packaging/dmg/background.tiff")

format = "UDZO"

files = [app_path]
symlinks = {"Applications": "/Applications"}

badge_icon = None
icon = icon_path if os.path.exists(icon_path) else None

background = bg_path

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
sidebar_width = 180

window_rect = ((200, 200), (660, 400))
default_view = "icon-view"
arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)
label_pos = "bottom"
text_size = 13
icon_size = 128

icon_locations = {
    "Rig.app": (180, 190),
    "Applications": (480, 190),
}
