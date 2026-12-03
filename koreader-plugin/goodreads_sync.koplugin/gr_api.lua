-- A small client for the handful of goodreads.com endpoints this plugin
-- needs. Goodreads has no public API for any of this any more, so like
-- every other Goodreads-sync tool still around, it drives the same
-- endpoints the website's own pages use: a signed-in session cookie plus
-- a Rails CSRF token (fetched once from the front page and cached).
--
-- This talks to an external site we don't control: a layout change there
-- can break the scraping this module does (the CSRF token, and the
-- best-effort shelf/review-id lookups near the bottom). Everything else
-- is a plain form POST with a JSON or empty reply.
--
-- The pure parsing/formatting logic lives in gr_util.lua, where it can be
-- unit-tested without KOReader's or LuaSocket's runtime; this module is
-- just that logic wired up to real HTTP requests.

local http = require("socket.http")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local json = require("json")
local logger = require("logger")

local GRUtil = require("gr_util")
local GRLog = require("gr_log")

local GRApi = {}
GRApi.settings = nil -- set by the caller before any request
GRApi.cleanCookie = GRUtil.cleanCookie

local BASE = "https://www.goodreads.com"
local UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

-- How many same-URL "rotated session" redirects request() will follow
-- before giving up and returning the redirect as-is. Bounded (not
-- unlimited) so an endpoint that genuinely never settles - like book id
-- 1, confirmed live to loop forever regardless of cookie freshness -
-- still terminates quickly and reports failure, rather than retrying
-- forever; raised from 1 to 3 after on-device testing showed a fresh
-- sign-in can take two rotation hops to settle, not just one.
local MAX_ROTATION_RETRIES = 3

