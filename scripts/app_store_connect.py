#!/usr/bin/env python3
"""Look at, back up and fill in TaskMenu's Mac App Store version draft.

    python3 scripts/app_store_connect.py status
    python3 scripts/app_store_connect.py backup --out <folder>
    python3 scripts/app_store_connect.py fill --version 1.9.0 --from <folder> [--apply]
    python3 scripts/app_store_connect.py attach-build --version 1.9.0 --build 4 [--apply]

`fill` reads whats-new.txt, description.txt, review-notes.txt and *.png (in name
order) from the folder. It and `attach-build` only print what would change until
you add --apply, and a fill saves a backup first. Nothing here submits a version
for review or releases one: the user does that in App Store Connect.

The API key comes from APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID and
APP_STORE_CONNECT_KEY_PATH, set in the environment or in the file named by
--config or APP_STORE_CONNECT_CONFIG. The key and the tokens made from it stay in
memory and are never printed.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import struct
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

API = "https://api.appstoreconnect.apple.com"
APP_ID = "6763780237"
BUNDLE_ID = "dev.crazytan.TaskMenu"
LOCALE = "en-US"
DISPLAY_TYPE = "APP_DESKTOP"
SCREENSHOT_SIZE = (2880, 1800)
CREDENTIALS = ("APP_STORE_CONNECT_KEY_ID", "APP_STORE_CONNECT_ISSUER_ID", "APP_STORE_CONNECT_KEY_PATH")
TEXT_LIMIT = 4000
# Versions whose text and screenshots Apple still lets us change.
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}
# Versions that are finished, so a new one can be created beside them.
FINISHED = {"READY_FOR_DISTRIBUTION", "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE", "DEVELOPER_REMOVED_FROM_SALE"}


class Failure(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


# Never follow a redirect: it could carry the token to another host.
OPENER = urllib.request.build_opener(NoRedirect)


def read_credentials(config: str | None) -> dict[str, str]:
    values = {name: os.environ[name] for name in CREDENTIALS if os.environ.get(name)}
    if config:
        path = Path(config).expanduser()
        if not path.is_file():
            raise Failure("The App Store Connect config file does not exist.")
        # Parsed as data, not run by a shell.
        for line in path.read_text().splitlines():
            name, _, value = line.strip().removeprefix("export ").partition("=")
            if name in CREDENTIALS:
                values[name] = value.strip().strip("\"'")
    missing = [name for name in CREDENTIALS if not values.get(name)]
    if missing:
        raise Failure("Missing " + ", ".join(missing) + ". Pass --config or set them in the environment.")
    return values


class Client:
    def __init__(self, credentials: dict[str, str]):
        self.credentials = credentials
        self.token = ""
        self.expires = 0.0

    def bearer(self) -> str:
        if time.time() > self.expires - 60:
            try:
                import jwt
            except ImportError:
                raise Failure("Needs PyJWT: python3 -m pip install 'pyjwt[crypto]'")
            path = self.credentials["APP_STORE_CONNECT_KEY_PATH"].replace("$HOME", "~").replace("${HOME}", "~")
            try:
                key = Path(path).expanduser().read_text()
            except OSError:
                raise Failure("Could not read the App Store Connect key file.") from None
            now = int(time.time())
            self.expires = now + 900
            self.token = jwt.encode(
                {"iss": self.credentials["APP_STORE_CONNECT_ISSUER_ID"], "iat": now,
                 "exp": now + 900, "aud": "appstoreconnect-v1"},
                key, algorithm="ES256",
                headers={"kid": self.credentials["APP_STORE_CONNECT_KEY_ID"], "typ": "JWT"},
            )
        return self.token

    def call(self, method: str, path: str, body: dict | None = None, allow_missing: bool = False) -> dict:
        url = path if path.startswith("https://") else API + path
        if urllib.parse.urlsplit(url).netloc != urllib.parse.urlsplit(API).netloc:
            raise Failure("Refusing to send the token to another host.")
        for attempt in range(4):
            request = urllib.request.Request(
                url, method=method, data=json.dumps(body).encode() if body is not None else None,
                headers={"Authorization": "Bearer " + self.bearer(), "Content-Type": "application/json"},
            )
            try:
                with OPENER.open(request, timeout=60) as response:
                    data = response.read()
                    return json.loads(data) if data else {}
            except urllib.error.HTTPError as error:
                if error.code == 404 and allow_missing:
                    return {"data": None}
                # A write may have gone through before a 5xx, so only reads retry on those.
                if attempt < 3 and (error.code == 429 or (error.code >= 500 and method == "GET")):
                    time.sleep(2 ** attempt * 2)
                    continue
                raise Failure(f"{method} {urllib.parse.urlsplit(url).path}: {describe(error)}") from None
            except urllib.error.URLError as error:
                if attempt < 3 and method == "GET":
                    time.sleep(2 ** attempt * 2)
                    continue
                raise Failure(f"{method} {urllib.parse.urlsplit(url).path}: {error.reason}. "
                              "Run status before trying again.") from None
        raise Failure("Gave up after four tries.")

    def get(self, path: str, allow_missing: bool = False):
        return self.call("GET", path, allow_missing=allow_missing).get("data")

    def list(self, path: str) -> list[dict]:
        items, url = [], path
        while url:
            page = self.call("GET", url)
            items += page["data"]
            url = page.get("links", {}).get("next")
        return items


def describe(error: urllib.error.HTTPError) -> str:
    try:
        errors = json.loads(error.read())["errors"]
        return f"HTTP {error.code}: " + "; ".join(f"{e.get('code')}: {e.get('detail')}" for e in errors)
    except (ValueError, KeyError):
        return f"HTTP {error.code}"


def resource(kind: str, attributes: dict | None = None, identifier: str | None = None,
             **relationships: tuple[str, str]) -> dict:
    data: dict = {"type": kind}
    if identifier:
        data["id"] = identifier
    if attributes:
        data["attributes"] = attributes
    if relationships:
        data["relationships"] = {
            name: {"data": {"type": target, "id": target_id}} for name, (target, target_id) in relationships.items()
        }
    return {"data": data}


def state(version: dict) -> str:
    attributes = version["attributes"]
    return attributes.get("appVersionState") or attributes.get("appStoreState") or "UNKNOWN"


def versions(client: Client) -> list[dict]:
    app = client.get(f"/v1/apps/{APP_ID}")
    if app["attributes"]["bundleId"] != BUNDLE_ID:
        raise Failure("The app id does not belong to " + BUNDLE_ID)
    return client.list(f"/v1/apps/{APP_ID}/appStoreVersions?filter[platform]=MAC_OS&limit=50")


def details(client: Client, version: dict) -> dict:
    """Everything `fill` can change on a version, plus what sits beside it."""
    base = f"/v1/appStoreVersions/{version['id']}"
    localizations = []
    for localization in client.list(base + "/appStoreVersionLocalizations"):
        sets = []
        for shots in client.list(f"/v1/appStoreVersionLocalizations/{localization['id']}/appScreenshotSets"):
            sets.append({"set": shots, "screenshots": client.list(f"/v1/appScreenshotSets/{shots['id']}/appScreenshots")})
        localizations.append({"localization": localization, "sets": sets})
    return {
        "version": version,
        "localizations": localizations,
        "review": client.get(base + "/appStoreReviewDetail", allow_missing=True),
        "build": client.get(base + "/build", allow_missing=True),
    }


def show(found: dict) -> None:
    attributes = found["version"]["attributes"]
    build = found["build"]["attributes"]["version"] if found["build"] else "none"
    print(f"macOS {attributes['versionString']}: {state(found['version'])}, "
          f"release {attributes.get('releaseType')}, build {build}")
    for entry in found["localizations"]:
        text = entry["localization"]["attributes"]
        print(f"  {text['locale']}: description {len(text.get('description') or '')} characters, "
              f"What's New {len(text.get('whatsNew') or '')} characters")
        for shots in entry["sets"]:
            print(f"    {shots['set']['attributes']['screenshotDisplayType']}")
            for shot in shots["screenshots"]:
                a = shot["attributes"]
                size = a.get("imageAsset") or {}
                print(f"      {a['fileName']} {size.get('width')}x{size.get('height')} "
                      f"{(a.get('assetDeliveryState') or {}).get('state')}")
    review = (found["review"] or {}).get("attributes") or {}
    contact = all(review.get(k) for k in ("contactFirstName", "contactLastName", "contactPhone", "contactEmail"))
    print(f"  review notes {len(review.get('notes') or '')} characters, contact {'set' if contact else 'MISSING'}, "
          f"demo account {'required' if review.get('demoAccountRequired') else 'not required'}")


def save_backup(client: Client, folder: Path, found: dict) -> Path:
    """Text, review notes and screenshots as they are now. Leaves out the review
    contact and demo password, which `fill` never changes."""
    name = found["version"]["attributes"]["versionString"]
    target = folder / f"{name}-{datetime.datetime.now():%Y%m%d-%H%M%S}"
    target.mkdir(parents=True)
    review = (found["review"] or {}).get("attributes") or {}
    (target / "review-notes.txt").write_text(review.get("notes") or "")
    (target / "version.json").write_text(json.dumps(found["version"]["attributes"], indent=2))
    for entry in found["localizations"]:
        text = entry["localization"]["attributes"]
        place = target / text["locale"]
        place.mkdir()
        (place / "text.json").write_text(json.dumps(text, indent=2, ensure_ascii=False))
        (place / "description.txt").write_text(text.get("description") or "")
        (place / "whats-new.txt").write_text(text.get("whatsNew") or "")
        for shots in entry["sets"]:
            kind = place / shots["set"]["attributes"]["screenshotDisplayType"]
            kind.mkdir()
            for index, shot in enumerate(shots["screenshots"], start=1):
                a = shot["attributes"]
                asset = a.get("imageAsset")
                if not asset:
                    print(f"  {a['fileName']} has no image to save yet")
                    continue
                url = asset["templateUrl"].format(w=asset["width"], h=asset["height"], f="png")
                if not url.startswith("https://"):
                    raise Failure("Unexpected screenshot address; nothing was changed.")
                # Public image host: no token here.
                with OPENER.open(url, timeout=60) as response:
                    (kind / f"{index:02d}-{Path(a['fileName']).name}").write_bytes(response.read())
    print(f"Backup: {target}")
    return target


def png_size(path: Path) -> tuple[int, int]:
    header = path.read_bytes()[:24]
    if header[:8] != b"\x89PNG\r\n\x1a\n":
        raise Failure(f"{path.name} is not a PNG")
    return struct.unpack(">II", header[16:24])


def read_package(folder: Path) -> tuple[dict[str, str], list[Path]]:
    texts = {}
    for name in ("whats-new", "description", "review-notes"):
        path = folder / f"{name}.txt"
        if not path.is_file():
            raise Failure(f"Missing {path}")
        texts[name] = path.read_text().strip()
        if not texts[name] or len(texts[name]) > TEXT_LIMIT:
            raise Failure(f"{path.name} must have 1 to {TEXT_LIMIT} characters, not {len(texts[name])}")
    images = sorted(folder.glob("*.png"))
    if not 1 <= len(images) <= 10:
        raise Failure(f"Expected 1 to 10 screenshots, found {len(images)}")
    for image in images:
        if png_size(image) != SCREENSHOT_SIZE:
            raise Failure(f"{image.name} is not {SCREENSHOT_SIZE[0]}x{SCREENSHOT_SIZE[1]}")
    return texts, images


def md5(path: Path) -> str:
    return hashlib.md5(path.read_bytes()).hexdigest()  # what Apple checks the upload against


def upload(client: Client, set_id: str, image: Path) -> str:
    data = image.read_bytes()
    reserved = client.call("POST", "/v1/appScreenshots", resource(
        "appScreenshots", {"fileName": image.name, "fileSize": len(data)},
        appScreenshotSet=("appScreenshotSets", set_id)))["data"]
    for operation in reserved["attributes"]["uploadOperations"]:
        if not operation["url"].startswith("https://"):
            raise Failure("Unexpected upload address")
        part = data[operation["offset"]:operation["offset"] + operation["length"]]
        request = urllib.request.Request(
            operation["url"], method=operation["method"], data=part,
            headers={h["name"]: h["value"] for h in operation["requestHeaders"]})
        try:
            OPENER.open(request, timeout=120).close()
        except urllib.error.URLError as error:
            # The address is signed, so leave it out of the message.
            raise Failure(f"Uploading {image.name} failed ({getattr(error, 'code', 'no connection')})") from None
    client.call("PATCH", f"/v1/appScreenshots/{reserved['id']}", resource(
        "appScreenshots", {"uploaded": True, "sourceFileChecksum": md5(image)}, reserved["id"]))
    deadline = time.time() + 300
    while time.time() < deadline:
        delivery = client.get(f"/v1/appScreenshots/{reserved['id']}")["attributes"]["assetDeliveryState"]
        if delivery["state"] == "COMPLETE":
            print(f"  uploaded {image.name}")
            return reserved["id"]
        if delivery["state"] == "FAILED":
            raise Failure(f"Apple rejected {image.name}: {delivery.get('errors')}")
        time.sleep(3)
    raise Failure(f"{image.name} is still processing after five minutes")


def replace_screenshots(client: Client, localization_id: str, entry: dict, images: list[Path]) -> None:
    current = next((s for s in entry["sets"]
                    if s["set"]["attributes"]["screenshotDisplayType"] == DISPLAY_TYPE), None)
    if current is None:
        created = client.call("POST", "/v1/appScreenshotSets", resource(
            "appScreenshotSets", {"screenshotDisplayType": DISPLAY_TYPE},
            appStoreVersionLocalization=("appStoreVersionLocalizations", localization_id)))["data"]
        current = {"set": created, "screenshots": []}
    set_id, old = current["set"]["id"], current["screenshots"]
    # The new ones go up first, so a failed upload never leaves the set empty.
    # A set holds ten, so make room only when both would not fit.
    if len(old) + len(images) > 10:
        raise Failure("Too many screenshots to add the new ones before removing the old; remove some by hand.")
    new = [upload(client, set_id, image) for image in images]
    for shot in old:
        client.call("DELETE", f"/v1/appScreenshots/{shot['id']}")
    client.call("PATCH", f"/v1/appScreenshotSets/{set_id}/relationships/appScreenshots",
                {"data": [{"type": "appScreenshots", "id": shot_id} for shot_id in new]})


def checksums(entry: dict) -> list[str]:
    return [shot["attributes"].get("sourceFileChecksum") for s in entry["sets"]
            if s["set"]["attributes"]["screenshotDisplayType"] == DISPLAY_TYPE for shot in s["screenshots"]]


def differences(found: dict, texts: dict[str, str], images: list[Path]) -> tuple[dict, list[str]]:
    entry = next((e for e in found["localizations"]
                  if e["localization"]["attributes"]["locale"] == LOCALE), None)
    if entry is None:
        raise Failure(f"The version has no {LOCALE} text")
    now = entry["localization"]["attributes"]
    review = (found["review"] or {}).get("attributes") or {}
    changes = []
    if (now.get("whatsNew") or "").strip() != texts["whats-new"]:
        changes.append("What's New")
    if (now.get("description") or "").strip() != texts["description"]:
        changes.append("description")
    if (review.get("notes") or "").strip() != texts["review-notes"]:
        changes.append("review notes")
    if checksums(entry) != [md5(image) for image in images]:
        changes.append("screenshots")
    return entry, changes


def newest(found: list[dict]) -> dict:
    return max(found, key=lambda v: v["attributes"]["createdDate"])


def fill(client: Client, options: argparse.Namespace) -> None:
    texts, images = read_package(options.source)
    known = versions(client)
    version = next((v for v in known if v["attributes"]["versionString"] == options.version), None)
    if version and state(version) not in EDITABLE:
        raise Failure(f"{options.version} is {state(version)}, so its text can't be changed.")
    others = [v for v in known if v is not version and state(v) not in FINISHED]
    if others:
        listed = ", ".join(f"{v['attributes']['versionString']} ({state(v)})" for v in others)
        raise Failure(f"Another version is in progress: {listed}. Ask the user before going on.")

    release_type = options.release_type or newest(known)["attributes"]["releaseType"]
    before = details(client, version or newest(known))
    show(before)
    if not options.apply:
        if version is None:
            print(f"Would create macOS {options.version}, release {release_type}")
        print("Would change: " + (", ".join(differences(before, texts, images)[1]) or "nothing"))
        print("Nothing was changed. Add --apply to do it.")
        return

    save_backup(client, options.backup, before)
    if version is None:
        version = client.call("POST", "/v1/appStoreVersions", resource(
            "appStoreVersions", {"platform": "MAC_OS", "versionString": options.version,
                                 "releaseType": release_type},
            app=("apps", APP_ID)))["data"]
        print(f"Created macOS {options.version}")
        # Apple copies the last version's text and screenshots into the new one.
        before = details(client, version)
    entry, changes = differences(before, texts, images)
    localization_id = entry["localization"]["id"]

    if "What's New" in changes or "description" in changes:
        client.call("PATCH", f"/v1/appStoreVersionLocalizations/{localization_id}", resource(
            "appStoreVersionLocalizations",
            {"whatsNew": texts["whats-new"], "description": texts["description"]}, localization_id))
    if "review notes" in changes:
        notes = {"notes": texts["review-notes"]}
        if before["review"]:
            review_id = before["review"]["id"]
            client.call("PATCH", f"/v1/appStoreReviewDetails/{review_id}",
                        resource("appStoreReviewDetails", notes, review_id))
        else:
            client.call("POST", "/v1/appStoreReviewDetails", resource(
                "appStoreReviewDetails", notes, appStoreVersion=("appStoreVersions", version["id"])))
    if "screenshots" in changes:
        replace_screenshots(client, localization_id, entry, images)

    after = details(client, client.get(f"/v1/appStoreVersions/{version['id']}"))
    show(after)
    left = differences(after, texts, images)[1]
    if left:
        raise Failure("App Store Connect does not match the files yet: " + ", ".join(left))
    print(f"Filled in and read back macOS {options.version}. It has not been submitted for review.")


def attach_build(client: Client, options: argparse.Namespace) -> None:
    version = next((v for v in versions(client) if v["attributes"]["versionString"] == options.version), None)
    if version is None or state(version) not in EDITABLE:
        raise Failure(f"There is no editable macOS {options.version}.")
    query = urllib.parse.urlencode({
        "filter[app]": APP_ID, "filter[preReleaseVersion.platform]": "MAC_OS",
        "filter[preReleaseVersion.version]": options.version, "filter[version]": options.build})
    builds = client.list("/v1/builds?" + query)
    if len(builds) != 1:
        raise Failure(f"Found {len(builds)} builds for {options.version} ({options.build}); upload it first.")
    if builds[0]["attributes"]["processingState"] != "VALID":
        raise Failure(f"The build is {builds[0]['attributes']['processingState']}, not ready yet.")
    if not options.apply:
        print(f"Would attach build {options.build} to {options.version}. Add --apply to do it.")
        return
    path = f"/v1/appStoreVersions/{version['id']}"
    client.call("PATCH", path + "/relationships/build", {"data": {"type": "builds", "id": builds[0]["id"]}})
    if (client.get(path + "/build") or {}).get("id") != builds[0]["id"]:
        raise Failure("The build is not attached.")
    print(f"Attached build {options.build} to macOS {options.version}. It has not been submitted for review.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--config", default=os.environ.get("APP_STORE_CONNECT_CONFIG"))
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status")
    backup = commands.add_parser("backup")
    backup.add_argument("--out", type=Path, required=True)
    filling = commands.add_parser("fill")
    filling.add_argument("--version", required=True)
    filling.add_argument("--from", dest="source", type=Path, required=True)
    filling.add_argument("--backup", type=Path, default=Path("scratch/app-store/backups"))
    filling.add_argument("--release-type", choices=["MANUAL", "AFTER_APPROVAL"],
                         help="for a new version; the last version's setting if left out")
    filling.add_argument("--apply", action="store_true")
    attaching = commands.add_parser("attach-build")
    attaching.add_argument("--version", required=True)
    attaching.add_argument("--build", required=True)
    attaching.add_argument("--apply", action="store_true")
    options = parser.parse_args()
    if getattr(options, "version", None) and not re.fullmatch(r"\d+\.\d+(\.\d+)?", options.version):
        raise Failure("The version must look like 1.9.0")

    client = Client(read_credentials(options.config))
    if options.command == "fill":
        fill(client, options)
    elif options.command == "attach-build":
        attach_build(client, options)
    else:
        known = sorted(versions(client), key=lambda v: v["attributes"]["createdDate"], reverse=True)
        for version in known:
            print(f"{version['attributes']['versionString']}: {state(version)} ({version['attributes']['createdDate'][:10]})")
        found = details(client, known[0])
        show(found)
        if options.command == "backup":
            save_backup(client, options.out, found)


if __name__ == "__main__":
    try:
        main()
    except Failure as failure:
        sys.exit(f"error: {failure}")
