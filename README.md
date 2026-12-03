# Goodreads sync for KOReader

A small, independent KOReader plugin that keeps Goodreads in step with
what you're reading: it shelves the open book as **Currently reading**,
pushes your reading percentage as you turn pages, and shelves it as
**Read** (with an optional star rating and finished date) once you reach
the end.

Goodreads retired its public API years ago, so — like every other
Goodreads-sync tool still around — this drives the same endpoints the
website's own pages use, authenticated with your browser's session
cookie. See [`koreader-plugin/goodreads_sync.koplugin/gr_api.lua`](koreader-plugin/goodreads_sync.koplugin/gr_api.lua)
for exactly what it calls.

## What's in this repo

- [`koreader-plugin/goodreads_sync.koplugin/`](koreader-plugin/goodreads_sync.koplugin) —
  the plugin itself.
- [`browser-extension/`](browser-extension) — a small, unpublished Chrome/Edge
  extension that reads your goodreads.com cookies and sends them to the
  plugin over your local network, so you don't have to type a long cookie
  on an e-ink keyboard.
- [`tests/`](tests) — unit tests for the plugin's pure logic (cookie
  cleaning, encoding, scraping, clamping); see [tests/README.md](tests/README.md).

## Features

- **Auto-linking**: prefers a Goodreads id or ISBN embedded in the book's
  own metadata when one is there (reliable for series books especially,
  where a custom sort-order filename like "01 - Title" would otherwise
  confuse a plain title/author search), falling back to a title/author
  search on Goodreads otherwise; if more than one match comes back, asks
  you to pick.
- **Shelving**: Currently reading on open, Read when you finish.
- **Progress sync**: pushes your percentage every ~10 page turns.
- **Mismatch detection**: before moving a book to Currently reading, makes
  a best-effort check for whether Goodreads already has it on a different
  shelf (e.g. Read from a previous time through it) and asks before
  touching it, instead of silently overwriting.
- **Finished-date editing**: offers to back-date a book shelved as Read,
  instead of leaving Goodreads' default of "today".
- **Star rating**: prompts for 1-5 stars once a book is shelved as Read.
- **Three sign-in paths**: paste a cookie by hand, receive it from the
  companion browser extension over your local network, or (on devices
  that have one) read it straight off disk from the device's own stock
  web browser — no pairing, no leaving the device at all.
- **Offline queue**: if you're not connected when a push would happen, the
  *latest* intended state for that book (shelf/progress/rating/date) is
  queued instead of lost, and persists across restarts. It's replayed
  automatically once you're back online; `Tools → Goodreads sync → Sync
  queued now` retries anything that failed on a genuine error rather than
  just being offline.
- **Configurable**: push cadence (every N pages), an On-hold shelf mapping
  (for KOReader's On-hold status, since Goodreads has no built-in
  equivalent), and verbose logging, all from `Tools → Goodreads sync →
  Settings`.
- **Per-book exclude**: "Don't sync this book" skips a book entirely,
  overriding everything else.
- **Pause sync**: a master on/off switch that keeps your sign-in and
  book links intact without touching Goodreads while it's off.
- **Manual "Sync this book now"**: forces an immediate shelve + progress
  push for the open book, bypassing the push cadence and the
  unchanged-percent skip. Registered with KOReader's Dispatcher, so it
  can be assigned to a gesture (Taps and gestures → Gesture manager,
  under the **Reader** section — it only applies with a book open) or a
  Profile, the same way KOReader's own kosync plugin exposes its manual
  push action.

## Installing the plugin

1. Copy `koreader-plugin/goodreads_sync.koplugin/` into KOReader's
   `plugins` folder (on a Kindle: `koreader/plugins/`).
2. Restart KOReader.
3. `Tools → Goodreads sync`.

## Signing in

### Option A — paste a cookie

1. On a computer, sign in to goodreads.com, open developer tools (F12) →
   Network, reload, click any request to goodreads.com, and copy its
   `Cookie` request header value.
2. `Tools → Goodreads sync → Sign in… → Paste a cookie…`, paste it, Save.

### Option B — the browser extension

1. Load `browser-extension/` as an unpacked extension (`chrome://extensions`
   → Developer mode → "Load unpacked") in a browser where you're signed in
   to goodreads.com.
2. On the device: `Tools → Goodreads sync → Sign in… → From browser
   extension…`. It shows an address and a 4-digit code.
3. Open the extension's popup, type the address and code, Send.

### Option C — the stock web browser (on-device, no pairing)

Some e-readers (confirmed on a jailbroken Kindle) ship their own stock web
browser, and KOReader runs with full filesystem access on the same
device — so it can read that browser's own cookie file directly, with no
extension, pairing code, or network transfer at all.

1. On the device, open the stock browser (on Kindle: the "Experimental
   Browser," not KOReader) and sign in to goodreads.com there.
2. Back in KOReader: `Tools → Goodreads sync → Sign in… → From stock
   browser (on-device)…`.

This only works if the device's stock browser is Chromium-based and
stores cookies unencrypted at a path this plugin knows about (currently
just the Kindle's `/var/local/browser/cookies`); see
[`gr_browser_cookies.lua`](koreader-plugin/goodreads_sync.koplugin/gr_browser_cookies.lua).
If it fails, the menu action says why (file not found, not signed in
there yet, etc.) rather than guessing.

Whichever way you sign in, the cookie eventually expires; repeat the
relevant steps above when pushes silently stop working — or check
`Tools → Goodreads sync → Test connection` first, which tells you
specifically whether the saved cookie still authenticates (rather than
just whether goodreads.com can be reached at all).

## Tests

```sh
lua tests/run_tests.lua
```

Unit tests for the plugin's pure logic, runnable with any plain Lua
interpreter — see [tests/README.md](tests/README.md) for what they cover
and don't.

## Limitations

- This drives undocumented, reverse-engineered endpoints on goodreads.com.
  A layout change there can break it without warning — check KOReader's
  logs if sync seems to have stopped.
- Mismatch detection and finished-date editing scrape the book's Goodreads
  page with heuristics that aren't guaranteed to match the site's current
  markup; both fail safe (they skip the feature rather than guess wrong),
  so treat them as a nice-to-have, not a guarantee.
- It only pushes what you do in KOReader — it doesn't pull shelf, rating
  or review changes made on Goodreads itself back down.
- The browser-extension cookie transfer is plain HTTP on your local
  network: fine on Wi-Fi you trust, not on a shared or public one.

## License

MIT — see [LICENSE](LICENSE).
