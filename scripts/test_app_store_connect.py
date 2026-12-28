#!/usr/bin/env python3
"""Tests for app_store_connect.py against a stand-in for Apple's API."""

import argparse
import contextlib
import io
import struct
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import app_store_connect as asc


def version(number, state, identifier, created):
    return {"id": identifier, "attributes": {
        "versionString": number, "appVersionState": state, "createdDate": created, "releaseType": "AFTER_APPROVAL"}}


class FakeClient:
    """Keeps versions, text, notes and screenshots, and records every write."""

    def __init__(self, versions):
        self.versions = versions
        self.text = {"locale": "en-US", "description": "old", "whatsNew": None}
        self.notes = "old notes"
        self.shots = [("old-shot", "old-checksum")]
        self.writes = []
        self.processing = "VALID"
        self.attached = None

    def get(self, path, allow_missing=False):
        if path == f"/v1/apps/{asc.APP_ID}":
            return {"attributes": {"bundleId": asc.BUNDLE_ID}}
        if path.endswith("/appStoreReviewDetail"):
            return {"id": "review", "attributes": {"notes": self.notes}}
        if path.endswith("/build"):
            return self.attached and {"id": self.attached, "attributes": {"version": "4"}}
        return next(v for v in self.versions if path.endswith(v["id"]))

    def list(self, path):
        if "/appStoreVersions?" in path:
            return list(self.versions)
        if path.startswith("/v1/builds?"):
            return [{"id": "build-4", "attributes": {"processingState": self.processing}}]
        if path.endswith("/appStoreVersionLocalizations"):
            return [{"id": "text", "attributes": dict(self.text)}]
        if path.endswith("/appScreenshotSets"):
            return [{"id": "set", "attributes": {"screenshotDisplayType": asc.DISPLAY_TYPE}}]
        return [{"id": i, "attributes": {"fileName": i, "sourceFileChecksum": c}} for i, c in self.shots]

    def call(self, method, path, body=None, allow_missing=False):
        self.writes.append((method, path, body))
        attributes = (body or {}).get("data", {})
        attributes = attributes.get("attributes", {}) if isinstance(attributes, dict) else {}
        if path == "/v1/appStoreVersions":
            created = version(attributes["versionString"], "PREPARE_FOR_SUBMISSION", "new", "2026-12-28")
            self.versions.append(created)
            return {"data": created}
        if "/appStoreVersionLocalizations/" in path:
            self.text.update(attributes)
        if "/appStoreReviewDetails/" in path:
            self.notes = attributes["notes"]
        if method == "DELETE":
            self.shots = [s for s in self.shots if not path.endswith(s[0])]
        if path.endswith("/relationships/build"):
            self.attached = body["data"]["id"]
        return {"data": None}


class FillTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.folder = Path(scratch.name)
        self.package = self.folder / "package"
        self.package.mkdir()
        for name in ("whats-new", "description", "review-notes"):
            (self.package / f"{name}.txt").write_text(f"new {name}\n")
        for index in (1, 2):
            self.png(f"{index}.png", *asc.SCREENSHOT_SIZE)
        self.live = version("1.5.0", "READY_FOR_DISTRIBUTION", "live", "2026-04-25")

    def png(self, name, width, height):
        (self.package / name).write_bytes(
            b"\x89PNG\r\n\x1a\n" + b"\0\0\0\rIHDR" + struct.pack(">II", width, height) + name.encode())

    def fill(self, client, apply=True):
        options = argparse.Namespace(version="1.9.0", source=self.package, apply=apply,
                                     backup=self.folder / "backups", release_type=None)

        def upload(_, set_id, image):
            client.writes.append(("UPLOAD", set_id, None))
            client.shots.append((image.name, asc.md5(image)))
            return image.name

        output = io.StringIO()
        with mock.patch.object(asc, "upload", upload), contextlib.redirect_stdout(output):
            asc.fill(client, options)
        return output.getvalue()

    def test_dry_run_writes_nothing(self):
        client = FakeClient([self.live])
        self.assertIn("Would change: What's New, description, review notes, screenshots", self.fill(client, apply=False))
        self.assertEqual(client.writes, [])

    def test_creates_the_version_and_fills_it_in(self):
        client = FakeClient([self.live])
        self.fill(client)
        self.assertEqual(client.text["whatsNew"], "new whats-new")
        self.assertEqual(client.text["description"], "new description")
        self.assertEqual(client.notes, "new review-notes")
        self.assertEqual([name for name, _ in client.shots], ["1.png", "2.png"])
        self.assertEqual(client.writes[0][2]["data"]["attributes"]["releaseType"], "AFTER_APPROVAL")
        self.assertEqual(next((self.folder / "backups").glob("*/en-US/description.txt")).read_text(), "old")

    def test_uploads_new_screenshots_before_deleting_old_ones(self):
        client = FakeClient([self.live])
        self.fill(client)
        methods = [method for method, *_ in client.writes]
        self.assertLess(max(i for i, m in enumerate(methods) if m == "UPLOAD"), methods.index("DELETE"))

    def test_never_touches_review_submissions(self):
        client = FakeClient([self.live])
        self.fill(client)
        self.assertFalse([path for _, path, _ in client.writes if "ubmission" in path or "Release" in path])

    def test_second_fill_changes_nothing(self):
        client = FakeClient([self.live])
        self.fill(client)
        client.writes.clear()
        self.fill(client)
        self.assertEqual(client.writes, [])

    def test_stops_when_another_version_is_in_progress(self):
        client = FakeClient([self.live, version("1.8.0", "WAITING_FOR_REVIEW", "other", "2026-12-01")])
        with self.assertRaisesRegex(asc.Failure, "1.8.0"):
            self.fill(client)
        self.assertEqual(client.writes, [])

    def test_stops_when_the_version_is_in_review(self):
        client = FakeClient([self.live, version("1.9.0", "IN_REVIEW", "same", "2026-12-28")])
        with self.assertRaisesRegex(asc.Failure, "IN_REVIEW"):
            self.fill(client)
        self.assertEqual(client.writes, [])

    def test_refuses_a_wrong_screenshot_size(self):
        self.png("3.png", 1280, 800)
        client = FakeClient([self.live])
        with self.assertRaisesRegex(asc.Failure, "3.png"):
            self.fill(client)
        self.assertEqual(client.writes, [])

    def attach(self, client):
        with contextlib.redirect_stdout(io.StringIO()):
            asc.attach_build(client, argparse.Namespace(version="1.9.0", build="4", apply=True))

    def test_attaches_a_processed_build_only(self):
        client = FakeClient([version("1.9.0", "PREPARE_FOR_SUBMISSION", "draft", "2026-12-28")])
        client.processing = "PROCESSING"
        with self.assertRaisesRegex(asc.Failure, "PROCESSING"):
            self.attach(client)
        client.processing = "VALID"
        self.attach(client)
        self.assertEqual(client.attached, "build-4")


class CredentialTests(unittest.TestCase):
    def test_config_is_read_as_data(self):
        with tempfile.TemporaryDirectory() as folder:
            config = Path(folder) / "config.env"
            config.write_text("# note\nexport APP_STORE_CONNECT_KEY_ID=\"$(touch x)\"\n"
                              "APP_STORE_CONNECT_ISSUER_ID='issuer'\nAPP_STORE_CONNECT_KEY_PATH=~/key.p8\n")
            values = asc.read_credentials(str(config))
        self.assertEqual(values["APP_STORE_CONNECT_KEY_ID"], "$(touch x)")
        self.assertEqual(values["APP_STORE_CONNECT_ISSUER_ID"], "issuer")

    def test_token_is_never_sent_to_another_host(self):
        client = asc.Client({})
        with self.assertRaisesRegex(asc.Failure, "another host"):
            client.call("GET", "https://example.com/v1/apps")


if __name__ == "__main__":
    unittest.main()
