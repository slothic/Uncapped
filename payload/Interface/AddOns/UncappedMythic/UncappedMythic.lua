-- UncappedMythic
--
-- The keystone run HUD. When the server starts a timed Mythic+ run it sends the
-- time remaining, keystone level and the enemy-forces GOAL; this addon then shows
-- a movable panel with:
--   * a countdown timer (green -> red when the timer expires),
--   * an enemy-forces bar that runs 0-100% of what you actually need to kill,
--   * a boss log with engage markers and kill splits.
--
-- Receives its UMS / UMT / UMR / UMB protocol lines over CHAT_MSG_ADDON, prefix "UNC".
--
-- Two things the server owns that this addon used to guess at, and must not
-- guess at again -- both were real bugs:
--
--   * The enemy-forces GOAL. The bar used to run 0-100% of the dungeon's whole
--     trash count with the completion mark at 70%, so players read "82%" as
--     "not done" when the run was long since complete, and a Scarlet Monastery
--     wing (whose gate counts only that wing) could read 35% on a finished key.
--     The server now sends the required kill count and this bar treats it as
--     100%. There is no client-side threshold any more.
--
--   * The TIME REMAINING. The countdown used to tick down the raw time limit
--     while the server was charging a death penalty against it, so runs failed
--     with time still showing. The server now sends remaining-after-penalty and
--     re-sends it on every death.

-- Defaults for every saved setting (persisted in UncappedMythicDB).
local DEFAULTS = {
    -- Report #207: 0 = AUTO, show every boss the run actually has.
    --
    -- This used to be a flat 6, which was not a frame-pool limit (the pool has
    -- always grown on demand) but a render limit: RefreshBossLog only ever drew
    -- rows 1..bossLines, so on any dungeon with more than six encounters the
    -- extras arrived from the server, were stored, and were then silently
    -- dropped on the floor with nothing on screen to say so. Reported from
    -- Scholomance, which has seven. Raising 6 to 8 would just move the cliff --
    -- Karazhan and Naxxramas have far more -- so the count now follows the run.
    bossLines     = 0,                   -- boss rows to show; 0 = auto (all of them)
    -- Migration marker, and it MUST default to false. Saved settings are merged
    -- over these defaults, and an existing user has no saved value for a key that
    -- did not exist before -- so if this defaulted to true the migration below
    -- would read "already done" on the very first login and never fire, leaving
    -- everyone on their saved 6. See the ADDON_LOADED handler.
    bossLinesAuto = false,
    scale         = 1.0,                 -- HUD frame scale
    pos           = nil,                 -- saved { point=, x=, y= } after dragging
    colComplete   = { 0.1, 0.8, 0.1 },   -- enemy-forces bar, goal reached
    colIncomplete = { 0.8, 0.5, 0.1 },   -- enemy-forces bar, not there yet
    colTimerNormal  = { 0.6, 1.0, 0.6 }, -- timer, plenty of time
    colTimerLast    = { 1.0, 0.8, 0.2 }, -- timer, final minute
    colTimerExpired = { 1.0, 0.2, 0.2 }, -- timer, over the limit
}

-- Live settings table. Starts as a copy of DEFAULTS so the HUD is valid before
-- ADDON_LOADED; saved values are merged in at load and the global points here.
local db = {}
for k, v in pairs(DEFAULTS) do
    if type(v) == "table" then
        local t = {}
        for i = 1, #v do t[i] = v[i] end
        db[k] = t
    else
        db[k] = v
    end
end

-- ---------------------------------------------------------------------------
-- Frame
-- ---------------------------------------------------------------------------
local frame = CreateFrame("Frame", "UncappedMythicFrame", UIParent)
frame:SetSize(240, 150)
frame:SetPoint("TOP", UIParent, "TOP", 0, -120)
frame:SetFrameStrata("MEDIUM")
frame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true, tileSize = 32, edgeSize = 24,
    insets = { left = 8, right = 8, top = 8, bottom = 8 },
})
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", frame.StartMoving)
frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, _, x, y = self:GetPoint()
    db.pos = { point = point, x = x, y = y }
end)
frame:Hide()

-- Restore the saved HUD position, or fall back to the default anchor.
local function ApplyPosition()
    frame:ClearAllPoints()
    if db.pos then
        frame:SetPoint(db.pos.point, UIParent, db.pos.point, db.pos.x, db.pos.y)
    else
        frame:SetPoint("TOP", UIParent, "TOP", 0, -120)
    end
end

-- ---------------------------------------------------------------------------
-- Scale
-- ---------------------------------------------------------------------------
-- This HUD had a personal scale slider (db.scale) before the suite-wide zoom
-- existed, and both have to keep working. They are not two settings fighting
-- over one SetScale call -- they MULTIPLY: db.scale is registered as this
-- frame's "base" and the player's global zoom is applied on top of it, so
-- someone who deliberately shrank the HUD to 0.7 keeps it 30% smaller than
-- everything else no matter where the global slider goes.
--
-- Consequence: NOTHING in this file may call frame:SetScale() any more. A
-- direct call would silently drop the global multiplier until the next login.
-- Move the base value and then ask for a refresh instead.
local function ApplyScale()
    if UncappedScale_Refresh then
        UncappedScale_Refresh(frame)
    else
        frame:SetScale(db.scale or 1)   -- UncappedUI absent: personal scale only
    end
end

if UncappedScale_Register then
    UncappedScale_Register(frame, {
        group = "mythic",
        getBase = function() return db.scale or 1 end,
        -- The HUD remembers where it was dragged. Re-scaling rewrites its
        -- anchor offsets to hold it on the same spot on screen, so those
        -- corrected numbers -- not the pre-zoom ones -- are what must persist.
        savePosition = function(self)
            -- Only once the player has actually dragged the HUD. While db.pos
            -- is nil the default anchor is what ApplyPosition applies, and
            -- writing a "saved" position here would silently promote that
            -- default into a placement the player never made.
            if not db.pos then return end
            local point, _, _, x, y = self:GetPoint()
            if point then db.pos = { point = point, x = x, y = y } end
        end,
    })
end

frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
frame.title:SetPoint("TOP", frame, "TOP", 0, -12)
frame.title:SetTextColor(1.0, 0.82, 0.0)

--[[ Wipes used, on the title row, right-aligned.

     ★ ANCHORED TO THE FRAME, NOT INTO THE COLUMN. Everything below the title
     flows: timer hangs off title, bar hangs off timer, and every boss row hangs
     off the bar at `-4 - (i-1)*14`. Inserting a line anywhere in that chain
     pushes the whole boss log down by a row, and the log is the part people are
     actually reading. Sitting it beside the title costs no reflow at all.

     Hidden until the server says otherwise: the allowance is a RAID rule, and the
     server only sends UMW on a raid map, so a 5-man simply never shows it rather
     than showing "0/5" for a rule that is not running. ]]
frame.wipes = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
frame.wipes:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, -12)
frame.wipes:SetJustifyH("RIGHT")
frame.wipes:Hide()

--[[ Deaths this run (report #807), directly under the wipe counter.

     WHY IT IS A SEPARATE NUMBER FROM WIPES. A wipe says the fight ended; a death
     says how the fight went, and they are not the same measurement. A raid that
     cleared with nineteen deaths and no wipes had a completely different night
     from one that cleared clean, and until now the HUD could not tell them apart
     at all. The reporter's complaint was literally "it doesn't count up when you
     die" -- they were watching the wipe counter and expecting a death counter.

     ★ ANCHORED TO frame.wipes, WHICH IS ITSELF ANCHORED TO THE FRAME. Same reason
     as the note above: the title -> timer -> bar -> boss-rows chain must not gain
     a link, or every boss row shifts down and the log is the part people read.
     Hanging off wipes keeps both counters out of that chain entirely.

     ⚠ It does NOT hide when wipes hide. The wipe allowance is a raid rule and the
     server only sends UMW on a raid map -- deaths are counted on every run, five
     man included, so this shows wherever the server sends UMD. It starts hidden
     only because a run with no deaths yet has nothing worth a line. ]]
frame.deaths = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
frame.deaths:SetPoint("TOPRIGHT", frame.wipes, "BOTTOMRIGHT", 0, -2)
frame.deaths:SetJustifyH("RIGHT")
frame.deaths:Hide()

--[[ The Descent's lives (UML), as a banner ABOVE the HUD.  [2026-12-13]

     WHY IT EXISTS. A Descent has a fixed number of lives for the whole chain, and
     running out destroys everything earned on it. Until now the HUD showed none of
     that: a floor was titled "Mythic+ Keystone +37" like any other key, and on a raid
     floor the only counter on screen was "Wipes 1 / 5" -- a different rule with a
     bigger number. A player lost a seven-floor haul to his third death on floor 8,
     never saw it happen, and cleared the whole dungeon on a dead chain. The owner's
     instruction was that people must know EXACTLY how many lives they have left.

     ★ A SEPARATE FRAME, ABOVE THE HUD -- not a row in it. Same reason the wipe and
     death counters sit beside the title: title -> timer -> bar -> boss rows is a
     chain, and a new link shifts the whole boss log. This one is also meant to be
     louder than a counter, so it gets its own box, its own large line, and the rule
     spelled out underneath it every time.

     ★ A CHILD OF `frame`, so it shows, hides, scales and moves with the HUD and
     needs no visibility logic of its own beyond "is this run a Descent floor".

     Hidden unless the server sends UML, which it only does for a member of a chain
     standing on that chain's floor. Floor 1 never shows it: no chain exists until
     the first keystone is cleared, so there are no lives yet. ]]
frame.lives = CreateFrame("Frame", nil, frame)
frame.lives:SetSize(240, 58)
frame.lives:SetPoint("BOTTOM", frame, "TOP", 0, 0)
frame.lives:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
})
frame.lives:SetBackdropColor(0, 0, 0, 0.85)

frame.lives.head = frame.lives:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
frame.lives.head:SetPoint("TOP", frame.lives, "TOP", 0, -7)

frame.lives.count = frame.lives:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
frame.lives.count:SetPoint("TOP", frame.lives.head, "BOTTOM", 0, -2)

frame.lives.note = frame.lives:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
frame.lives.note:SetPoint("TOP", frame.lives.count, "BOTTOM", 0, -2)
frame.lives:Hide()

-- Above the HUD, unless the HUD has been dragged so close to the top of the screen
-- that the banner would be cut off -- then beside it. Both sides are converted to
-- screen pixels first: GetTop() is in each frame's OWN scale, and the HUD has one.
local function PlaceLives()
    frame.lives:ClearAllPoints()
    local top, screenTop = frame:GetTop(), UIParent:GetTop()
    if top and screenTop
            and (top + frame.lives:GetHeight()) * frame:GetEffectiveScale()
                > screenTop * UIParent:GetEffectiveScale() then
        frame.lives:SetPoint("TOPLEFT", frame, "TOPRIGHT", 2, 0)
    else
        -- Flush on the HUD's top edge, never tucked into it: an overlap put the
        -- banner's bottom line across the tracker's border on the preview render.
        frame.lives:SetPoint("BOTTOM", frame, "TOP", 0, 0)
    end
end
frame.lives:SetScript("OnShow", PlaceLives)
frame:HookScript("OnDragStop", PlaceLives)

-- Big countdown timer.
frame.timer = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
frame.timer:SetPoint("TOP", frame.title, "BOTTOM", 0, -4)

-- Enemy-forces bar.
frame.bar = CreateFrame("StatusBar", nil, frame)
frame.bar:SetSize(200, 16)
frame.bar:SetPoint("TOP", frame.timer, "BOTTOM", 0, -6)
frame.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
frame.bar:SetMinMaxValues(0, 1)
frame.bar:SetValue(0)
frame.bar.bg = frame.bar:CreateTexture(nil, "BACKGROUND")
frame.bar.bg:SetAllPoints(frame.bar)
frame.bar.bg:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")
frame.bar.bg:SetVertexColor(0.15, 0.15, 0.15, 0.8)

frame.barText = frame.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
frame.barText:SetPoint("CENTER", frame.bar, "CENTER", 0, 0)

-- Boss log rows.
frame.bossRows = {}
local function EnsureBossRow(i)
    if frame.bossRows[i] then return frame.bossRows[i] end
    local fs = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("TOPLEFT", frame.bar, "BOTTOMLEFT", 0, -4 - (i - 1) * 14)
    fs:SetJustifyH("LEFT")
    fs:SetWidth(200)
    frame.bossRows[i] = fs
    return fs
end

-- ---------------------------------------------------------------------------
-- Run state
-- ---------------------------------------------------------------------------
local run = {
    active = false,
    timed = false,       -- dungeon keystone (has a countdown) vs untimed raid
    startTime = 0,       -- GetTime() when `limit` was last rebased by the server
    limit = 0,           -- seconds remaining as of startTime (penalty already taken off)
    level = 0,
    token = nil,         -- server run id; a resync carries the same one
    trashKilled = 0,
    trashNeeded = 0,     -- kills required to complete == the bar's 100%
    bosses = {},      -- ordered list of { name=, done=, split= }
    bossIndex = {},   -- name -> index into bosses
}

-- Descent rockets. A burst is an event; only the counts belong in the reload cache.
local Rockets = {}
do
    local colours = {
        { "Red",    1, .23, .14, "Fire" },
        { "Blue", .19, .60, 1, "Frost, Arcane" },
        { "Green", .20, 1, .39, "Nature" },
        { "Purple", .76, .35, 1, "Shadow" },
        { "Gold", 1, .74, .11, "Physical, Holy" },
        { "White", 1, 1, 1, "All schools" },
    }
    local schools = { "Physical", "Holy", "Fire", "Nature", "Frost", "Shadow", "Arcane" }
    local match = { 5, 5, 1, 3, 2, 4, 2 }
    local badge = CreateFrame("Frame", nil, frame.lives)
    badge:SetSize(94, 26)
    badge:EnableMouse(true)
    badge:Hide()
    local icon = badge:CreateTexture(nil, "ARTWORK")
    icon:SetSize(24, 24)
    icon:SetPoint("LEFT")
    icon:SetTexture(GetItemIcon(21557) or "Interface\\Icons\\Spell_Fire_Fireball02")
    icon:SetTexCoord(.07, .93, .07, .93)
    local count = badge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    count:SetPoint("LEFT", icon, "RIGHT", 4, 0)
    local function tooltip()
        local r = run.rockets
        if not r then return end
        GameTooltip:SetOwner(badge, "ANCHOR_CURSOR")
        local scale = GetTime() < (r.finale or r.expires) and 100 or 1
        GameTooltip:SetText(scale == 100 and "New Year fireworks |cffffd100100x|r" or "Descent fireworks |cffffd1001x|r")
        GameTooltip:AddLine("Stacks last until this Descent or the event ends.", .8, .8, .8)
        if scale == 100 then GameTooltip:AddLine("Normal power returns Jan 4 at 00:00 CET.", 1, .82, 0) end
        GameTooltip:AddLine(" ")
        for i, c in ipairs(colours) do
            if r[i] > 0 then
                GameTooltip:AddDoubleLine(c[1] .. " Rocket x" .. r[i], c[5], c[2], c[3], c[4], 1, 1, 1)
            end
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Total damage bonus against enemies", 1, .82, 0)
        for i, school in ipairs(schools) do
            -- Mirror DescentFireworks::Salvo::BonusScale, keeping actual rocket counts.
            local bonus = scale * (4 * r.total + 8 * (r[match[i]] + r[6]))
            GameTooltip:AddDoubleLine(school, "+" .. bonus .. "%", 1, 1, 1, .45, 1, .55)
        end
        GameTooltip:Show()
    end
    badge:SetScript("OnEnter", tooltip)
    local function dismiss()
        if GameTooltip:IsOwned(badge) then GameTooltip:Hide() end
    end
    badge:SetScript("OnLeave", dismiss)
    badge:SetScript("OnHide", dismiss)

    -- Fifteen shells, alternating sides around the affix card and countdown.
    -- Six reusable particle groups, each retired before its next launch.
    local targets = {
        {.17,.56}, {.82,.65}, {.33,.78}, {.68,.40}, {.48,.88},
        {.13,.74}, {.86,.44}, {.25,.35}, {.70,.81}, {.42,.27},
        {.22,.64}, {.79,.70}, {.33,.43}, {.63,.85}, {.53,.32},
    }
    local sky = CreateFrame("Frame", nil, UIParent)
    sky:SetAllPoints(UIParent)
    sky:SetFrameStrata("HIGH")
    sky:EnableMouse(false)
    sky:Hide()
    local title = sky:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    title:SetPoint("TOP", sky, "TOP", 0, -72)
    title:SetShadowColor(0, 0, 0, 1)
    title:SetShadowOffset(2, -2)
    local function spark()
        local t = sky:CreateTexture(nil, "ARTWORK")
        t:SetTexture("Interface\\Cooldown\\star4")
        t:SetBlendMode("ADD")
        t:Hide()
        return t
    end
    local function draw(t, x, y, size, alpha)
        t:SetPoint("CENTER", sky, "BOTTOMLEFT", x, y)
        t:SetSize(size, size)
        t:SetAlpha(alpha)
        t:Show()
    end
    local pool, clock, tint = {}, 0
    local function shell(slot)
        local s = pool[slot]
        if not s then
            s = { core = spark() }
            for j = 1, 20 do
                local theta = j * 2.39996 + slot * .61
                local radius = .6 + .4 * (j % 3) / 2
                s[j] = { head = spark(), tail = spark(), x = math.cos(theta) * radius,
                    y = math.sin(theta) * radius }
            end
            pool[slot] = s
        end
        return s
    end
    local function retire(s)
        s.core:Hide()
        for _, p in ipairs(s) do p.head:Hide(); p.tail:Hide() end
        s.index = nil
    end
    local function animate(s, i, age, w, h)
        local x, y = targets[i][1] * w, targets[i][2] * h
        local radius = h * (.125 + .018 * (i % 4))
        if s.index ~= i then
            retire(s)
            s.index = i
            for j, p in ipairs(s) do
                if j % 4 == 0 then p.head:SetVertexColor(1, .85, .55)
                else p.head:SetVertexColor(tint[2], tint[3], tint[4]) end
                p.tail:SetVertexColor(tint[2], tint[3], tint[4])
            end
        end
        if age < .36 then
            -- Rising comet with a curved, tapering exhaust trail.
            for j = 1, 9 do
                local u = math.max(0, 1 - age / .36 + (j - 1) * .035)
                draw(s[j].tail, x + (x < w/2 and -1 or 1) * u * radius * .55,
                    y - (.65 * u + .35 * u * u) * y, 35 - j * 3, (10 - j) / 9)
            end
            return
        end
        local t = (age - .36) / 1.00
        local fade = 1 - t
        local distance = radius * (1 - (1 - t)^3)
        local trail = radius * (1 - (1 - math.max(0, t - .075))^3)
        local fall = radius * .56 * t * t
        draw(s.core, x, y, radius * (1.3 + t), math.max(0, 1 - t * 3.8))
        for j, p in ipairs(s) do
            local flicker = .82 + .18 * math.cos(j + 22 * t)
            draw(p.head, x + p.x * distance, y + p.y * distance - fall,
                (17 + 27 * fade) * flicker, math.min(1, fade * 2) * flicker)
            draw(p.tail, x + p.x * trail, y + p.y * trail - fall * .85, 23 * fade + 5, fade * .75)
        end
    end
    sky:SetScript("OnUpdate", function(self, dt)
        clock = clock + dt
        local w, h = self:GetWidth(), self:GetHeight()
        title:SetAlpha(math.min(1, math.max(0, 3.6 - clock)))
        for i = 1, #targets do
            local age = clock - (i - 1) * .24
            if age < 0 then break end
            local slot = (i - 1) % 6 + 1
            if age < 1.36 then
                animate(shell(slot), i, age, w, h)
            elseif pool[slot] and pool[slot].index == i then
                retire(pool[slot])
            end
        end
        if clock >= 4.73 then self:Hide() end
    end)
    local function stop()
        sky:Hide()
        for _, s in ipairs(pool) do retire(s) end
    end

    function Rockets.Layout()
        local r = run.rockets
        local retry = frame.lives.retry:IsShown()
        if not r or not run.active or not run.lives or run.lives <= 0 or r.floor ~= run.floor
                or r.token ~= run.token or GetTime() >= r.expires then
            run.rockets = nil
            stop()
            badge:Hide()
            frame.lives:SetHeight(retry and 82 or 58)
        else
            count:SetText("Rockets  " .. r.total)
            badge:SetPoint("TOP", frame.lives, "TOP", retry and -62 or 0, -55)
            frame.lives:SetHeight(86)
            badge:Show()
            if GameTooltip:IsOwned(badge) then tooltip() end
        end
        frame.lives.retry:SetPoint("TOP", frame.lives, "TOP", run.rockets and 49 or 0, -55)
        PlaceLives()
    end
    function Rockets.Clear()
        run.rockets = nil
        Rockets.Layout()
    end
    badge:SetScript("OnUpdate", function()
        local r = run.rockets
        if r and GetTime() >= r.expires then
            Rockets.Clear()
        elseif r and r.finale and r.finale > 0 and GetTime() >= r.finale then
            r.finale = 0
            if GameTooltip:IsOwned(badge) then tooltip() end
        end
    end)
    function Rockets.Receive(msg)
        local token, floor, burst, ttl, red, blue, green, purple, gold, white, finale =
            msg:match("^UMRK:(%d+):(%d+):(%d+):(%d+):(%d+):(%d+):(%d+):(%d+):(%d+):(%d+):(%d+)$")
        if not token or not run.active or tonumber(token) ~= run.token or tonumber(floor) ~= run.floor
                or not run.lives or run.lives < 1 or run.floor < 2 then return end
        local r = { tonumber(red), tonumber(blue), tonumber(green), tonumber(purple), tonumber(gold), tonumber(white) }
        r.total = 0
        for _, n in ipairs(r) do r.total = r.total + n end
        if r.total < 1 or r.total >= run.floor or tonumber(ttl) < 1 then return end
        r.token, r.floor, r.expires = run.token, run.floor, GetTime() + tonumber(ttl)
        r.finale = tonumber(finale) > 0 and GetTime() + tonumber(finale) or 0
        local fresh = not run.rockets
        run.rockets = r
        Rockets.Layout()
        local c = colours[tonumber(burst)]
        if fresh and c and r[tonumber(burst)] > 0 then
            stop()
            clock, tint = 0, c
            title:SetText(c[1] .. " Rocket!")
            title:SetTextColor(c[2], c[3], c[4])
            sky:Show()
        end
    end
