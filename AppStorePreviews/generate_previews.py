"""Composite the App Store preview images for the TaskMenu macOS listing.

Reads the window captures in ``sources/`` (produced by ``capture_sources.py``)
and frames each one on a marketing canvas: menu bar above, popover attached
beneath it, headline and supporting copy alongside.

The captures are used as-is. Nothing is redrawn or painted over them, so the
previews always show the shipping UI. Copy avoids other companies' product
names, which App Review flags under guideline 4.1(c).

It also frames the list and task captures the same way, without the copy, for
the README (``screenshots/``) and the website (``docs/assets/``).

    python3 AppStorePreviews/generate_previews.py

``--web`` or ``--store`` writes only that half.
"""

from __future__ import annotations

import argparse
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent
SOURCES = ROOT / "sources"
SIZE = (2880, 1800)
EXPORT_SIZES = [(2560, 1600), (1440, 900), (1280, 800)]

FONT_PATH = "/System/Library/Fonts/SFNS.ttf"
REGULAR, BOLD = "Regular", "Bold"

INK = "#1b2430"
INK_SOFT = "#4d5a6b"
ACCENT = "#0b63e5"
MENU_BAR_HEIGHT = 64

# Headline copy per screen. Deliberately free of other companies' brand names.
# `tethered` draws the popover hanging off the status item; Settings is a real
# window rather than a popover, so it is framed without the tether.
SPECS = [
    (
        "01-list.png",
        "taskmenu-preview-01-tasks.png",
        "Your day, one click away",
        "Every list lives in the menu bar. Add, filter, and tick things off without leaving what you're doing.",
        True,
    ),
    (
        "02-task.png",
        "taskmenu-preview-02-edit.png",
        "Details without a detour",
        "Schedule it, set a deadline, and keep formatted notes and subtasks together in one compact panel.",
        True,
    ),
    (
        "03-settings.png",
        "taskmenu-preview-03-settings.png",
        "Quiet by design",
        "No Dock icon and no window to manage. Launch at login, switch on reminders, and forget it's there.",
        False,
    ),
]


# README and website images: (capture, file name). The popover keeps its captured
# size, so nothing is resampled.
WEB_SPECS = [("01-list.png", "task-list.png"), ("02-task.png", "task-detail.png")]
WEB_SIZE = (880, 1200)
WEB_DIRECTORIES = [ROOT.parent / "screenshots", ROOT.parent / "docs" / "assets"]


def font(size: int, weight: str = REGULAR) -> ImageFont.FreeTypeFont:
    typeface = ImageFont.truetype(FONT_PATH, size=size)
    typeface.set_variation_by_name(weight)
    return typeface


def rgba(hex_color: str, alpha: int = 255) -> tuple[int, int, int, int]:
    hex_color = hex_color.lstrip("#")
    return tuple(int(hex_color[i : i + 2], 16) for i in (0, 2, 4)) + (alpha,)


def background(size: tuple[int, int] = SIZE) -> Image.Image:
    """White behind the popover, easing out to a pale blue grey at the edges."""
    # Pillow's radial gradient is a 256 px square, 0 in the middle.
    glow = Image.radial_gradient("L").resize(size, Image.Resampling.BICUBIC)
    edge, centre = Image.new("RGB", size, "#e1e8f2"), Image.new("RGB", size, "#fdfeff")
    return Image.composite(edge, centre, glow).convert("RGBA")


