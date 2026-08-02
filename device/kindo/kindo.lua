#!./luajit
--[[
Kindo — a standalone board app for jailbroken Kindles.

Runs on KOReader's runtime (LuaJIT, blitbuffer, input layer) but is its own
application, not a KOReader plugin. Launched from its own KUAL entry.

Rendering happens here rather than fetching a server-side PNG: with a real
widget tree we get crisp text and genuine tap targets, so ticking a task on the
device is a tap on a row instead of a coordinate-mapping exercise.
--]]

require("setupkoenv")

-- KOReader's input layer reads these globals at *require* time — pulling in
-- "device" without them throws in gesturedetector before a line of our code
-- runs. reader.lua does the same thing in the same order.
--
-- We point at our own settings file rather than settings.reader.lua so running
-- the board can't disturb KOReader's own state.
G_defaults = require("luadefaults"):open()
local DataStorage = require("datastorage")
G_reader_settings = require("luasettings"):open(
    DataStorage:getDataDir() .. "/settings.kindo.lua"
)

-- Order below mirrors reader.lua and is load-bearing: several of these modules
-- read globals and singletons at *require* time, so requiring them early fails
-- with confusing "attempt to call a nil value" errors deep inside KOReader.
local Blitbuffer = require("ffi/blitbuffer")
Blitbuffer:setUseCBB(true)
Blitbuffer:enableCBB(true)

local Device = require("device")

-- fontlist asks CanvasContext whether it's on a Kindle, so this has to happen
-- before anything pulls in the font layer.
local CanvasContext = require("document/canvascontext")
CanvasContext:init(Device)

local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local JSON = require("json")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")

local Screen = Device.screen

-- ---------------------------------------------------------------- settings

local cfg = dofile("/mnt/us/kindo/config.lua")

local W, H = Screen:getWidth(), Screen:getHeight()
local MARGIN = 40
-- Rows are deliberately tall: the whole row is the tap target, and on a 6"
-- panel with a fingertip, adjacent targets any tighter than this cause mistaps.
local ROW_H = 104
local BOX = 34
local HEADER_H = 130
local FOOTER_H = 78

-- --------------------------------------------------------------- transport

local function get(path)
    local sink = {}
    local ok, code = http.request({
        url = cfg.server .. path,
        sink = ltn12.sink.table(sink),
        create = function()
            local s = socket.tcp()
            s:settimeout(cfg.timeout)
            return s
        end,
    })
    if ok and code == 200 then return table.concat(sink) end
    return nil, code
end