end

--[[ Title alignment: centred when it has the row to itself, LEFT when a counter
     ("Raid wipes 1/5", "Deaths 3") is sharing it.  [2026-12-13]

     The counters sit top-right on the title's own row, and the title is centred,
     so the two meet in the middle: "Raid wipes 1/5" is wide enough to run into
     "Mythic+ Keystone +37". Found on the preview render before it shipped.

     ★ THE ANCHOR DOES NOT MOVE, ONLY THE TEXT INSIDE IT. The timer and the bar hang
     off the title's BOTTOM (see ApplyTimerVisibility), so re-anchoring the title to
     the left edge would drag both of them with it. Giving the string a fixed width
     keeps its centre exactly where it was, and justifying inside that width moves
     the words alone.

     Only while a run is live: a UMX end reason is a whole sentence, and a width
     would wrap it onto extra lines and push the bar down. Width 0 is "no width". ]]
local function LayoutTitle()
    if run.active and (frame.wipes:IsShown() or frame.deaths:IsShown()) then
        frame.title:SetWidth(216)
        frame.title:SetJustifyH("LEFT")
    else
        frame.title:SetWidth(0)
        frame.title:SetJustifyH("CENTER")
    end
end

local function fmtTime(seconds)
    local neg = seconds < 0
    seconds = math.abs(math.floor(seconds))
    local m = math.floor(seconds / 60)
    local s = seconds - m * 60
    return string.format("%s%d:%02d", neg and "-" or "", m, s)
end

-- Report #207: how many boss rows this run should be drawing right now.
--
-- One definition, used by both the renderer and the frame sizer so they can
-- never disagree about how tall the log is. bossLines = 0 means auto: every boss
-- the run has. A non-zero value is an explicit user cap, for anyone who would
-- rather keep the HUD short on a long raid.
local function VisibleBossCount()
    local n = #run.bosses
    if db.bossLines and db.bossLines > 0 and db.bossLines < n then
        return db.bossLines
    end
    return n
end

local function ResizeFrame()
    local rows = VisibleBossCount()
    -- Plus the "... and N more" line RefreshBossLog adds when a user cap is
    -- hiding bosses, or the frame would clip its own overflow notice.
    if #run.bosses > rows then rows = rows + 1 end
    local base = run.timed and 96 or 72   -- no timer row on an untimed raid
    frame:SetHeight(base + rows * 14 + 12)
end

-- Only 5-man dungeon keystones run against the clock. Raids in the hotzone /
-- keystone system are untimed, so there's no countdown to show for them.
local function InRaidInstance()
    local _, itype = IsInInstance()
    return itype == "raid"
end

-- Show/hide the countdown and pull the enemy-forces bar up to fill its place.
local function ApplyTimerVisibility()
    frame.bar:ClearAllPoints()
    if run.timed then
        frame.timer:Show()
        frame.bar:SetPoint("TOP", frame.timer, "BOTTOM", 0, -6)
    else
        frame.timer:Hide()
        frame.bar:SetPoint("TOP", frame.title, "BOTTOM", 0, -6)
    end
end

local function RefreshBossLog()
    -- Report #207: draw exactly as many rows as this run needs, creating them on
    -- demand. EnsureBossRow has always been an unbounded lazy pool -- the only
    -- thing capping the log at six was this loop's upper bound.
    local shown = VisibleBossCount()
    for i = 1, shown do
        EnsureBossRow(i):Show()
        local b = run.bosses[i]
        if b then
            if b.done then
                -- Fight duration first, run split second and dimmer. A bare time
                -- beside a boss name reads as "how long that took", so the number
                -- in that position must be the one people assume it is; the split
                -- keeps its place for anyone actually tracking a run, in brackets
                -- where it cannot be mistaken for the fight length.
                if b.duration then
                    frame.bossRows[i]:SetText(string.format(
                        "|cff00ff00v|r %s  |cffaaaaaa%s|r |cff666666(@%s)|r",
                        b.name, fmtTime(b.duration), fmtTime(b.split)))
                else
                    -- Engage never seen, so no duration exists. Show the split
                    -- explicitly marked rather than unlabelled where a duration
                    -- would normally sit.
                    frame.bossRows[i]:SetText(string.format(
                        "|cff00ff00v|r %s  |cff666666(@%s)|r", b.name, fmtTime(b.split)))
                end
            else
                frame.bossRows[i]:SetText(string.format("|cffffcc00>|r %s", b.name))
            end
        else
            frame.bossRows[i]:SetText("")
        end
    end

    -- Anything the pool still holds beyond what this run needs (a previous,
    -- longer dungeon, or a user cap that was just lowered) is blanked and
    -- hidden rather than left showing a stale name.
    for i = shown + 1, #frame.bossRows do
        frame.bossRows[i]:SetText("")
        frame.bossRows[i]:Hide()
    end

    -- Report #207: say so when a user cap is hiding bosses, instead of the log
    -- just stopping. The old fixed 6 gave no indication at all that a seventh
    -- boss existed, which is why this was reported as the tracker being broken
    -- rather than as a setting.
    local total = #run.bosses
    if total > shown then
        local more = EnsureBossRow(shown + 1)
        more:Show()
        more:SetText(string.format("|cff808080... and %d more (raise the row limit)|r", total - shown))
    end

    ResizeFrame()
end

-- Grow/shrink the visible boss rows live when the count setting changes.
-- RefreshBossLog owns both the creation and the hiding now, so this only has to
-- record the new cap and repaint.
local function ApplyBossLines(n)
    db.bossLines = n
    RefreshBossLog()
end

