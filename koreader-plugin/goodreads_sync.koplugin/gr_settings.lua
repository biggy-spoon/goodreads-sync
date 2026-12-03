-- Small persistence wrapper around a single LuaSettings file: the Goodreads
-- session cookie, the signed-in user's numeric id, and a per-book table
-- (keyed by the document's path) with the Goodreads edition id, title,
-- author and the shelf/percent we last pushed there.

local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local GRUtil = require("gr_util")

local GRSettings = {}
local store

local function open()
    if not store then
        store = LuaSettings:open(DataStorage:getSettingsDir() .. "/goodreads_sync.lua")
    end
    return store
end

function GRSettings:getCookie()
    return open():readSetting("cookie") or ""
end

function GRSettings:setCookie(cookie)
    open():saveSetting("cookie", cookie or ""):flush()
end

function GRSettings:hasCookie()
    return self:getCookie() ~= ""
end

function GRSettings:getUserId()
    return open():readSetting("user_id")
end

function GRSettings:setUserId(id)
    open():saveSetting("user_id", id):flush()
end

function GRSettings:getBooks()
    return open():readSetting("books") or {}
end

-- Returns the stored link for `path`, or nil.
function GRSettings:getBook(path)
    local books = self:getBooks()
    return books[path]
end

-- Merges `fields` into the stored link for `path` (creating it if needed).
function GRSettings:setBook(path, fields)
    local s = open()
    local books = s:readSetting("books") or {}
    local entry = GRUtil.mergeFields(books[path], fields)
    books[path] = entry
    s:saveSetting("books", books):flush()
    return entry
end

function GRSettings:forgetBook(path)
    local s = open()
    local books = s:readSetting("books") or {}
    books[path] = nil
    s:saveSetting("books", books):flush()
end

-- --------------------------------------------------------------- settings

local DEFAULT_PUSH_EVERY_N_PAGES = 10

function GRSettings:getPushEveryNPages()
    return tonumber(open():readSetting("push_every_n_pages")) or DEFAULT_PUSH_EVERY_N_PAGES
end

function GRSettings:setPushEveryNPages(n)
    n = math.max(1, math.floor(tonumber(n) or DEFAULT_PUSH_EVERY_N_PAGES))
    open():saveSetting("push_every_n_pages", n):flush()
end

-- The Goodreads exclusive shelf to use for KOReader's "On hold" status.
-- Blank (the default) means: don't try to sync On-hold at all.
function GRSettings:getOnHoldShelfName()
    return open():readSetting("on_hold_shelf_name") or ""
end

function GRSettings:setOnHoldShelfName(name)
    open():saveSetting("on_hold_shelf_name", (name or ""):gsub("^%s+", ""):gsub("%s+$", "")):flush()
end

function GRSettings:getVerboseLogging()
    return open():readSetting("verbose_logging") == true
end

function GRSettings:setVerboseLogging(enabled)
    open():saveSetting("verbose_logging", enabled and true or false):flush()
end

-- Master pause: stops all sync activity without touching the cookie or
-- any book links, so turning it back off picks up exactly where it left
-- off.
function GRSettings:isSyncPaused()
    return open():readSetting("sync_paused") == true
end

function GRSettings:setSyncPaused(paused)
    open():saveSetting("sync_paused", paused and true or false):flush()
end

-- ------------------------------------------------------------ offline queue

-- The offline queue holds, per book path, the *latest* intended state
-- (shelf/percent/rating/finished-date) that couldn't be sent because we
-- were offline. It's flushed opportunistically once online; see
-- gr_queue.lua. `failed` marks an entry whose last flush attempt was
-- tried while online and genuinely rejected (not just "we were
-- offline") - automatic flushes skip those; only an explicit "Sync
-- queued now" retries them.
function GRSettings:getQueue()
    return open():readSetting("queue") or {}
end

function GRSettings:getQueueEntry(path)
    return self:getQueue()[path]
end

function GRSettings:setQueueEntry(path, fields)
    local s = open()
    local queue = s:readSetting("queue") or {}
    local entry = GRUtil.mergeFields(queue[path], fields)
    queue[path] = entry
    s:saveSetting("queue", queue):flush()
    return entry
end

function GRSettings:removeQueueEntry(path)
    local s = open()
    local queue = s:readSetting("queue") or {}
    if queue[path] == nil then return end
    queue[path] = nil
    s:saveSetting("queue", queue):flush()
end

return GRSettings
