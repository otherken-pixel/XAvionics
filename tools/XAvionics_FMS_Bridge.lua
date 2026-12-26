-- XAvionics 2-Way G1000 / FMS Flight Plan Sync Bridge for X-Plane 12 (FlyWithLua)
-- Drop this file into: X-Plane 12/Resources/plugins/FlyWithLua/Scripts/XAvionics_FMS_Bridge.lua
--
-- Features:
--   1. Streams X-Plane's active G1000/FMS flight plan & active leg to XAvionics (UDP 49105)
--      whenever it changes in X-Plane.
--   2. Receives flight plan edits/imports from XAvionics (UDP 49106) and loads them live
--      into X-Plane's G1000/FMS so the exact magenta route appears on your G1000 MFD/PFD.
--   3. 100% non-blocking UDP — zero FPS impact.

local socket = require("socket")
local ffi = require("ffi")

local XAVIONICS_HOST = "127.0.0.1" -- Auto-updated to whichever Mac/iPad IP sends packets to port 49106
local XAVIONICS_PORT = 49105
local LISTEN_PORT    = 49106
local ALLOW_LAN      = false       -- Set true only if XAvionics runs on a separate device on your LAN
local AUTH_TOKEN     = ""          -- Optional shared secret matching XAvionics FMS Bridge authToken
local MAX_WAYPOINTS  = 200

-- Bind XPLMNavigation C API via LuaJIT FFI (built into FlyWithLua)
ffi.cdef[[
    typedef int XPLMNavType;
    typedef int XPLMNavRef;
    int  XPLMCountFMSEntries(void);
    int  XPLMGetDisplayedFMSEntry(void);
    int  XPLMGetDestinationFMSEntry(void);
    void XPLMSetDisplayedFMSEntry(int inIndex);
    void XPLMSetDestinationFMSEntry(int inIndex);
    void XPLMGetFMSEntryInfo(int inIndex, XPLMNavType *outType, char *outID, XPLMNavRef *outRef,
                             int *outAltitude, float *outLat, float *outLon);
    void XPLMSetFMSEntryInfo(int inIndex, XPLMNavRef inRef, int inAltitude);
    void XPLMSetFMSEntryLatLon(int inIndex, float inLat, float inLon, int inAltitude);
    void XPLMClearFMSEntry(int inIndex);
    XPLMNavRef XPLMFindNavAid(const char *inNameFragment, const char *inIDFragment,
                              float *inLat, float *inLon, int *inFrequency, XPLMNavType inType);
]]

local xplm = ffi.C
local udp = socket.udp()
udp:settimeout(0)
local BIND_HOST = ALLOW_LAN and "0.0.0.0" or "127.0.0.1"
udp:setsockname(BIND_HOST, LISTEN_PORT)

-- os.clock() is CPU time, which runs slower than the wall clock; the timers below need real seconds.
local now_seconds = socket.gettime

local last_sent_sig = nil -- nil: XAvionics has not been sent this plan yet
local last_heartbeat = 0
local last_poll = 0
local suppress_export_until = 0

local function nav_type_to_xp_code(t)
    if t == 1 then return 1 end       -- Airport
    if t == 2 then return 2 end       -- NDB
    if t == 4 then return 3 end       -- VOR
    if t == 512 then return 11 end    -- Fix
    return 28                         -- Lat/Lon
end

local function xp_code_to_nav_type(code)
    if code == 1 then return 1 end
    if code == 2 then return 2 end
    if code == 3 then return 4 end
    if code == 11 then return 512 end
    return 2048
end

local function escape_json(s)
    return (s or ""):gsub("\\", "\\\\"):gsub('"', '\\"')
end

local function token_field_json()
    if AUTH_TOKEN ~= "" then
        return string.format(',"token":"%s"', escape_json(AUTH_TOKEN))
    end
    return ""
end

local function is_authorized(msg)
    if AUTH_TOKEN == "" then return true end
    local tok = msg:match('"token"%s*:%s*"([^"]*)"')
    return tok == AUTH_TOKEN
end

