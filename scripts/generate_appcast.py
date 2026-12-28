#!/usr/bin/env python3
"""Add a release to the Sparkle appcast.

Keeps the existing items and puts the new one first. Its release notes are the
version's CHANGELOG.md section, embedded as Markdown, which Sparkle renders in
the update window. Standard library only; no network and no keys.
"""

import argparse
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DOWNLOADS = "https://github.com/crazytan/TaskMenu/releases/download"
ET.register_namespace("sparkle", SPARKLE)


def sparkle(name):
    return f"{{{SPARKLE}}}{name}"


def signature_attributes(raw):
    attributes = dict(re.findall(r'([\w:]+)="([^"]*)"', raw))
    signature = attributes.get("sparkle:edSignature", "")
    length = attributes.get("length", "")
    if not signature or not length.isdigit():
        raise ValueError("signature must contain sparkle:edSignature and length")
    return signature, length


def new_feed():
    root = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "TaskMenu"
    ET.SubElement(channel, "link").text = "https://taskmenu.crazytan.dev/"
    ET.SubElement(channel, "description").text = "Updates for the direct download of TaskMenu."
    ET.SubElement(channel, "language").text = "en"
    return root


def add_item(root, *, version, build, minimum_system, notes, signature, size):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError(f"version must be x.y.z: {version}")
    if not re.fullmatch(r"[1-9]\d*", build):
        raise ValueError(f"build must be a positive integer: {build}")
    if not notes.strip():
        raise ValueError(f"release notes for {version} are empty")
    ed_signature, length = signature_attributes(signature)
    if int(length) != size:
        raise ValueError(f"signature is for {length} bytes, but the DMG has {size}")
    channel = root.find("channel")
    if channel is None:
        raise ValueError("appcast has no channel")

    items = channel.findall("item")
    for item in items:
        if item.findtext(sparkle("shortVersionString")) == version:
            raise ValueError(f"appcast already has version {version}")
        # Sparkle compares build numbers, so a lower one is never offered.
        if int(item.findtext(sparkle("version"), "0")) >= int(build):
            raise ValueError(f"build {build} is not higher than every published build")

    item = ET.Element("item")
    ET.SubElement(item, "title").text = version
    ET.SubElement(item, sparkle("version")).text = build
    ET.SubElement(item, sparkle("shortVersionString")).text = version
    ET.SubElement(item, sparkle("minimumSystemVersion")).text = minimum_system
    ET.SubElement(item, "description", {sparkle("format"): "markdown"}).text = notes.strip() + "\n"
    ET.SubElement(item, "enclosure", {
        "url": f"{DOWNLOADS}/v{version}/TaskMenu-{version}.dmg",
        "type": "application/octet-stream",
        sparkle("edSignature"): ed_signature,
        "length": length,
    })
    channel.insert(list(channel).index(items[0]) if items else len(channel), item)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--feed", required=True, type=pathlib.Path, help="appcast to update, created if absent")
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--minimum-system", required=True)
    parser.add_argument("--notes", required=True, type=pathlib.Path)
    parser.add_argument("--signature", required=True, type=pathlib.Path, help="sign_update output")
    parser.add_argument("--dmg", required=True, type=pathlib.Path)
    arguments = parser.parse_args()

    root = ET.parse(arguments.feed).getroot() if arguments.feed.exists() else new_feed()
    add_item(
        root,
        version=arguments.version,
        build=arguments.build,
        minimum_system=arguments.minimum_system,
        notes=arguments.notes.read_text(encoding="utf-8"),
        signature=arguments.signature.read_text(encoding="utf-8"),
        size=arguments.dmg.stat().st_size,
    )
    ET.indent(root)
    ET.ElementTree(root).write(arguments.feed, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ET.ParseError) as error:
        sys.exit(f"error: {error}")
