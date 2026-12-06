#!/usr/bin/env python3
"""Builds the PaperVoice app icon: a page with a waveform cut through it, on a teal gradient.

Usage: make icon   (or python3 App/scripts/render-icon.py)
Needs rsvg-convert (brew install librsvg). Writes:
  App/Resources/AppIcon.icon/                        Icon Composer bundle (icon.json + Assets/glyph.svg).
                                                     iOS 26 renders it with Liquid Glass in the default,
                                                     dark, clear and tinted styles. Open it in Icon
                                                     Composer (Xcode > Open Developer Tool) to tweak.
  App/Resources/Assets.xcassets/AppIcon.appiconset/  flat light, dark and tinted PNGs of the same design
  App/Resources/Icon/AppIcon-*.svg                   the flat SVG sources of those PNGs
  docs/images/icon-{light,dark}.png                  256 px copies for the README and the AltStore source
"""
import json
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[2]
ICON_BUNDLE = ROOT / "App/Resources/AppIcon.icon"
ICONSET = ROOT / "App/Resources/Assets.xcassets/AppIcon.appiconset"
FLAT = ROOT / "App/Resources/Icon"
DOCS = ROOT / "docs/images"

TEAL = (0.055, 0.604, 0.655)  # #0E9AA7, the base colour Icon Composer builds its gradient from

# Three layers on a 1024 canvas, back to front: a tilted page behind (the stack), the front page,
# and the waveform as raised bars on the page. Each is a separate Liquid Glass layer.
PAGE_W, PAGE_H, PAGE_R = 470, 640, 72
PAGE_X, PAGE_Y = 512 - PAGE_W / 2 + 18, 512 - PAGE_H / 2 + 10
BACK_TILT, BACK_SHIFT = -9, (-58, -26)
BARS = [(-150, 100), (-100, 200), (-50, 300), (0, 390), (50, 280), (100, 180), (150, 90)]
BAR_W = 34


def page_path(x=None, y=None):
    x = PAGE_X if x is None else x
    y = PAGE_Y if y is None else y
    w, h, r = PAGE_W, PAGE_H, PAGE_R
    return (f"M{x + r} {y} h{w - 2 * r} a{r} {r} 0 0 1 {r} {r} v{h - 2 * r} a{r} {r} 0 0 1 {-r} {r} "
            f"h{-(w - 2 * r)} a{r} {r} 0 0 1 {-r} {-r} v{-(h - 2 * r)} a{r} {r} 0 0 1 {r} {-r} z")


def back_transform():
    cx, cy = PAGE_X + PAGE_W / 2, PAGE_Y + PAGE_H / 2
    return f"translate({BACK_SHIFT[0]} {BACK_SHIFT[1]}) rotate({BACK_TILT} {cx} {cy})"


def bars_path():
    cx, cy, r = PAGE_X + PAGE_W / 2, PAGE_Y + PAGE_H / 2, BAR_W / 2
    return "".join(
        f"M{cx + dx - r} {cy - h / 2 + r} a{r} {r} 0 0 1 {BAR_W} 0 v{h - BAR_W} a{r} {r} 0 0 1 {-BAR_W} 0 z"
        for dx, h in BARS
    )


def bar_highlights():
    """A thin specular streak down the left of each bar, like light on a glass rod."""
    cx, cy = PAGE_X + PAGE_W / 2, PAGE_Y + PAGE_H / 2
    return "".join(
        f'<rect x="{cx + dx - BAR_W / 2 + 6}" y="{cy - h / 2 + 12}" width="9" height="{max(h - 24, 9)}" rx="4.5" '
        f'fill="#FFFFFF" opacity="0.45"/>'
        for dx, h in BARS
    )


def layer_svg(body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
            f'  {body}\n</svg>\n')


LAYERS = {
    "back.svg": layer_svg(f'<path fill="#FFFFFF" transform="{back_transform()}" d="{page_path()}"/>'),
    "page.svg": layer_svg(f'<path fill="#FFFFFF" d="{page_path()}"/>'),
    "wave.svg": layer_svg(f'<path fill="#0E9AA7" d="{bars_path()}"/>'),
}


def srgb(rgb, a=1.0):
    return "srgb:" + ",".join(f"{c:.5f}" for c in (*rgb, a))


GRAY_DARK = (0.80, 0.84, 0.86)
TEAL_BRIGHT = (0.27, 0.85, 0.86)

