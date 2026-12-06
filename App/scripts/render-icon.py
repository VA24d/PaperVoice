#!/usr/bin/env python3
"""Renders the PaperVoice app icon (light, dark and tinted) from one vector template.

Usage: make icon   (or python3 App/scripts/render-icon.py)
Needs rsvg-convert (brew install librsvg). Writes:
  App/Resources/Icon/AppIcon-{light,dark,tinted}.svg   vector sources
  App/Resources/Assets.xcassets/AppIcon.appiconset/     1024 px PNGs for Xcode
  docs/images/icon-{light,dark}.png                     256 px copies for the README
"""
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "App/Resources/Icon"
ICONSET = ROOT / "App/Resources/Assets.xcassets/AppIcon.appiconset"
DOCS = ROOT / "docs/images"

# Each variant: background gradient stops, page colours, text-line colour, wave gradient, glow.
VARIANTS = {
    "light": dict(
        bg=[("0", "#6D5BFF"), ("0.55", "#3B82F6"), ("1", "#14C2CF")],
        halo="#FFFFFF", halo_opacity="0.22",
        page_top="#FFFFFF", page_bottom="#EEF2FF", fold="#D9E0FF",
        line="#5B6B9A",
        wave=[("0", "#FFE27A"), ("1", "#FF8A5C")],
        glow="#FFC46B", glow_opacity="0.55", shadow_opacity="0.28",
    ),
    "dark": dict(
        bg=[("0", "#1A1440"), ("0.6", "#0E1A3A"), ("1", "#062A33")],
        halo="#6D5BFF", halo_opacity="0.35",
        page_top="#E9ECF8", page_bottom="#C9D0EA", fold="#A9B3DA",
        line="#47527A",
        wave=[("0", "#7CF0FF"), ("0.5", "#8FA8FF"), ("1", "#FFB86B")],
        glow="#7CC8FF", glow_opacity="0.6", shadow_opacity="0.5",
    ),
    # Tinted icons are luminance only: the system multiplies them by the user's tint colour.
    "tinted": dict(
        bg=[("0", "#000000"), ("1", "#000000")],
        halo="#FFFFFF", halo_opacity="0.0",
        page_top="#BDBDBD", page_bottom="#9E9E9E", fold="#7A7A7A",
        line="#3A3A3A",
        wave=[("0", "#FFFFFF"), ("1", "#E6E6E6")],
        glow="#FFFFFF", glow_opacity="0.25", shadow_opacity="0.0",
    ),
}

# Sound-wave bars: (centre x, height). Page sits left of centre so page + waves read as one mark.
BARS = [(640, 120), (706, 230), (772, 340), (838, 210), (904, 110)]
WAVE_CY = 512


def stops(pairs):
    return "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in pairs)


def svg(v):
    bars = "".join(
        f'<rect x="{x - 24}" y="{WAVE_CY - h / 2}" width="48" height="{h}" rx="24"/>' for x, h in BARS
    )
    lines = "".join(
        f'<rect x="232" y="{y}" width="{w}" height="34" rx="17"/>'
        for y, w in [(420, 250), (500, 210), (580, 250), (660, 150)]
    )
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">{stops(v['bg'])}</linearGradient>
    <radialGradient id="halo" cx="0.3" cy="0.22" r="0.75">
      <stop offset="0" stop-color="{v['halo']}" stop-opacity="{v['halo_opacity']}"/>
      <stop offset="1" stop-color="{v['halo']}" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="page" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{v['page_top']}"/><stop offset="1" stop-color="{v['page_bottom']}"/>
    </linearGradient>
    <linearGradient id="wave" x1="0" y1="0" x2="0" y2="1">{stops(v['wave'])}</linearGradient>
    <filter id="blur" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="28"/></filter>
    <filter id="shadow" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="22"/></filter>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#halo)"/>
  <g transform="translate(-35 0)">
  <path d="M206 236 h258 l126 126 v436 a40 40 0 0 1 -40 40 h-344 a40 40 0 0 1 -40 -40 v-522 a40 40 0 0 1 40 -40 z"
        fill="#000" opacity="{v['shadow_opacity']}" filter="url(#shadow)" transform="translate(0 24)"/>
  <path d="M206 220 h258 l126 126 v436 a40 40 0 0 1 -40 40 h-344 a40 40 0 0 1 -40 -40 v-522 a40 40 0 0 1 40 -40 z" fill="url(#page)"/>
  <path d="M464 220 v94 a32 32 0 0 0 32 32 h94 z" fill="{v['fold']}"/>
  <g fill="{v['line']}">{lines}</g>
  <g fill="{v['glow']}" opacity="{v['glow_opacity']}" filter="url(#blur)">{bars}</g>
  <g fill="url(#wave)">{bars}</g>
  </g>
</svg>
"""


def main():
    SRC.mkdir(parents=True, exist_ok=True)
    DOCS.mkdir(parents=True, exist_ok=True)
    names = {"light": "AppIcon.png", "dark": "AppIcon-Dark.png", "tinted": "AppIcon-Tinted.png"}
    for name, v in VARIANTS.items():
        path = SRC / f"AppIcon-{name}.svg"
        path.write_text(svg(v))
        subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", str(path),
                        "-o", str(ICONSET / names[name])], check=True)
        if name != "tinted":
            subprocess.run(["rsvg-convert", "-w", "256", "-h", "256", str(path),
                            "-o", str(DOCS / f"icon-{name}.png")], check=True)
    print("rendered", ", ".join(names.values()))


if __name__ == "__main__":
    main()
