# Changelog

## 2.2.0

- **Series-name search fallback**: diagnosed a real failure case (the
  user's Dungeon Crawler Carl #1 copy): its embedded `<dc:title>` was
  "Dungeon Crawler Carl 33" - wrong, not derived from the filename, and
  not something 2.1.0's identifier matching could help with either
  (that book has only `uuid`/`calibre` identifiers, no Goodreads id or
  ISBN). Confirmed live against goodreads.com: that title text returns
  zero search results, while `doc_props.series` ("Dungeon Crawler
  Carl") + author returns 5, including the correct book. No safe way
  to detect a "wrong" title from the string alone (a real book can
  legitimately end in a number, e.g. "1984") - instead, when the
  title/author search comes back empty, `ensureLinked` now retries once
  with series name + author (a separate, independently-populated
  field) before giving up, surfacing the normal pick-from-a-list dialog
  instead of a dead end. No change for any book whose title/author
  search already succeeds.

## 2.1.0

- **Metadata-based matching**: `ensureLinked` now prefers a Goodreads id
  or ISBN from the book's own embedded metadata (KOReader's
  `doc_props.identifiers`, confirmed against crengine's `epubfmt.cpp` to
  be a `\n`-separated list of `scheme:value` entries parsed from the
  EPUB's own `<dc:identifier>` tags) over a free-text title/author
  search. Reported as a real problem: a series book with a custom
  sort-order filename (e.g. "01 - Title") doesn't confuse this at all,
  since the filename never enters into it - only `doc_props`, which
  KOReader populates from the book's actual metadata, does.
  `GRUtil.parseIdentifiers` (new, unit-tested) extracts a Goodreads id
  or ISBN from that string; `GRApi:getBookById` (new) resolves an id
  directly via the book's public page, without a text search at all.
  An ISBN match is only trusted when it's the single result from a
  search; zero or multiple results fall through to the existing
  title/author search, same as a book with no identifiers at all.

## 2.0.0

A configurability- and reach-focused release built from an interview on
what should be adjustable, finalized after a round of on-device testing
and a holistic UX pass. Consolidates what had been tracked as
1.2.0-rc1 through rc4 and 2.0.0-rc1 through rc7.

**New:**

- **Offline queue** (`gr_queue.lua`): when a push can't be sent because
  you're offline, the latest intended state for that book
  (shelf/progress/rating/finished-date) is merged into a persisted
  queue instead of being dropped, and flushed automatically once back
  online. A genuine failure (not just being offline) marks that entry
  and stops automatic retries for it; "Sync queued now" retries
  everything, including past failures.
- **Settings submenu**: push-every-N-pages (was a fixed 10), an
  On-hold shelf name mapping (KOReader's On-hold status has no
  built-in Goodreads equivalent; point it at a custom exclusive shelf
  on your account), and a verbose-logging toggle for easier
  `crash.log` debugging (`gr_log.lua`).
- **Pause sync**: a master switch, independent of being signed in,
  that stops all activity without touching your cookie or book links.
- **Per-book exclude**: "Don't sync this book" for a book you don't
  want touching your Goodreads account at all.
- **Manual "Sync this book now"**: flushes the offline queue, then
  shelves and pushes progress for the open book immediately,
  bypassing both the push cadence and the "skip if unchanged" percent
  check. Registered with KOReader's Dispatcher, so it's assignable to
  a gesture (Gesture manager's **Reader** section), a Profile, or a
  customized toolbar button, the same way KOReader's own kosync
  plugin exposes its manual "push progress" action.
- **On-device sign-in** (`gr_browser_cookies.lua`): reads a Goodreads
  session cookie straight off disk from the device's own stock web
  browser - no desktop extension or pasting a cookie by hand. Works
  because KOReader has full filesystem access on the device:
  `HttpOnly` (which blocks JavaScript from reading a cookie) is a
  browser-engine restriction, not a filesystem one. Requires having
  signed in to goodreads.com in the stock browser at least once.
  Confirmed on a jailbroken Kindle: the stock "Experimental Browser"
  is Chromium-based, its cookie database lives at
  `/var/local/browser/cookies`, and the cookies this plugin needs
  (`_session_id2`, `at-main`, etc.) are stored unencrypted there.
- **Test connection**: checks whether the saved cookie actually
  authenticates right now, against a real linked book when one
  exists (falling back to a weaker "goodreads.com is reachable" check
  with nothing linked yet, rather than overclaiming "Connected" on no
  real evidence of it).

**Fixed during on-device testing** (all found via `crash.log` or a
live SSH check against the real site, never guessed at):

- Goodreads' Rails backend rotates the session cookie on some
  requests and redirects back to the same URL, expecting the next
  request to present the new cookie - `gr_api.lua`'s `request()` now
  adopts any `Set-Cookie` and follows such a redirect (bounded to 3
  hops, so a request that genuinely never settles still fails fast
  instead of looping forever). Added `GRUtil.mergeSetCookie` and
  `GRUtil.absoluteUrl` (new, unit-tested pure functions).
- Test connection's probe book id (1) turned out to be exactly such a
  never-settling case on its own, consistent with that old,
  heavily-hit id attracting anti-bot handling; it now uses a real
  linked book instead, with an honest fallback (not another
  hardcoded id) when nothing is linked yet.

**UX:** the menu had grown to 13 flat top-level items. The three
sign-in methods are now under one "Sign in…" entry (shows "Signed in
✓" once you are), the three manual shelf overrides under one "Shelve
as…" entry, "Sync queued now" shows the pending count, and the
remaining items are reordered so account-level actions come before
per-book ones.

## 1.1.0-rc12

- Fixed a crash ("attempt to index field 'document' (a nil value)") in
  `pushCurrentlyReading`/`pushFinished`: both re-read
  `self.ui.document.file` *inside* an `ensureLinked` callback that can
  fire a real delay later (after a network search, or after the reader
  picks from a multi-match list) - if the book had been closed by then,
  `self.ui.document` was already nil. `ensureLinked` now resolves the
  path once up front and threads it through the whole async chain as a
  second callback argument (`callback(link, path)`), instead of any
  later code re-reading `self.ui.document`.

## 1.1.0-rc11

- Fixed progress sync staying stuck forever if you sign in to Goodreads
  *after* a book is already open: linking a book to Goodreads and
  shelving it only happened once, in `onReaderReady` (fired once at
  open). If sign-in hadn't happened yet at that point, the book was
  never linked, and every later `onPageUpdate` push silently no-opped
  since it requires an existing link. `onPageUpdate` now also retries
  the link/shelve step (cheaply, since it no-ops once already linked),
  so a late sign-in self-heals within a page-turn interval or two
  instead of needing the book closed and reopened.

## 1.1.0-rc10

- Fixed the extension still being blocked by its own `connect-src`
  policy after the rc9 fix: a CSP source expression that omits a port
  matches only the scheme's *default* port (80 for `http:`), per the
  CSP spec — so `http://*` matched nothing but port 80, silently
  excluding the e-reader's port 8970. Added an explicit wildcard port
  (`http://*:* https://*:*`). Browser-extension-only change.

## 1.1.0-rc9

- Fixed the browser extension failing with a CORS/network error on
  Firefox ("Content-Security-Policy: Upgrading insecure request...").
  Firefox's default extension CSP was upgrading the `http://` request to
  the e-reader to `https://`; since the e-reader's cookie receiver only
  speaks plain HTTP, that handshake failed before any response came
  back, which surfaced as a generic CORS failure. Added an explicit
  `content_security_policy` to `browser-extension/manifest.json` with a
  `connect-src` that allows plain `http://`, replacing whatever default
  policy was causing the upgrade. Browser-extension-only change — no
  koplugin files changed, so nothing new needs reinstalling on the
  e-reader for this one.

## 1.1.0-rc8

- Fixed the cookie-receiver panel leaving e-ink ghosting behind after
  pressing Stop: `onStop` called `UIManager:close(self)` with no refresh
  type, which lets UIManager pick its own (lesser) default. Passing
  `"full"` forces a complete refresh that actually clears the panel's
  afterimage.

## 1.1.0-rc7

- Fixed the browser extension failing to reach the e-reader with "Could
  not reach the e-reader" on Chrome, even with correct address/code and
  both devices on the same network: Chrome's Private Network Access
  check blocks a page/extension from fetching a local-network address
  unless the server's preflight response includes
  `Access-Control-Allow-Private-Network: true`. Added it to
  `gr_cookie_receiver.lua`'s response headers.

## 1.1.0-rc6

- Fixed the cookie-receiver panel still appearing invisible after the
  self.dimen fix: the "Sign in from browser extension…" and "Sign in by
  pasting a cookie…" menu entries had `keep_menu_open = true`, which
  keeps KOReader's touch menu open on top after tapping. The panel was
  likely being drawn underneath the still-open menu; what looked like
  tapping its Stop button was probably the outer menu dismissing itself
  on an outside tap. Removed `keep_menu_open` from both entries, since
  neither is a toggle that needs the menu to stay open.

## 1.1.0-rc5

- Fixed the cookie-receiver panel rendering invisible (though still
  tappable — closing it worked, nothing else did): `ReceiverWidget` never
  set `self.dimen`, which UIManager needs to know what screen region to
  actually paint/refresh. Gesture hit-testing doesn't need it (it walks
  the widget tree directly), which is why taps still worked while nothing
  was visible. Added `self.dimen = self[1]:getSize()`, matching the
  pattern KOReader's own full-screen widgets use.

## 1.1.0-rc4

- Fixed the cookie-receiver freezing KOReader entirely: `Receiver.open`
  called a blocking `os.execute("iptables ...")` to open the Kindle's
  firewall for the listening port, and ran it *before* showing the
  panel. If that call hung on a given device (no `iptables` in PATH,
  slow netfilter module load, etc.), the whole UI thread froze before
  ever drawing anything — matching exactly what on-device testing showed
  (port reachable via the OS's TCP backlog, panel never rendered).
  Removed the firewall toggle entirely (unneeded on the tested device —
  the port was reachable without it) and moved `UIManager:show()` to the
  very first thing `Receiver.open` does, so the panel appears even if
  something later goes wrong.

## 1.1.0-rc3

- Fixed the cookie-receiver panel not appearing until the next screen
  refresh (e.g. after a sleep/wake cycle): `Receiver.open` now calls
  `UIManager:forceRePaint()` right after showing the widget, instead of
  relying on some later redraw to flush it to the e-ink screen.

## 1.1.0-rc2

- Fixed a crash on "Sign in from browser extension…": the cookie
  receiver's status widget passed `face = nil` to `TextBoxWidget`
  instead of a real font face, which made KOReader's text renderer index
  a nil value. Found via `crash.log` after a real on-device test.

## 1.1.0-rc1

Testing build — no functional change from 1.0.0's code; this tag exists
to mark the round of live testing on real hardware.

## 1.0.0

First release.

- Auto-links the open book to Goodreads by title/author.
- Shelves as Currently reading on open, Read on finish.
- Pushes reading percentage every ~10 page turns.
- Mismatch detection: best-effort check before overwriting a shelf
  Goodreads already has the book on.
- Finished-date editing: offers to back-date a book shelved as Read.
- Star rating prompt once a book is shelved as Read.
- Two sign-in paths: paste a cookie, or receive one from the companion
  browser extension over the local network.