# Groups are listed front to back, as in Icon Composer's sidebar.
ICON_JSON = {
    "fill": {"automatic-gradient": srgb(TEAL)},
    "groups": [
        {
            "name": "waveform",
            "layers": [{"image-name": "wave.svg", "name": "wave", "glass": True,
                        "fill": {"automatic-gradient": srgb(TEAL)},
                        "fill-specializations": [{"appearance": "dark", "value": {"automatic-gradient": srgb(TEAL_BRIGHT)}}]}],
            "shadow": {"kind": "layer-color", "opacity": 0.6},
            "specular": True,
            "translucency": {"enabled": False, "value": 0.0},
        },
        {
            "name": "pages",
            "layers": [
                {"image-name": "page.svg", "name": "page", "glass": True,
                 "fill-specializations": [{"appearance": "dark", "value": {"solid": srgb(GRAY_DARK)}}]},
                {"image-name": "back.svg", "name": "back", "glass": True, "opacity": 0.55},
            ],
            "shadow": {"kind": "neutral", "opacity": 0.55},
            "specular": True,
            "translucency": {"enabled": True, "value": 0.35},
        },
    ],
    "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
}

# Flat renders imitate the glass: (background top, bottom, page top, page bottom, bar top, bar bottom).
FLAT_VARIANTS = {
    "light": ("#4ED6D8", "#08889A", "#FFFFFF", "#DDF3F5", "#2CC3CB", "#08808F"),
    "dark": ("#2C2C30", "#121214", "#E9F1F3", "#AFC3C8", "#6FE6E6", "#139FAB"),
    "tinted": ("#000000", "#000000", "#E0E0E0", "#9A9A9A", "#5A5A5A", "#2E2E2E"),
}


def flat_svg(bg_top, bg_bottom, page_top, page_bottom, bar_top, bar_bottom):
    page, bars = page_path(), bars_path()
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{bg_top}"/><stop offset="1" stop-color="{bg_bottom}"/></linearGradient>
    <radialGradient id="glow" cx="0.5" cy="0.08" r="0.7"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.28"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></radialGradient>
    <linearGradient id="page" x1="0" y1="0" x2="0.35" y2="1"><stop offset="0" stop-color="{page_top}" stop-opacity="0.97"/><stop offset="1" stop-color="{page_bottom}" stop-opacity="0.9"/></linearGradient>
    <linearGradient id="rim" x1="0" y1="0" x2="0.6" y2="1"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.95"/><stop offset="0.45" stop-color="#FFFFFF" stop-opacity="0.15"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0.55"/></linearGradient>
    <linearGradient id="spec" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.75"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
    <linearGradient id="bar" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{bar_top}"/><stop offset="1" stop-color="{bar_bottom}"/></linearGradient>
    <clipPath id="pageclip"><path d="{page}"/></clipPath>
    <filter id="soft" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="22"/></filter>
    <filter id="tight" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="7"/></filter>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#glow)"/>
  <g transform="{back_transform()}">
    <path d="{page}" fill="#000000" opacity="0.18" filter="url(#soft)" transform="translate(0 18)"/>
    <path d="{page}" fill="#FFFFFF" fill-opacity="0.38"/>
    <path d="{page}" fill="none" stroke="url(#rim)" stroke-width="5" opacity="0.8"/>
  </g>
  <path d="{page}" fill="#00313A" opacity="0.30" filter="url(#soft)" transform="translate(0 26)"/>
  <path d="{page}" fill="url(#page)"/>
  <g clip-path="url(#pageclip)">
    <ellipse cx="{PAGE_X + PAGE_W * 0.35}" cy="{PAGE_Y - 40}" rx="{PAGE_W * 0.75}" ry="150" fill="url(#spec)" opacity="0.55"/>
  </g>
  <path d="{page}" fill="none" stroke="url(#rim)" stroke-width="6"/>
  <path d="{bars}" fill="#00313A" opacity="0.35" filter="url(#tight)" transform="translate(0 10)"/>
  <path d="{bars}" fill="url(#bar)"/>
  {bar_highlights()}
</svg>
"""


def main():
    (ICON_BUNDLE / "Assets").mkdir(parents=True, exist_ok=True)
    for stale in (ICON_BUNDLE / "Assets").glob("*.svg"):
        stale.unlink()
    for name, body in LAYERS.items():
        (ICON_BUNDLE / "Assets" / name).write_text(body)
    (ICON_BUNDLE / "icon.json").write_text(json.dumps(ICON_JSON, indent=2) + "\n")

    FLAT.mkdir(parents=True, exist_ok=True)
    DOCS.mkdir(parents=True, exist_ok=True)
    pngs = {"light": "AppIcon.png", "dark": "AppIcon-Dark.png", "tinted": "AppIcon-Tinted.png"}
    for name, colors in FLAT_VARIANTS.items():
        svg = FLAT / f"AppIcon-{name}.svg"
        svg.write_text(flat_svg(*colors))
        subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", str(svg), "-o", str(ICONSET / pngs[name])], check=True)
        if name != "tinted":
            subprocess.run(["rsvg-convert", "-w", "256", "-h", "256", str(svg), "-o", str(DOCS / f"icon-{name}.png")], check=True)
    print("wrote AppIcon.icon and", ", ".join(pngs.values()))


if __name__ == "__main__":
    main()
