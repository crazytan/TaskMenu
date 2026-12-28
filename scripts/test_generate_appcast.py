#!/usr/bin/env python3
"""Offline tests: python3 scripts/test_generate_appcast.py"""

import unittest
import xml.etree.ElementTree as ET

from generate_appcast import add_item, new_feed, sparkle


def add(root, version="1.9.0", build="4", signature='sparkle:edSignature="c2ln" length="10"', size=10, notes="- New"):
    add_item(root, version=version, build=build, minimum_system="14.4", notes=notes, signature=signature, size=size)


class AppcastTests(unittest.TestCase):
    def test_newest_item_comes_first_and_older_ones_stay(self):
        root = new_feed()
        add(root)
        root = ET.fromstring(ET.tostring(root))
        add(root, version="1.9.1", build="5")
        versions = [item.findtext("title") for item in root.iter("item")]
        self.assertEqual(versions, ["1.9.1", "1.9.0"])
        self.assertEqual(root.find("channel")[0].tag, "title")

    def test_item_points_at_the_release_dmg(self):
        root = new_feed()
        add(root)
        enclosure = root.find("channel/item/enclosure")
        self.assertEqual(
            enclosure.get("url"),
            "https://github.com/crazytan/TaskMenu/releases/download/v1.9.0/TaskMenu-1.9.0.dmg",
        )
        self.assertEqual(enclosure.get(sparkle("edSignature")), "c2ln")
        self.assertEqual(root.findtext(f"channel/item/{sparkle('version')}"), "4")

    def test_rejects_what_installed_copies_would_ignore_or_refuse(self):
        root = new_feed()
        add(root)
        for change in [
            {},
            {"version": "1.9.1", "build": "4"},
            {"version": "1.9.1", "build": "3"},
            {"version": "1.9", "build": "5"},
            {"version": "1.9.1", "build": "5", "size": 11},
            {"version": "1.9.1", "build": "5", "signature": 'length="10"'},
            {"version": "1.9.1", "build": "5", "notes": " \n"},
        ]:
            with self.subTest(change), self.assertRaises(ValueError):
                add(root, **change)
        self.assertEqual(len(list(root.iter("item"))), 1)


if __name__ == "__main__":
    unittest.main()
