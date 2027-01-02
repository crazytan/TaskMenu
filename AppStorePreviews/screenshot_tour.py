"""Photograph every main screen of the app, to look through before a release.

Launches the testing window once per screen, always on made-up tasks held in
memory: no Google account, Keychain or network. Writes one PNG per screen and a
`contact-sheet.png` with all of them to `build/screenshot-tour/`.

Run from the repository root after building the App Store configuration:

    python3 AppStorePreviews/screenshot_tour.py

`--app <path>` tours another build, `--out <folder>` writes elsewhere, and naming
screens (`offline settings-tasks`) captures only those.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from PIL import Image, ImageDraw

from capture_sources import ROOT, built_app, grab_window, require_unlocked_screen
from generate_previews import font

# (file name, launch arguments). See "UI Tasks" in AGENTS.md for the arguments.
TOUR = [
    ("sign-in", ["--signed-out"]),
    ("demo", ["--demo"]),
    ("demo-dark", ["--demo", "--dark"]),
    ("edit-task", ["--capture", "task"]),
    ("edit-task-dark", ["--dark", "--capture", "task"]),
    ("notes-and-subtasks", []),
    ("scheduled-and-deadlines", ["--list", "seeded-due-dates", "--sort-due-date"]),
    ("long-subtasks", ["--list", "seeded-long-subtasks"]),
    ("empty-list", ["--list", "seeded-empty"]),
    ("all-completed", ["--list", "seeded-completed"]),
    ("side-by-side", ["--side-by-side", "--secondary-list", "seeded-due-dates"]),
    ("offline", ["--offline"]),
    ("offline-changes", ["--offline-queue"]),
    ("other-account-edits", ["--other-account-edits"]),
    ("thank-you-card", ["--support-card"]),
    ("support-window", ["--support"]),
    ("support-window-dark", ["--dark", "--support"]),
    ("settings-general", ["--settings", "general"]),
    ("settings-tasks", ["--settings", "tasks"]),
    ("settings-account", ["--settings", "account"]),
    ("settings-sync", ["--settings-sync", "--settings", "sync"]),
    ("settings-about", ["--settings", "about"]),
    ("settings-general-dark", ["--dark", "--settings", "general"]),
]
COLUMNS = 5
CELL = (640, 900)
GAP = 40
CAPTION = 60


def contact_sheet(shots: list[tuple[str, Path]], destination: Path) -> None:
    rows = -(-len(shots) // COLUMNS)
    columns = min(COLUMNS, len(shots))
    sheet = Image.new(
        "RGB", (columns * (CELL[0] + GAP) + GAP, rows * (CELL[1] + CAPTION + GAP) + GAP), "#c9d1dc")
    draw = ImageDraw.Draw(sheet)
    for index, (name, path) in enumerate(shots):
        x = GAP + index % COLUMNS * (CELL[0] + GAP)
        y = GAP + index // COLUMNS * (CELL[1] + CAPTION + GAP)
        draw.text((x, y), name, font=font(34, "Bold"), fill="#1b2430")
        image = Image.open(path)
        image.thumbnail(CELL, Image.Resampling.LANCZOS)
        sheet.paste(image, (x, y + CAPTION), image)
    sheet.save(destination, optimize=True)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("screens", nargs="*", metavar="screen")
    parser.add_argument("--app", type=Path)
    parser.add_argument("--out", type=Path, default=ROOT.parent / "build" / "screenshot-tour")
    options = parser.parse_args()
    unknown = set(options.screens) - {name for name, _ in TOUR}
    if unknown:
        raise SystemExit("Unknown screens: " + ", ".join(sorted(unknown)))
    app = (options.app or built_app()).resolve()
    if not (app / "Contents/MacOS/TaskMenu").exists():
        raise SystemExit(f"No built app at {app}; build the App Store scheme first.")
    require_unlocked_screen()
    options.out.mkdir(parents=True, exist_ok=True)

    shots = []
    # One at a time: testing windows share a throwaway preferences domain.
    for name, arguments in TOUR:
        if options.screens and name not in options.screens:
            continue
        image, _ = grab_window(app, ["--announce-window", *arguments], settle=2,
                               fixed_width="--side-by-side" not in arguments)
        path = options.out / f"{name}.png"
        image.save(path)
        shots.append((name, path))
        print(f"wrote {path}")
    contact_sheet(shots, options.out / "contact-sheet.png")
    print(f"wrote {options.out / 'contact-sheet.png'}")


if __name__ == "__main__":
    sys.exit(main())
