filesystem = "APFS"
format = "ULFO"
files = [(defines["app"], "Minutes.app")]
symlinks = {"Applications": "/Applications"}
background = defines["background"]

window_rect = ((160, 140), (680, 380))
icon_size = 120
text_size = 14
icon_locations = {
    "Minutes.app": (174, 212),
    "Applications": (506, 212),
}
