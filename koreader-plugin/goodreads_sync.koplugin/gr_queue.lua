-- The offline queue: when we're not connected, main.lua merges the
-- *latest* intended state for a book here instead of trying (and
-- failing) a request. Flush replays each queued book's state once we're
-- online - one attempt per book. A book whose attempt is genuinely
-- rejected (not just "we were offline") is marked `failed` and skipped
-- by automatic flushes from then on; only an explicit "Sync queued now"
-- (retryAll) tries those again.
--
-- Queue entries look like:
--   { book_id, title, shelf, percent, rating,
--     finished_date = { year, month, day } or nil,
--     failed = true or nil }

local GRSettings = require("gr_settings")
local GRLog = require("gr_log")

local GRQueue = {}

-- Merges `fields` into the queued state for `path` (creating it if
-- needed), clearing any prior failure - new intent deserves a fresh try.
function GRQueue.merge(path, fields)
    fields = fields or {}
    fields.failed = nil
    return GRSettings:setQueueEntry(path, fields)
end

function GRQueue.has(path)
    local e = GRSettings:getQueueEntry(path)
    return e ~= nil
end

-- Replays one queued entry against the API. Returns true on full
-- success (entry should be dropped), false otherwise (entry should be
-- marked failed, or left as-is if we're not actually online).
local function flushOne(api, entry)
    if not entry.book_id then return true end -- nothing sensible to send; drop it
    if entry.shelf then
        if not api:addToShelf(entry.book_id, entry.shelf) then return false end
    end
    if entry.percent then
        if not api:setProgress(entry.book_id, entry.percent) then return false end
    end
    if entry.rating then
        if not api:setRating(entry.book_id, entry.rating) then return false end
    end
    if entry.finished_date then
        -- Best-effort: a failure here doesn't fail the whole entry, since
        -- the shelf/progress/rating above are the parts that matter most
        -- and setDateFinished is itself already documented as best-effort.
        api:setDateFinished(entry.book_id, entry.finished_date)
    end
    return true
end

-- Attempts every non-failed queued entry (or every entry at all, with
-- `include_failed`). Returns { sent = {title, ...}, failed = {title, ...} }.
function GRQueue.flush(api, NetworkMgr, include_failed)
    local result = { sent = {}, failed = {} }
    if not NetworkMgr:isConnected() then return result end
    local queue = GRSettings:getQueue()
    for path, entry in pairs(queue) do
        if include_failed or not entry.failed then
            GRLog.info("flushing queued sync for", entry.title or path)
            if flushOne(api, entry) then
                GRSettings:removeQueueEntry(path)
                result.sent[#result.sent + 1] = entry.title or path
            else
                GRSettings:setQueueEntry(path, { failed = true })
                result.failed[#result.failed + 1] = entry.title or path
            end
        end
    end
    return result
end

return GRQueue
