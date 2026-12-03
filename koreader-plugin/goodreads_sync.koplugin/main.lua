-- Goodreads sync: shelves the open book as Currently reading, pushes
-- progress as you read, and shelves it as Read (with a star rating) when
-- you finish. See gr_api.lua for the endpoints, gr_settings.lua for where
-- the cookie/links/settings are kept, and gr_queue.lua for what happens
-- offline.

local Dispatcher = require("dispatcher")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local InputDialog = require("ui/widget/inputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
local _ = require("gettext")
local T = require("ffi/util").template

local GRSettings = require("gr_settings")
local GRApi = require("gr_api")
local GRUtil = require("gr_util")
local GRCookieReceiver = require("gr_cookie_receiver")
local GRQueue = require("gr_queue")
local GRLog = require("gr_log")

local GoodreadsSync = WidgetContainer:extend{
    name = "goodreadssync",
    is_doc_only = false,
}

local function api()
    GRApi.settings = GRSettings
    return GRApi
end

local function notify(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

-- Signed in, not paused. Does not imply a book is linked or excluded -
-- callers still check those separately.
function GoodreadsSync:isActive()
    return GRSettings:hasCookie() and not GRSettings:isSyncPaused()
end

function GoodreadsSync:isExcluded(path)
    local book = GRSettings:getBook(path)
    return book and book.excluded == true or false
end

-- --------------------------------------------------------------- sign-in

function GoodreadsSync:signIn()
    local dialog
    dialog = InputDialog:new{
        title = _("Sign in to Goodreads"),
        description = _("On a computer, sign in to goodreads.com, open the page's developer tools, "
            .. "and copy the value of the Cookie request header from any request to goodreads.com. "
            .. "Paste it below."),
        input = GRSettings:getCookie(),
        input_type = "string",
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    local cookie = GRApi.cleanCookie(dialog:getInputText())
                    GRSettings:setCookie(cookie)
                    api():resetCsrfToken()
                    UIManager:close(dialog)
                    notify(cookie == "" and _("Signed out of Goodreads.") or _("Goodreads cookie saved."))
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function GoodreadsSync:signOut()
    GRSettings:setCookie("")
    api():resetCsrfToken()
    notify(_("Signed out of Goodreads."))
end

-- Checks whether the saved cookie actually authenticates right now,
-- distinct from just being able to reach goodreads.com at all. Does not
-- require a document to be open.
function GoodreadsSync:testConnection()
    if not GRSettings:hasCookie() then
        notify(_("Not signed in to Goodreads."))
        return
    end
    if not NetworkMgr:isConnected() then
        notify(_("You're offline."))
        return
    end
    -- A real, already-linked book id - not the arbitrary id 1, which
    -- turned out to loop forever on its own (a fresh session cookie
    -- every hit) even when signed in; confirmed via crash.log.
    local book_id
    for _, book in pairs(GRSettings:getBooks()) do
        if book.book_id then book_id = book.book_id; break end
    end
    local result = api():testConnection(book_id)
    if result.ok and result.reason == "reachable_only" then
        notify(_("Goodreads is reachable, but there's no linked book yet to fully confirm this sign-in. Open and sync a book, then test again."))
    elseif result.ok then
        notify(_("Connected: Goodreads accepts this sign-in."))
    elseif result.reason == "not_signed_in" then
        notify(_("Goodreads no longer accepts this sign-in. Sign in again."))
    elseif result.reason == "network" then
        notify(_("Could not reach Goodreads. Check your connection."))
    else
        notify(T(_("Unexpected response from Goodreads (HTTP %1, redirected to: %2)."),
            tostring(result.code), result.location ~= "" and result.location or _("(no redirect)")))
    end
end

-- Listens on the local network for the companion browser extension
-- (browser-extension/ in this project) to send the cookie, instead of
-- typing it in on an e-ink keyboard.
function GoodreadsSync:receiveFromBrowser()
    GRCookieReceiver.open(function(cookie)
        GRSettings:setCookie(GRApi.cleanCookie(cookie))
        api():resetCsrfToken()
    end)
end

-- Reads a Goodreads cookie straight off disk from the device's own stock
-- web browser (see gr_browser_cookies.lua) - no pairing, no extension,
-- no leaving the device at all. Requires having signed in to
-- goodreads.com in that browser at least once.
function GoodreadsSync:signInFromStockBrowser()
    local GRBrowserCookies = require("gr_browser_cookies")
    local cookie, err = GRBrowserCookies.read("goodreads.com")
    if not cookie then
        local reasons = {
            ["not-found"] = _("No stock browser cookie file was found on this device."),
            ["copy-failed"] = _("Could not read the stock browser's cookie file."),
            ["open-failed"] = _("Could not open the stock browser's cookie database."),
            ["query-failed"] = _("Could not query the stock browser's cookie database."),
            ["empty"] = _("Not signed in to goodreads.com in the stock browser yet."),
        }
        notify(reasons[err] or _("Could not read a cookie from the stock browser."))
        return
    end
    GRSettings:setCookie(GRApi.cleanCookie(cookie))
    api():resetCsrfToken()
    notify(_("Goodreads cookie read from the stock browser and saved."))
end

-- ------------------------------------------------------------- book link

-- Finds (or asks the user to pick) the Goodreads book for the currently
-- open document, and remembers the choice. `callback(link, path)` may run
-- much later (after a search, or after the reader picks from a list), by
-- which point the book may have been closed - so `path` is the one
-- resolved here at the start, not something to re-read from
-- self.ui.document inside callback (it may be nil by then). Needs a live
-- connection to search; offline and not-yet-linked simply does nothing
-- (there's no book_id yet to queue anything against).
function GoodreadsSync:ensureLinked(callback)
    local doc = self.ui and self.ui.document
    if not doc then return end
    local path = doc.file
    local link = GRSettings:getBook(path)
    if link and link.book_id then return callback(link, path) end
    if not NetworkMgr:isConnected() then return end

    local props = self.ui.doc_props or {}

    -- Prefer the book's own embedded metadata (a Goodreads id or ISBN, if
    -- present) over a free-text title/author search: a custom sort-order
    -- filename (e.g. "01 - Title") never enters into this at all, since
    -- it only ever comes from doc_props, not the filename, and an exact
    -- id/ISBN match avoids the wrong-edition mismatches a fuzzy search
    -- can produce for series books in particular.
    local ids = GRUtil.parseIdentifiers(props.identifiers)
    if ids.goodreads_id then
        local book = api():getBookById(ids.goodreads_id)
        if book then
            local saved = GRSettings:setBook(path, {
                book_id = book.book_id, title = book.title, authors = book.authors,
            })
            return callback(saved, path)
        end
        -- A dead/renamed id shouldn't block falling through to the
        -- ISBN or title/author paths below.
    end
    if ids.isbn then
        local isbn_results = api():search(ids.isbn)
        if isbn_results and #isbn_results == 1 then
            local saved = GRSettings:setBook(path, {
                book_id = isbn_results[1].book_id, title = isbn_results[1].title, authors = isbn_results[1].authors,
            })
            return callback(saved, path)
        end
        -- Zero or multiple ISBN matches: fall through to the title/
        -- author search below rather than guess among them (an ISBN
        -- search returning more than one hit is unusual enough that
        -- trusting the plain-text search's own disambiguation is safer).
    end

    local title = props.title or ""
    local author = props.authors
    if type(author) == "table" then author = author[1] end
    author = type(author) == "string" and (author:match("^[^\n]+") or author) or ""
    local query = (title .. " " .. author):gsub("^%s+", ""):gsub("%s+$", "")
    if query == "" then return end

    local results = api():search(query)
    if not results or #results == 0 then
        -- The embedded title field itself can be wrong (seen in practice:
        -- a book tagged with its series name plus an unrelated number
        -- instead of its real title) in a way no amount of query-string
        -- cleanup can safely detect without risking a false positive on a
        -- real, legitimately-numbered title. doc_props.series is a
        -- separate, independent field - worth one more try with it
        -- before giving up, since a wrong/missing title doesn't
        -- necessarily mean a wrong/missing series name too.
        local series = props.series
        if type(series) == "string" and series ~= "" then
            local series_query = (series .. " " .. author):gsub("^%s+", ""):gsub("%s+$", "")
            if series_query ~= "" and series_query ~= query then
                results = api():search(series_query)
            end
        end
        if not results or #results == 0 then
            notify(_("Could not find this book on Goodreads."))
            return
        end
    end
    if #results == 1 then
        local saved = GRSettings:setBook(path, {
            book_id = results[1].book_id, title = results[1].title, authors = results[1].authors,
        })
        return callback(saved, path)
    end
    self:chooseBook(path, results, callback)
end

function GoodreadsSync:chooseBook(path, results, callback)
    local buttons = {}
    for i = 1, math.min(#results, 8) do
        local r = results[i]
        buttons[#buttons + 1] = {{
            text = r.title .. (r.authors ~= "" and (" — " .. r.authors) or ""),
            callback = function()
                UIManager:close(self._choose_dialog)
                local saved = GRSettings:setBook(path, { book_id = r.book_id, title = r.title, authors = r.authors })
                callback(saved, path)
            end,
        }}
    end
    buttons[#buttons + 1] = {{
        text = _("Cancel"),
        callback = function() UIManager:close(self._choose_dialog) end,
    }}
    self._choose_dialog = ButtonDialog:new{
        title = _("Which book is this on Goodreads?"),
        buttons = buttons,
    }
    UIManager:show(self._choose_dialog)
end

-- ----------------------------------------------------------------- sync

-- Shelves `link` as Currently reading, unless our best-effort check finds
-- it already on some other exclusive shelf on the site, in which case the
-- reader is asked before anything is touched. Queues instead of sending
-- when offline.
function GoodreadsSync:pushCurrentlyReading()
    if not self:isActive() then return end
    self:ensureLinked(function(link, path)
        if self:isExcluded(path) then return end
        if link.shelf == "currently-reading" or link.shelf == "read" then return end
        if not NetworkMgr:isConnected() then
            GRQueue.merge(path, { book_id = link.book_id, title = link.title, shelf = "currently-reading" })
            return
        end
        local remote_shelf = api():currentShelf(link.book_id)
        if remote_shelf and remote_shelf ~= "to-read" and remote_shelf ~= "currently-reading" then
            return self:askTakeOver(path, link, remote_shelf)
        end
        if api():addToShelf(link.book_id, "currently-reading") then
            GRSettings:setBook(path, { shelf = "currently-reading" })
            GRLog.info("shelved as Currently reading:", link.title)
        end
    end)
end

-- Asked once per book per KOReader run: Goodreads already has it as
-- `remote_shelf` (e.g. "read" from a previous time through it, or a shelf
-- of the reader's own). Moving it to Currently reading is the reader's
-- call, not something this plugin does on a guess.
function GoodreadsSync:askTakeOver(path, link, remote_shelf)
    if self._asked_take_over and self._asked_take_over[path] then return end
    self._asked_take_over = self._asked_take_over or {}
    self._asked_take_over[path] = true
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = T(_("Goodreads already has \"%1\" on another shelf (%2), so its progress will not be sent.\n\nMove it to Currently reading anyway?"),
            link.title, remote_shelf),
        ok_text = _("Currently reading"),
        cancel_text = _("Leave it"),
        ok_callback = function()
            if not NetworkMgr:isConnected() then
                GRQueue.merge(path, { book_id = link.book_id, title = link.title, shelf = "currently-reading" })
                return
            end
            if api():addToShelf(link.book_id, "currently-reading") then
                GRSettings:setBook(path, { shelf = "currently-reading" })
            end
        end,
    })
end

-- `force`: resend even if this is the same percent we last sent (used by
-- a manual "Sync this book now", where the point is to push regardless).
function GoodreadsSync:pushProgress(percent, force)
    if not self:isActive() then return end
    local path = self.ui and self.ui.document and self.ui.document.file
    if not path then return end
    if self:isExcluded(path) then return end
    local link = GRSettings:getBook(path)
    if not (link and link.book_id) then return end
    local whole = math.floor(percent + 0.5)
    if not force and link.last_percent == whole then return end
    if not NetworkMgr:isConnected() then
        GRQueue.merge(path, { book_id = link.book_id, title = link.title, percent = whole })
        return
    end
    if api():setProgress(link.book_id, whole) then
        GRSettings:setBook(path, { last_percent = whole })
    end
end

function GoodreadsSync:pushFinished()
    if not self:isActive() then return end
    self:ensureLinked(function(link, path)
        if self:isExcluded(path) then return end
        if link.shelf == "read" then return end
        if not NetworkMgr:isConnected() then
            GRQueue.merge(path, { book_id = link.book_id, title = link.title, shelf = "read" })
            return
        end
        if not api():addToShelf(link.book_id, "read") then return end
        GRSettings:setBook(path, { shelf = "read" })
        notify(T(_("Shelved as Read on Goodreads: %1"), link.title))
        self:askFinishedDate(link, path)
        self:askForRating(link, path)
    end)
end

-- Shelves `link` onto the configured On-hold shelf (Settings → On-hold
-- shelf name). A no-op with a hint if that setting is blank.
function GoodreadsSync:pushOnHold()
    local shelf = GRSettings:getOnHoldShelfName()
    if shelf == "" then
        notify(_("Set an On-hold shelf name first, in Goodreads sync → Settings."))
        return
    end
    if not self:isActive() then return end
    self:ensureLinked(function(link, path)
        if self:isExcluded(path) then return end
        if link.shelf == shelf then return end
        if not NetworkMgr:isConnected() then
            GRQueue.merge(path, { book_id = link.book_id, title = link.title, shelf = shelf })
            return
        end
        if api():addToShelf(link.book_id, shelf) then
            GRSettings:setBook(path, { shelf = shelf })
            notify(T(_("Shelved as \"%1\" on Goodreads."), shelf))
        else
            notify(T(_("Could not shelve on \"%1\" - check the shelf name is exactly right."), shelf))
        end
    end)
end

-- A manual "do everything for this book, right now": flushes the queue,
-- then shelves and pushes progress for the currently open book
-- regardless of the push-every-N-pages cadence or whether the percent
-- has changed since the last push.
function GoodreadsSync:syncNow()
    if not self:isActive() then return end
    local doc = self.ui and self.ui.document
    if not doc then return end
    if self:isExcluded(doc.file) then
        notify(_("This book is excluded from sync."))
        return
    end
    self:flushQueue(false)
    local pageno = self.view and self.view.state and self.view.state.page
    local ok, page_count = pcall(function() return doc:getPageCount() end)
    if pageno and ok and page_count and page_count > 0 then
        local percent = pageno / page_count * 100
        if percent >= 99.5 then
            self:pushFinished()
        else
            self:pushCurrentlyReading()
            self:pushProgress(percent, true)
        end
    else
        self:pushCurrentlyReading()
    end
    notify(_("Synced with Goodreads."))
end

-- Goodreads defaults a freshly-shelved Read book to today. Offers to
-- back-date it instead, for a book actually finished earlier (e.g. one
-- imported with reading history already behind it).
function GoodreadsSync:askFinishedDate(link, path)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = T(_("\"%1\" was shelved as Read with today's date. Was it actually finished on a different day?"), link.title),
        ok_text = _("Pick a date…"),
        cancel_text = _("Today is fine"),
        ok_callback = function() self:pickFinishedDate(link, path) end,
    })
