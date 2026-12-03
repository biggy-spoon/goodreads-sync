-- Reads a Goodreads session cookie straight off disk from the device's
-- own stock web browser's cookie database, instead of needing a desktop
-- browser extension or a pasted cookie. This only works because KOReader
-- runs with full filesystem access on the device: HttpOnly (which blocks
-- JavaScript from reading a cookie) is a browser/JS-engine restriction,
-- not a filesystem one, so it doesn't apply to us reading the raw
-- SQLite file the browser itself writes to.
--
-- Confirmed on a jailbroken Kindle: the stock "Experimental Browser" is
-- Chromium-based and keeps an unencrypted Cookies-format SQLite database
-- at /var/local/browser/cookies. Other devices/firmwares may use a
-- different path, format, or encrypt cookie values (Chromium normally
-- does, via the OS keyring; this build evidently has none available and
-- falls back to plaintext) - COOKIE_DB_PATHS is deliberately a list so
-- more can be added, and every failure mode here is a clean "didn't
-- work", never a guess.

local DataStorage = require("datastorage")

local GRBrowserCookies = {}

GRBrowserCookies.COOKIE_DB_PATHS = {
    "/var/local/browser/cookies", -- stock Kindle "Experimental Browser" (Chromium-based)
}

local function fileExists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

-- Copies `src` to `dst` byte-for-byte. We always read from a copy, never
-- the live file directly, so we can't lock or corrupt the browser's own
-- database out from under it while it might still be running.
local function copyFile(src, dst)
    local inp = io.open(src, "rb")
    if not inp then return false end
    local data = inp:read("*a")
    inp:close()
    if not data then return false end
    local out = io.open(dst, "wb")
    if not out then return false end
    out:write(data)
    out:close()
    return true
end

-- Returns a "name=value; name=value" Cookie header for `host` (matched
-- against both the bare host and its ".host" cookie-domain form), or
-- nil, reason ("not-found" | "copy-failed" | "open-failed" |
-- "query-failed" | "empty").
function GRBrowserCookies.read(host)
    local src
    for _, path in ipairs(GRBrowserCookies.COOKIE_DB_PATHS) do
        if fileExists(path) then src = path; break end
    end
    if not src then return nil, "not-found" end

    local scratch = DataStorage:getSettingsDir() .. "/goodreads_sync_cookie_scratch.sqlite"
    os.remove(scratch)
    if not copyFile(src, scratch) then return nil, "copy-failed" end

    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok then os.remove(scratch); return nil, "open-failed" end
    local ok2, conn = pcall(SQ3.open, scratch)
    if not ok2 or not conn then os.remove(scratch); return nil, "open-failed" end

    local ok3, results = pcall(function()
        return conn:exec(string.format(
            "SELECT name, value FROM cookies WHERE host_key = '%s' OR host_key = '.%s';", host, host))
    end)
    pcall(function() conn:close() end)
    os.remove(scratch)
    if not ok3 or not results or not results.name then return nil, "query-failed" end

    local seen, order = {}, {}
    for i = 1, #results.name do
        local name, value = results.name[i], results.value[i]
        if name and value and value ~= "" and not seen[name] then
            seen[name] = value
            order[#order + 1] = name
        end
    end
    if #order == 0 then return nil, "empty" end
    local parts = {}
    for _, name in ipairs(order) do parts[#parts + 1] = name .. "=" .. seen[name] end
    return table.concat(parts, "; ")
end

return GRBrowserCookies
