"""Capture the App Store preview source screenshots from the running app.

Launches TaskMenu's testing window once per screen with `--capture <screen>`,
which renders the realistic sample data while signed in -- so the shots carry
no demo banner, and never a real Google account's tasks. The app prints the
window it wants captured, so this grabs that exact window rather than trying to
find it in a screenshot of the whole display.

Run from the repository root after building the App Store configuration:

    python3 AppStorePreviews/capture_sources.py

`--app <path>` captures another build, for trying out a layout, and naming
screens (`list task`) captures only those.
"""

from __future__ import annotations

import argparse
import re
import os
import subprocess
import sys
import signal
import tempfile
import time
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent
SOURCES = ROOT / "sources"

SCREENS = ["list", "task", "settings"]
DESCRIPTOR = re.compile(
    r"CAPTURE window=(?P<window>\d+) titlebar=(?P<titlebar>\d+)"
    r" scale=(?P<scale>\d+) width=(?P<width>\d+)"
)


def built_app() -> Path:
    # Capture from the App Store configuration so the shots match the shipping
    # Mac App Store build: APP_STORE_BUILD compiles the donation section out of
    # Settings, so a Debug capture would show controls
    # the listing's build does not have (App Review rejects that under 2.3.3).
    settings = subprocess.run(
        [
            "xcodebuild", "-project", "TaskMenu.xcodeproj",
            "-scheme", "TaskMenu (App Store)",
            "-configuration", "AppStore", "-destination", "platform=macOS",
            "-showBuildSettings",
        ],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    for line in settings.splitlines():
        if " BUILT_PRODUCTS_DIR " in line:
            return Path(line.split(" = ", 1)[1].strip()) / "TaskMenu.app"
    raise SystemExit("Could not resolve BUILT_PRODUCTS_DIR; build the App Store scheme first.")


def require_unlocked_screen() -> None:
    session = subprocess.run(["ioreg", "-n", "Root", "-d1", "-a"], capture_output=True, text=True).stdout
    if re.search(r"<key>CGSSessionScreenIsLocked</key>\s*<true/>", session):
        raise SystemExit("The screen is locked, and macOS doesn't capture windows then. Unlock it and re-run.")


def grab_window(
    app: Path, arguments: list[str], background: bool = False, settle: float = 3, fixed_width: bool = True
) -> tuple[Image.Image, int]:
    """Launch the testing window with these arguments and return a picture of
    the window it announces, with its title bar height in pixels. Pass
    `fixed_width=False` for a window that widens after it is announced."""
    log = Path(tempfile.mkdtemp()) / "stdout.txt"
    log.touch()
    arguments = ["--testing-window", "--solid", *arguments]
    # `open` lets the app come to the front, so its switches and selected
    # segment are drawn in the accent color, unless it is told not to (-g).
    subprocess.run(
        ["open", "-n", *(["-g"] if background else []), "--stdout", str(log), str(app), "--args", *arguments],
        check=True,
    )
    try:
        descriptor = None
        deadline = time.time() + 20
        while time.time() < deadline and not descriptor:
            time.sleep(0.2)
            descriptor = DESCRIPTOR.search(log.read_text())
        if not descriptor:
            raise SystemExit(f"App did not report a capture window for '{' '.join(arguments)}'.")

        window_number = int(descriptor.group("window"))
        scale = int(descriptor.group("scale"))
        expected_width = int(descriptor.group("width")) * scale
        if scale < 2:
            raise SystemExit(
                "The app's window is on a 1x display, which would ship upscaled "
                "screenshots. Move it to the Retina display and re-run."
            )
        # Let the seeded tasks land and the detail push finish animating.
        time.sleep(settle)

        # screencapture refuses to write dotfiles, so keep the scratch name plain.
        with tempfile.TemporaryDirectory() as scratch:
            raw = Path(scratch) / "raw.png"
            # -o drops the drop shadow, so the crop is the window rect exactly.
            subprocess.run(
                ["screencapture", "-x", "-o", f"-l{window_number}", str(raw)],
                check=True,
            )
            # Keep the alpha: the window's rounded corners are transparent,
            # and dropping it paints them black.
            image = Image.open(raw).convert("RGBA")
            if fixed_width and image.width != expected_width:
                raise SystemExit(
                    f"Captured {image.width}px wide but the window is "
                    f"{expected_width}px at {scale}x; refusing to ship a rescaled shot."
                )
            return image, int(descriptor.group("titlebar"))
    finally:
        # Only the copy launched here: same binary, same arguments.
        command = re.escape(f"{app}/Contents/MacOS/TaskMenu {' '.join(arguments)}")
        for pid in subprocess.run(
            ["pgrep", "-f", f"^{command}$"], capture_output=True, text=True,
        ).stdout.split():
            os.kill(int(pid), signal.SIGTERM)


def capture(app: Path, screen: str, destination: Path) -> None:
    # The list stays in the background, which keeps a blinking caret out of its
    # add-task field.
    image, titlebar = grab_window(app, ["--capture", screen], background=screen == "list")
    # Settings has its tabs in the title bar, so keep the whole window, with the
    # transparent corners macOS gave it.
    if screen != "settings":
        image = image.crop((0, titlebar, image.width, image.height))
    image.save(destination)
    print(f"wrote {destination.relative_to(ROOT.parent)} ({image.width}x{image.height})")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("screens", nargs="*", metavar="screen")
    parser.add_argument("--app", type=Path)
    options = parser.parse_args()
    app = (options.app or built_app()).resolve()
    if not (app / "Contents/MacOS/TaskMenu").exists():
        raise SystemExit(f"No built app at {app}; build the App Store scheme first.")
    require_unlocked_screen()
    SOURCES.mkdir(exist_ok=True)
    for index, screen in enumerate(SCREENS, start=1):
        if not options.screens or screen in options.screens:
            capture(app, screen, SOURCES / f"{index:02d}-{screen}.png")


if __name__ == "__main__":
    sys.exit(main())
