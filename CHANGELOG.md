# Changelog

## 2.0.0-rc7 (unreleased)

Holistic UX pass before finalizing 2.0.0: the menu had grown to 13 flat
top-level items mixing sign-in methods, account toggles, per-book
actions, and manual overrides - a lot to scan on an e-ink touch menu.

- The three sign-in methods (paste/extension/stock-browser) are now
  under one "Sign in…" entry (shows "Signed in ✓" once you are),
  instead of three separate top-level rows.
- The three manual shelf overrides (Currently reading/On hold/Read) are
  now under one "Shelve as…" entry.
- "Sync queued now" shows the pending count in its own label (e.g.
  "Sync queued now (2 pending)") instead of being silent about whether
  there's anything to sync.
- Reordered the remaining top-level items so account-level actions
  (sign in, sign out, test connection, pause) come first and per-book
  actions (sync now, exclude, shelve, settings) follow.
- No behavior changes - purely menu structure and labels.

## 2.0.0-rc6

- Reported via on-device testing: right after a fresh sign-in, a 302
  could take *two* session-rotation hops to settle, not just one -
  `request()` only followed one before giving up, so "Test connection"
  reported failure on the first try and succeeded on an immediate
  second try (the first call had already rotated the cookie, so the
  next one started from a settled session). Raised the bound from 1 to
  3 retries (`MAX_ROTATION_RETRIES`) - still bounded, so an endpoint
  that genuinely never settles (book id 1) still terminates quickly and
  reports failure rather than retrying forever.

## 2.0.0-rc5

- Fixed rc4's fallback: with no book linked yet, it fell straight back
  to the same problematic id 1, reintroducing the exact loop rc4 fixed
  for anyone before their first linked book. Deliberately no fixed-id
  fallback any more (any hardcoded id risks the same anti-bot fate
  eventually) - with nothing linked, `GRApi:testConnection` now only
  confirms goodreads.com is reachable (a CSRF token can be fetched),
  returned as `{ ok = true, reason = "reachable_only" }` so the menu
  action can say plainly that it couldn't fully confirm the sign-in,
  rather than overclaiming "Connected" on no real evidence of it.

## 2.0.0-rc4

- Found via `crash.log` after retesting rc3 live: the rc3 fix works
  exactly as designed (cookie gets updated, the retry fires), but the
  retried request *also* came back with a fresh session cookie and
  another 302 to the same URL - book id 1 specifically loops forever
  on `/review/edit/1` regardless of how fresh the cookie is, consistent
  with that very old, heavily-hit id attracting anti-bot handling.
  `GRApi:testConnection` now takes a `book_id` parameter; "Test
  connection" picks a real, already-linked book from the library
  instead of the arbitrary id 1 when one is available.

## 2.0.0-rc3

- Found and fixed the actual cause behind rc2's "unexpected" 302:
  checked live, with the real stored cookie, directly against
  goodreads.com (via SSH, reading only response headers - never the
  cookie value itself) - it was never an auth failure. Goodreads'
  Rails backend rotates `_session_id2` on some requests and redirects
  back to the exact same URL, expecting the next request to present
  the new cookie; `gr_api.lua`'s `request()` never adopted a rotated
  cookie or followed that redirect, so it looked exactly like "not
  signed in" when it wasn't. Added `GRUtil.mergeSetCookie` and
  `GRUtil.absoluteUrl` (new, unit-tested pure functions) and wired them
  into `request()`: any `Set-Cookie` response is now merged into the
  saved cookie, and a 301/302 that isn't the sign-in wall is followed
  once with the updated cookie. This affects every API call, not just
  Test connection.

## 2.0.0-rc2

- "Test connection" now surfaces the actual redirect `Location` on an
  "unexpected" (non-200, non-sign-in-wall) response, instead of just
  the HTTP code. Reported via on-device testing: an authenticated
  request returned a 302 somewhere *other* than `/user/new` -
  `testConnection`'s "authenticated means 200" assumption was only ever
  confirmed for the *anonymous* case (redirects to `/user/new`); the
  authenticated case was never actually checked against a real signed-in
  session. Surfacing the Location lets this be diagnosed with a real
  data point instead of guessed at again.

## 2.0.0-rc1

Bumped to 2.0.0: a configurability- and reach-focused release built
from an interview on what should be adjustable, consolidating what had
been tracked as 1.2.0-rc1 through rc4 into one entry.

- **Offline queue** (`gr_queue.lua`, new): when a push can't be sent
  because you're offline, the latest intended state for that book
  (shelf/progress/rating/finished-date) is merged into a persisted
  queue instead of being dropped. It's flushed automatically on the
  next natural trigger (reader-ready, a page-turn interval) once back
  online; a genuine failure (not just being offline) marks that entry
  and stops automatic retries for it, surfaced via `Sync queued now`
  (manual, retries everything including past failures).
- **Settings submenu**: push-every-N-pages (was a fixed 10), an
  On-hold shelf name mapping (KOReader's On-hold status has no
  built-in Goodreads equivalent; this lets you point it at a custom
  exclusive shelf on your account), and a verbose-logging toggle for
  easier `crash.log` debugging going forward. `gr_log.lua` (new): a
  thin logger wrapper gated on that setting, used in `gr_api.lua`'s
  request path.
- **Pause sync**: a master switch, independent of being signed in,
  that stops all activity without touching your cookie or book links.
- **Per-book exclude**: "Don't sync this book" in the menu, for a book
  you don't want touching your Goodreads account at all.
- **Manual "Sync this book now"**: flushes the offline queue, then
  shelves and pushes progress for the open book immediately, bypassing
  both the push cadence and the "skip if unchanged" percent check
  (`pushProgress` gained a `force` parameter for this). Registered
  with KOReader's Dispatcher (`onDispatcherRegisterActions`), so it's
  assignable to a gesture (Gesture manager's **Reader** section), a
  Profile, or a customized toolbar button — the same way KOReader's
  own kosync plugin exposes its manual "push progress" action.
- **On-device sign-in** (`gr_browser_cookies.lua`, new): "Sign in from
  stock browser (on-device)…" reads a Goodreads session cookie
  straight off disk from the device's own stock web browser, instead
  of needing a desktop browser extension or pasting a cookie by hand.
  Works because KOReader has full filesystem access on the device:
  `HttpOnly` (which blocks JavaScript from reading a cookie) is a
  browser-engine restriction, not a filesystem one, so it doesn't
  apply here. Requires having signed in to goodreads.com in the stock
  browser at least once. Confirmed on a jailbroken Kindle: the stock
  "Experimental Browser" is Chromium-based, its cookie database lives
  at `/var/local/browser/cookies`, and the cookies this plugin needs
  (`_session_id2`, `at-main`, etc.) are stored unencrypted there.
- **Test connection**: checks whether the saved cookie actually
  authenticates right now (`GRApi:testConnection`, GET
  `/review/edit/1`, which redirects an unauthenticated request to
  `/user/new` — confirmed live against the real site), distinct from
  just being able to reach goodreads.com at all.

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