local function post(path, body)
    local sink = {}
    local ok, code = http.request({
        url = cfg.server .. path,
        method = "POST",
        headers = {
            ["Content-Type"] = "application/json",
            ["Content-Length"] = tostring(#body),
        },
        source = ltn12.source.string(body),
        sink = ltn12.sink.table(sink),
    })
    if not (ok and code == 200) then return false end

    -- The server reports when it changed local state but Discord didn't fully
    -- agree, so we can say so rather than quietly drift.
    local decoded_ok, data = pcall(JSON.decode, table.concat(sink))
    if decoded_ok and type(data) == "table" and data.warning then
        return true, data.warning
    end
    return true
end

-- ----------------------------------------------------------------- widgets

local CheckBox = WidgetContainer:extend({ checked = false })

function CheckBox:getSize() return Geom:new({ w = BOX, h = BOX }) end

function CheckBox:paintTo(bb, x, y)
    -- Drawn rather than typeset: box-drawing glyphs aren't reliably present in
    -- every font, and a filled rect reads unambiguously on 16-level grayscale.
    if self.checked then
        bb:paintRect(x, y, BOX, BOX, Blitbuffer.COLOR_BLACK)
    else
        bb:paintBorder(x, y, BOX, BOX, 3, Blitbuffer.COLOR_BLACK)
    end
end

local Board = InputContainer:extend({
    tasks = nil,
    status = "starting…",
    rows = nil, -- y ranges -> task, rebuilt each paint
})

function Board:init()
    self.tasks = {}
    self.rows = {}
    self.dimen = Geom:new({ x = 0, y = 0, w = W, h = H })
    if Device:isTouchDevice() then
        self.ges_events = {
            Tap = { GestureRange:new({ ges = "tap", range = self.dimen }) },
        }
    end
end

function Board:getSize() return Geom:new({ w = W, h = H }) end

function Board:paintTo(bb, x, y)
    bb:fill(Blitbuffer.COLOR_WHITE)

    local open = 0
    for _, t in ipairs(self.tasks) do
        if not t.done then open = open + 1 end
    end

    local head = TextWidget:new({
        text = os.date("%A %-d %B"),
        face = Font:getFace("cfont", 30),
        bold = true,
    })
    head:paintTo(bb, MARGIN, 34)

    local sub = TextWidget:new({
        text = self.status,
        face = Font:getFace("cfont", 16),
        fgcolor = Blitbuffer.COLOR_GRAY_5,
    })
    sub:paintTo(bb, MARGIN, 82)

    local count = TextWidget:new({
        text = open .. " open",
        face = Font:getFace("cfont", 20),
    })
    count:paintTo(bb, W - MARGIN - count:getSize().w, 44)

    bb:paintRect(MARGIN, HEADER_H, W - 2 * MARGIN, 3, Blitbuffer.COLOR_BLACK)

    self.rows = {}
    local ry = HEADER_H + 26
    local capacity = math.floor((H - HEADER_H - FOOTER_H - 26) / ROW_H)

    for i, t in ipairs(self.tasks) do
        if i > capacity then break end

        local label = TextWidget:new({
            text = t.text,
            face = Font:getFace("cfont", 22),
            bold = t.priority and not t.done,
            fgcolor = t.done and Blitbuffer.COLOR_GRAY_5 or Blitbuffer.COLOR_BLACK,
            max_width = W - MARGIN * 2 - BOX - 24,
        })
        local lh = label:getSize().h
        -- Centre box and text against each other rather than against the row,
        -- so they stay aligned if either size changes.
        local text_y = ry + math.floor((ROW_H - lh) / 2)
        local box_y = ry + math.floor((ROW_H - BOX) / 2)
        local tx = MARGIN + BOX + 24

        local box = CheckBox:new({ checked = t.done })
        box:paintTo(bb, MARGIN, box_y)

        if t.priority and not t.done then
            bb:paintRect(14, ry + 14, 6, ROW_H - 28, Blitbuffer.COLOR_BLACK)
        end

        label:paintTo(bb, tx, text_y)

        if t.done then
            -- Derive the line position from the widget's own height. Hardcoding
            -- an offset put it above the glyphs, which read as an underline.
            bb:paintRect(
                tx,
                text_y + math.floor(lh / 2),
                label:getSize().w,
                2,
                Blitbuffer.COLOR_GRAY_5
            )
        end

        -- Leave a gap between hit areas so a slightly-off tap misses rather
        -- than silently ticking the neighbour.
        table.insert(self.rows, { top = ry + 6, bottom = ry + ROW_H - 6, task = t })
        ry = ry + ROW_H
    end

    if #self.tasks == 0 then
        local empty = TextWidget:new({
            text = "Nothing to do",
            face = Font:getFace("cfont", 26),
            fgcolor = Blitbuffer.COLOR_GRAY_5,
        })
        empty:paintTo(bb, (W - empty:getSize().w) / 2, H / 2 - 40)
    end

    -- Footer: real labelled targets rather than a secret gesture. Tapping a
    -- corner you can't see is how you end up rebooting to get out.
    local fy = H - FOOTER_H
    bb:paintRect(MARGIN, fy, W - 2 * MARGIN, 2, Blitbuffer.COLOR_GRAY_5)
    self.refresh_zone = { top = fy, bottom = H, left = 0, right = W / 2 }
    self.quit_zone = { top = fy, bottom = H, left = W / 2, right = W }

    local r = TextWidget:new({ text = "Refresh", face = Font:getFace("cfont", 20) })
    r:paintTo(bb, MARGIN, fy + 22)
    local q = TextWidget:new({ text = "Quit", face = Font:getFace("cfont", 20) })
    q:paintTo(bb, W - MARGIN - q:getSize().w, fy + 22)
end

-- ------------------------------------------------------------------ update

function Board:redraw()
    UIManager:setDirty(self, "ui")
end

function Board:flash()
    UIManager:setDirty(self, "full")
end

function Board:load()
    local body = get("/tasks.json")
    if not body then
        self.status = "offline — showing last known"
        self:redraw()
        return false
    end
    local ok, data = pcall(JSON.decode, body)
    if not ok or not data then
        self.status = "bad response from server"
        self:redraw()
        return false
    end
    self.tasks = data.tasks or {}
    self.status = "updated as of " .. os.date("%H:%M")
    self:redraw()
    return true
end

function Board:onTap(_, ges)
    local px, py = ges.pos.x, ges.pos.y

    if py >= (self.quit_zone and self.quit_zone.top or H) then
        if px >= W / 2 then
            UIManager:quit()
            return true
        end
        self:load()
        self:flash()
        return true
    end

    for _, row in ipairs(self.rows) do
        if py >= row.top and py < row.bottom then
            local t = row.task
            local want = not t.done -- tapping toggles, so a mistap is undoable

            -- Optimistic: flip locally and repaint now, sync after. Waiting on
            -- the network before acknowledging a tap feels broken.
            t.done = want
            self:redraw()

            local body = string.format(
                '{"message_id": %s, "done": %s}',
                t.id,
                tostring(want)
            )
            local ok, warning = post("/complete", body)
            if not ok then
                t.done = not want
                self.status = "could not reach server — not saved"
                self:redraw()
            elseif warning then
                self.status = warning
                self:redraw()
            end
            return true
        end
    end
    return true
end

function Board:onCloseWidget()
    UIManager:quit()
end

-- -------------------------------------------------------------------- main

local board = Board:new({})
UIManager:show(board)
board:load()
board:flash()

local function tick()
    board:load()
    UIManager:scheduleIn(cfg.interval, tick)
end
UIManager:scheduleIn(cfg.interval, tick)

UIManager:run()