local function read_xplane_fms()
    local count = xplm.XPLMCountFMSEntries()
    local dest = xplm.XPLMGetDestinationFMSEntry()
    local outType = ffi.new("XPLMNavType[1]")
    local outID   = ffi.new("char[64]")
    local outRef  = ffi.new("XPLMNavRef[1]")
    local outAlt  = ffi.new("int[1]")
    local outLat  = ffi.new("float[1]")
    local outLon  = ffi.new("float[1]")

    local items = {}
    local sig_parts = { tostring(dest) }
    local active = nil -- index into `items`, which leaves out entries without a position

    for i = 0, count - 1 do
        outID[0] = 0
        xplm.XPLMGetFMSEntryInfo(i, outType, outID, outRef, outAlt, outLat, outLon)
        local lat = tonumber(outLat[0]) or 0
        local lon = tonumber(outLon[0]) or 0
        if lat ~= 0 or lon ~= 0 then
            if i == dest then active = #items end
            local ident = ffi.string(outID):gsub("%s+", "")
            local code = nav_type_to_xp_code(tonumber(outType[0]) or 0)
            local alt = tonumber(outAlt[0]) or 0
            items[#items + 1] = string.format(
                '{"ident":"%s","type":%d,"lat":%.6f,"lon":%.6f,"alt":%.1f}',
                escape_json(ident), code, lat, lon, alt
            )
            sig_parts[#sig_parts + 1] = string.format("%s:%.3f,%.3f", ident, lat, lon)
        end
    end

    local active_json = active and tostring(active) or "null"
    local json = string.format('{"op":"xp_plan","active":%s,"waypoints":[%s]%s}',
                               active_json, table.concat(items, ","), token_field_json())
    return json, table.concat(sig_parts, "|")
end

-- True when X-Plane already has these waypoints, so only the active leg needs setting.
local function same_route(wpts)
    if xplm.XPLMCountFMSEntries() ~= #wpts then return false end
    local outType = ffi.new("XPLMNavType[1]")
    local outID   = ffi.new("char[64]")
    local outRef  = ffi.new("XPLMNavRef[1]")
    local outAlt  = ffi.new("int[1]")
    local outLat  = ffi.new("float[1]")
    local outLon  = ffi.new("float[1]")
    for idx, wp in ipairs(wpts) do
        xplm.XPLMGetFMSEntryInfo(idx - 1, outType, outID, outRef, outAlt, outLat, outLon)
        if math.abs(tonumber(outLat[0]) - wp.lat) > 0.0015 or math.abs(tonumber(outLon[0]) - wp.lon) > 0.0015
           or tonumber(outAlt[0]) ~= wp.alt then
            return false
        end
    end
    return true
end

local function apply_incoming_plan(msg)
    local active_str = msg:match('"active"%s*:%s*(%d+)')
    local active_idx = active_str and tonumber(active_str) or nil
    local wpts = {}

    for block in msg:gmatch("{[^{}]+}") do
        if #wpts >= MAX_WAYPOINTS then break end
        local ident = block:match('"ident"%s*:%s*"([^"]*)"')
        local t     = tonumber(block:match('"type"%s*:%s*(%-?%d+)'))
        local lat   = tonumber(block:match('"lat"%s*:%s*(%-?[%d%.]+)'))
        local lon   = tonumber(block:match('"lon"%s*:%s*(%-?[%d%.]+)'))
        local alt   = tonumber(block:match('"alt"%s*:%s*(%-?[%d%.]+)')) or 0
        if ident and lat and lon
           and lat >= -90 and lat <= 90
           and lon >= -180 and lon <= 180 then
            wpts[#wpts + 1] = { ident = ident, type = t or 28, lat = lat, lon = lon, alt = math.floor(alt + 0.5) }
        end
    end

    local unchanged = same_route(wpts)

    -- Clear existing X-Plane FMS entries from back to front
    local existing = unchanged and 0 or xplm.XPLMCountFMSEntries()
    for i = existing - 1, 0, -1 do
        xplm.XPLMClearFMSEntry(i)
    end

    local lat_ptr = ffi.new("float[1]")
    local lon_ptr = ffi.new("float[1]")

    for idx, wp in ipairs(unchanged and {} or wpts) do
        local slot = idx - 1
        lat_ptr[0] = wp.lat
        lon_ptr[0] = wp.lon
        local nav_type = xp_code_to_nav_type(wp.type)
        local ref = -1
        if wp.ident ~= "" and wp.type ~= 28 then
            ref = xplm.XPLMFindNavAid(nil, wp.ident, lat_ptr, lon_ptr, nil, nav_type)
        end
        if ref ~= -1 then
            xplm.XPLMSetFMSEntryInfo(slot, ref, wp.alt)
        else
            xplm.XPLMSetFMSEntryLatLon(slot, wp.lat, wp.lon, wp.alt)
        end
    end

    if active_idx and active_idx >= 0 and active_idx < #wpts then
        xplm.XPLMSetDestinationFMSEntry(active_idx)
        xplm.XPLMSetDisplayedFMSEntry(active_idx)
    elseif #wpts >= 2 and not unchanged then
        xplm.XPLMSetDestinationFMSEntry(1)
        xplm.XPLMSetDisplayedFMSEntry(1)
    end

    local _, new_sig = read_xplane_fms()
    last_sent_sig = new_sig
    suppress_export_until = now_seconds() + 1.5
end

function xavionics_fms_bridge_tick()
    local now = now_seconds()

    -- 1. Drain incoming packets from XAvionics (auto-learn Mac/iPad sender IP)
    while true do
        local data, sender_ip = udp:receivefrom()
        if not data then break end
        if is_authorized(data) then
            if sender_ip and sender_ip ~= "" then
                XAVIONICS_HOST = sender_ip
            end
            if data:find('"op"%s*:%s*"set_plan"') then
                apply_incoming_plan(data)
            elseif data:find('"op"%s*:%s*"get_plan"') then
                last_sent_sig = nil -- send the plan at the next poll
            end
        end
    end

    -- 2. Poll X-Plane FMS every 0.8s and push changes to XAvionics
    if now - last_poll >= 0.8 then
        last_poll = now
        if now >= suppress_export_until then
            local json, sig = read_xplane_fms()
            if sig ~= last_sent_sig then
                last_sent_sig = sig
                udp:sendto(json, XAVIONICS_HOST, XAVIONICS_PORT)
                last_heartbeat = now
            elseif now - last_heartbeat >= 4.0 then
                last_heartbeat = now
                local hello = string.format('{"op":"hello","active":null,"waypoints":[]%s}', token_field_json())
                udp:sendto(hello, XAVIONICS_HOST, XAVIONICS_PORT)
            end
        end
    end
end

do_every_frame("xavionics_fms_bridge_tick()")
logMsg("XAvionics 2-Way FMS Bridge active (UDP 49105 <-> 49106)")