def status_glyph(diameter: int, colour: tuple[int, int, int, int]) -> Image.Image:
    """Render the shipping menu bar icon: a solid disc with a checkmark cut out
    (see ``TaskMenu/Resources/MenuBarIcon.svg``). The checkmark is negative
    space, so it shows whatever sits behind the icon - the bar, or the blue
    highlight while the popover is open - exactly like the template asset macOS
    draws. Supersampled, then downscaled, for clean anti-aliased edges."""
    ss = 8
    box = diameter * ss
    unit = box / 18.0  # the SVG is an 18x18 viewBox

    mask = Image.new("L", (box, box), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse((0.5 * unit, 0.5 * unit, 17.5 * unit, 17.5 * unit), fill=255)

    check = [(4.5 * unit, 9 * unit), (7.5 * unit, 12.5 * unit), (13.5 * unit, 5 * unit)]
    stroke = 2 * unit
    md.line(check, fill=0, width=round(stroke), joint="curve")
    radius = stroke / 2  # round the caps/joins the SVG asks for
    for x, y in check:
        md.ellipse((x - radius, y - radius, x + radius, y + radius), fill=0)

    mask = mask.resize((diameter, diameter), Image.Resampling.LANCZOS)
    if colour[3] != 255:
        mask = mask.point(lambda v: v * colour[3] // 255)

    glyph = Image.new("RGBA", (diameter, diameter), colour[:3] + (0,))
    glyph.putalpha(mask)
    return glyph


def menu_bar(canvas: Image.Image, icon_x: int, active: bool, height: int = MENU_BAR_HEIGHT) -> None:
    """Translucent menu bar; `active` highlights the status item as macOS does
    while its popover is open."""
    unit = height / MENU_BAR_HEIGHT
    draw = ImageDraw.Draw(canvas)
    canvas.alpha_composite(Image.new("RGBA", (canvas.width, height), rgba("#ffffff", 190)))
    draw.line((0, height, canvas.width, height), fill=rgba("#d9e0ea"), width=2)

    centre_y = height // 2
    draw.text((canvas.width - round(48 * unit), centre_y), "9:41 AM", font=font(round(27 * unit), "Medium"),
              fill=rgba(INK), anchor="rm")

    if active:
        half = round(36 * unit)
        inset = round(7 * unit)
        draw.rounded_rectangle(
            (icon_x - half, inset, icon_x + half, height - inset),
            radius=round(15 * unit),
            fill=rgba(ACCENT),
        )

    diameter = round(36 * unit)
    glyph = status_glyph(diameter, rgba("#ffffff") if active else rgba(INK))
    canvas.alpha_composite(glyph, (icon_x - diameter // 2, centre_y - diameter // 2))


def rounded(image: Image.Image, radius: int) -> Image.Image:
    """Round the top corners the title-bar crop left square; the capture's own
    alpha already rounds the bottom ones."""
    ss = 4
    mask = Image.new("L", (image.width * ss, image.height * ss), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, mask.width - 1, mask.height - 1), radius=radius * ss, fill=255)
    mask = mask.resize(image.size, Image.Resampling.LANCZOS)
    out = image.convert("RGBA")
    out.putalpha(ImageChops.multiply(out.getchannel("A"), mask))
    return out


def place(canvas: Image.Image, panel: Image.Image, xy: tuple[int, int], arrow_x: int | None, scale: float) -> None:
    """Put the panel on the canvas with a soft shadow, a hairline edge and,
    for a popover, the arrow pointing at the status item."""
    shape = Image.new("L", canvas.size, 0)
    shape.paste(panel.getchannel("A"), xy)
    fill = panel.getpixel((panel.width // 2, round(6 * scale)))
    if arrow_x is not None:
        ss = 4
        width, height = round(22 * scale), round(20 * scale)
        arrow = Image.new("L", (2 * width * ss, height * ss), 0)
        ImageDraw.Draw(arrow).polygon(
            [(width * ss, 0), (0, height * ss), (2 * width * ss, height * ss)], fill=255
        )
        arrow = arrow.resize((2 * width, height), Image.Resampling.LANCZOS)
        shape.paste(255, (arrow_x - width, xy[1] - height + 1), arrow)

    for offset, blur, alpha in ((12, 10, 36), (56, 44, 74)):
        layer = Image.new("RGBA", canvas.size, rgba("#0a1432", 0))
        layer.putalpha(ImageChops.offset(shape, 0, round(offset * scale)).point(lambda v, a=alpha: v * a // 255))
        canvas.alpha_composite(layer.filter(ImageFilter.GaussianBlur(blur * scale)))
    edge = Image.new("RGBA", canvas.size, rgba("#0a1432", 0))
    edge.putalpha(shape.filter(ImageFilter.MaxFilter(3)).point(lambda v: v * 60 // 255))
    canvas.alpha_composite(edge)
    body = Image.new("RGBA", canvas.size, fill[:3] + (0,))
    body.putalpha(shape)
    canvas.alpha_composite(body)
    canvas.alpha_composite(panel, xy)


def wrap_lines(draw: ImageDraw.ImageDraw, text: str, typeface: ImageFont.FreeTypeFont, limit: int) -> list[str]:
    lines: list[str] = []
    for paragraph in text.split("\n"):
        line = ""
        for word in paragraph.split():
            candidate = f"{line} {word}".strip()
            if draw.textlength(candidate, font=typeface) <= limit or not line:
                line = candidate
            else:
                lines.append(line)
                line = word
        lines.append(line)
    return lines


def compose(source: Path, headline: str, subhead: str, filename: str, tethered: bool) -> None:
    canvas = background()
    capture = Image.open(source).convert("RGBA")

    # Scale the popover captures to a consistent on-canvas height so the
    # previews read as a set. Settings is wider than it is tall, so its width
    # decides instead, and it keeps its own title bar and rounded corners.
    target_height = 1440
    scale = target_height / capture.height
    if not tethered:
        scale = min(scale, 1260 / capture.width)
    panel = capture.resize(
        (round(capture.width * scale), round(capture.height * scale)),
        Image.Resampling.LANCZOS,
    )
    if tethered:
        panel = rounded(panel, radius=round(26 * scale))

    panel_x = SIZE[0] - panel.width - (300 if tethered else 200)
    panel_y = MENU_BAR_HEIGHT + 34 if tethered else (SIZE[1] + MENU_BAR_HEIGHT - panel.height) // 2
    icon_x = panel_x + panel.width // 2

    menu_bar(canvas, icon_x, active=tethered)

    place(canvas, panel, (panel_x, panel_y), icon_x if tethered else None, scale)

    draw = ImageDraw.Draw(canvas)
    text_left = 210
    text_width = panel_x - text_left - 190

    headline_font = font(104, BOLD)
    headline_lines = wrap_lines(draw, headline, headline_font, text_width)
    body_font = font(42)
    body_lines = wrap_lines(draw, subhead, body_font, text_width)

    headline_leading, body_leading = 122, 64
    block_height = len(headline_lines) * headline_leading + 54 + len(body_lines) * body_leading
    y = (SIZE[1] - block_height) // 2

    for line in headline_lines:
        draw.text((text_left, y), line, font=headline_font, fill=rgba(INK), anchor="la")
        y += headline_leading
    y += 54
    for line in body_lines:
        draw.text((text_left, y), line, font=body_font, fill=rgba(INK_SOFT, 235), anchor="la")
        y += body_leading

    canvas.convert("RGB").save(ROOT / filename, "PNG", optimize=True)


def frame_for_web(source: Path, filename: str) -> None:
    canvas = background(WEB_SIZE)
    panel = rounded(Image.open(source), radius=26)
    x = (WEB_SIZE[0] - panel.width) // 2
    menu_bar(canvas, WEB_SIZE[0] // 2, active=True, height=60)
    place(canvas, panel, (x, 60 + 26), WEB_SIZE[0] // 2, 1)
    for directory in WEB_DIRECTORIES:
        canvas.convert("RGB").save(directory / filename, "PNG", optimize=True)
        print(f"wrote {directory.relative_to(ROOT.parent)}/{filename}")


def main() -> None:
    parser = argparse.ArgumentParser()
    half = parser.add_mutually_exclusive_group()
    half.add_argument("--web", action="store_true")
    half.add_argument("--store", action="store_true")
    options = parser.parse_args()

    if not options.store:
        for source_name, filename in WEB_SPECS:
            if not (SOURCES / source_name).exists():
                raise SystemExit(f"Missing {source_name}. Run: python3 AppStorePreviews/capture_sources.py")
            frame_for_web(SOURCES / source_name, filename)
    if options.web:
        return

    missing = [name for name, *_ in SPECS if not (SOURCES / name).exists()]
    if missing:
        raise SystemExit(
            "Missing source captures: "
            + ", ".join(missing)
            + "\nRun: python3 AppStorePreviews/capture_sources.py"
        )

    for source_name, filename, headline, subhead, tethered in SPECS:
        compose(SOURCES / source_name, headline, subhead, filename, tethered)
        print(f"wrote {filename}")

    for export_size in EXPORT_SIZES:
        export_dir = ROOT / f"{export_size[0]}x{export_size[1]}"
        export_dir.mkdir(exist_ok=True)
        for _, filename, *_ in SPECS:
            Image.open(ROOT / filename).convert("RGB").resize(
                export_size, Image.Resampling.LANCZOS
            ).save(export_dir / filename, "PNG", optimize=True)
        print(f"wrote {export_dir.name}/")


if __name__ == "__main__":
    main()
