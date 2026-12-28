# Release scripts

- `app_store_connect.py` shows, backs up and fills in the Mac App Store version draft, and attaches its build. It never submits for review (tests: `python3 scripts/test_app_store_connect.py`).
- `AppStoreExportOptions.plist` is the `xcodebuild -exportArchive` configuration that signs and uploads the Mac App Store archive. It fails on a reused build number instead of changing it.
- `export_direct_app.sh` exports the Developer ID app from an archive, which signs Sparkle's nested helpers. Ship this app, not the archived one.
- `extract_changelog.sh` extracts release notes for a version from `CHANGELOG.md`.
- `install_developer_id_profiles.py` validates the app and widget profiles against the installed signing identity, team, bundle IDs, expiration, and shared capabilities; installs them and exports their UUIDs for manual signing in GitHub Actions.
- `make_dmg.sh` verifies the signed app and widget, packages the DMG, and notarizes it.
- `stage_appcast.sh` signs a published DMG and adds it to `docs/appcast.xml`; `--check-live` compares the live feed. Uses `generate_appcast.py` (tests: `python3 scripts/test_generate_appcast.py`) and `verify_update_signature.swift` (`--self-test`).
- `stamp_build_metadata.sh` records the checked-out commit in generated build metadata.
- `verify_app.sh` checks a signed app for its channel: everything an update needs in the direct download, none of it in the App Store build.

Signing certificates and provisioning profiles are supplied through repository secrets; do not commit them. The update signing key is only in the release Mac's login keychain.