end

function GoodreadsSync:pickFinishedDate(link, path)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local today = os.date("*t")
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Date finished"),
        fields = {
            { description = _("Year"), input_type = "number", text = tostring(today.year) },
            { description = _("Month"), input_type = "number", text = tostring(today.month) },
            { description = _("Day"), input_type = "number", text = tostring(today.day) },
        },
        buttons = {{
            {
                text = _("Cancel"),
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    local fields = dialog:getFields()
                    local when = {
                        year = tonumber(fields[1]), month = tonumber(fields[2]), day = tonumber(fields[3]),
                    }
                    UIManager:close(dialog)
                    if not (when.year and when.month and when.day) then return end
                    if not NetworkMgr:isConnected() then
                        GRQueue.merge(path, { book_id = link.book_id, title = link.title, finished_date = when })
                        notify(_("You're offline: the finished date will be sent once back online."))
                        return
                    end
                    if api():setDateFinished(link.book_id, when) then
                        notify(_("Finished date updated on Goodreads."))
                    else
                        notify(_("Could not set a custom finished date (Goodreads' page may have changed); it stays as today."))
                    end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function GoodreadsSync:askForRating(link, path)
    local buttons = {}
    for stars = 5, 1, -1 do
        buttons[#buttons + 1] = {{
            text = string.rep("★", stars) .. string.rep("☆", 5 - stars),
            callback = function()
                UIManager:close(self._rate_dialog)
                if not NetworkMgr:isConnected() then
                    GRQueue.merge(path, { book_id = link.book_id, title = link.title, rating = stars })
                    notify(_("You're offline: the rating will be sent once back online."))
                    return
                end
                if api():setRating(link.book_id, stars) then
                    notify(T(_("Rated %1 stars on Goodreads."), stars))
                end
            end,
        }}
    end
    buttons[#buttons + 1] = {{ text = _("Skip"), callback = function() UIManager:close(self._rate_dialog) end }}
    self._rate_dialog = ButtonDialog:new{ title = _("Rate this book on Goodreads?"), buttons = buttons }
    UIManager:show(self._rate_dialog)
end

-- Tries once to send everything currently queued. `include_failed = true`
-- (the explicit "Sync queued now" menu action) also retries entries a
-- past attempt already gave up on; the opportunistic calls from
-- onReaderReady/onPageUpdate don't.
function GoodreadsSync:flushQueue(include_failed)
    if not self:isActive() then return end
    local result = GRQueue.flush(api(), NetworkMgr, include_failed)
    if include_failed then
        if #result.sent == 0 and #result.failed == 0 then
            notify(_("Nothing queued to sync."))
        else
            local parts = {}
            if #result.sent > 0 then parts[#parts + 1] = T(_("Sent: %1"), table.concat(result.sent, ", ")) end
            if #result.failed > 0 then parts[#parts + 1] = T(_("Still failing: %1"), table.concat(result.failed, ", ")) end
            notify(table.concat(parts, "\n"))
        end
    end
end

-- -------------------------------------------------------------- hooks

-- Makes "Sync this book now" assignable to a gesture (and visible in
-- Profiles, toolbar customization, etc.) via KOReader's Dispatcher.
-- reader=true restricts it to contexts with a document open, matching
-- syncNow's own requirement.
function GoodreadsSync:onDispatcherRegisterActions()
    Dispatcher:registerAction("goodreadssync_sync_now", {
        category = "none", event = "GoodreadsSyncNow",
        title = _("Goodreads sync: sync this book now"), reader = true,
    })
end

function GoodreadsSync:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    self._pages_since_push = 0
end

function GoodreadsSync:onGoodreadsSyncNow()
    self:syncNow()
end

function GoodreadsSync:onReaderReady()
    self:flushQueue(false)
    self:pushCurrentlyReading()
end

function GoodreadsSync:onPageUpdate(pageno)
    if not self:isActive() then return end
    self._pages_since_push = (self._pages_since_push or 0) + 1
    if self._pages_since_push < GRSettings:getPushEveryNPages() then return end
    self._pages_since_push = 0
    local doc = self.ui and self.ui.document
    if not (doc and pageno) then return end
    if self:isExcluded(doc.file) then return end
    self:flushQueue(false)
    -- Signing in can happen after onReaderReady already ran (e.g. mid-session
    -- via the browser extension), which is the only other place a book gets
    -- linked and shelved; retry that here too so a late sign-in isn't stuck
    -- until the book is closed and reopened.
    local path = doc.file
    local link = GRSettings:getBook(path)
    if not (link and link.book_id) then self:pushCurrentlyReading() end
    local ok, page_count = pcall(function() return doc:getPageCount() end)
    if not (ok and page_count and page_count > 0) then return end
    local percent = pageno / page_count * 100
    self:pushProgress(percent)
    if percent >= 99.5 then self:pushFinished() end
end

function GoodreadsSync:onCloseDocument()
    self._pages_since_push = 0
end

-- ------------------------------------------------------------- settings

function GoodreadsSync:editPushEveryNPages()
    local dialog
    dialog = InputDialog:new{
        title = _("Push progress every how many pages?"),
        input = tostring(GRSettings:getPushEveryNPages()),
        input_type = "number",
        buttons = {{
            { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    GRSettings:setPushEveryNPages(tonumber(dialog:getInputText()))
                    UIManager:close(dialog)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function GoodreadsSync:editOnHoldShelfName()
    local dialog
    dialog = InputDialog:new{
        title = _("On-hold shelf name"),
        description = _("The exact name of a custom exclusive shelf in your Goodreads account "
            .. "(e.g. \"paused\") to use for On-hold books. Leave blank to not sync On-hold at all."),
        input = GRSettings:getOnHoldShelfName(),
        input_type = "string",
        buttons = {{
            { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    GRSettings:setOnHoldShelfName(dialog:getInputText())
                    UIManager:close(dialog)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function GoodreadsSync:settingsMenu()
    return {
        {
            text_func = function() return T(_("Push progress every %1 pages"), GRSettings:getPushEveryNPages()) end,
            keep_menu_open = true,
            callback = function() self:editPushEveryNPages() end,
        },
        {
            text_func = function()
                local shelf = GRSettings:getOnHoldShelfName()
                return shelf == "" and _("On-hold shelf name (not set)") or T(_("On-hold shelf name: %1"), shelf)
            end,
            keep_menu_open = true,
            callback = function() self:editOnHoldShelfName() end,
        },
        {
            text = _("Verbose logging"),
            checked_func = function() return GRSettings:getVerboseLogging() end,
            callback = function() GRSettings:setVerboseLogging(not GRSettings:getVerboseLogging()) end,
        },
    }
end

function GoodreadsSync:signInMenu()
    return {
        {
            text = _("Paste a cookie…"),
            callback = function() self:signIn() end,
        },
        {
            text = _("From browser extension…"),
            callback = function() self:receiveFromBrowser() end,
        },
        {
            text = _("From stock browser (on-device)…"),
            callback = function() self:signInFromStockBrowser() end,
        },
    }
end

function GoodreadsSync:shelveMenu()
    return {
        {
            text = _("Currently reading"),
            enabled_func = function() return self:isActive() and self.ui.document ~= nil end,
            callback = function() self:pushCurrentlyReading() end,
        },
        {
            text = _("On hold"),
            enabled_func = function() return self:isActive() and self.ui.document ~= nil and GRSettings:getOnHoldShelfName() ~= "" end,
            callback = function() self:pushOnHold() end,
        },
        {
            text = _("Read"),
            enabled_func = function() return self:isActive() and self.ui.document ~= nil end,
            callback = function() self:pushFinished() end,
        },
    }
end

function GoodreadsSync:addToMainMenu(menu_items)
    menu_items.goodreads_sync = {
        text = _("Goodreads sync"),
        sub_item_table = {
            {
                text_func = function() return GRSettings:hasCookie() and _("Signed in ✓") or _("Sign in…") end,
                sub_item_table = self:signInMenu(),
            },
            {
                text = _("Sign out"),
                enabled_func = function() return GRSettings:hasCookie() end,
                callback = function() self:signOut() end,
            },
            {
                text = _("Test connection"),
                enabled_func = function() return GRSettings:hasCookie() end,
                callback = function() self:testConnection() end,
            },
            {
                text_func = function() return GRSettings:isSyncPaused() and _("Resume sync") or _("Pause sync") end,
                enabled_func = function() return GRSettings:hasCookie() end,
                callback = function() GRSettings:setSyncPaused(not GRSettings:isSyncPaused()) end,
            },
            {
                text = _("Sync this book now"),
                enabled_func = function() return self:isActive() and self.ui.document ~= nil end,
                callback = function() self:syncNow() end,
            },
            {
                text_func = function()
                    return self:isExcluded(self.ui.document and self.ui.document.file)
                        and _("Sync this book") or _("Don't sync this book")
                end,
                enabled_func = function() return self.ui.document ~= nil end,
                callback = function()
                    local path = self.ui.document.file
                    GRSettings:setBook(path, { excluded = not self:isExcluded(path) })
                end,
            },
            {
                text = _("Shelve as…"),
                sub_item_table = self:shelveMenu(),
            },
            {
                text_func = function()
                    local n = 0
                    for _ in pairs(GRSettings:getQueue()) do n = n + 1 end
                    return n > 0 and T(_("Sync queued now (%1 pending)"), n) or _("Sync queued now")
                end,
                enabled_func = function() return self:isActive() end,
                callback = function() self:flushQueue(true) end,
            },
            {
                text = _("Settings"),
                sub_item_table = self:settingsMenu(),
            },
        },
    }
end

return GoodreadsSync
