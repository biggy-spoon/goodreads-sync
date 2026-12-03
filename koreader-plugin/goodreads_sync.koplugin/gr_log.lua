-- A thin wrapper around KOReader's logger: GRLog.info(...) only writes
-- when the "Verbose logging" setting is on, keeping crash.log quiet by
-- default. Real failures should keep using logger.warn directly - this
-- is for the request/response trail that's only useful when actively
-- debugging.

local logger = require("logger")
local GRSettings = require("gr_settings")

local GRLog = {}

function GRLog.info(...)
    if GRSettings:getVerboseLogging() then
        logger.info("Goodreads sync:", ...)
    end
end

return GRLog