-- The bar is 0-100% of what the run actually REQUIRES, not of the dungeon's
-- whole trash count. Kills past the goal are surplus and are not shown -- the
-- bar (and the count, and the percentage) all stop at the goal, so "100%" means
-- exactly "this part of the run is done" with no 70% notch to interpret.
local function RefreshBar()
    local needed = run.trashNeeded
    local shown = run.trashKilled
    if needed > 0 and shown > needed then shown = needed end

    -- [#1139] A map with no static spawn population has NO clear requirement, and
    -- saying so is not the same as saying nothing is done. The Black Morass is the
    -- case: every mob in it is summoned by the rift waves, so RunTrashTotal returns a
    -- hard 0 for map 269 and IsForcesGateMet is true on a total of 0 -- the run
    -- completes on the encounter and the counter is irrelevant. Painting the literal
    -- "Enemy Forces  0 / 0  (0%)" in the incomplete colour for the whole run reads as
    -- a broken counter, and was reported as one.
    --
    -- Deliberately NOT :Hide() -- the boss-log rows anchor to frame.bar's BOTTOMLEFT
    -- and hiding it leaves a hole in the middle of the HUD. Same rule UpdateWipes
    -- already applies to a zero allowance, stated the other way round.
    if needed <= 0 then
        frame.bar:SetValue(1)
        local c = db.colComplete
        frame.bar:SetStatusBarColor(c[1], c[2], c[3])
        frame.barText:SetText("Enemy Forces  -  no clear requirement")
        return
    end

    local frac = 0
    if needed > 0 then
        frac = shown / needed
    end
    frame.bar:SetValue(frac)
    if frac >= 1 then
        local c = db.colComplete                     -- goal reached
        frame.bar:SetStatusBarColor(c[1], c[2], c[3])
    else
        local c = db.colIncomplete                   -- not yet
        frame.bar:SetStatusBarColor(c[1], c[2], c[3])
    end
    frame.barText:SetText(string.format("Enemy Forces  %d / %d  (%d%%)",
        shown, needed, math.floor(frac * 100 + 0.5)))
end

-- The countdown's text changes once a second and its colour three times in a
-- whole run, so both are memoised and only pushed when they actually move.
-- Anything that can make either disagree with what is on screen -- a new run, a
-- resync, a colour picked in the settings page -- clears the memo through here.
local function ResetTimerPaint()
    frame.shownSec, frame.shownBand = nil, nil
end

frame:SetScript("OnUpdate", function(self)
    -- [#863/#837] A finished run holds its reason on screen briefly, then puts
    -- itself away. Checked BEFORE the run.active guard below, because by the time
    -- this matters the run is deliberately no longer active -- putting it after
    -- would mean the frame never hides and we would have replaced a stuck HUD with
    -- a differently stuck HUD.
    if self.hideAt then
        if GetTime() >= self.hideAt then
            self.hideAt = nil
            self:Hide()
        end
        return
    end

    if not run.active or not run.timed then return end
    local remaining = run.limit - (GetTime() - run.startTime)
    if remaining < 0 then remaining = 0 end   -- hold at 0:00, never wrap to negative

    -- fmtTime allocates a string, SetText repaints a font string, and neither
    -- has anything new to say between whole seconds. Doing both every frame was
    -- ~60 allocations and ~60 repaints a second for the entire duration of every
    -- Mythic+ run -- permanently on, in the content where the frame budget is
    -- tightest. The house pattern is already written down in the sibling file
    -- (UncappedShardsHUD's driver: "the text at roughly 10 Hz, because a number
    -- changing sixty times a second is unreadable and costs a SetText each
    -- time"); this file simply had not followed it.
    local sec = math.floor(remaining)
    if sec ~= self.shownSec then
        self.shownSec = sec
        self.timer:SetText(fmtTime(remaining))
    end

    -- Three bands, so three SetTextColor calls in a whole run.
    local band
    if remaining <= 0 then band = 3                   -- over the timer
    elseif remaining <= 60 then band = 2              -- last minute
    else band = 1 end
    if band ~= self.shownBand then
        self.shownBand = band
        local c = (band == 3 and db.colTimerExpired)
               or (band == 2 and db.colTimerLast)
               or db.colTimerNormal
        self.timer:SetTextColor(c[1], c[2], c[3])
    end
end)

-- ---------------------------------------------------------------------------
-- Protocol
-- ---------------------------------------------------------------------------
-- `remaining` is seconds left with the death penalty already subtracted, and
-- `token` identifies the run. A message carrying the SAME token as the run we are
-- already showing is a resync -- a death, a reconnect, a re-entry after a
-- worldserver restart -- and must keep the boss log and kill count it has already
-- built. Only a different token is a new run and wipes them. Before the token
-- existed every resync cleared the boss log, so reconnecting mid-key showed an
-- empty boss list for a dungeon you were most of the way through.
local function StartRun(remaining, level, trashNeeded, token)
    local sameRun = (token ~= nil and run.token ~= nil and token == run.token)

    run.active = true
    -- [#863/#837] Cancel any pending "run ended" hide. A group that fails a key and
    -- immediately re-enters would otherwise start a live run carrying the previous
    -- run's hide timer, and the HUD would vanish a few seconds in.
    frame.hideAt = nil
    -- Timed only for a real dungeon keystone with a limit; raids are untimed.
    run.timed = (remaining and remaining > 0) and not InRaidInstance()
    run.startTime = GetTime()
    run.limit = remaining
    run.level = level
    run.token = token
    run.trashNeeded = trashNeeded
    -- [2026-09-07] Remember WHERE this run is. PLAYER_ENTERING_WORLD uses it to
    -- drop a run whose instance we are no longer standing in: the old test was
    -- `not IsInInstance()`, and a Descent floor change is instance -> instance,
    -- so nothing cleared the previous floor's clock. GetRealZoneText rather than
    -- a map id because 3.3.5a's GetInstanceInfo does not return one.
    run.zone = GetRealZoneText()

    if not sameRun then
        run.trashKilled = 0
        run.bosses = {}
        run.bossIndex = {}
        -- New run, so the allowance is untouched again. Hidden rather than set to
        -- 0/n: the server re-sends UMW right after this on a raid, and on a 5-man
        -- it never will, so hiding is the correct state for both.
        run.wipesUsed = 0
        run.wipeAllowance = nil
        frame.wipes:Hide()
        -- Deaths belong to the run, so a new run starts at none (report #807).
        -- Hidden rather than "Deaths 0" for the same reason UpdateDeaths hides a
        -- zero: a run nobody has died on yet should not carry a line about it.
        run.deaths = 0
        frame.deaths:Hide()
        -- [2026-12-13] And the Descent banner. A new token is a new run, and an
        -- ordinary key must not inherit the last floor's lives; on a Descent floor
        -- the server sends UML straight after this UMS and it comes back. Written
        -- out rather than calling ClearLives, which is defined further down.
        run.lives, run.livesMax, run.floor, run.floorMax = nil, nil, nil, nil
        Rockets.Clear()
        frame.lives:Hide()
    end

    LayoutTitle()
    frame.title:SetText("Mythic+ Keystone +" .. level)
    ResetTimerPaint()
    ApplyTimerVisibility()
    RefreshBar()
    RefreshBossLog()
    frame:Show()
end

-- Timer-only resync (UMR). Rebases the countdown without touching the bar or
-- the boss log -- sent on every death, so the penalty shows up on the clock the
-- instant it is charged instead of only being felt when the run fails.
local function ResyncTimer(remaining)
    if not run.active then return end
    run.startTime = GetTime()
    run.limit = remaining
    ResetTimerPaint()
end

-- `engagedAt` is a local GetTime() stamp, not a server value.
--
-- The server sends a SPLIT with the kill -- seconds since the run began -- which
-- is the right thing for a splits board but is not how long the fight took. Those
-- read the same for the first boss and diverge badly by the last: a Black Temple
-- run on 2026-08-04 showed 54:58 against the Illidari Council for a fight that
-- lasted about fifty seconds, and it was reported as the timer being broken.
--
-- Timing it client-side needs no wire change and no server rebuild, and works on
-- untimed raids where there is no countdown to derive elapsed from. If the engage
-- was never seen -- addon loaded mid-fight, or a resync -- duration stays nil and
-- the row falls back to showing the split alone.
local function EngageBoss(name)
    if run.bossIndex[name] then return end
    table.insert(run.bosses, { name = name, done = false, split = 0, engagedAt = GetTime() })
    run.bossIndex[name] = #run.bosses
    RefreshBossLog()
end

local function KillBoss(name, split)
    local idx = run.bossIndex[name]
    if not idx then
        -- Kill without a preceding engage: nothing to measure from.
        table.insert(run.bosses, { name = name, done = true, split = split })
        run.bossIndex[name] = #run.bosses
    else
        local b = run.bosses[idx]
        b.done  = true
        b.split = split
        if b.engagedAt then
            b.duration = GetTime() - b.engagedAt
        end
    end
    RefreshBossLog()
end

local function UpdateTrash(killed, needed)
    run.trashKilled = killed
    run.trashNeeded = needed
    RefreshBar()
end

--[[ Wipes used out of the allowance (report #366).

     Colour carries the urgency so the number does not have to be read carefully
     mid-fight: normal while there is room, red on the last one. A raid that has
     one wipe left should be able to tell at a glance, because the moment it
     matters is the moment nobody is reading text.

     An allowance of 0 means "wipes never fail the run" server-side, so there is
     nothing to count and the line stays hidden rather than showing "3/0". ]]
local function UpdateWipes(used, allowance)
    run.wipesUsed = used
    run.wipeAllowance = allowance

    if not allowance or allowance == 0 then
        frame.wipes:Hide()
        LayoutTitle()
        return
    end

    -- [2026-12-13] ★ NEVER NEXT TO A LIVE DESCENT'S LIVES. The wipe allowance (5) and
    -- a Descent's lives (3) are two different budgets, and on a raid floor this line
    -- was the only number on the HUD -- so "1 / 5" was read as five lives, by a
    -- player who then lost a haul to his third death. While the Descent banner is
    -- counting lives this stays hidden: one budget on screen, the one that is running.
    -- The numbers are still stored above, so the moment the Descent is lost and the
    -- floor becomes an ordinary key, UpdateLives repaints this with the true count.
    if run.lives and run.lives > 0 then
        frame.wipes:Hide()
        LayoutTitle()
        return
    end

    local left = allowance - used
    if left < 0 then left = 0 end

    -- "Raid wipes", not "Wipes": it has to name its own rule. A wipe is the whole
    -- group dead at once, which is not what a life is. Spacing tightened so the
    -- longer label takes about the room the old one did beside the title.
    frame.wipes:SetText(string.format("Raid wipes %d/%d", used, allowance))
    if left <= 1 then
        frame.wipes:SetTextColor(1.0, 0.3, 0.3)      -- last wipe (NOT a life)
    elseif left <= 2 then
        frame.wipes:SetTextColor(1.0, 0.82, 0.0)
    else
        frame.wipes:SetTextColor(0.8, 0.8, 0.8)
    end
    frame.wipes:Show()
    LayoutTitle()
end

--[[ Deaths this run (report #807).

     No allowance to compare against and no urgency colouring, deliberately: this
     is a record of how the run went, not a resource you are spending. Colouring
     it red at some threshold would invent a rule the server does not have.

     Zero stays hidden. A clean run should not carry a line saying "Deaths 0" --
     the absence of the line IS the zero, and it keeps the HUD quiet for the runs
     where nothing has gone wrong yet. ]]
local function UpdateDeaths(count)
    run.deaths = count

    if not count or count == 0 then
        frame.deaths:Hide()
        LayoutTitle()
        return
    end

    frame.deaths:SetText(string.format("Deaths  %d", count))
    frame.deaths:SetTextColor(0.8, 0.8, 0.8)
    frame.deaths:Show()
    LayoutTitle()
end

--[[ The Descent's lives (UML:<left>:<max>:<floor>:<maxFloors>).  [2026-12-13]

     The count is the big line and it reads "N of M", never a bare number: "2" does
     not say whether that is good. Colour carries the urgency for the moment nobody
     is reading -- green with a full set, gold once one is gone, red on the last.

     The rule is printed under it EVERY time, not only when it is about to bite.
     The player who lost a haul to this had been told the rule once, in a window he
     clicked through seven floors earlier.

     ★ ZERO IS A STATE, NOT A HIDE. Out of lives means the chain is gone while the
     dungeon carries on as an ordinary key -- still clearable, still paying its own
     reward, and opening a brand-new descent at floor 1 when it is cleared. Taking
     the banner down there would recreate the original report exactly: a HUD that
     looks like nothing happened. It stays up, in red, saying what the run is now.

     `announce` is false for the /reload restore: the state is being redrawn, not
     changed, and replaying the warning sound on a reload would be a lie. ]]
-- Recovery is separate from .mythic reset, which forfeits the current floor.
-- Keep the UMS token from the click. A late submission must never reset a new floor.
do
    local retry = CreateFrame("Button", nil, frame.lives, "UIPanelButtonTemplate")
    frame.lives.retry = retry
    retry:SetSize(112, 22)
    retry:SetPoint("TOP", frame.lives, "TOP", 0, -55)
    retry:SetText("Retry floor")
    retry:Hide()

    local box = CreateFrame("Frame", nil, UIParent)
    box:SetSize(434, 260)
    box:SetPoint("CENTER")
    box:SetFrameStrata("DIALOG")
    box:EnableMouse(true)
    box:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left=10, right=10, top=10, bottom=10 },
    })
    box:Hide()

    local function label(font, top)
        local text = box:CreateFontString(nil, "OVERLAY", font)
        text:SetPoint("TOPLEFT", 26, top)
        text:SetWidth(382)
        text:SetJustifyH("LEFT")
        return text
    end
    local title = label("GameFontNormalLarge", -24)
    label("GameFontHighlight", -52):SetText("For blocking bugs only. After one minute, the original leader can retry once per Descent. Bring everyone inside, alive and out of combat.")
    label("GameFontRed", -98):SetText("The party keeps its haul and remaining lives. No kill stats on the replay. Staff review reports. Abuse can result in a ban.")
    label("GameFontNormal", -143):SetText("What broke? Name the boss or door and what happened.")
    local edit = CreateFrame("EditBox", nil, box, "InputBoxTemplate")
    edit:SetPoint("TOPLEFT", box, "TOPLEFT", 32, -163)
    edit:SetSize(370, 24)
    if edit.SetMaxBytes then edit:SetMaxBytes(200) else edit:SetMaxLetters(200) end
    edit:SetAutoFocus(false)
    local hint = label("GameFontHighlightSmall", -190)
    local submit = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
    submit:SetSize(174, 24)
    submit:SetPoint("BOTTOMRIGHT", -24, 21)
    submit:SetText("Send report and retry")
    local cancel = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
    cancel:SetSize(90, 24)
    cancel:SetPoint("RIGHT", submit, "LEFT", -8, 0)
    cancel:SetText("Cancel")
    local function close()
        edit:ClearFocus()
        box:Hide()
    end
    local function validate()
        local msg = edit:GetText()
        local chars = #msg:gsub("[%s\128-\191]", "")
        hint:SetText(string.format("At least 12 non-space characters. %d/200 bytes", #msg))
        if chars >= 12 and #msg <= 200 and not msg:find("[%c|]") then
            submit:Enable()
            return true
        end
        submit:Disable()
    end
    edit:SetScript("OnTextChanged", validate)
    edit:SetScript("OnEscapePressed", close)
    cancel:SetScript("OnClick", close)
    retry:HookScript("OnHide", close)
    retry:SetScript("OnClick", function()
        if not run.active or not run.token or not run.floor then return end
        if box.token ~= run.token then edit:SetText("") end
        box.token = run.token
        title:SetText("Retry Descent floor " .. run.floor .. "?")
        box:Show()
        validate()
        edit:SetFocus()
    end)
    submit:SetScript("OnClick", function()
        if not run.active or box.token ~= run.token or not retry:IsVisible() then close(); return end
        if not validate() then return end
        SendAddonMessage("REAGENTBANK", "UMRETRY1:" .. box.token .. ":" .. edit:GetText(), "WHISPER", UnitName("player"))
        close()
    end)
end

local function ClearLives()
    run.lives, run.livesMax, run.floor, run.floorMax = nil, nil, nil, nil
    Rockets.Clear()
    frame.lives:Hide()
    UpdateWipes(run.wipesUsed or 0, run.wipeAllowance)
end

local function UpdateLives(left, max, floor, floorMax, announce, retryFloor)
    if not left or not max or max == 0 then
        ClearLives()
        return
    end

    local before = run.lives
    run.lives, run.livesMax, run.floor, run.floorMax = left, max, floor, floorMax

    local where = string.format("DESCENT +%d   Floor %d/%d", run.level or 0, floor or 0, floorMax or 0)

    if left <= 0 then
        frame.lives.head:SetText(where)
        frame.lives.count:SetText("DESCENT LOST")
        frame.lives.count:SetTextColor(1.0, 0.2, 0.2)
        frame.lives.note:SetText("Out of lives. This is an ordinary key now.")
        frame.lives.note:SetTextColor(1.0, 0.5, 0.5)
    else
        frame.lives.head:SetText(where)
        frame.lives.count:SetText(string.format("Lives left:  %d of %d", left, max))
        if left == 1 then
            frame.lives.count:SetTextColor(1.0, 0.2, 0.2)
            -- [2026-12-17] A lost Descent keeps its plain haul now; only the depth bonus goes.
            frame.lives.note:SetText("LAST LIFE: die and the depth bonus is lost")
            frame.lives.note:SetTextColor(1.0, 0.5, 0.5)
        else
            if left >= max then
                frame.lives.count:SetTextColor(0.3, 1.0, 0.3)
            else
                frame.lives.count:SetTextColor(1.0, 0.82, 0.0)
            end
            frame.lives.note:SetText("Depth caps at 16. Lose all lives, lose bonus.")
            frame.lives.note:SetTextColor(0.85, 0.85, 0.85)
        end
    end

    run.retryFloor = retryFloor
    local canRetry = retryFloor == 0 and left > 0 and floor and floor >= 2
        and (GetNumPartyMembers() == 0 and GetNumRaidMembers() == 0
            or IsPartyLeader() or (IsRaidLeader and IsRaidLeader()))
    frame.lives:SetHeight(canRetry and 82 or 58)
    if canRetry then frame.lives.retry:Show() else frame.lives.retry:Hide() end
    Rockets.Layout()
    if left > 0 and retryFloor == floor then
        frame.lives.note:SetText("RETRY  -  No kill stats on this floor")
        frame.lives.note:SetTextColor(1.0, 0.6, 0.1)
    end
    frame.lives:Show()
    PlaceLives()

    -- Re-run the wipe line against the new state: hidden while lives are being
    -- counted, back (with whatever the server last sent) once the Descent is lost.
    UpdateWipes(run.wipesUsed or 0, run.wipeAllowance)

    -- A life just went. The server also puts the count mid-screen itself (it has to
    -- reach clients without this addon), so this only adds the sound -- and, for the
    -- last one, the raid-warning line, because that is the event that must not be
    -- missed and a red error-frame line in the middle of a pull can be.
    if announce and before and left < before then
        PlaySound("RaidWarning")
        if left <= 0 and RaidNotice_AddMessage and RaidWarningFrame then
            RaidNotice_AddMessage(RaidWarningFrame,
                "DESCENT OVER - out of lives. Depth bonus lost, plain haul kept.",
                ChatTypeInfo["RAID_WARNING"])
        end
    end
end

-- ---------------------------------------------------------------------------
-- Surviving /reload  (report #433)
-- ---------------------------------------------------------------------------
-- ★ THE SERVER CANNOT SEE A /reload. It fires no login and no map-enter hook, so
--   none of the three things that push run state (OnPlayerEnterAll, run start,
--   and a death's UMR) happen. The state push is event-driven, never periodic --
--   there is no heartbeat to wait for -- and the addon has no way to ask for one:
--   it sends the server nothing at all, and mod-mythic-plus registers no incoming
--   addon-message handler to answer with if it did.
--
-- ★ AND THE MESSAGES THAT DO KEEP ARRIVING CANNOT BRING THE HUD BACK. StartRun is
--   the only path with a frame:Show(); UMR early-returns on `not run.active`, and
--   UMT/UMB quietly accumulate into a frame nobody can see. So the HUD stayed
--   hidden for the rest of the key, and leaving and re-entering the instance was
--   the only recovery.
--
-- The fix is entirely client-side because the information never actually left the
-- client -- it was only being thrown away. `run` is rebuilt from defaults on load,
-- and is not in SavedVariables. Park a snapshot in the saved table on the way out
-- and put it back on the way in.
--
-- ★ THE SNAPSHOT MUST NOT SURVIVE A RELOG, only a reload, or a stale HUD would
--   appear on a run that has since ended. Two independent stamps say which one
--   happened, and both must agree:
--     GetTime() is monotonic within one client PROCESS and restarts near zero with
--       a new one, so a snapshot from a previous session reads as being in the
--       future and is refused.
--     time() is wall clock, which catches the rare fresh session that has already
--       been up longer than the saved GetTime().
--   A reload clears both in seconds; anything slower is treated as a new session
--   and the HUD waits for the server, exactly as it does today.
--
-- The timer needs no adjustment: run.startTime is a GetTime() stamp and GetTime()
-- does not restart across a reload, so the countdown resumes where it was.
local RUN_CACHE_MAX_AGE = 60

local function SnapshotRun()
    if not run.active then
        db.runCache = nil
        return
    end

    db.runCache = {
        savedAt     = GetTime(),
        savedAtReal = time(),
        run         = run,
    }
end

local function RestoreRun()
    local cache = db.runCache
    db.runCache = nil

    if type(cache) ~= "table" or type(cache.run) ~= "table" then return end
    if not IsInInstance() then return end

    local since = GetTime() - (cache.savedAt or 0)
    if since < 0 or since > RUN_CACHE_MAX_AGE then return end
    if (time() - (cache.savedAtReal or 0)) > RUN_CACHE_MAX_AGE then return end

    local saved = cache.run
    if not saved.active then return end

    run.active      = true
    run.timed       = saved.timed or false
    run.startTime   = saved.startTime or GetTime()
    run.limit       = saved.limit or 0
    run.level       = saved.level or 0
    run.token       = saved.token
    run.trashKilled = saved.trashKilled or 0
    run.trashNeeded = saved.trashNeeded or 0
    run.bosses      = saved.bosses or {}
    run.bossIndex   = saved.bossIndex or {}

    frame.title:SetText("Mythic+ Keystone +" .. run.level)
    ApplyTimerVisibility()
    RefreshBar()
    RefreshBossLog()

    -- ★ THE TWO COUNTERS HAVE TO BE REBUILT EXPLICITLY, and neither was.
    --
    -- Everything above is restored because RefreshBar and RefreshBossLog redraw
    -- from `run`. The wipe and death lines have no refresher -- they are only ever
    -- painted by their Update function, from a server message -- so a /reload left
    -- both blank until the server happened to send another one, which for wipes
    -- means "until the next wipe". Found while adding deaths (report #807); the
    -- wipe half was the same latent bug and is fixed with it rather than left as
    -- the odd one out.
    UpdateWipes(saved.wipesUsed or 0, saved.wipeAllowance)
    UpdateDeaths(saved.deaths or 0)
    -- [2026-12-13] Same again for the Descent banner: painted only from a UML, and
    -- the server sends none on a /reload. nil lives clears it, which is right for
    -- an ordinary key. No announce -- nothing changed, it is being redrawn.
    run.rockets = saved.rockets
    UpdateLives(saved.lives, saved.livesMax, saved.floor, saved.floorMax, false, saved.retryFloor)

    frame:Show()
end

-- Prefix for the whole server->client pipe.
local ADDON_PIPE_PREFIX = "UNC"

local listener = CreateFrame("Frame")
listener:RegisterEvent("CHAT_MSG_ADDON")
listener:RegisterEvent("ADDON_LOADED")
listener:RegisterEvent("PLAYER_ENTERING_WORLD")
-- Both fire on /reload, and either one is early enough to park the run before the
-- saved variables are written -- see SnapshotRun (report #433). Both are taken
-- rather than one because the pair is not documented to fire in a fixed order, and
-- a snapshot written twice costs nothing.
listener:RegisterEvent("PLAYER_LEAVING_WORLD")
listener:RegisterEvent("PLAYER_LOGOUT")
listener:SetScript("OnEvent", function(self, event, a1, a2)
    if event == "ADDON_LOADED" then
        if a1 == "UncappedMythic" then
            -- Load saved settings (account-wide), filling any missing key from
            -- DEFAULTS, then point the global at our live table so edits persist.
            if type(UncappedMythicDB) == "table" then
                local s = UncappedMythicDB
                for k in pairs(DEFAULTS) do
                    if s[k] ~= nil then db[k] = s[k] end
                end
                -- [affix] Carry the affix sub-table across explicitly. It is not a
                -- DEFAULTS key, and DEFAULTS' table values are ARRAY-copied above
                -- (for i = 1, #v), which would flatten a string-keyed table to
                -- empty anyway. Without this the affix settings reset every login.
                if type(s.affix) == "table" then db.affix = s.affix end
                -- Same reason, for the in-flight run parked by SnapshotRun: it is
                -- not a DEFAULTS key, so the merge above would drop it and the
                -- reload it exists to survive would still blank the HUD (#433).
                if type(s.runCache) == "table" then db.runCache = s.runCache end
                -- Same reason again, for the map-draw panel's dragged position. Not a
                -- DEFAULTS key, so without this line the frame jumps back to centre
                -- screen on every login. ⚠ Only the POSITION is carried -- the draw
                -- itself is deliberately never saved (see the KEYSTONE MAP DRAW
                -- section: a stale draw would send a player to the wrong dungeon).
                if type(s.drawPos) == "table" then db.drawPos = s.drawPos end
            end
            -- Report #207: one-time migration off the old fixed 6.
            --
            -- Changing the DEFAULT to auto does nothing for anyone who has
            -- already logged in once: their saved 6 is merged back in above and
            -- keeps truncating Scholomance exactly as before. Everyone still
            -- sitting on the stale default is moved to auto once, and the marker
            -- means someone who deliberately picks 6 afterwards keeps it.
            if not db.bossLinesAuto then
                db.bossLinesAuto = true
                if db.bossLines == 6 then db.bossLines = 0 end
            end

            UncappedMythicDB = db
            -- Not frame:SetScale -- see ApplyScale's note. The saved personal
            -- scale has only just been merged in, so the combined value has to
            -- be re-resolved now.
            ApplyScale()
            ApplyPosition()
            ApplyBossLines(db.bossLines)
            -- Affix settings load from the SAME db table, so it has to happen after
            -- the line above has finished rebuilding it -- hence a direct call
            -- rather than a second ADDON_LOADED handler racing this one.
            if UncappedMythicAffixLoad then UncappedMythicAffixLoad() end
            if UncappedMythicRefresh then UncappedMythicRefresh() end
        end
        return
    end

    if event == "PLAYER_ENTERING_WORLD" then
        -- Left the instance -> the run is over for this client; put the HUD away.
        --
        -- [2026-09-07] ...and so is arriving in a DIFFERENT instance. The Descent
        -- moves the group instance -> instance, so IsInInstance() stays true and
        -- this branch used to be skipped entirely -- which is how Stratholme's
        -- clock followed a player into Dire Maul. The zone test is guarded on a
        -- non-empty string because the zone can read blank for a moment right on
        -- the loading screen, and a false clear here would hide a live run; if
        -- that ever happens the server's SendRunHud on entry puts it straight back.
        local here = GetRealZoneText()
        if run.active and (not IsInInstance()
                or (run.zone and here and here ~= "" and here ~= run.zone)) then
            run.active = false
            Rockets.Clear()
            frame:Hide()
        elseif not run.active then
            -- A /reload arrives here with `run` freshly rebuilt from defaults and
            -- nothing on the wire that could ever refill it. RestoreRun self-guards
            -- on being in an instance and on the snapshot being from this session,
            -- and clears the snapshot either way (report #433).
            RestoreRun()
        end
        return
    end

    if event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_LOGOUT" then
        SnapshotRun()
        return
    end

    -- ONE transport: CHAT_MSG_ADDON under the "UNC" prefix.
    --
    --   CHAT_MSG_ADDON : a1 = prefix, a2 = body
    --
    -- ⚠ Never re-add a per-player chat channel as a second leg: the join
    -- permanently holds one of the client's ten channel slots, which players on
    -- this realm's custom channels do run out of.
    if a1 ~= ADDON_PIPE_PREFIX then return end
    local msg = a2
    if not msg then
        return
    end
    if msg:sub(1,5) == "UMRK:" then
        Rockets.Receive(msg)
        return
    end

    -- UMS:<remainingSec>:<level>:<requiredKills>:<runToken>
    local remaining, level, needed, token = msg:match("^UMS:(%d+):(%d+):(%d+):(%d+)$")
    if remaining then
        StartRun(tonumber(remaining), tonumber(level), tonumber(needed), tonumber(token))
        return
    end

    -- UMR:<remainingSec> -- timer rebase only (death penalty applied).
    local resync = msg:match("^UMR:(%d+)$")
    if resync then
        ResyncTimer(tonumber(resync))
        return
    end

    -- UMT:<killed>:<requiredKills>
    local killed, needKills = msg:match("^UMT:(%d+):(%d+)$")
    if killed then
        UpdateTrash(tonumber(killed), tonumber(needKills))
        return
    end

    --[[
        UMX:<reason>  -- the run has ENDED. [#863/#837]

        ★★ Until this existed the addon had NO way to learn a run was over except
        the player walking out of the instance (PLAYER_ENTERING_WORLD, above). So a
        failed run left the HUD up with a frozen clock and a trash bar that kept
        filling, because the server also kept counting kills against a dead run.

        That is both reports: one group cleared the whole of Blackfathom inside a
        run that had died five seconds in, watching the bar reach 100%, and filed
        "key did not end when it should" -- and the other saw a clock that never
        started and called it "the key keeps bugging out".

        The HUD is left VISIBLE for a few seconds carrying the reason rather than
        vanishing: a run ending is information, and a frame that simply disappears
        is how people end up unsure whether it ended or the addon broke.
    ]]
    local endReason = msg:match("^UMX:(.+)$")
    if endReason then
        run.active = false
        Rockets.Clear()
        run.timed  = false                       -- stops the OnUpdate clock
        LayoutTitle()                            -- back to centred, no width: this is a sentence
        frame.title:SetText("|cffff4040" .. endReason .. "|r")
        frame.hideAt = GetTime() + 8             -- honoured at the top of OnUpdate
        frame:Show()                             -- make sure the reason is actually seen
        return
    end

    -- UMZ -- the SILENT clear. "There is no run here."
    --
    -- Sent on entering any map that is not a live keystone. UMX announces an
    -- outcome and holds the frame up for eight seconds; this one just takes the
    -- HUD down, because "you walked into a dungeon" is not news. It is the
    -- client's recovery from a run that ended without ever telling us -- the
    -- state this whole pass exists to make unreachable.
    if msg == "UMZ" then
        run.active = false
        Rockets.Clear()
        run.timed  = false
        run.zone   = nil
        frame.hideAt = nil
        frame:Hide()
        return
    end

    -- UMW:<wipesUsed>:<allowance>  -- raids only; the server does not send it
    -- for a 5-man, which is why this can just show whatever it is given.
    local used, allow = msg:match("^UMW:(%d+):(%d+)$")
    if used then
        UpdateWipes(tonumber(used), tonumber(allow))
        return
    end

    -- UMD:<deaths>  -- deaths so far this run (report #807). Sent on every run,
    -- five-man and raid alike, unlike UMW which is a raid-only rule.
    local deaths = msg:match("^UMD:(%d+)$")
    if deaths then
        UpdateDeaths(tonumber(deaths))
        return
    end

    -- UML:<livesLeft>:<livesMax>:<floor>:<maxFloors>  -- the Descent's lives.
    -- [2026-12-13] Sent after UMS on a chain's floor and again on every life
    -- spent; 0 left is "descent lost". See UpdateLives.
    local lleft, lmax, lfloor, lfloorMax, retryFloor = msg:match("^UML:(%d+):(%d+):(%d+):(%d+):?(%d*)$")
    if lleft then
        UpdateLives(tonumber(lleft), tonumber(lmax), tonumber(lfloor), tonumber(lfloorMax), true, tonumber(retryFloor))
        return
    end

    -- UMB:e:<name>  (engage)   or   UMB:k:<name>:<seconds>  (kill)
    local ename = msg:match("^UMB:e:(.+)$")
    if ename then
        EngageBoss(ename)
        return
    end
    local kname, ksplit = msg:match("^UMB:k:(.+):(%d+)$")
    if kname then
        KillBoss(kname, tonumber(ksplit))
        return
    end
end)

-- ---------------------------------------------------------------------------
-- Settings page (ESC > Interface > AddOns > Uncapped > Mythic+ HUD)
-- ---------------------------------------------------------------------------
if UncappedUI then
    local refreshers = {}
    local function track(w)
        refreshers[#refreshers + 1] = w.uncappedRefresh
        return w
    end

    -- Colour helpers: DB stores { r, g, b }; the widget wants get()->r,g,b / set(r,g,b).
    local function colGet(key)
        return function() local c = db[key]; return c[1], c[2], c[3] end
    end
    local function colSet(key, apply)
        return function(r, g, b) db[key] = { r, g, b }; if apply then apply() end end
    end

    local panel, L = UncappedUI.CreatePanel("Mythic+ HUD",
        "The keystone-run HUD: countdown timer, enemy-forces bar and boss splits.")

    L:Header("Layout")
    -- Report #207: 0 is AUTO and is the default -- the log grows to fit whatever
    -- the dungeon has. The slider is now a cap for anyone who wants the HUD kept
    -- short, not the thing that decides how many bosses exist. Top end raised to
    -- 20 so an explicit cap can still cover the longest raid.
    track(L:Slider("Boss log rows (0 = auto, fit the dungeon)", 0, 20, 1,
        function() return db.bossLines end,
        function(v) ApplyBossLines(v) end, "%d"))
    track(L:Slider("HUD scale (on top of the Uncapped window scale)", 0.5, 2.0, 0.05,
        function() return db.scale end,
        function(v) db.scale = v; ApplyScale() end, "%.2f"))
    L:Button("Reset HUD position", function() db.pos = nil; ApplyPosition() end, 180)

    L:Gap(6)
    L:Header("Enemy forces")
    L:Note("|cff808080The bar runs 0-100% of what the run requires -- 100% means done. The goal comes from the server, so there is nothing to configure here.|r", 32)
    track(L:Color("Enemy-forces complete colour",   colGet("colComplete"),   colSet("colComplete", RefreshBar)))
    track(L:Color("Enemy-forces incomplete colour", colGet("colIncomplete"), colSet("colIncomplete", RefreshBar)))

    L:Gap(6)
    L:Header("Timer")
    -- ResetTimerPaint, or a colour picked mid-run would not show until the clock
    -- crossed into a different band.
    track(L:Color("Timer normal colour",      colGet("colTimerNormal"),  colSet("colTimerNormal",  ResetTimerPaint)))
    track(L:Color("Timer last-minute colour", colGet("colTimerLast"),    colSet("colTimerLast",    ResetTimerPaint)))
    track(L:Color("Timer expired colour",     colGet("colTimerExpired"), colSet("colTimerExpired", ResetTimerPaint)))

    L:Gap(6)
    L:Note("|cff808080Colours, scale and boss-row count update the HUD live; the saved HUD position restores on login. Use /mplus test to preview.|r", 40)

    UncappedMythicPanel = panel
    function UncappedMythicRefresh()
        for _, r in ipairs(refreshers) do r() end
    end
end

-- ---------------------------------------------------------------------------
-- Slash: toggle / test / config
-- ---------------------------------------------------------------------------
SLASH_UNCAPPEDMYTHIC1 = "/mplus"
SlashCmdList["UNCAPPEDMYTHIC"] = function(arg)
    if arg == "config" or arg == "options" then
        if UncappedUI and UncappedMythicPanel then
            UncappedUI.Open(UncappedMythicPanel)
        else
            DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+|r: settings page unavailable (UncappedOptions not loaded).")
        end
        return
    end
    if arg == "test" then
        -- 84 required (70% of a 120-mob dungeon); 61 killed -> ~73% of the goal.
        StartRun(1800, 7, 84, 1)
        EngageBoss("Rhahk'Zor")
        KillBoss("Rhahk'Zor", 74)
        UpdateTrash(61, 84)
        EngageBoss("Mr. Smite")
        return
    end
    if arg == "testdeath" then
        -- Same run token -> a resync: the boss log and bar must survive, only the
        -- clock moves (this is what a death now does).
        StartRun(1800, 7, 84, 1)
        EngageBoss("Rhahk'Zor")
        KillBoss("Rhahk'Zor", 74)
        UpdateTrash(61, 84)
        ResyncTimer(1650)
        DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+|r: timer resynced to 27:30 -- boss log should be intact.")
        return
    end
    if arg == "testraid" then
        StartRun(0, 3, 140, 2)   -- limit 0 -> untimed run, previews the no-timer raid HUD
        EngageBoss("Magtheridon")
        UpdateTrash(140, 140)
        return
    end
    if frame:IsShown() then
        frame:Hide()
    elseif run.active then
        frame:Show()
    else
        DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+|r: no active keystone run.")
    end
end

-- ===========================================================================
-- AFFIX STRIP + ANNOUNCEMENTS
-- ===========================================================================
--
-- Lives in THIS file rather than its own on purpose. A .lua added to the .toc
-- is only picked up when the client next launches -- /reload re-runs the files
-- the client already knows about, so a new file silently does nothing until a
-- full restart. Keeping it here means /reload is enough to iterate on it.
--
-- Two pieces:
--
--   * A strip of affix icons hanging under the keystone HUD. Hover one for its
--     name and what it actually does to you.
--   * An announcement: a card appears centre-screen with the affix name, plays a
--     voice line, then shrinks and flies into its slot on the strip -- so the
--     thing you just heard visibly becomes the icon you'll be reading for the
--     rest of the run.
--
-- The strip anchors OUTSIDE the HUD's bottom edge, so the layout maths in
-- ResizeFrame (tuned around the timer, bar and boss rows) did not have to
-- change. It is still a CHILD of the frame, so it inherits show/hide, scale
-- and dragging for free.
--
-- Voice lines are Diablo III hero barks, extracted per docs/ops/CASC_ASSET_EXTRACTION.md
-- and converted to .wav -- 3.3.5a's PlaySoundFile does NOT accept .ogg (GTFO ships
-- .wav for exactly this reason). Each affix is NAMED after its line, which is why
-- they read the way they do.

local HUD = frame   -- the HUD frame created at the top of this file

local SOUND_DIR = "Interface\\AddOns\\UncappedMythic\\Sounds\\"
local ICON_DIR  = "Interface\\Icons\\"

-- ---------------------------------------------------------------------------
-- Voice keys for generated affixes  (UMV:<wireKey>:<voKey>)
-- ---------------------------------------------------------------------------
-- wireKey -> voKey, learned from the server at run start. The 15 bespoke affixes
-- are NOT in here: they carry their own `sound` in the catalogue below and keep it.
--
-- ★ THE voKey IS THE FILENAME STEM. There is deliberately no voKey -> clip lookup
--   table on this side. The server's `mythic_plus_affix_def.vo` names the file
--   directly, so `vo_ground_burn` plays Sounds\vo_ground_burn.wav.
--
--   That is not laziness, it removes a whole class of bug: a client-side mapping
--   keyed on server-side values is a drift machine, and this realm has been bitten
--   by that shape repeatedly. With the identity mapping there is nothing to drift.
--   Two affixes share a clip by sharing a `vo` value, which is exactly how the
--   behaviour pools are meant to work, and adding a clip is a .wav plus an UPDATE
--   with no addon code change at all.
--
--   ⟹ CONTRACT FOR WHOEVER POPULATES `vo`: the value must be a bare filename stem
--     -- letters, digits and underscores only, no extension, no path. Anything
--     else is rejected by the sanitiser in PlayAffixVoice and plays nothing.
--
-- ⚠⚠ NEVER PERSIST THIS TABLE. wireKey for a generated affix is "g" + the
--    positional affix_id, so it is re-minted every time the catalogue is
--    regenerated and a key saved today can name a different affix tomorrow. It is
--    valid only for the lifetime of the run that sent it, which is all it is used
--    for. It is a plain local for that reason -- it must never reach db /
--    UncappedMythicDB, and it is deliberately NOT carried across a reload (the
--    server re-sends the whole preamble on rejoin).
local VO = {}

-- ---------------------------------------------------------------------------
-- Per-effect icon override  (voKey -> bare texture name under Interface\Icons\)
-- ---------------------------------------------------------------------------
-- ★ THE STABLE HOME FOR THE 33 PER-EFFECT ICONS, and the repair route for the 52
--   affixes whose minted SpellIconID does not exist in this client (see AffixTexture).
--
--   Empty on purpose. Populating it is a pure ADDON change -- no DBC row, no patch
--   rebuild, no server change, no config -- and every entry takes effect the moment
--   the payload ships.
--
-- ⚠ KEYED ON THE voKey (the EFFECT), NOT ON THE wireKey. That is the point of putting
--   it here rather than in the card handler:
--
--     · the effect key is stable -- 33 of them, and `eff_shred_armour` still means
--       shred-armour after the catalogue is re-minted;
--     · a wireKey is "g" + a positional affix_id and is re-minted with the catalogue,
--       so a table keyed on it would silently repoint icons at the wrong affixes;
--     · 426 rows collapse to 33 entries, which is a table a person can read.
--
-- ⚠ IT IS INERT UNTIL `mythic_plus_affix_def.vo` IS POPULATED, because that is what
--   fills VO and there is no other way for this client to learn an affix's effect.
--   Icons and voice lines therefore land together. If icons are wanted FIRST, the
--   honest options are to populate `vo` alone (it drives both and costs nothing while
--   no .wav files are shipped) or to give the card its own texture-name field -- NOT
--   to key this table on the wireKey.
--
-- Values are bare names: "Spell_Shadow_DeathAndDecay", not a full path and no
-- extension. AffixTexture prefixes ICON_DIR.
local ICON_BY_VO = {}

-- Animation beats, seconds. Driving the card off a fixed beat rather than clip
-- length keeps every affix feeling the same weight; the shortest ("Vengeance!",
-- 1.07s) simply finishes early and the card sits a moment longer.
--
-- ⚠ [2026-09-05] THE OLD COMMENT HERE WAS WRONG IN BOTH HALVES, AND THE WRONG
--   MENTAL MODEL IS WHY THE BUDGET WAS NEVER CHECKED. It said "HOLD is sized to
--   the longest voice line (~2.6s) so a clip is never cut off by the card
--   leaving".
--
--   1. A clip is NEVER cut off by the card leaving. PlaySoundFile hands the file
--      to the sound engine and it plays to completion; it has no relationship to
--      the frame at all. Hiding the card cannot stop it.
--   2. The number that actually matters is therefore not HOLD but the WHOLE card
--      cycle, because that is when the NEXT clip starts on top of this one:
--
--          GROW + HOLD + FLY + LAND  =  0.25 + 1.70 + 0.55 + 0.35  =  2.85s
--
--      (LAND is declared with the flyer further down, which is part of why the
--      four beats were never added up in one place.)
--
-- ★ MEASURED AGAINST THE DELIVERED CLIP SET, not estimated. 42 files (15 bespoke
--   names + 27 eff_* behaviour keys), 3.05 MB, 22,050 Hz 16-bit mono:
--
--       longest    eff_ctl_pacify   2.529s
--       next       hubris           2.449s   endlesstide 2.449s   thecycle 2.44s
--       median     decay            1.661s
--
--   ⟹ NOTHING IN THE SET EXCEEDS THE 2.85s CYCLE, and nothing exceeds even the
--     2.6s authoring gate below. Verified three independent ways so the number is
--     not taken from one field: the packer's own `trimmed_s`, its `over_budget`
--     flag (false on all 42), and duration recomputed from each file's byte count
--     as (bytes - 44) / 44100. All three agree.
--
--   ⚠ THE BUDGET STAYS AT 2.85s and needs no headroom added. There is no longer a
--     single exception anywhere in the set: the one clip that used to overrun was
--     `duplicate` at 3.94s, and the affix has been repointed to a shorter line that
--     is also a better semantic match. THE GRANDFATHERED EXCEPTION IS RETIRED -- a
--     gate with no exceptions is worth more than a wider budget, because an
--     exception is a thing every future reader has to be told about.
--
-- ⟹ ACCEPTANCE GATE FOR EVERY NEW CLIP: mono, 22,050 Hz, 16-bit, **<= 2.6s**.
--   ★ THIS IS THE ONLY NUMBER AN AUTHOR NEEDS. 2.85s is the mechanical ceiling at
--     which clips begin to overlap; 2.6s is the standard, and it sits below the
--     ceiling on purpose so a re-cut has margin. Do not introduce a third number
--     between them -- two numbers that must be kept in sync is how the wrong one
--     gets quoted.
--
-- ⚠⚠ AUDIO PLACEMENT IS ALL-OR-NOTHING, AND IS NOT DONE FROM HERE. The 15 clips in
--    Sounds/ today are 44,100 Hz -- twice the rate this comment documents -- and
--    they already disagree with each other by 4.78 dB, with an old-vs-new worst
--    case of 8.45 dB (roughly a doubling in perceived loudness). So the requalified
--    set must land for all 15 together or not at all: a half-replaced set sounds
--    broken in a way that reads as a bug rather than a mix.
--    The 42-file set is staged at tools/casc/bark_wav/ (15 overwrite, 27 add, 0
--    delete) and is placed by the release step, deliberately NOT by whoever is
--    editing this file.
local GROW, HOLD, FLY = 0.25, 1.70, 0.55

-- ---------------------------------------------------------------------------
-- Catalogue
-- ---------------------------------------------------------------------------
-- Named after the voice line each one carries. `tag` is the spoken words, shown
-- on the card and in the tooltip so the audio and the text agree.
--
-- Icon paths are cosmetic: 3.3.5a renders a missing texture as blank rather than
-- erroring, so a wrong name costs an empty square and nothing else. These are
-- WotLK-era names (mostly Death Knight, which shipped with 3.0) but they are not
-- verified against the client's MPQ -- if any square is blank, that's why.
local AFFIX = {
    decay = {
        name = "Decay",
        tag  = "Decay and rot!",
        desc = "Enemies leave pools of acid beneath whoever they are attacking.\nStanding in one burns 6% of your health every second.",
        counter = "Move out and it stops. The pool grows -- it does not follow.",
        icon = "Spell_Shadow_DeathAndDecay", sound = "decay",
        color = { 0.55, 0.85, 0.30 },
    },
    finecorpse = {
        name = "Fine Corpses",
        tag  = "You will make a fine corpse.",
        desc = "Slain enemies detonate a few seconds after they fall, marking the\nground first. Anyone still standing there is left at 1% health and\nlaunched skyward -- and the fall will finish the job.",
        counter = "Step off the corpse. Caught anyway, the airtime is yours --\ninstant heal, Divine Shield, or a potion before you land.",
        icon = "Spell_Shadow_AnimateDead", sound = "finecorpse",
        color = { 0.90, 0.45, 0.15 },
    },
    thecycle = {
        name = "The Cycle",
        tag  = "All must serve the Cycle.",
        desc = "Trash enemies split in two when they die, at reduced health and\ndamage. The halves can split once more.",
        counter = "Pull smaller. Save your AoE for the second wave.",
        icon = "Spell_Shadow_RaiseDead", sound = "thecycle",
        color = { 0.65, 0.40, 0.85 },
    },
    endlesstide = {
        name = "Endless Tide",
        tag  = "Break beneath the endless tide!",
        desc = "Stone falls without end. A patch of ground is marked near you,\nand four seconds later it collapses -- burning anyone still standing\nin it for 10% of your health per second, for six seconds.",
        counter = "Walk out of the marked ground. Four seconds is plenty --\nif you are looking down.",
        icon = "Spell_Nature_Earthquake", sound = "endlesstide",
        color = { 0.40, 0.70, 0.95 },
    },
    bloodletting = {
        name = "Bloodletting",
        tag  = "Bleed, you filth!",
        desc = "Every enemy you kill opens a wound. You bleed for 5% of your\nmaximum health over 5 seconds, up to five wounds at once.",
        counter = "Stagger your kills instead of cleaving a whole pack down at once.",
        icon = "Ability_Rogue_Rupture", sound = "bloodletting",
        color = { 0.85, 0.15, 0.20 },
    },
    vengeance = {
        name = "Vengeance",
        tag  = "Vengeance!",
        desc = "Each slain enemy has a 12% chance to send a fast shade after one\nplayer. It cannot be tanked, and it leaves after twelve seconds.",
        -- [2026-09-05] WAS "Kite it, root it, or burst it down." KITING IS IMPOSSIBLE:
        -- creature_template 200009 has speed_run 1.35 against the player's 1.0, so it is
        -- strictly faster than you and running only delays the hit. Root and burst are
        -- both real -- the shade has no immunities at all (CreatureImmunitiesId 0,
        -- flags_extra 0) and is excluded from keystone HP scaling at
        -- mythic_plus.cpp:257, so it dies at ordinary health. Saying so also teaches
        -- why the obvious answer fails, which the old line did not.
        counter = "Root it or burst it down -- it is faster than you, so running only\ndelays it. Left alone, it leaves on its own.",
        icon = "Ability_Warrior_Revenge", sound = "vengeance",
        color = { 0.95, 0.80, 0.25 },
    },
    weakenedflesh = {
        name = "Weakened Flesh",
        tag  = "Your flesh is weak!",
        desc = "Taking damage sears the wound shut. For 2 seconds afterwards you\nreceive 50% less healing from every source.",
        counter = "You will not be healed through this -- break contact, or\nmitigate instead of leaning on the healer.",
        icon = "Spell_Shadow_UnholyFrenzy", sound = "weakenedflesh",
        color = { 0.70, 0.75, 0.55 },
    },
    sundered = {
        name = "Sundered",
        tag  = "Your defenses are nothing!",
        desc = "Every enemy that dies makes its surviving allies hit harder and\nheals them, stacking.",
        counter = "Bring the pack down evenly and finish it together.",
        icon = "Ability_Warrior_Sunder", sound = "sundered",
        color = { 0.95, 0.55, 0.35 },
    },
    hubris = {
        name = "Hubris",
        tag  = "I am so good I astound myself.",
        desc = "Showing off pays. Your damage climbs for every second you stand\nperfectly still, and collapses the instant you move.",
        counter = "None needed -- this one is a temptation, not a threat. Every\nother affix in the run wants you moving.",
        icon = "Ability_Warrior_InnerRage", sound = "hubris",
        color = { 0.95, 0.90, 0.60 },
    },
    -- The five below draw their voice line from D_Hero_Taunt rather than CriticalHit,
    -- so they are a different set of speakers from the first ten. Wording confirmed by
    -- ear 2026-07-30 and checked against Conv_Hero_Taunt.stl.
    wardingorbs = {
        name = "Warding Orbs",
        tag  = "Are you bent on self-destruction?",   -- Taunt 0053
        desc = "An unstable orb forms near a player in combat and lights up at once.\nSix seconds later it detonates for 30-40% of the health of anyone\nwithin 15 yards who can see it.",
        counter = "Destroy it. Any spec can, in a cast or two -- and killing it\nmeans nothing happens at all.",
        icon = "Spell_Nature_WispSplode", sound = "wardingorbs",
        color = { 0.45, 0.80, 0.95 },
    },
    duplicate = {
        name = "Twinned",
        tag  = "The darkness in you cannot match what's within me.",   -- Taunt 0144
        desc = "Some trash enemies arrive alongside a duplicate of themselves.",
        counter = "Nothing to dodge -- the pack is simply bigger than it looks.\nPull accordingly.",
        icon = "Spell_Magic_LesserInvisibilty", sound = "duplicate",
        color = { 0.70, 0.70, 0.80 },
    },
    cursed = {
        name = "Cursed",
        tag  = "Your blood will fall like rain.",   -- Taunt 0067
        desc = "A curse lands on a random player and detonates 8 seconds later,\nhitting the whole group.",
        counter = "Cleanse it. With nobody who can, it falls off on its own after\n3 seconds of taking no damage.",
        icon = "Spell_Shadow_CurseOfSargeras", sound = "cursed",
        color = { 0.60, 0.30, 0.70 },
    },
    frenzy = {
        name = "Frenzy",
        tag  = "You're almost not worth it.",   -- Taunt 0099
        desc = "Past 60% of the run timer, bosses deal 50% more damage for the\nrest of the fight. Dungeons only -- raid keys are untimed.",
        -- [#1284] WAS "Hold burst for it", WHICH WAS THE OPPOSITE OF THE ANSWER.
        -- Frenzy is not a window that opens at 60% -- it is a permanent +50% boss
        -- damage that switches on once you pass 60% of the timer and never switches
        -- off. Banking cooldowns for it therefore GUARANTEES you enter the enraged
        -- phase, which is exactly what the reporter worked out and we had not.
        counter = "Beat the 60% mark. Past it, bosses hit 50% harder for the rest of\nthe run -- spend cooldowns early, do not bank them.",
        icon = "Ability_Racial_BloodRage", sound = "frenzy",
        color = { 0.95, 0.30, 0.20 },
    },
    bulwark = {
        name = "Bulwark",
        tag  = "I am too much for you.",   -- Taunt 0091
        desc = "Bosses periodically shield themselves for 5% of their maximum\nhealth. Fail to break it within 8 seconds and they heal that much.",
        counter = "Burst the shield down. This is a damage check on a timer.",
        icon = "Spell_Holy_PowerWordShield", sound = "bulwark",
        color = { 0.85, 0.85, 0.45 },
    },
    storm = {
        name = "Storm",
        tag  = "The storm breaks!",
        desc = "Lightning marks a player, then strikes three seconds later for\n40% of their health. Anyone else within 8 yards is chained\nfor 60% as much.",
        counter = "Spread. You get the three seconds the mark is on you -- use them.",
        icon = "Spell_Nature_Lightning", sound = "storm",
        color = { 0.55, 0.75, 1.00 },
    },
}

-- One place that turns an AFFIX entry into a texture, because there are now two
-- kinds of entry. The hand-written fifteen name a file in our own icon folder; a
-- generated card carries the minted SPELL ID instead and the client resolves the
-- art itself -- which is why a card costs no bytes for artwork and cannot ship a
-- path to a file the player does not have.
-- ⚠ EVERY EXIT RETURNS A USABLE PATH. This runs inside BeginNext, i.e. during the
--   server's opening freeze, and a Lua error there does not just lose an icon -- it
--   aborts the announcement and takes out the intro for the REST OF THE RUN.
--
--   The old form ended `return ICON_DIR .. a.icon` with no guard, so any AFFIX
--   entry carrying neither `iconID` nor `icon` threw. Nothing produced such an
--   entry at the time -- generated cards always set `iconID`, all 15 bespoke
--   entries set `icon` -- but "no current producer does this" is a property of the
--   producers, not of this function, and a new producer is exactly the case that
--   breaks it. One is arriving now (fixed per-effect icons replacing the
--   modulo-indexed palette).
--
--   A blank square is the correct failure here: 3.3.5a renders a missing texture as
--   nothing rather than erroring, so a wrong path costs an empty icon and the run
--   continues.
-- ★★ AN EXPLICIT TEXTURE NAME BEATS A SPELL ID, AND THIS ORDER IS THE WHOLE FIX
--    FOR 52 AFFIXES THAT CURRENTLY RENDER A BROKEN ICON.
--
--   `iconID` does not name a texture. It names a SPELL, whose Spell.dbc row carries a
--   SpellIconID, which indexes SpellIcon.dbc, which finally names a file. The mint fed
--   that chain SpellIconIDs from a table LARGER than 3.3.5a ships: the client's highest
--   valid id is 4038 and ten minted rows exceed it, so GetSpellInfo returns no texture
--   and those affixes fall through to the question mark. One bad id accounts for 18 of
--   the 52.
--
-- ★ THE ART IS NOT MISSING. Every one of those textures exists as a FILE in the
--   client; only the SpellIcon.dbc row that would let an *id* reach it is absent. And
--   it is systemic rather than a mint slip -- the client ships 6,308 icon files of
--   which only 3,061 are addressable by id at all, so the id scheme can name barely
--   half the art that is installed. A texture NAME reaches all of it.
--
-- ⚠ WHY THIS IS NOT FIXED IN THE DBC INSTEAD. `iconID` is the affix's minted
--   visImpact, and that one field also drives the impact effect and the combat-log
--   name. Repointing it to a spell with a valid icon would silently change both --
--   three changes to fix one, and two of them player-visible in ways nobody asked for.
--   Preferring a name here changes only the picture.
--
-- Resolution ladder, first hit wins:
--   1. `a.icon`         -- an explicit texture name on the entry (the bespoke 15).
--   2. ICON_BY_VO[voKey]-- the per-effect override table; see its declaration.
--   3. `a.iconID`       -- the minted spell id. Correct for most rows, broken for 52.
--   4. the question mark.
local function AffixTexture(a, key)
    local fallback = ICON_DIR .. "INV_Misc_QuestionMark"
    if not a then return fallback end

    if type(a.icon) == "string" and a.icon ~= "" then
        return ICON_DIR .. a.icon
    end

    local byVo = key and VO[key] and ICON_BY_VO[VO[key]]
    if type(byVo) == "string" and byVo ~= "" then
        return ICON_DIR .. byVo
    end

    if a.iconID then
        -- ⚠⚠ GetSpellInfo, NOT GetSpellTexture. On 3.3.5a GetSpellTexture(n)
        --    treats n as a SPELLBOOK INDEX, not a spell id -- so every minted
        --    affix id fell straight through to the fallback and the whole strip
        --    rendered question marks. GetSpellInfo(id) reads Spell.dbc directly
        --    and returns the icon path as its third value, which is how every
        --    other addon here does it (UncappedAnima.lua:245, UncappedForge:479).
        local _, _, tex = GetSpellInfo(a.iconID)
        return tex or fallback
    end
    return fallback
end

-- Fixed display order, so the strip never reshuffles between runs. Roughly grouped:
-- environmental hazards, then debuffs, then death-triggered, then boss-only.
-- ⚠ "finecorpse" is deliberately absent. Fine Corpses is affixtype 21 and its row
-- in mythic_plus_affix_pool carries enabled = 0, and the server loads the pool
-- WHERE enabled = 1 -- so it cannot be drawn into any run. Its AFFIX entry above
-- is kept so re-enabling it server-side needs no client release, but listing it
-- here advertised a fifteenth affix players can never see.
-- ---------------------------------------------------------------------------
-- Generated affixes (the 2026-09-03 rework). Everything a self-describing UMG
-- card cannot carry, because it would cost bytes on every run to send something
-- that never changes.
-- ---------------------------------------------------------------------------

-- The counterplay sentence, per COUNTERPLAY primitive key. These are the server's
-- own `display` strings from mythic_plus_affix_primitive, copied here rather than
-- sent: twenty-six fixed sentences do not belong in a 255-byte-capped message that
-- goes out once per affix per run.
--
-- ⚠ Keys must match the primitive table exactly. An unknown key falls back to a
--   generic line rather than showing nothing -- an affix card with a blank
--   counterplay reads as "there is no answer", which is the one thing this rework
--   guarantees is never true.
local COUNTERPLAY_COPY = {
    ctr_break_cc       = "Break free of it.",
    ctr_break_los      = "Put something solid between you and it.",
    ctr_burst_deadline = "Beat the clock. It only gets worse, and deaths make it worse faster.",
    ctr_cleanse        = "Cleanse the poison or disease.",
    ctr_communicate    = "Call it out -- someone else has to act on it.",
    ctr_decurse        = "Remove the curse.",
    ctr_dispel_magic   = "Dispel it.",
    -- [#1336] Do NOT promise survivability here. This one string serves every
    -- control family, including stun, fear and disorient -- and those strip your
    -- dodge, parry and block while they hold you, so "it is survivable" is a claim
    -- the game cannot keep. The honest advice is that there is no REACTIVE answer
    -- (no control effect lasts the ~4500ms a dispel or defensive needs to be worth
    -- pressing), so the play is to already have mitigation up when it lands.
    ctr_endure         = "Nothing to press -- mitigate before it lands.",
    ctr_face_away      = "Look away from it.",
    ctr_hold_still     = "Stand perfectly still.",
    ctr_instant_heal   = "Heal it off, fast.",
    ctr_interrupt      = "Interrupt the cast.",
    ctr_kill_object    = "Destroy it.",
    ctr_kite           = "Play through it -- nothing is chasing you, nothing removes it, and it drops on its own.",
    ctr_move_out       = "Move out of it.",
    ctr_outrange       = "Get out of range.",
    ctr_pre_position   = "Be somewhere else before it happens.",
    ctr_sacrifice_tempo= "Give up the clock. Slow down and it stops mattering.",
    ctr_save_cooldown  = "Keep one cooldown in reserve for this.",
    ctr_soak           = "Stand in it. Somebody has to.",
    ctr_spread         = "Spread out.",
    ctr_stack          = "Group up.",
    ctr_stagger_kills  = "Kill them one at a time.",
    ctr_stop_damage    = "Stop attacking for a moment.",
    ctr_swap_target    = "Switch targets.",
    ctr_use_defensive  = "Pop a defensive.",
}

-- A stable colour per generated affix, so the same affix is the same colour every
-- time anyone meets it. Derived from the key rather than sent, and deliberately
-- not random: a colour that moves between runs makes the strip unreadable at a
-- glance, which is the only thing the strip is for.
local GENERATED_PALETTE = {
    { 0.85, 0.35, 0.30 }, { 0.35, 0.65, 0.90 }, { 0.60, 0.80, 0.35 },
    { 0.80, 0.60, 0.25 }, { 0.70, 0.45, 0.85 }, { 0.30, 0.80, 0.70 },
    { 0.90, 0.55, 0.65 }, { 0.55, 0.60, 0.85 },
}
local function GeneratedColour(key)
    local h = 0
    for i = 1, string.len(key) do
        h = (h * 31 + string.byte(key, i)) % 1000003
    end
    return GENERATED_PALETTE[(h % #GENERATED_PALETTE) + 1]
end

-- ★★★ A LIVE AFFIX MUST NEVER BE INVISIBLE. This is the fallback the server has
--     always believed this addon had, and never did.
--
--   WireCard() refuses to send a card once it passes 240 bytes, and its comment
--   justified that as "better than the addon's own 'unknown affix' fallback".
--   THERE WAS NO SUCH FALLBACK. A key with no card was dropped by SetActive, so a
--   refused card did not downgrade the affix's presentation -- it removed the affix
--   from the UI completely: no strip icon, no card, no voice, nothing logged, while
--   the affix was live and damaging the player. The trade-off that comment weighed,
--   "empty explanation vs fallback", was never the one on offer. The real one was
--   "empty explanation vs INVISIBLE", and refusing chose invisible.
--
-- ⟹ An ugly entry is strictly better than an affix a player cannot know about. The
--   name is the wire key, because that is genuinely all we were told; the icon is
--   the question mark, and the description says why it is blank rather than being
--   blank.
--
-- ★ This is safe only because AffixTexture now returns a usable path when an entry
--   carries neither `icon` nor `iconID` -- which is exactly this entry. That guard
--   was added an hour before this function needed it.
--
-- ⚠ `generated = true` IS LOAD-BEARING: the UMG handler overwrites an entry only
--   when it is absent or generated, so a real card arriving later still replaces
--   this. Deliberately NOT added to ORDER -- it is a runtime rescue for one run, not
--   a catalogue entry to be auditioned by the preview commands.
local function EnsurePlaceholderAffix(key)
    if AFFIX[key] then return AFFIX[key] end
    if type(key) ~= "string" or key == "" then return nil end

    AFFIX[key] = {
        name    = key,
        tag     = "",
        desc    = "This affix is running, but its description was too long to send.\nWhat it does to you is real; only the text is missing.",
        counter = "Unknown -- watch what it does and react to that.",
        color   = GeneratedColour(key),
        -- No `icon` and no `iconID`, so AffixTexture yields the question mark.
        generated   = true,
        placeholder = true,
    }
    return AFFIX[key]
end

local ORDER = {
    "endlesstide", "storm", "wardingorbs",
    "sundered", "weakenedflesh", "cursed",
    "bloodletting", "decay", "thecycle", "duplicate", "vengeance",
    "frenzy", "bulwark", "hubris",
}

-- Hard cap on simultaneous affixes. Three is a set you can hold in your head and
-- plan around; more becomes noise, and the intro that introduces them has to fit in
-- the opening freeze (3 x 2.85s of animation = 8.55s, inside a 10s window).
-- Enforced here as a backstop -- the server also has to respect it, because the
-- affix count comes from the DB and a config mistake must not be able to exceed it.
local MAX_ACTIVE = 3

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
-- `draw` gates the keystone map-draw panel. It rides this table rather than getting
-- its own SavedVariable because db.affix is already carried across the login merge
-- correctly, and that merge is the part of this addon most easily got wrong.
local cfg = { sound = true, animate = true, strip = true, draw = true }

-- Resolve and play one affix's voice line.
--
-- ★ SILENCE IS THE NORMAL OUTCOME AND MUST NEVER BE AN ERROR. `vo` is empty on all
--   2,715 rows until the assignment is approved and the SQL applied by hand, so
--   the server sends no UMV, `VO` stays empty, and every generated affix takes the
--   `return` below. That is today's behaviour exactly, and it is the state the
--   realm will be in on the day this ships -- so it is the path that matters most.
--
-- Every failure here is a quiet return rather than a message. The one thing that
-- could genuinely break a player's run is an error thrown inside the announcement,
-- because the announcement runs during the server's opening freeze -- which is why
-- the original `a.sound` guard existed at all, and why nothing below concatenates
-- a value it has not just tested.
--
-- A missing .wav is NOT an error: PlaySoundFile on a path that does not exist
-- simply does not play. So a voKey whose clip has not shipped yet degrades to
-- silence on its own, with no version check and no manifest coupling.
-- ★★ THE IDENTITY MAPPING HAS NO FAILURE SIGNAL OF ITS OWN, SO THIS SUPPLIES ONE.
--
--   Because the voKey IS the filename, a value that is WRONG but WELL-FORMED is
--   indistinguishable from one that is absent: both pass the sanitiser, both find
--   no file, and a missing file is silent BY DESIGN. That is correct for players
--   and useless for whoever is debugging.
--
--   This nearly shipped broken exactly that way: the first assignment SQL set `vo`
--   to the D3 *sound name* while the files were named by *key*. Every value was
--   valid `[A-Za-z0-9_]`, every lookup missed, and the symptom was silence --
--   identical to the not-yet-populated state the feature is designed to sit in.
--
--   So every call records what it attempted and why it stopped. Silent for players,
--   one `/mpa vo` (or `/dump UncappedMythicVODebug`) for anyone diagnosing.
--
-- ⚠ A PLAIN GLOBAL, NEVER A SAVED VARIABLE. It is keyed by wireKey, which is
--   positional and does not survive a catalogue regeneration -- persisting it would
--   eventually describe the wrong affix. It is not in the .toc SavedVariables list
--   and must not be added to it.
UncappedMythicVODebug = { last = nil, byKey = {} }

local function VONote(key, outcome, stem)
    local rec = {
        key     = key,
        outcome = outcome,
        stem    = stem,
        path    = stem and (SOUND_DIR .. stem .. ".wav") or nil,
    }
    UncappedMythicVODebug.last = rec
    UncappedMythicVODebug.byKey[key] = rec
    return rec
end

-- The single definition of "what would this affix say". PlayAffixVoice plays it and
-- `/mpa vo` reports it, and they MUST agree -- a diagnostic that resolves the stem
-- by its own copy of the rule will confidently report the wrong answer the first
-- time the rule changes, which is worse than having no diagnostic.
--
-- ⚠ This function existed for about ten minutes as two copies before that was
--   noticed. It is the same two-copies-of-one-rule shape as the original
--   PlaySoundFile pair, reintroduced by the tool built to diagnose it.
--
-- Returns the stem (or nil) and the AFFIX entry (or nil) so callers can tell the
-- two nil cases apart without repeating the lookup.
local function ResolveVoiceStem(key)
    local a = AFFIX[key]
    return (a and a.sound) or VO[key], a
end

local function PlayAffixVoice(key)
    if not cfg.sound then
        VONote(key, "muted -- 'Play voice lines' is off")
        return
    end

    -- ⚠ NO EARLY RETURN ON `not a`, AND DO NOT ADD ONE BACK.
    --
    --   The voice must not be coupled to the CARD. `AFFIX[key]` exists for a
    --   generated affix only because a UMG card arrived, and WireCard() REFUSES to
    --   send a card at all above 240 bytes -- so gating the voice on `a` re-imports
    --   the exact card-size dependency that UMV was given its own verb to escape.
    --
    -- ★★ THE GENERAL SHAPE, WHICH IS WHY THIS COMMENT IS LONGER THAN THE FIX:
    --    a mitigation verified at the layer it was designed for, defeated one layer
    --    up. The isolation is real ON THE WIRE -- a UMV line genuinely cannot push a
    --    card over its budget -- and the server comment says exactly that, truthfully.
    --    It is lost HERE, in the consumer, where both values are read through one
    --    presence check. Neither layer is wrong on its own; the guarantee dies in the
    --    join between them.
    --
    -- ⚠ HONESTY ABOUT WHAT THIS FIXES: NOTHING, TODAY. It is defence in depth, not a
    --   live repair, and the reason matters. Every caller that can reach this
    --   function has ALREADY gated on AFFIX[key] -- SetActive drops a cardless key
    --   from `active`, Announce returns on `not AFFIX[key]`, and BeginNext returns on
    --   `not a`. So a card-refused affix never gets this far to be rescued.
    --
    --   ⟹ The real defect is one level further out and is NOT fixed here: a refused
    --     card makes the whole affix invisible -- no strip icon, no announcement, no
    --     voice -- while it is still damaging the player. See the note left on
    --     WireCard() in mythic_affix_grammar.cpp.
    -- Explicit clip wins. The 15 bespoke affixes carry a hand-picked line that
    -- nothing derivable improves on, and their `sound` is already a filename stem
    -- ("decay" -> decay.wav), so both paths resolve identically from here.
    -- Generated affixes have sound = nil and fall through to the server's voKey.
    local stem, a = ResolveVoiceStem(key)
    if not stem then
        -- Both are the normal state until `vo` is populated. NEITHER is an error.
        if a then
            VONote(key, "no voice key (server sent no UMV for it)")
        else
            VONote(key, "no card and no voice key for this affix")
        end
        return
    end

    -- ⚠ `stem` is free text out of a database column and is about to become a file
    --   path, so it is checked rather than trusted. Anything but letters, digits
    --   and underscores is refused: it cannot escape the Sounds folder, and a
    --   typo'd or malformed `vo` value plays nothing instead of building a garbage
    --   path. find() returns nil when the pattern does not match.
    if type(stem) ~= "string" or stem == "" or stem:find("[^%w_]") then
        VONote(key, "voice key rejected by the sanitiser", tostring(stem))
        return
    end

    local rec = VONote(key, "played", stem)
    local ok = PlaySoundFile(rec.path)
    -- ★ THE ONE REAL FAILURE SIGNAL THIS CLIENT OFFERS. 3.3.5a's PlaySoundFile
    --   returns false when it could not play the file; there is no other way to
    --   tell a wrong stem from a right one (UncappedSoundLab.lua:63-67 records the
    --   same limitation). Anything but an explicit false is treated as success,
    --   because the return is not documented to be meaningful otherwise.
    --
    --   `outcome = "no file at that path"` is THE diagnostic: it means the voKey
    --   was well-formed and the .wav it names is not shipped -- i.e. `vo` and the
    --   clip filenames disagree, which is the mismatch described above.
    if ok == false then
        rec.outcome = "no file at that path"
    end
end

-- ---------------------------------------------------------------------------
-- The strip
-- ---------------------------------------------------------------------------
local strip = CreateFrame("Frame", "UncappedMythicAffixStrip", HUD)
strip:SetPoint("TOP", HUD, "BOTTOM", 0, -2)
strip:SetSize(200, 30)
strip:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true, tileSize = 32, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
})

strip.empty = strip:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
strip.empty:SetPoint("CENTER", strip, "CENTER", 0, 0)
strip.empty:SetText("No affixes")

local active = {}      -- ordered list of affix keys currently in play
local slots = {}       -- reusable icon buttons

local function EnsureSlot(i)
    if slots[i] then return slots[i] end
    local b = CreateFrame("Button", nil, strip)
    b:SetSize(22, 22)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints(b)
    b.border = b:CreateTexture(nil, "OVERLAY")
    b.border:SetPoint("TOPLEFT", b, "TOPLEFT", -1, 1)
    b.border:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 1, -1)
    b.border:SetTexture("Interface\\Buttons\\WHITE8X8")
    b.border:SetDrawLayer("BACKGROUND")
    b:SetScript("OnEnter", function(self)
        local a = AFFIX[self.affixKey]
        if not a then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(a.name, a.color[1], a.color[2], a.color[3])
        -- `tag` is the spoken words. Some affixes have a clip whose exact wording is
        -- not transcribed yet; show nothing rather than a guess.
        if a.tag and a.tag ~= "" then
            GameTooltip:AddLine('"' .. a.tag .. '"', 0.6, 0.6, 0.6, true)
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(a.desc, 1, 1, 1, true)
        if a.counter then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Counterplay: " .. a.counter, 0.4, 0.9, 0.4, true)
        end
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- Clicking an icon replays that affix's announcement -- the quickest way to
    -- hear a line again without going through the settings page.
    b:SetScript("OnClick", function(self)
        if self.affixKey then UncappedMythicAffix_Announce(self.affixKey, true) end
    end)
    slots[i] = b
    return b
end

-- Preview button, pinned to the right end of the strip.
local preview = CreateFrame("Button", nil, strip)
preview:SetSize(18, 18)
preview:SetPoint("RIGHT", strip, "RIGHT", -6, 0)
preview.tex = preview:CreateTexture(nil, "ARTWORK")
preview.tex:SetAllPoints(preview)
preview.tex:SetTexture("Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up")
preview:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Preview announcements", 1, 0.82, 0)
    GameTooltip:AddLine("Plays the intro for every affix in this run, in order.\nWith no run active, previews all of them.", 1, 1, 1, true)
    GameTooltip:Show()
end)
preview:SetScript("OnLeave", function() GameTooltip:Hide() end)
preview:SetScript("OnClick", function() UncappedMythicAffix_Preview() end)

local function LayoutStrip()
    local n = #active
    for i = 1, math.max(n, #slots) do
        local b = slots[i]
        if i <= n then
            b = EnsureSlot(i)
            local a = AFFIX[active[i]]
            b.affixKey = active[i]
            b.icon:SetTexture(AffixTexture(a, active[i]))
            -- Reset alpha explicitly: an announcement dims its destination icon and
            -- only restores it on landing, so an interrupted one must not leave the
            -- slot permanently dimmed.
            b.icon:SetAlpha(1)
            b.border:SetVertexColor(a.color[1], a.color[2], a.color[3], 0.9)
            b:ClearAllPoints()
            b:SetPoint("LEFT", strip, "LEFT", 8 + (i - 1) * 26, 0)
            b:Show()
        elseif b then
            b:Hide()
        end
    end
    -- No SetShown in 3.3.5a -- that is a later addition, so show/hide explicitly.
    if n == 0 then strip.empty:Show() else strip.empty:Hide() end
    -- Width tracks the icon count plus room for the preview button.
    strip:SetWidth(math.max(200, 8 + n * 26 + 34))
    if cfg.strip then strip:Show() else strip:Hide() end
end

-- ---------------------------------------------------------------------------
-- The announcement card
-- ---------------------------------------------------------------------------
-- ⚠ NOT REGISTERED WITH THE PLAYER'S WINDOW ZOOM, and it must stay that way.
-- SetScale is this card's ANIMATION channel: PlaceCard below drives it every
-- frame to grow the card in, and re-divides the anchor offset by the same
-- number to stop it drifting. A second owner writing to the same SetScale
-- would be overwritten 30 times a second anyway, and would break PlaceCard's
-- offset compensation while it lasted. The card is a three-second flourish at
-- screen centre, not a window a player places or reads at leisure.
local card = CreateFrame("Frame", "UncappedMythicAffixCard", UIParent)
-- UI audit 2026-08-16: siblings of this window had these and it did not.
if UncappedScale_Register then UncappedScale_Register(card, { group = "mythic" }) end
card:SetSize(340, 92)
card:SetFrameStrata("DIALOG")
card:SetPoint("CENTER", UIParent, "CENTER", 0, 140)
card:Hide()
card:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true, tileSize = 32, edgeSize = 26,
    insets = { left = 9, right = 9, top = 9, bottom = 9 },
})

card.icon = card:CreateTexture(nil, "ARTWORK")
card.icon:SetSize(46, 46)
card.icon:SetPoint("LEFT", card, "LEFT", 18, 0)

card.kicker = card:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
card.kicker:SetPoint("TOPLEFT", card.icon, "TOPRIGHT", 12, -1)
card.kicker:SetText("AFFIX")
card.kicker:SetTextColor(0.65, 0.60, 0.50)

card.name = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
card.name:SetPoint("TOPLEFT", card.kicker, "BOTTOMLEFT", 0, -1)

card.tag = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
card.tag:SetPoint("TOPLEFT", card.name, "BOTTOMLEFT", 0, -3)
card.tag:SetWidth(230)
card.tag:SetJustifyH("LEFT")
card.tag:SetTextColor(0.72, 0.68, 0.58)

-- A frame's centre in UIParent coordinate units, measured from UIParent's
-- BOTTOM-LEFT. GetCenter() reports in the frame's own scale, so convert up to real
-- pixels and back down into UIParent units -- the HUD is user-scalable, so its
-- scale and UIParent's are usually different.
local function CenterInUIParent(f)
    if not f then return nil end
    local x, y = f:GetCenter()
    if not x then return nil end
    -- TEXTURES ARE NOT FRAMES. card.icon and slot.icon are LayoutFrames: they have
    -- GetCenter() but GetEffectiveScale() only exists on Frame, so calling it on a
    -- texture errors -- and because that threw from inside OnUpdate it aborted the
    -- handler before the phase advanced, so it re-threw every single frame (1026
    -- errors in one demo). Read the scale off the nearest Frame instead.
    local scaler = f.GetEffectiveScale and f or f:GetParent()
    if not scaler or not scaler.GetEffectiveScale then return nil end
    local s = scaler:GetEffectiveScale() / UIParent:GetEffectiveScale()
    return x * s, y * s
end

-- The flying icon.
--
-- This is a SEPARATE frame from the card, and it animates with SetSize rather than
-- SetScale, for one reason that cost a rewrite: **a frame's SetPoint offsets are
-- expressed in that frame's own scale units.** Shrinking the card with SetScale
-- therefore shrank its anchor offsets too, dragging it back toward UIParent's
-- centre instead of out to the strip -- which looked like the card sliding
-- sideways and fading out mid-screen. SetSize leaves the anchor maths alone, so
-- the flyer goes exactly where it is told and arrives at icon size.
local flyer = CreateFrame("Frame", nil, UIParent)
flyer:SetFrameStrata("TOOLTIP")
flyer:SetSize(46, 46)
flyer:Hide()
flyer.icon = flyer:CreateTexture(nil, "ARTWORK")
flyer.icon:SetAllPoints(flyer)
flyer.ring = flyer:CreateTexture(nil, "BACKGROUND")
flyer.ring:SetPoint("TOPLEFT", flyer, "TOPLEFT", -2, 2)
flyer.ring:SetPoint("BOTTOMRIGHT", flyer, "BOTTOMRIGHT", 2, -2)
flyer.ring:SetTexture("Interface\\Buttons\\WHITE8X8")

-- ---------------------------------------------------------------------------
-- The opening freeze
-- ---------------------------------------------------------------------------
-- The server roots everyone for a few seconds at run start so the affix intro can
-- play before anyone pulls. It has to be the server that freezes: movement is
-- server-authoritative and an addon cannot hold a player in place. All this frame
-- does is explain the pause, so nobody reads a frozen character as a bug.
local intro = CreateFrame("Frame", nil, UIParent)
intro:SetSize(360, 46)
intro:SetPoint("CENTER", UIParent, "CENTER", 0, 28)
intro:SetFrameStrata("DIALOG")
intro:Hide()

intro.label = intro:CreateFontString(nil, "OVERLAY", "GameFontNormal")
intro.label:SetPoint("TOP", intro, "TOP", 0, 0)
-- [#1002] "-- don't attack yet" is load-bearing, not decoration. The freeze is
-- enforced server-side and pulling during it FAILS THE RUN, and nothing on screen
-- used to say so: 29 of 102 recorded keystone failures, across 18 different
-- players, happened in the final 1.45 seconds of a countdown labelled only
-- "Affixes for this run".
intro.label:SetText("Affixes for this run -- don't attack yet")
intro.label:SetTextColor(0.70, 0.65, 0.55)

intro.count = intro:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
intro.count:SetPoint("TOP", intro.label, "BOTTOM", 0, -2)

local introEnd = nil        -- GetTime() the freeze lifts, or nil

local CARD_Y = 140          -- card's resting height above screen centre, UIParent units
local FLY_END_SIZE = 22     -- matches a strip slot
local LAND = 0.35           -- settle flash

-- Keep the card visually pinned while it scales. Offsets are in the card's own
-- scale units, so they have to be divided by the scale or the card drifts upward
-- as it grows.
local function PlaceCard(scale)
    card:SetScale(scale)
    card:ClearAllPoints()
    card:SetPoint("CENTER", UIParent, "CENTER", 0, CARD_Y / scale)
end

local queue = {}
local anim = nil

local function BeginNext()
    if anim or #queue == 0 then return end
    local key = table.remove(queue, 1)
    local a = AFFIX[key]
    if not a then return end

    card.icon:SetTexture(AffixTexture(a, key))
    card.name:SetText(a.name)
    card.name:SetTextColor(a.color[1], a.color[2], a.color[3])
    card.tag:SetText((a.tag and a.tag ~= "") and ('"' .. a.tag .. '"') or "")
    card:SetBackdropBorderColor(a.color[1], a.color[2], a.color[3])

    -- Target the slot this affix will occupy, so the card flies to where its icon
    -- actually ends up. Falls back to the strip itself when the affix is not in
    -- the active set (previewing with no run).
    local target = strip
    for i, k in ipairs(active) do
        if k == key and slots[i] then target = slots[i] end
    end

    anim = { key = key, t = 0, phase = "grow", target = target, color = a.color }
    -- Dim the destination icon for the duration. The strip icon already exists by
    -- the time an announcement plays, so without this the flyer lands on top of an
    -- identical icon and vanishing reads as nothing happening. Dimmed, the arrival
    -- is what lights it up.
    if target and target.icon then target.icon:SetAlpha(0.25) end
    card:SetAlpha(0)
    PlaceCard(0.7)
    card:Show()

    -- Every guard that used to live here is now inside PlayAffixVoice, which both
    -- announcement paths share. ⚠ The reason it is guarded at all has not changed:
    -- this runs during the server's opening freeze, so an error thrown here kills
    -- the whole intro for the rest of the run.
    PlayAffixVoice(key)
end

-- The animation is driven by its own always-shown, contentless frame, NOT by the
-- card: a hidden frame's OnUpdate does not run in this client, and the card gets
-- hidden the moment the flyer takes over. Driving from the card meant the fly and
-- land phases never ticked at all.
local driver = CreateFrame("Frame", nil, UIParent)
driver:SetSize(1, 1)
driver:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)

driver:SetScript("OnUpdate", function(_, elapsed)
    -- Countdown first, and outside the `anim` guard: the freeze outlasts the last
    -- announcement by a second or so, so it has to keep ticking after the queue
    -- drains or the number would freeze on screen while the player still cannot move.
    if introEnd then
        local left = introEnd - GetTime()
        if left > 0 then
            -- [#1002] floor, NOT ceil.
            --
            -- ceil showed "1" for the whole of the final second and then the frame
            -- simply vanished -- no zero, no go signal. So the number a player saw
            -- last was a number that meant "still frozen", and the obvious reading of
            -- a "1" that disappears is "that's it, go". Pulling on it fails the run.
            -- floor counts 2, 1, 0 and holds 0 for the last second, so the moment the
            -- freeze actually lifts is the moment GO! replaces it below.
            intro.count:SetText(string.format("%d", math.floor(left)))
            -- Amber, going red over the last two seconds.
            if left <= 2 then
                intro.count:SetTextColor(1.0, 0.35, 0.25)
            else
                intro.count:SetTextColor(1.0, 0.82, 0.0)
            end
        elseif left > -0.6 then
            -- [#1002] A POSITIVE RELEASE SIGNAL. The frame used to disappear and that
            -- was the entire notification. Green GO! for six tenths of a second is
            -- unmissable and unambiguous, and it lines up with the server's own
            -- "Go! The keystone clock is running." going out at the same instant.
            intro.count:SetText("GO!")
            intro.count:SetTextColor(0.25, 1.0, 0.35)
            intro.label:SetText("Keystone is live")
        else
            introEnd = nil
            intro:Hide()
        end
    end

    if not anim then return end
    anim.t = anim.t + elapsed

    if anim.phase == "grow" then
        local p = math.min(anim.t / GROW, 1)
        card:SetAlpha(p)
        PlaceCard(0.7 + 0.3 * p)
        if p >= 1 then anim.phase, anim.t = "hold", 0 end

    elseif anim.phase == "hold" then
        card:SetAlpha(1)
        PlaceCard(1)
        if anim.t >= HOLD then
            -- Hand off to the flyer. Both endpoints are captured NOW: the strip has
            -- finished laying out, so the slot's position is final, and the card is
            -- about to be hidden so its icon's position must be read first.
            local sx, sy = CenterInUIParent(card.icon)
            local tx, ty = CenterInUIParent(anim.target)
            if sx and tx then
                anim.sx, anim.sy, anim.tx, anim.ty = sx, sy, tx, ty
                flyer.icon:SetTexture(card.icon:GetTexture())
                local c = anim.color
                flyer.ring:SetVertexColor(c[1], c[2], c[3], 0.9)
                flyer:SetSize(46, 46)
                flyer:ClearAllPoints()
                flyer:SetPoint("CENTER", UIParent, "BOTTOMLEFT", sx, sy)
                flyer:SetAlpha(1)
                flyer:Show()
                anim.phase, anim.t = "fly", 0
            else
                -- No usable target (strip hidden, or laid out after this fired).
                -- Skip the flight rather than animate to a garbage coordinate.
                anim.phase, anim.t = "done", 0
            end
            card:Hide()
        end

    elseif anim.phase == "fly" then
        local p = math.min(anim.t / FLY, 1)
        local e = p * p * (3 - 2 * p)               -- smoothstep
        local x = anim.sx + (anim.tx - anim.sx) * e
        local y = anim.sy + (anim.ty - anim.sy) * e
        local size = 46 + (FLY_END_SIZE - 46) * e
        flyer:ClearAllPoints()
        flyer:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
        flyer:SetSize(size, size)
        if p >= 1 then
            flyer:Hide()
            anim.phase, anim.t = "land", 0
        end

    elseif anim.phase == "land" then
        -- Settle: flash the slot's border white and ease it back to the affix
        -- colour, so the icon that just arrived is the one your eye lands on.
        local p = math.min(anim.t / LAND, 1)
        local c = anim.color
        local slot = anim.target
        if slot then
            if slot.border then
                local w = 1 - p          -- white at impact, easing to the affix colour
                slot.border:SetVertexColor(c[1] + (1 - c[1]) * w,
                                           c[2] + (1 - c[2]) * w,
                                           c[3] + (1 - c[3]) * w, 0.9)
            end
            if slot.icon then slot.icon:SetAlpha(0.25 + 0.75 * p) end
        end
        if p >= 1 then anim.phase = "done" end

    elseif anim.phase == "done" then
        card:Hide()
        card:SetAlpha(1)
        -- Never leave a slot dimmed, including when the flight was skipped for a
        -- missing target.
        if anim.target and anim.target.icon then anim.target.icon:SetAlpha(1) end
        anim = nil
        BeginNext()
    end
end)

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------
-- ★★ SHAPE DEDUPE. Is this affix's SOUND already about to be heard?
--
--   The catalogue is 426 drawable rows over **33 distinct shapes** (confirmed twice
--   tonight by two independent methods), so a floor that opens with several affixes
--   will routinely draw two that share an `eff`. They have different names and
--   different cards, but they resolve to the SAME clip -- and two identical clips
--   two seconds apart do not read as "this is happening twice", they read as a
--   stuttering, broken audio file.
--
-- ★ The voKey IS the shape key, so this needs no new data. Two rows sharing an
--   `eff` share a `vo` value and therefore a stem; ResolveVoiceStem already answers
--   the question.
--
-- ⚠ DO NOT "FIX" A REPEAT BY PLAYING A DIFFERENT CLIP. Explicitly ruled against, and
--   the reasoning is the whole design in one line: if two affixes both shred armour,
--   the player's armour IS being shredded twice. A second, different sound would
--   imply two mechanics where the engine runs one -- the exact failure this
--   catalogue keeps producing, a surface claiming more than the system does.
--   A repeat within a floor is TRUE; variety would be a LIE. The answer is to
--   collapse it, never to disguise it.
--
-- ⟹ It also shortens the opening burst, which is the binding constraint at depth:
--   thirteen affixes are only ever ~8 distinct sounds, so the intro gets shorter
--   exactly when it most needs to.
--
-- Window is "already in flight" -- queued, or currently animating -- NOT "heard this
-- run". A later floor drawing the same shape again is a new event and must announce.
--
-- ⚠⚠ READ THIS BEFORE BUILDING THE CLASS-BADGE STRIP. THIS DEDUPES ON **SHAPE**
--    (`eff`, via the voKey), NOT ON **ANSWER CLASS**. The two are different axes and
--    must not be conflated:
--
--      · SHAPE (`eff`) is what the engine actually runs. Two rows sharing it really
--        do the same thing to the player, which is why collapsing their sound is
--        true. 426 drawable rows over 33 shapes.
--      · ANSWER CLASS is derived from `ctr`, which has no executor at all, and is
--        assigned by an `affix_id` MODULO across 95.7% of draw weight -- so four
--        identical stuns can carry four different classes. It is not a valid
--        grouping key for anything the player is told.
--
--    ⟹ If a future strip groups icons by answer class, that grouping is NOT this
--      one and must not be wired to it. Grouping the AUDIO by class would collapse
--      sounds that differ and separate sounds that are identical -- the exact
--      inversion of what this function is for.
local function ShapeAlreadyAnnouncing(stem)
    -- No clip resolved means no shape to collide with. Two affixes that are both
    -- silent must both still get their card.
    if not stem then return false end
    if anim and anim.key and ResolveVoiceStem(anim.key) == stem then return true end
    for _, queued in ipairs(queue) do
        if ResolveVoiceStem(queued) == stem then return true end
    end
    return false
end

-- Queue one affix's announcement. `force` skips the animation setting so the
-- preview button and icon clicks always do something visible.
function UncappedMythicAffix_Announce(key, force)
    if not AFFIX[key] then return end

    -- ⚠ `force` means a person asked for this one specifically -- an icon click, a
    --   /mpa audition. Never dedupe those: the whole point of clicking an icon is to
    --   hear THAT affix, and /mpa all exists to audition every line in turn.
    if not force and ShapeAlreadyAnnouncing((ResolveVoiceStem(key))) then
        VONote(key, "collapsed -- another affix of this shape is already announcing")
        return
    end

    if not cfg.animate and not force then
        -- Animation off: play the line on its own so the announcement is not
        -- silently nothing. Same resolver as the animated path, so the two cannot
        -- drift apart -- they used to be two copies of the same concatenation.
        PlayAffixVoice(key)
        return
    end
    queue[#queue + 1] = key
    BeginNext()
end

-- Replace the run's affix set.
--
-- ⚠⚠⚠ [2026-09-05] THE `was` DELTA GUARD BELOW DOES NOT PROTECT A RECONNECT, AND
--   THE COMMENT THAT SAID IT DID IS WHY THE BUG SURVIVED. It used to read:
--
--     "Announces only what is NEW, so a mid-run resync (reconnect, death,
--      worldserver restart) re-sends the same list without replaying nine voice
--      lines at someone."
--
--   `was` is built from `active`, and `active` is a plain local that starts EMPTY
--   on every fresh load of this file. So after the exact events the comment
--   names -- a reconnect, a /reload, a worldserver restart -- nothing is in
--   `was`, EVERY affix reads as new, and the guard fires the whole set. It works
--   only in the one case it was never needed for: a resync inside a session that
--   never dropped.
--
--   Measured cost: at today's server cap of 3 that is 3 cards and 3 voice lines,
--   8.55s, on every reconnect. Under the Descent's affix curve
--   (docs/design/MYTHIC_DEPTH.md 5.2, active = base + floor - 1) a floor-11 run
--   carries 13, which is 13 barks back to back and **37 seconds** of opaque
--   centre-screen card at somebody who has just finished loading back in.
--
-- ⟹ THE FIX IS AT THE CALL SITE, NOT HERE: the `UMA:` handler no longer asks for
--   an announcement at all (see the note there). This function is left intact --
--   including the delta guard -- because the Descent's per-floor draw is the case
--   it was actually written for, and it is correct for that: a floor transition
--   happens INSIDE a live session, so `active` genuinely holds the previous
--   floor's set and the delta is genuinely one affix.
--
-- ★ `announce` therefore has NO caller passing true as of this edit. That is
--   deliberate, not dead code awaiting deletion. Before wiring it back up to
--   anything, be sure the path you are wiring cannot be reached after a reload
--   with an empty `active`, or you will re-create exactly the bug above.
function UncappedMythicAffix_SetActive(keys, announce)
    local was = {}
    for _, k in ipairs(active) do was[k] = true end

    active = {}
    -- ✅ [2026-09-05] SELECTION NOW FOLLOWS THE SERVER'S DRAW ORDER, NOT `ORDER`.
    --
    --   This used to build a `want` set and then walk ORDER, taking the first
    --   MAX_ACTIVE it found. ORDER is SESSION-LOCAL -- the 14 bespoke keys followed
    --   by generated keys appended in the order THIS client first saw them (see the
    --   UMG handler) -- so once more keys arrive than MAX_ACTIVE, WHICH ONES SURVIVE
    --   depended on what that player happened to meet in earlier runs. Two players
    --   in one group could hold two different subsets of the same run, silently,
    --   with no error on either side.
    --
    -- ⚠ FIXED WHILE IT IS STILL A NO-OP, DELIBERATELY. The server caps the draw at
    --   3 (mythic_plus.h:713 MAX_ACTIVE_AFFIXES) and MAX_ACTIVE is 3, so nothing is
    --   dropped today and this changes no selection. It stops being a no-op the
    --   moment that constant moves for the Descent -- at which point affixes would
    --   start vanishing from the strip with nothing logged, which is the same
    --   silent-nothing failure this catalogue has already produced three times and
    --   found by accident every time. Shipping the fix uncoupled from the cap change
    --   means only one thing is being debugged when the cap does move.
    --
    -- ★ WHAT IS AND IS NOT A NO-OP -- established, not assumed:
    --     · THE SET is identical at n <= 3. Both forms admit exactly the keys
    --       present in AFFIX, and neither can reach the cap.
    --     · THE ORDER can differ, so this IS mildly player-visible. ORDER floats
    --       bespoke affixes ahead of generated ones and floats any generated affix
    --       seen in an earlier run ahead of a new one; the draw order does neither.
    --       On a fresh session drawing three generated affixes the two agree exactly,
    --       because ORDER's tail is appended in preamble order, which IS draw order.
    --     · ONE SET DIFFERENCE IS POSSIBLE AND IT IS A FIX, NOT A REGRESSION:
    --       `finecorpse` is in AFFIX but deliberately absent from ORDER, so the old
    --       walk would have DROPPED it if it were ever drawn. Its pool row is
    --       disabled so it never is, but a keys-walk would render it correctly.
    --
    --   ⟹ Group members now agree on both the set and the order, and neither
    --     depends on what any individual client has seen before.
    -- ⚠ NO LONGER `if AFFIX[k]`. A key with no card used to be silently dropped
    --   here, which is what made a refused card remove a live affix from the UI
    --   entirely. EnsurePlaceholderAffix admits it with a degraded entry instead and
    --   returns nil only for a genuinely unusable key.
    local seen = {}
    for _, k in ipairs(keys) do
        if not seen[k] and #active < MAX_ACTIVE and EnsurePlaceholderAffix(k) then
            seen[k] = true
            active[#active + 1] = k
        end
    end
    LayoutStrip()

    if announce then
        for _, k in ipairs(active) do
            if not was[k] then UncappedMythicAffix_Announce(k) end
        end
    end
end

function UncappedMythicAffix_Clear()
    active = {}
    LayoutStrip()
end

-- The strip is a child of the HUD, so previewing outside a run needs the HUD up.
-- StartRun is local to UncappedMythic.lua and deliberately not reached into here;
-- the frame and its title are globals, which is enough to make the demo not look
-- like a blank panel.
local function ShowHudForDemo()
    if not HUD:IsShown() then HUD:Show() end
    local t = HUD.title and HUD.title:GetText()
    if not t or t == "" then
        HUD.title:SetText("Mythic+ Affix Preview")
    end
end

-- The run-start sequence: set this run's affixes, show the freeze countdown, and
-- introduce each affix in turn. `seconds` is how long the server is holding everyone
-- still, so the countdown matches the actual root rather than guessing.
function UncappedMythicAffix_RunIntro(keys, seconds)
    seconds = tonumber(seconds) or 10
    UncappedMythicAffix_SetActive(keys, false)      -- capped to MAX_ACTIVE
    ShowHudForDemo()

    introEnd = GetTime() + seconds
    intro.count:SetText(string.format("%.0f", math.ceil(seconds)))
    intro:Show()

    -- Announce all of them back to back. The queue already serialises, and three
    -- affixes take 8.55s against a 10s freeze, so the last one lands with room spare.
    for _, k in ipairs(active) do
        UncappedMythicAffix_Announce(k)
    end
end

function UncappedMythicAffix_Preview()
    local list = active
    if #list == 0 then list = ORDER end
    for _, k in ipairs(list) do
        queue[#queue + 1] = k
    end
    BeginNext()
end

-- ---------------------------------------------------------------------------
-- Protocol
-- ---------------------------------------------------------------------------
-- ★ LIVE, not test data. The worldserver emits both UMI: and UMA:
-- (mod-mythic-plus/src/mythic_plus.cpp:1217 and :1219), so the affix strip, the
-- cards and the voice lines are all in production. The old note said the
-- opposite, and that is exactly the line someone reads before deciding this
-- code path does not matter.
--
--   UMI:<freezeSeconds>:<key>,<key>,...   run start: countdown plus full intro
--   UMA:<key>,<key>,...                   set the run's affix list
--
-- Keys are the catalogue keys above, not numeric ids, so a server-side reorder
-- cannot silently repoint an affix at the wrong card.
--
-- ⚠ UMX IS NOT AN AFFIX OPCODE. It is "the run has ENDED", handled by the HUD's
--   own listener above (reports #863/#837), and BOTH frames see every UNC message
--   -- so a second reading of UMX here was a live collision. It was harmless only
--   by accident: end reasons are sentences with spaces and ^UMX:(%S+)$ cannot
--   match them, so the first single-word reason would have fired an affix
--   announcement instead. The affix meaning is dropped; the server has only ever
--   sent the run-end form.

-- Called from the main ADDON_LOADED handler above, deliberately NOT from a second
-- handler of its own: both would fire on the same event with no defined order, and
-- whichever lost the race would have its work thrown away when the other reassigned
-- UncappedMythicDB. Settings live in the same `db` table as the rest of the HUD, so
-- they persist through the addon's existing SavedVariables.
function UncappedMythicAffixLoad()
    local saved = db.affix
    if type(saved) == "table" then
        for k in pairs(cfg) do
            if saved[k] ~= nil then cfg[k] = saved[k] end
        end
    end
    db.affix = cfg
    LayoutStrip()
end

local affixListener = CreateFrame("Frame")
affixListener:RegisterEvent("CHAT_MSG_ADDON")
affixListener:SetScript("OnEvent", function(self, event, a1, a2)
    if a1 ~= ADDON_PIPE_PREFIX then return end
    local msg = a2
    if not msg then return end

    -- UMV:<wireKey>:<voKey> -- this affix's voice line.
    --
    -- Rides its own message rather than a sixth UMG field because the card is
    -- REFUSED whole above 240 bytes (mythic_affix_grammar.cpp WireCard), so
    -- widening it would have silently dropped the most verbose affixes off the
    -- strip. Sent in the same preamble as the cards, before UMI/UMA, so the key is
    -- known by the time the announcement fires.
    --
    -- ⚠ Stored in the session-local VO table and nowhere else -- see the warning at
    --   its declaration. The wireKey is positional and does not survive a catalogue
    --   regeneration, so persisting this pairing would eventually play the wrong
    --   line for the wrong affix.
    --
    -- Unmatched (empty vo, old server, or a server that never sends it) simply
    -- means no entry, and PlayAffixVoice returns silently.
    local vkey, vpool = msg:match("^UMV:([^:]+):([^:]+)$")
    if vkey then
        VO[vkey] = vpool
        return
    end

    -- UMG:<key>:<spellId>:<ctrKey>:<name>:<description> -- a SELF-DESCRIBING affix.
    --
    -- ★★ WITHOUT THIS THE GENERATED AFFIXES ARE INVISIBLE. UncappedMythicAffix_SetActive
    --    drops every key it cannot find in AFFIX, and there are over two thousand
    --    generated affixes that cannot possibly be listed here by hand. The server
    --    sends a card for each one immediately BEFORE the UMA/UMI that names it, so
    --    by the time the list arrives the key resolves like any other.
    --
    -- ⚠ Registered, not merged into the hand-written entries: the fifteen bespoke
    --   affixes have better copy than anything derivable and must keep it, so a card
    --   never overwrites an existing key.
    local gkey, gspell, gctr, grest = msg:match("^UMG:([^:]+):(%d+):([^:]+):(.*)$")
    if gkey then
        -- Rewritten every time a card arrives, but ONLY over another generated
        -- entry. The description carries live numbers, so a cached card from an
        -- earlier run must not outlive a retune; the fifteen bespoke affixes have
        -- hand-written copy and voice lines that nothing derivable can improve on,
        -- and a card must never overwrite one of those.
        if (not AFFIX[gkey]) or AFFIX[gkey].generated then
            local isNew = not AFFIX[gkey]
            -- The name is up to the first colon; everything after it is the
            -- description, which may legitimately contain colons and percent signs.
            local gname, gdesc = grest:match("^([^:]*):(.*)$")
            if not gname then gname, gdesc = grest, "" end
            AFFIX[gkey] = {
                name    = gname,
                -- ⚠ The flying intro card shows the NAME and the TAG and nothing
                --   else -- desc and counter are only ever read from the strip
                --   tooltip. So the tag has to be what the affix DOES, not the
                --   name again: a card reading 'Trailing Vengeance' over
                --   '"Trailing Vengeance"' tells a player nothing in the ten
                --   seconds they have to read it. The bespoke fifteen put a
                --   flavour line here because they also have a voice line saying
                --   it; these do not.
                tag     = gdesc,
                desc    = gdesc,
                counter = COUNTERPLAY_COPY[gctr] or "Read the affix and react to it.",
                -- The minted spell id, not a texture path: the client already has
                -- that Spell.dbc row, so this is art for free and cannot go stale.
                iconID  = tonumber(gspell),
                sound   = nil,
                color   = GeneratedColour(gkey),
                generated = true,
            }
            -- ⚠ Only once, or ORDER grows without bound across a session.
            --
            --   [2026-09-05] The ORIGINAL reason given here -- "ORDER is walked on
            --   every SetActive ... and would let one affix claim several slots on
            --   the strip" -- IS NO LONGER TRUE: SetActive selects from the server's
            --   key list now, not from ORDER. The guard still matters, because ORDER
            --   is the catalogue the preview paths enumerate (`SetActive(ORDER, ...)`
            --   and the /mpa listings), and a duplicate there would show the same
            --   affix twice in a preview and re-announce it.
            if isNew then ORDER[#ORDER + 1] = gkey end
        end
        return
    end

    -- UMI:<freezeSeconds>:<key>,<key>,... -- run start. Sent once, when the server
    -- has just rooted the group; drives the countdown and the full intro sequence.
    local secs, ilist = msg:match("^UMI:(%d+):(.*)$")
    if secs then
        local keys = {}
        for k in ilist:gmatch("[^,]+") do keys[#keys + 1] = k end
        UncappedMythicAffix_RunIntro(keys, tonumber(secs))
        return
    end

    -- UMGO -- the freeze was lifted EARLY; the countdown is over now. [2026-12-11]
    --
    -- Sent only on a Descent floor, when somebody pulls during the countdown: the
    -- server starts the clock on the spot instead of failing the run (a failed
    -- floor cost a player four floors of haul -- see the anti-pull block in
    -- mythic_plus_all_mapscript.cpp). Without this the number would keep counting
    -- down a freeze that no longer exists. Moving introEnd to now lets the driver
    -- above show its ordinary GO! and hide itself; nothing else changes.
    if msg == "UMGO" then
        if introEnd then introEnd = GetTime() end
        return
    end

    -- UMA:<key>,<key>,... -- set the run's affix list WITHOUT announcing anything.
    --
    -- ★★★ [2026-09-05] THIS USED TO PASS `true` AND IT WAS THE RECONNECT BARK
    --   STORM. The delta guard inside SetActive compares against `active`, which
    --   is empty on a fresh load, so every affix read as new and the client
    --   replayed the ENTIRE set: 3 voice lines today, and 13 back-to-back barks
    --   over 37 seconds on a floor-11 Descent run, every time somebody's
    --   connection dropped. Full working in SetActive's own comment above.
    --
    -- ⚠ THIS IS NOT A JUDGEMENT CALL -- IT IS THE CONTRACT THE SERVER ALREADY
    --   STATES. UMA is the freezeSeconds == 0 form (mythic_plus.h:1870-1871) and
    --   its only emitter is the join/resume path, whose own comment at
    --   mythic_plus_all_mapscript.cpp:898-900 reads:
    --
    --       "Joining an in-progress run: populate the strip but do NOT freeze or
    --        replay the intro -- the run is already under way."
    --
    --   The server has always meant "populate, do not announce". The client was
    --   simply not honouring it. Verified 2026-09-05: SendRunAffixes has exactly
    --   three call sites and UMA has exactly one emitter -- the join path -- so
    --   nothing that is a genuinely NEW draw arrives here.
    --
    -- ★ Nothing is lost by the silence. The strip is still populated, so a player
    --   who joins or reconnects mid-run gets every icon and every tooltip, and
    --   clicking an icon replays that affix's announcement on demand -- which the
    --   settings page already tells them ("Click one to replay its announcement").
    --
    -- ⟹ A run START still announces: that is UMI, which routes to
    --   UncappedMythicAffix_RunIntro and is untouched. If a future depth
    --   transition needs to announce a newly-added floor affix, send it as UMI
    --   (it has a freeze to play into anyway). Do NOT re-arm the announcement
    --   here -- see the `announce` note on SetActive.
    local list = msg:match("^UMA:(.*)$")
    if list then
        local keys = {}
        for k in list:gmatch("[^,]+") do keys[#keys + 1] = k end
        UncappedMythicAffix_SetActive(keys, false)
        return
    end
end)

-- ---------------------------------------------------------------------------
-- Settings page
-- ---------------------------------------------------------------------------
if UncappedUI then
    local refreshers = {}
    local function track(w)
        refreshers[#refreshers + 1] = w.uncappedRefresh
        return w
    end

    local panel, L = UncappedUI.CreatePanel("Mythic+ Affixes",
        "The affix strip under the keystone HUD, and the announcement that introduces each one.")

    L:Header("Announcements")
    track(L:Check("Play the intro animation", function() return cfg.animate end,
        function(v) cfg.animate = v end))
    track(L:Check("Play voice lines", function() return cfg.sound end,
        function(v) cfg.sound = v end))
    L:Note("|cff808080Voice lines are Diablo III hero barks. They play on the sound-effects channel, so they follow that volume slider.|r", 32)

    L:Gap(6)
    L:Header("Strip")
    track(L:Check("Show the affix strip", function() return cfg.strip end,
        function(v) cfg.strip = v; LayoutStrip() end))
    L:Note("|cff808080Hover an icon for what the affix does and how to play against it. Click one to replay its announcement.|r", 32)

    L:Gap(6)
    L:Button("Preview all affixes", function()
        ShowHudForDemo()
        UncappedMythicAffix_SetActive(ORDER, false)
        UncappedMythicAffix_Preview()
    end, 200)
    L:Note("|cff808080Shows the HUD with every affix loaded and plays each intro in turn.|r", 28)

    UncappedMythicAffixPanel = panel
    function UncappedMythicAffixRefresh()
        for _, r in ipairs(refreshers) do r() end
    end
end

-- ---------------------------------------------------------------------------
-- Slash
-- ---------------------------------------------------------------------------
SLASH_UNCAPPEDMYTHICAFFIX1 = "/mplusaffix"
SLASH_UNCAPPEDMYTHICAFFIX2 = "/mpa"
SlashCmdList["UNCAPPEDMYTHICAFFIX"] = function(arg)
    arg = (arg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")

    -- The default demo simulates a REAL run start: three affixes drawn at random,
    -- the freeze countdown, and the intro sequence. Use `all` to audition every line.
    if arg == "" or arg == "intro" or arg == "demo" then
        local pool, pick = {}, {}
        for _, k in ipairs(ORDER) do pool[#pool + 1] = k end
        for _ = 1, MAX_ACTIVE do
            if #pool == 0 then break end
            pick[#pick + 1] = table.remove(pool, math.random(#pool))
        end
        UncappedMythicAffix_RunIntro(pick, 10)
        return
    end
    if arg == "all" then
        -- Audition every line. Deliberately does NOT touch the active set: SetActive
        -- caps at MAX_ACTIVE, so pushing 10 through it would silently drop 7. The
        -- announcements just queue, and the ones with no slot fly to the strip itself.
        ShowHudForDemo()
        for _, k in ipairs(ORDER) do UncappedMythicAffix_Announce(k, true) end
        return
    end
    if arg == "strip" then
        ShowHudForDemo()
        UncappedMythicAffix_SetActive(ORDER, false)
        DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+|r: strip loaded with all affixes -- hover them.")
        return
    end
    if arg == "clear" then
        UncappedMythicAffix_Clear()
        return
    end
    if arg == "list" then
        DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+ affixes|r:")
        for _, k in ipairs(ORDER) do
            local a = AFFIX[k]
            DEFAULT_CHAT_FRAME:AddMessage(string.format("  |cff%02x%02x%02x%s|r  (%s)  \"%s\"",
                a.color[1] * 255, a.color[2] * 255, a.color[3] * 255, a.name, k, a.tag))
        end
        return
    end
    -- Voice-line diagnostics. The whole point is that a wrong-but-well-formed voKey
    -- is SILENT and therefore invisible; this is what makes it visible. Prints what
    -- each active affix would play and what the last attempt actually did.
    if arg == "vo" then
        DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+ voice lines|r:")

        local n = 0
        for k in pairs(VO) do n = n + 1 end
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "  voice keys received this session: |cffffffff%d|r%s", n,
            n == 0 and "  |cff808080(none -- server sent no UMV; `vo` is probably still empty)|r" or ""))

        if #active == 0 then
            DEFAULT_CHAT_FRAME:AddMessage("  |cff808080no active affixes -- try /mpa intro first|r")
        end
        for _, k in ipairs(active) do
            local stem = ResolveVoiceStem(k)
            local rec = UncappedMythicVODebug.byKey[k]
            DEFAULT_CHAT_FRAME:AddMessage(string.format(
                "  |cffffffff%s|r  stem=|cff80ff80%s|r  last=|cff808080%s|r",
                k, tostring(stem), rec and rec.outcome or "not attempted yet"))
        end

        local last = UncappedMythicVODebug.last
        if last then
            DEFAULT_CHAT_FRAME:AddMessage(string.format(
                "  last attempt: %s -> %s (%s)",
                tostring(last.key), tostring(last.path), tostring(last.outcome)))
        end
        DEFAULT_CHAT_FRAME:AddMessage("  |cff808080\"no file at that path\" means `vo` and the shipped .wav names disagree.|r")
        return
    end

    if AFFIX[arg] then
        ShowHudForDemo()
        UncappedMythicAffix_Announce(arg, true)
        return
    end

    DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+|r: /mpa [intro | all | strip | clear | list | vo | <affix key>]")
    DEFAULT_CHAT_FRAME:AddMessage("  |cff808080intro|r = simulate a run start (3 random affixes + freeze countdown), |cff808080all|r = hear every line, |cff808080vo|r = voice-line diagnostics")
end

-- ===========================================================================
-- KEYSTONE MAP DRAW  (UMKD:)
-- ===========================================================================
--
-- The keystone binds you to ONE dungeon, drawn when you take the key. This shows
-- which one, BEFORE you travel -- which is the whole point of drawing at acquire
-- rather than at run start.
--
-- ★★ THIS IS A DIFFERENT SURFACE FROM THE AFFIX STRIP AND IS DELIBERATELY NOT ON IT.
--    The strip is run state: it lives under the keystone HUD, appears when a run
--    starts and describes what is happening to you right now. A held draw is
--    PRE-travel state -- you read it in a city, deciding whether to go -- and the HUD
--    it would have hung from is not even shown then. Its own small frame is the
--    honest shape.
--
-- ⚠⚠ THE FAILURE MODE IS THE DESIGN. There are THREE server states and they are not
--    two, so read this before changing anything here:
--
--      1. FEATURE OFF   -> the server sends NOTHING, ever. This frame is created
--                          hidden and nothing shows it, so the player sees no panel
--                          at all. Correct: MythicMapDraw is gated off and DrawAllows
--                          FAILS OPEN while it is, so there is no binding to describe
--                          and an empty "no map drawn" panel would announce a mechanic
--                          this realm does not currently have.
--      2. NO DRAW HELD  -> "UMKD:0". Hides the frame. This one has to be a message,
--                          because "send nothing" cannot take down a panel a previous
--                          draw put up.
--      3. DRAW HELD     -> the full form; show it.
--
--    ⟹ ABSENT, NEVER EMPTY. The frame must never render with a blank or placeholder
--      map, because DrawAllows fails open in states 1 and 2 -- so a visible-but-empty
--      panel would imply a binding the server is not enforcing, which is worse than
--      showing nothing.
--
-- ⚠ NOT PERSISTED, for the same reason the voice-key table is not: this is server
--   state with a server lifetime. It is re-sent on login, and a saved copy could
--   outlive the draw it describes and send a player confidently to a dungeon they are
--   no longer bound to.
local draw = { mapId = 0, wingKnown = true, secs = 0, label = "" }

local drawFrame = CreateFrame("Frame", "UncappedMythicDrawFrame", UIParent)
drawFrame:SetSize(230, 62)
drawFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
drawFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true, tileSize = 32, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
})
drawFrame:SetMovable(true)
drawFrame:EnableMouse(true)
drawFrame:RegisterForDrag("LeftButton")
drawFrame:SetScript("OnDragStart", drawFrame.StartMoving)
drawFrame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local _, _, _, x, y = self:GetPoint()
    db.drawPos = { x = x, y = y }
end)
-- ★ Created hidden and left that way. State 1 above depends on nothing ever showing
--   it, so there is no :Show() anywhere except RefreshDraw, which requires a mapId.
drawFrame:Hide()

drawFrame.title = drawFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
drawFrame.title:SetPoint("TOP", drawFrame, "TOP", 0, -8)
drawFrame.title:SetText("Your keystone is bound to")
drawFrame.title:SetTextColor(0.70, 0.65, 0.55)

drawFrame.where = drawFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
drawFrame.where:SetPoint("TOP", drawFrame.title, "BOTTOM", 0, -3)
drawFrame.where:SetTextColor(1.0, 0.82, 0.0)

drawFrame.note = drawFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
drawFrame.note:SetPoint("TOP", drawFrame.where, "BOTTOM", 0, -3)

local function RefreshDraw()
    if db.drawPos then
        drawFrame:ClearAllPoints()
        drawFrame:SetPoint("CENTER", UIParent, "CENTER", db.drawPos.x or 0, db.drawPos.y or 180)
    end

    -- States 1 and 2 both land here. Hiding is the whole behaviour; nothing is drawn
    -- and no placeholder text is left behind.
    if draw.mapId == 0 or not cfg.draw then
        drawFrame:Hide()
        return
    end

    drawFrame.where:SetText(draw.label)

    -- ★ SAY WHEN THE ANSWER IS INCOMPLETE RATHER THAN SHOWING TWO THIRDS OF ONE.
    --   Five maps are split into wings (Scarlet Monastery, Dire Maul, Maraudon,
    --   Stratholme, Blackrock Spire) and their wing names are bare -- "Graveyard",
    --   "Library", "Armory", "Cathedral". A player told only "Library" has not been
    --   told which building, and one told a map name with no wing has been given an
    --   answer that is missing the half that decides where they walk.
    --
    --   The server sets wingKnown = 0 for exactly that case, and this is the line
    --   that refuses to pretend otherwise.
    if not draw.wingKnown then
        drawFrame.note:SetText("|cffff8040Wing not yet fixed -- choose it on the keystone.|r")
    elseif draw.secs and draw.secs > 0 then
        drawFrame.note:SetText(string.format("|cff808080Complete it to draw another, or wait %d min.|r",
            math.ceil(draw.secs / 60)))
    else
        drawFrame.note:SetText("|cff808080Complete it to draw another.|r")
    end

    drawFrame:Show()
end

local drawListener = CreateFrame("Frame")
drawListener:RegisterEvent("CHAT_MSG_ADDON")
drawListener:SetScript("OnEvent", function(self, event, a1, a2)
    if a1 ~= ADDON_PIPE_PREFIX then return end
    local msg = a2
    if not msg then return end

    -- UMKD:0 -- the character holds no draw. Take the panel down.
    if msg == "UMKD:0" then
        draw.mapId, draw.wingKnown, draw.secs, draw.label = 0, true, 0, ""
        RefreshDraw()
        return
    end

    -- UMKD:<mapId>:<wingKnown>:<secondsUntilRedraw>:<label>
    -- The label is the tail: it is a DBC map name in the player's own locale and may
    -- contain spaces, hyphens and punctuation.
    local mid, known, secs, label = msg:match("^UMKD:(%d+):([01]):(%d+):(.+)$")
    if mid then
        draw.mapId     = tonumber(mid) or 0
        draw.wingKnown = (known == "1")
        draw.secs      = tonumber(secs) or 0
        draw.label     = label
        RefreshDraw()
        return
    end
end)

-- Its own settings page rather than a line on the affix page, for the same reason it
-- is its own frame: this is not affix state. ⚠ It also HAS to be declared here rather
-- than with the other two panels -- RefreshDraw is a local defined above, and a
-- callback written earlier in the file would capture nil.
if UncappedUI then
    local panel, L = UncappedUI.CreatePanel("Mythic+ Keystone Draw",
        "The dungeon your keystone is bound to, shown before you travel to it.")

    L:Header("Display")
    L:Check("Show the keystone draw panel", function() return cfg.draw end,
        function(v) cfg.draw = v; RefreshDraw() end)
    L:Note("|cff808080Drag the panel to move it. It appears only while you actually hold a draw, and stays hidden on realms where keystones are not bound to a dungeon.|r", 44)

    L:Gap(6)
    L:Button("Reset panel position", function()
        db.drawPos = nil
        drawFrame:ClearAllPoints()
        drawFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
    end, 200)

    UncappedMythicDrawPanel = panel
end

SLASH_UNCAPPEDMYTHICDRAW1 = "/mpdraw"
SlashCmdList["UNCAPPEDMYTHICDRAW"] = function()
    DEFAULT_CHAT_FRAME:AddMessage("|cffffcc00Uncapped Mythic+ keystone draw|r:")
    if draw.mapId == 0 then
        -- ⚠ Deliberately does NOT say "you hold no draw" -- states 1 and 2 are
        --   indistinguishable from here, and claiming the second would be a claim
        --   about a feature that may not be running at all.
        DEFAULT_CHAT_FRAME:AddMessage("  |cff808080no draw known -- either you hold none, or map draw is off on this realm.|r")
        return
    end
    DEFAULT_CHAT_FRAME:AddMessage(string.format("  map |cffffffff%d|r  %s", draw.mapId, draw.label))
    DEFAULT_CHAT_FRAME:AddMessage(string.format("  wing resolved: %s   redraw in: %d min",
        draw.wingKnown and "yes" or "|cffff8040NO|r", math.ceil((draw.secs or 0) / 60)))
end

-- ===========================================================================
-- [Custom][2026-09-15] Descent Bans.
--
-- kirei: "people are complaining about ulduar and other raids in descent. We are in
-- maintenance mode. So let people ban 3 dungeon or raids they don't want to run."
--
-- Server side is MythicMapDraw::BanMapForAccount/UnbanMapForAccount (see
-- mythic_mapdraw.h in mod-mythic-plus) -- this page only shows the 74 capable maps
-- with a checkbox each and talks the "MPB" wire protocol documented at the top of
-- mythic_plus_ban_comms.cpp. .mythic ban/unban/bans is the same feature with no
-- addon required.
--
-- ⚠ ACCOUNT-WIDE, and for a GROUP the account that matters is the LEADER's (owner
--   ruling) -- so a character's own ticks here can go dark mid-run if they are not
--   leading. That is server-side behaviour this page cannot see or change; it only
--   shows and edits the bans of the account it is running under.
--
-- Rows are built ONCE from the first reply and then only their checked state and
-- label are touched -- rebuilding 74 checkboxes from scratch on every toggle (the
-- naive mirror of the auto-sell list's pattern) would be needless churn for a list
-- that is static between restarts. Never patched locally beyond the click itself:
-- every accepted edit is answered with a fresh full list, exactly like auto-sell,
-- so a rejected ban (MPBERR:FULL) resyncs the checkbox back to what the server has.
-- ===========================================================================
if UncappedUI then
    local BAN_TRANSPORT = "REAGENTBANK"   -- client -> server (shared addon transport)
    local BASE_SLOTS = 3  -- fallback for a pre-milestone server
    local BAN_ROW_H = 22

    local function BanSend(body)
        if SendAddonMessage then
            SendAddonMessage(BAN_TRANSPORT, body, "WHISPER", UnitName("player"))
        end
    end

    local ban = {
        entries = {},    -- ordered {mapId, isRaid, banned, name}
        slots = BASE_SLOTS,
        pending = nil,   -- burst accumulator between MPBBEG and MPBEND
        rows = {},       -- reusable row frames, index 1..n
    }

    local panel, L = UncappedUI.CreatePanel("Descent Bans",
        "Exclude |cff3ce7ffdungeons|r and |cffff4040raids|r from random keystones and Descent floors "
        .. "across your account. In a group, the run owner's bans apply.")

    L:Header("Banned maps")
    local countFS = L:Note("|cff808080Loading...|r", 16)
    local progressFS = L:Note("", 18)
    L:Gap(6)
    local listTop = L.y

    local function BanGrow(rowCount)
        local host = panel.uncappedContent
        if not (host and host.uncappedIsScrollContent) then return end
        host:SetHeight(-listTop + (rowCount * BAN_ROW_H) + 24)
    end

    local function UsedCount()
        local used = 0
        for _, e in ipairs(ban.entries) do
            if e.banned then used = used + 1 end
        end
        return used
    end

    local function BanRow(i)
        local row = ban.rows[i]
        if row then return row end

        row = CreateFrame("CheckButton", nil, panel.uncappedContent, "UICheckButtonTemplate")
        row:SetPoint("TOPLEFT", panel.uncappedContent, "TOPLEFT", 16, listTop - (i - 1) * BAN_ROW_H)
        row:SetWidth(20)
        row:SetHeight(20)

        row.label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        row.label:SetPoint("LEFT", row, "RIGHT", 2, 0)
        row.label:SetJustifyH("LEFT")

        row:SetScript("OnClick", function(self)
            local entry = ban.entries[i]
            if not entry then return end

            if self:GetChecked() then
                if UsedCount() >= ban.slots then
                    self:SetChecked(false)
                    DEFAULT_CHAT_FRAME:AddMessage("|cffff4040[Descent Bans]|r You already have "
                        .. ban.slots .. " maps banned. Unban one first.")
                    return
                end
                BanSend("MPBBAN:" .. entry.mapId)
            else
                BanSend("MPBUNBAN:" .. entry.mapId)
            end
        end)

        ban.rows[i] = row
        return row
    end

    local function BanRedraw()
        local n = #ban.entries

        for i = 1, n do
            local entry = ban.entries[i]
            local row = BanRow(i)
            row.label:SetText((entry.isRaid and "|cffff4040" or "|cff3ce7ff") .. entry.name .. "|r")
            row:SetChecked(entry.banned)
            row:Show()
        end

        for i = n + 1, #ban.rows do
            ban.rows[i]:Hide()
        end

        countFS:SetText("|cffffd100Banned maps: " .. UsedCount() .. " of " .. ban.slots .. "|r")
        if ban.nextLevel then
            local best = ban.best > 0 and ("+" .. ban.best) or "None"
            local goal = ban.nextLevel == 0 and "All slots unlocked"
                or ("Next slot at +" .. ban.nextLevel .. " or higher in time")
            progressFS:SetText("Account best: |cffffffff" .. best .. "|r    |cffffd100" .. goal .. "|r")
        else
            progressFS:SetText("")
        end
        BanGrow(n)
    end

    local banComms = CreateFrame("Frame")
    banComms:RegisterEvent("CHAT_MSG_ADDON")
    banComms:SetScript("OnEvent", function(_, _, prefix, text)
        if prefix ~= ADDON_PIPE_PREFIX or not text then return end
        if text:sub(1, 3) ~= "MPB" then return end

        if text:sub(1, 6) == "MPBBEG" then
            local slots, best, nextLevel = text:match("^MPBBEG:%d+:(%d+):(%d+):(%d+)$")
            ban.pending = { entries = {}, slots = tonumber(slots) or BASE_SLOTS,
                best = tonumber(best), nextLevel = tonumber(nextLevel) }
            return
        end

        if text == "MPBEND" then
            if not ban.pending then return end
            ban.entries, ban.slots = ban.pending.entries, ban.pending.slots
            ban.best, ban.nextLevel = ban.pending.best, ban.pending.nextLevel
            ban.pending = nil
            table.sort(ban.entries, function(a, b) return a.name < b.name end)
            BanRedraw()
            return
        end

        local mapId, isRaid, isBanned, name = text:match("^MPBROW:(%d+):([01]):([01]):(.+)$")
        if mapId then
            if not ban.pending then return end
            table.insert(ban.pending.entries, {
                mapId = tonumber(mapId), isRaid = (isRaid == "1"), banned = (isBanned == "1"), name = name,
            })
            return
        end

        local errMap, code = text:match("^MPBERR:(%d+):(%a+)$")
        if errMap then
            DEFAULT_CHAT_FRAME:AddMessage("|cffff4040[Descent Bans]|r " .. (code == "FULL"
                and ("You already have " .. ban.slots .. " maps banned.") or "That map could not be banned.")
                .. " Resyncing...")
            BanSend("MPBGET")   -- the click that caused this was optimistic; pull the true state back
            return
        end
    end)

    -- Ask on login and every time the page is opened -- the same reasoning the
    -- auto-sell list gives: it is the only thing that keeps this honest when the
    -- account's bans were edited with .mythic ban/unban, or by another character.
    local banWaker = CreateFrame("Frame")
    banWaker:RegisterEvent("PLAYER_LOGIN")
    banWaker:SetScript("OnEvent", function() BanSend("MPBGET") end)
    panel:HookScript("OnShow", function() BanSend("MPBGET") end)

    UncappedMythicBanPanel = panel
end

SLASH_UNCAPPEDMYTHICBANS1 = "/mpbans"
SlashCmdList["UNCAPPEDMYTHICBANS"] = function()
    if UncappedMythicBanPanel and UncappedUI then
        UncappedUI.Open(UncappedMythicBanPanel)
    end
end

-- Veterinaerskolen. Native horse icons use separate caster GUIDs, so hover
-- any one for the combined damage taken and that horse's own remaining time.
do
    local id = 66381
    local originalName = GetSpellInfo(id)
    local function neigh(name, spell)
        return spell == id or (name and name == originalName)
    end
    local function describe(tip, unit, name, expires, spell)
        if not neigh(name, spell) then return end
        local stacks = 0
        for i = 1, 40 do
            local n, _, _, _, _, _, _, _, _, _, sid = UnitDebuff(unit, i)
            if not n then break end
            if neigh(n, sid) then stacks = stacks + 1 end
        end
        tip:ClearLines()
        tip:AddLine("Veterinærskolen på Christianshavn", 1, .82, 0)
        tip:AddLine("WEEEHEEHEEE!  +" .. (200 * math.max(1, stacks)) .. "% damage taken", 1, .35, .25)
        tip:AddLine("Each horse adds 200% for its own 10 seconds.", 1, 1, 1)
        if expires and expires > 0 then
            tip:AddLine(string.format("This neigh expires in %.1f s", math.max(0, expires - GetTime())), .8, .8, .8)
        end
        tip:Show()
    end
    hooksecurefunc(GameTooltip, "SetUnitDebuff", function(tip, unit, i, filter)
        local name, _, _, _, _, _, expires, _, _, _, spell = UnitDebuff(unit, i, filter)
        describe(tip, unit, name, expires, spell)
    end)
    if GameTooltip.SetUnitAura then
        hooksecurefunc(GameTooltip, "SetUnitAura", function(tip, unit, i, filter)
            local name, _, _, _, _, _, expires, _, _, _, spell = UnitAura(unit, i, filter)
            describe(tip, unit, name, expires, spell)
        end)
    end
end
