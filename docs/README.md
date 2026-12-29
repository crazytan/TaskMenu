# Website

The official TaskMenu site is static HTML served from this directory. Keep the
homepage dependency-free and preserve the existing public routes.

- `index.html` — product homepage, real app tour, download and installation.
- `styles.css` — responsive homepage layout and accessible interaction styles.
- `tokens.css` — homepage color, typography, spacing, and motion tokens.
- `assets/` — app icon and framed app screenshots. `task-list.png` and
  `task-detail.png` are generated, along with the README's `screenshots/`, by
  `AppStorePreviews/capture_sources.py list task` and then
  `AppStorePreviews/generate_previews.py --web`; don't edit them by hand, and
  never use a real account's tasks. `assets/fonts/`
  contains self-hosted Geist and Bricolage Grotesque with their OFL licenses.
- `privacy.html`, `terms.html`, `support.html` — existing policy/support pages.
- `appcast.xml` — the update feed that direct-download copies read, once the first
  release with in-app updates is out. Written by `scripts/stage_appcast.sh`; never
  edit it by hand. Pushing it to `main` offers the update to users.
- `RELEASING.md` — app distribution and signing guide.
- `.hallmark/` — homepage design findings and history.

Cloudflare Pages publishes this directory as soon as it is pushed to `main`,
before any release. Keep text and images about unreleased features on a branch
until the release commit; the `release` skill checks every page and image then.

Preview from the repository root with `python3 -m http.server 8765 --directory docs`
and open `http://localhost:8765/`. Check 320, 375, 414, 768, and desktop widths,
keyboard focus, installation disclosure, and asset loading after changes.

The homepage uses no JavaScript, analytics, or third-party font requests. The
direct-download links point to the latest GitHub release; do not hardcode a
version. Both download areas also link to TaskMenu on the Mac App Store.