local function request(method, url, body, extra_headers, _retry_count)
    local NetworkMgr = require("ui/network/manager")
    if not NetworkMgr:isConnected() then return nil end
    local cookie = GRUtil.cleanCookie(GRApi.settings and GRApi.settings:getCookie())
    if cookie == "" then return nil end

    local headers = {
        ["User-Agent"] = UA,
        ["Accept"] = "*/*",
        ["Cookie"] = cookie,
        ["Referer"] = BASE .. "/",
        ["Origin"] = BASE,
    }
    if extra_headers then for k, v in pairs(extra_headers) do headers[k] = v end end
    if method == "POST" then
        headers["Content-Type"] = headers["Content-Type"] or "application/x-www-form-urlencoded"
        headers["Content-Length"] = tostring(body and #body or 0)
    end

    local sink = {}
    socketutil:set_timeout(15, 30)
    local ok, code, resp_headers = http.request({
        url = url,
        method = method,
        headers = headers,
        source = body and ltn12.source.string(body) or nil,
        sink = ltn12.sink.table(sink),
        redirect = false,
    })
    socketutil:reset_timeout()
    if not ok then
        logger.warn("Goodreads sync: request failed:", code)
        return nil
    end
    local status = tonumber(code)
    GRLog.info(method, url, "->", status)

    -- Goodreads' Rails backend sometimes rotates _session_id2 and
    -- redirects back to the same URL, expecting the next request to
    -- present the new cookie - confirmed live (2026-12-03): a signed-in
    -- request got a 302 with a fresh _session_id2 via Set-Cookie,
    -- pointing right back at the URL that was requested. Without
    -- adopting that cookie and retrying, this looks exactly like an
    -- auth failure when it isn't one.
    local set_cookie = resp_headers and (resp_headers["set-cookie"] or resp_headers["Set-Cookie"])
    if set_cookie and GRApi.settings then
        local merged = GRUtil.mergeSetCookie(GRApi.settings:getCookie(), set_cookie)
        if merged ~= GRUtil.cleanCookie(GRApi.settings:getCookie()) then
            GRApi.settings:setCookie(merged)
            GRLog.info("cookie updated from Set-Cookie response")
        end
    end
    local retry_count = _retry_count or 0
    if (status == 301 or status == 302) and set_cookie and retry_count < MAX_ROTATION_RETRIES then
        local loc = resp_headers and (resp_headers.location or resp_headers.Location)
        if loc and not (loc:find("/user/new", 1, true) or loc:find("/user/sign_in", 1, true)) then
            return request(method, GRUtil.absoluteUrl(BASE, loc), body, extra_headers, retry_count + 1)
        end
    end

    return status, table.concat(sink), resp_headers
end

function GRApi:ensureCsrfToken(force)
    if self._csrf and not force then return self._csrf end
    local code, body = request("GET", BASE .. "/")
    if code ~= 200 then return nil end
    local token = GRUtil.scrapeCsrf(body)
    if token then self._csrf = token end
    return token
end

function GRApi:resetCsrfToken()
    self._csrf = nil
end

-- Looks a book up by free-text query (title, or "title author"). Returns a
-- list of { book_id, edition_id, title, authors, goodreads_url } or nil.
function GRApi:search(query)
    if not query or query == "" then return {} end
    local url = BASE .. "/book/auto_complete?format=json&q=" .. GRUtil.urlencode(query)
    local code, body = request("GET", url, nil, { Accept = "application/json" })
    if code ~= 200 or not body or body == "" then return nil end
    local ok, decoded = pcall(json.decode, body)
    if not ok then return nil end
    return GRUtil.parseSearchResults(decoded, BASE)
end

-- Resolves a specific Goodreads book id directly (no text search), via
-- its public book page. Used when the open book's own embedded metadata
-- names an exact Goodreads id, which is far more reliable than a
-- free-text title/author search - especially for series books, where a
-- custom sort-order filename (e.g. "01 - Title") can otherwise end up
-- in the search query and return the wrong edition or no match at all.
-- Returns { book_id, edition_id, title, authors, goodreads_url } or nil.
function GRApi:getBookById(book_id)
    local code, body = request("GET", BASE .. "/book/show/" .. tostring(book_id), nil, {
        Accept = "text/html,application/xhtml+xml",
    })
    if code ~= 200 then return nil end
    return {
        book_id = tostring(book_id),
        edition_id = tostring(book_id),
        title = GRUtil.scrapeOgTitle(body) or ("Goodreads #" .. tostring(book_id)),
        authors = "",
        goodreads_url = BASE .. "/book/show/" .. tostring(book_id),
    }
end

-- Adds/moves `book_id` to exclusive shelf `shelf` ("to-read",
-- "currently-reading" or "read"). Returns true/false.
function GRApi:addToShelf(book_id, shelf)
    local token = self:ensureCsrfToken()
    if not token then return false end
    local body = GRUtil.formEncode({ book_id = book_id, name = shelf, authenticity_token = token })
    local code = request("POST", BASE .. "/shelf/add_to_shelf", body, {
        ["X-Requested-With"] = "XMLHttpRequest",
    })
    if code == 404 then
        -- A stale cached token is the usual cause; one retry with a fresh one.
        self:resetCsrfToken()
        token = self:ensureCsrfToken(true)
        if not token then return false end
        body = GRUtil.formEncode({ book_id = book_id, name = shelf, authenticity_token = token })
        code = request("POST", BASE .. "/shelf/add_to_shelf", body, { ["X-Requested-With"] = "XMLHttpRequest" })
    end
    return code == 200 or code == 201 or code == 204
end

-- Sends a 1-100 reading percentage. The book must already be on an
-- exclusive shelf (Goodreads otherwise answers 404).
function GRApi:setProgress(book_id, percent)
    local pct = GRUtil.clampPercent(percent)
    local token = self:ensureCsrfToken()
    if not token then return false end
    local body = GRUtil.formEncode({
        authenticity_token = token,
        ["user_status[book_id]"] = book_id,
        ["user_status[percent]"] = tostring(pct),
    })
    local code = request("POST", BASE .. "/user_status.json", body, {
        ["X-Requested-With"] = "XMLHttpRequest",
        Accept = "application/json",
    })
    return code == 200 or code == 201 or code == 204
end

-- 1-5 stars. Goodreads only keeps a rating once the book is on the Read
-- shelf, so call this after addToShelf(id, "read").
function GRApi:setRating(book_id, rating)
    local stars = GRUtil.clampStars(rating)
    local token = self:ensureCsrfToken()
    if not token then return false end
    local url = BASE .. "/review/rate/" .. book_id .. "?rating=" .. stars
    local code = request("POST", url, "", { ["X-Requested-With"] = "XMLHttpRequest" })
    return code == 200 or code == 201 or code == 204
end

-- Checks whether the current cookie actually authenticates, not just
-- whether a request can be made at all. GET /review/edit/<book_id>
-- redirects an unauthenticated request to /user/new; confirmed live
-- against the real site. `book_id` must be a real book already linked
-- in this account's library - deliberately no fallback to a fixed id
-- like 1: that was tried, and turned out to loop forever even when
-- signed in (a fresh session cookie every hit, redirecting back to
-- itself), consistent with such an old, heavily-hit id being a magnet
-- for anti-bot handling. Any other hardcoded id risks the same fate
-- eventually, so there deliberately isn't one.
--
-- Without a book_id (nothing linked yet), this falls back to a weaker
-- check: just that a CSRF token can be fetched, which only confirms
-- goodreads.com is reachable, not that the cookie actually
-- authenticates - returned as { ok = true, reason = "reachable_only" }
-- so callers can word that distinction instead of overclaiming "signed
-- in" on no real evidence of it.
--
-- The authenticated-and-not-looping case (with a real book_id) hasn't
-- been independently confirmed beyond "presumably 200" - a redirect
-- elsewhere falls into "unexpected" rather than being guessed at either
-- way, with the actual Location included so it can be diagnosed.
-- Returns { ok = true } or { ok = true, reason = "reachable_only" } or
-- { ok = false, reason = "network" | "not_signed_in" | "unexpected",
-- code = <http code>, location = <redirect target, if any> }.
function GRApi:testConnection(book_id)
    if not book_id then
        local token = self:ensureCsrfToken()
        if token then return { ok = true, reason = "reachable_only" } end
        return { ok = false, reason = "network" }
    end
    local code, body, headers = request("GET", BASE .. "/review/edit/" .. tostring(book_id), nil, {
        Accept = "text/html,application/xhtml+xml",
    })
    if not code then return { ok = false, reason = "network" } end
    if code == 200 then return { ok = true } end
    local loc = (headers and (headers.location or headers.Location)) or ""
    if code == 301 or code == 302 then
        if loc:find("/user/new", 1, true) or loc:find("/user/sign_in", 1, true) then
            return { ok = false, reason = "not_signed_in" }
        end
    end
    return { ok = false, reason = "unexpected", code = code, location = loc }
end

-- Best-effort read of which exclusive shelf the signed-in account already
-- has `book_id` on; see GRUtil.scrapeShelf for the caveats. Callers must
-- treat nil as "couldn't tell, proceed as usual", never as "no shelf".
function GRApi:currentShelf(book_id)
    local code, body = request("GET", BASE .. "/review/edit/" .. tostring(book_id), nil, {
        Accept = "text/html,application/xhtml+xml",
    })
    if code ~= 200 then return nil end
    return GRUtil.scrapeShelf(body)
end

-- Best-effort: back-dates when a book was finished, instead of leaving
-- Goodreads' default of "today". `when` is a table with year/month/day.
-- Goodreads has no simple form field for this on the plain shelving
-- endpoint; the real UI posts a reading-session row from the book's edit
-- page. This mirrors that in the most generic way we can justify without
-- live markup to check against, and gives up cleanly (false) rather than
-- risk corrupting the request if the page doesn't match.
function GRApi:setDateFinished(book_id, when)
    if not (when and when.year and when.month and when.day) then return false end
    local code, body = request("GET", BASE .. "/review/edit/" .. tostring(book_id), nil, {
        Accept = "text/html,application/xhtml+xml",
    })
    if code ~= 200 then return false end
    local token = GRUtil.scrapeCsrf(body) or self:ensureCsrfToken()
    local review_id = GRUtil.scrapeReviewId(body)
    if not (token and review_id) then return false end
    local form = {
        authenticity_token = token,
        ["review[id]"] = review_id,
        ["review[read_at][year]"] = tostring(when.year),
        ["review[read_at][month]"] = tostring(when.month),
        ["review[read_at][day]"] = tostring(when.day),
    }
    local rcode = request("POST", BASE .. "/review/update/" .. tostring(book_id), GRUtil.formEncode(form), {
        ["X-Requested-With"] = "XMLHttpRequest",
        Accept = "text/html",
    })
    return rcode == 200 or rcode == 201 or rcode == 204 or rcode == 302 or rcode == 303
end

return GRApi
