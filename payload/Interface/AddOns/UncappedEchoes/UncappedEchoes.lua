--[[ UncappedEchoes -- the lever and Boss Echoes. Client half of mod-boss-echoes.

     Every boss killed in a keystone spins the lever: three reels, each a spell and a
     rarity. The server rolls and applies the result; this addon only shows it, and sends
     requests to open, re-spin, wear and choose a talent tree. The protocol is at the top of
     modules/mod-boss-echoes/src/boss_echoes_comms.cpp and must be changed in both places.

     ★ The spin is shown twice on purpose. A small strip near the top of the screen plays
       the reels the moment the boss dies, whatever else is open, because a result nobody
       sees is not a reward. The window (/echoes) is where it can be held and re-spun.

     ★ No AnimationGroup anywhere in this suite; movement is OnUpdate on a frame that is
       always shown, because a hidden frame's OnUpdate does not run on this client. ]]

local ADDON = "UncappedEchoes"
local PIPE_PREFIX = "UNC"            -- server -> client
local SEND_PREFIX = "REAGENTBANK"    -- client -> server, always a whisper to self

local E = { cfg = { on = 1, slots = 3, capPerLevel = 50, respinMax = 5, permille = { 1, 3, 6, 10, 50 } },
            bonus = {}, owned = {}, load = { 0, 0, 0, dormant = 0 }, bossName = {}, bossTheme = {},
            spins = {}, queue = {}, viewIndex = 0, hold = { false, false, false }, slot = 1, tab = 1 }
_G.UncappedEchoes = E

local RARITY = {
    [0] = { name = "Common",    r = 0.72, g = 0.72, b = 0.72 },
    [1] = { name = "Uncommon",  r = 0.12, g = 1.00, b = 0.00 },
    [2] = { name = "Rare",      r = 0.00, g = 0.56, b = 1.00 },
    [3] = { name = "Epic",      r = 0.72, g = 0.33, b = 1.00 },
    [4] = { name = "Legendary", r = 1.00, g = 0.50, b = 0.00 },
    [5] = { name = "Artifact",  r = 0.90, g = 0.80, b = 0.50 },
}

local THEME = {
    [1] = "Sweeping", [2] = "Mark and Detonate", [3] = "Wildfire", [4] = "Concentration",
    [5] = "Lightning Rod", [6] = "Living Weapon", [7] = "Scatter", [8] = "Overkill",
    [9] = "Late Strike", [10] = "One Button", [11] = "Hazard", [12] = "Thrown Back",
    [13] = "The Dead Serve",
}

local ERRORS = {
    loading = "Your Echoes are still loading. Try again in a moment.",
    gone    = "That spin is too old to re-spin.",
    off     = "Re-spins are switched off right now.",
    max     = "That spin has been re-spun as many times as it can be.",
    nothing = "Nothing to re-spin: every reel is held.",
    anima   = "Not enough Anima for that re-spin.",
    slot    = "That slot is not available.",
    tree    = "Choose Auto or one of your three talent trees.",
    combat  = "You cannot change Echoes in combat.",
    notowned = "You have not unlocked that Echo.",
    parse   = "The server did not understand that request.",
}

local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"
local AUTO_ICON = "Interface\\Icons\\INV_Sword_04"
local SPIN_ICONS = {
    "Interface\\Icons\\Spell_Nature_Lightning", "Interface\\Icons\\Spell_Fire_FlameBolt",
    "Interface\\Icons\\Ability_Rogue_SinisterStrike", "Interface\\Icons\\Spell_Frost_FrostBolt02",
    "Interface\\Icons\\Spell_Shadow_ShadowBolt", "Interface\\Icons\\Ability_Warrior_Cleave",
    "Interface\\Icons\\Spell_Holy_HolySmite", "Interface\\Icons\\Ability_Hunter_SteadyShot",
    "Interface\\Icons\\Spell_Deathknight_DeathStrike", "Interface\\Icons\\Ability_Druid_Mangle2",
}

local BACKDROP = {
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local function Send(msg)
    SendAddonMessage(SEND_PREFIX, msg, "WHISPER", UnitName("player"))
end

local function Comma(n)
    local s = tostring(math.floor((n or 0) + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

local function Pct(permille)
    return string.format("%.1f%%", (permille or 0) / 10)
end

local function SpellName(id)
    if not id or id == 0 then return "Auto-attack" end
    return (GetSpellInfo(id)) or ("Spell " .. id)
end

local function SpellIcon(id)
    if not id or id == 0 then return AUTO_ICON end
    local _, _, icon = GetSpellInfo(id)
    return icon or QUESTION
end

local function Split(text, sep)
    local out = {}
    for piece in string.gmatch(text .. sep, "(.-)" .. sep) do out[#out + 1] = piece end
    return out
end

local function Print(text)
    DEFAULT_CHAT_FRAME:AddMessage("|cffc9a0ffEchoes:|r " .. text)
end

local function Sound(name, file)
    if UncappedEchoesDB and UncappedEchoesDB.sound == false then return end
    if file then PlaySoundFile(file) else PlaySound(name) end
end

local function SpinById(id)
    for i, s in ipairs(E.spins) do
        if s.id == id then return s, i end
    end
end

-- ---------------------------------------------------------------------------
-- One reel widget, used by both the strip and the window
-- ---------------------------------------------------------------------------
-- Players asked on day one whether a reel has to be collected. It does not, and the
-- tooltip says so in as many words: what landed is already on the character.
local function ReelTooltip(self)
    local reel = self.reel
    if not reel then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if reel.echo then
        GameTooltip:AddLine("Boss Echo", 0.90, 0.80, 0.50)
        GameTooltip:AddLine("Unlocked for your whole account. Nothing to collect.", 0.25, 1, 0.25, true)
        GameTooltip:AddLine("Wear it on the Echoes tab. A re-spin never touches this reel.", 1, 1, 1, true)
    else
        local q = RARITY[reel.result] or RARITY[0]
        GameTooltip:AddLine(SpellName(reel.spell), q.r, q.g, q.b)
        if reel.base < reel.result then
            local b = RARITY[reel.base] or RARITY[0]
            GameTooltip:AddLine("All three reels rolled " .. b.name .. ", so each one went up a step to "
                .. q.name .. ".", 1, 0.82, 0, true)
        end
        if reel.applied > 0 then
            GameTooltip:AddLine("+" .. Pct(reel.applied) .. " damage with this spell.", 1, 1, 1, true)
            GameTooltip:AddLine("Permanent on this character. Applies in keystones only.", 0.25, 1, 0.25, true)
        else
            GameTooltip:AddLine("This spell's bonus is at its ceiling, so the reel added nothing to it."
                .. (reel.anima > 0 and (" It paid " .. Comma(reel.anima) .. " Anima instead.") or ""), 1, 1, 1, true)
            GameTooltip:AddLine("Deeper keys raise the ceiling. See the Bonuses tab.", 0.7, 0.7, 0.7, true)
        end
        GameTooltip:AddLine("Only a re-spin without Hold ticked would swap this reel for a new roll.", 0.7, 0.7, 0.7, true)
    end
    GameTooltip:Show()
end

local function CreateReel(parent, size, withText)
    local f = CreateFrame("Frame", nil, parent)
    f:SetWidth(size + 12); f:SetHeight(size + 12)
    f:SetBackdrop(BACKDROP)
    f:SetBackdropColor(0.05, 0.04, 0.08, 0.92)

    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetWidth(size); f.icon:SetHeight(size)
    f.icon:SetPoint("CENTER")
    f.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    f.glow = f:CreateTexture(nil, "OVERLAY")
    f.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    f.glow:SetBlendMode("ADD")
    f.glow:SetWidth(size * 1.75); f.glow:SetHeight(size * 1.75)
    f.glow:SetPoint("CENTER")
    f.glow:Hide()

    if withText then
        f.name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.name:SetPoint("TOP", f, "BOTTOM", 0, -4)
        f.name:SetWidth(size + 70)
        f.rarity = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f.rarity:SetPoint("TOP", f.name, "BOTTOM", 0, -3)
        f.value = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.value:SetPoint("TOP", f.rarity, "BOTTOM", 0, -3)
        f.value:SetWidth(size + 80)
        f:EnableMouse(true)
        f:SetScript("OnEnter", ReelTooltip)
        f:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    return f
end

-- Show a reel's final result. `reel` is nil for an empty widget.
local function PaintReel(f, reel)
    f.reel = reel
    if not reel then
        f.icon:SetTexture(QUESTION)
        f.glow:Hide()
        f:SetBackdropBorderColor(0.4, 0.4, 0.4)
        if f.name then f.name:SetText(""); f.rarity:SetText(""); f.value:SetText("") end
        return
    end

    local q = RARITY[reel.result] or RARITY[0]
    f.icon:SetTexture(reel.echo and "Interface\\Icons\\Spell_Arcane_PrismaticCloak" or SpellIcon(reel.spell))
    f:SetBackdropBorderColor(q.r, q.g, q.b)
    f.glow:SetVertexColor(q.r, q.g, q.b)
    if reel.result >= 2 then f.glow:Show() else f.glow:Hide() end

    if f.name then
        f.name:SetText(reel.echo and "Boss Echo" or SpellName(reel.spell))
        -- TSP, 2026-12-18: three Commons that had stepped up showed as three plain
        -- Uncommons on different spells, and "three of a kind" read as a false alarm.
        -- A reel that was raised now shows what it rolled and what it became.
        if not reel.echo and reel.base < reel.result then
            local b = RARITY[reel.base] or RARITY[0]
            f.rarity:SetText(string.format("|cff%02x%02x%02x%s|r |cffffffff>|r %s",
                math.floor(b.r * 255), math.floor(b.g * 255), math.floor(b.b * 255), b.name, q.name))
        else
            f.rarity:SetText(q.name)
        end
        f.rarity:SetTextColor(q.r, q.g, q.b)
        if reel.echo then
            f.value:SetText("|cffe6cc80Echo unlocked|r")
        elseif reel.applied > 0 then
            f.value:SetText("+" .. Pct(reel.applied) .. " damage")
        elseif reel.anima > 0 then
            f.value:SetText("|cff9d9d9dAt its ceiling|r\n+" .. Comma(reel.anima) .. " Anima")
        else
            f.value:SetText("|cff9d9d9dAt its ceiling|r")
        end
    end
end

-- ---------------------------------------------------------------------------
-- The strip: plays every live spin, whatever else is on screen
-- ---------------------------------------------------------------------------
local strip
local driver = CreateFrame("Frame", nil, UIParent)
driver:SetWidth(1); driver:SetHeight(1)
driver:SetPoint("TOPLEFT")

local STOP_AT = { 0.7, 1.1, 1.5 }   -- seconds until each reel lands
local HOLD_FOR = 3.0                -- seconds the result stays up
local anim                          -- { spin, t, stopped = {}, speed }

local function BuildStrip()
    if strip then return end
    strip = CreateFrame("Frame", "UncappedEchoesStrip", UIParent)
    strip:SetWidth(250); strip:SetHeight(118)
    strip:SetPoint("TOP", UIParent, "TOP", 0, -150)
    strip:SetFrameStrata("HIGH")
    strip:SetBackdrop(BACKDROP)
    strip:SetBackdropColor(0.03, 0.02, 0.06, 0.88)
    strip:SetBackdropBorderColor(0.55, 0.42, 0.80)
    strip:EnableMouse(true)
    strip:SetScript("OnMouseUp", function() E.Toggle(true) end)
    strip:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("The lever", 0.90, 0.80, 0.50)
        GameTooltip:AddLine("Whatever lands here is added to your character for good, the moment the reels stop. Nothing to click.", 0.25, 1, 0.25, true)
        GameTooltip:AddLine("Click to open the lever window.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    strip:SetScript("OnLeave", function() GameTooltip:Hide() end)

    strip.title = strip:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    strip.title:SetPoint("TOP", 0, -8)
    strip.sub = strip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    strip.sub:SetPoint("BOTTOM", 0, 8)

    strip.reels = {}
    for i = 1, 3 do
        local r = CreateReel(strip, 44, false)
        r:SetPoint("CENTER", strip, "CENTER", (i - 2) * 66, -2)
        strip.reels[i] = r
    end
    strip:Hide()
end

local function Summary(spin)
    local parts = {}
    for i = 1, 3 do
        local r = spin.reels[i]
        local q = RARITY[r.result] or RARITY[0]
        local hex = string.format("|cff%02x%02x%02x", q.r * 255, q.g * 255, q.b * 255)
        if r.echo then
            parts[#parts + 1] = hex .. "Echo|r"
        elseif r.applied > 0 then
            parts[#parts + 1] = hex .. "+" .. Pct(r.applied) .. "|r"
        else
            parts[#parts + 1] = hex .. "ceiling|r"
        end
    end
    return table.concat(parts, "   ")
end

local function StartNext()
    local spin = table.remove(E.queue, 1)
    if not spin then
        anim = nil
        return
    end
    BuildStrip()
    -- A clear pays several spins at once: play the backlog quickly.
    -- A deep Descent floor pays its floor number in spins per boss, so a clear can
    -- queue dozens: those go by faster still, or the strip would run for a minute.
    local speed = (#E.queue >= 10) and 8 or (#E.queue >= 2) and 3 or 1
    anim = { spin = spin, t = 0, stopped = {}, speed = speed, tick = 0 }
    strip.title:SetText((E.bossName[spin.boss] or "Boss") .. "  |cffffffff+" .. spin.level .. "|r")
    strip.sub:SetText(spin.clear and "Clear bonus" or "")
    for i = 1, 3 do PaintReel(strip.reels[i], nil) end
    strip:SetAlpha(1)
    strip:Show()
end

local function LandReel(i)
    local spin = anim.spin
    local reel = spin.reels[i]
    PaintReel(strip.reels[i], reel)
    if reel.echo then
        Print("|cffe6cc80Echo of " .. (E.bossName[spin.boss] or "the boss") .. " unlocked|r for your whole account. Open /echoes to wear it.")
    end
    if reel.echo or reel.result >= 5 then
        Sound("RaidWarning")
        Sound(nil, "Sound\\Interface\\LevelUp2.wav")
    elseif reel.result == 4 then
        Sound("LEVELUP")
    elseif reel.result == 3 then
        Sound("QUESTCOMPLETED")
    else
        Sound("igMainMenuOptionCheckBoxOn")
    end
end

driver:SetScript("OnUpdate", function(_, elapsed)
    if not anim then
        if #E.queue > 0 then StartNext() end
        return
    end

    anim.t = anim.t + elapsed * anim.speed
    anim.tick = anim.tick + elapsed

    -- Reels still turning show a new icon about fifteen times a second.
    if anim.tick >= 0.065 then
        anim.tick = 0
        for i = 1, 3 do
            if not anim.stopped[i] then
                strip.reels[i].icon:SetTexture(SPIN_ICONS[math.random(#SPIN_ICONS)])
            end
        end
    end

    for i = 1, 3 do
        if not anim.stopped[i] and anim.t >= STOP_AT[i] then
            anim.stopped[i] = true
            LandReel(i)
            if i == 3 then
                strip.sub:SetText(Summary(anim.spin))
                if anim.spin.triple then
                    local b = RARITY[anim.spin.reels[1].base] or RARITY[0]
                    Print("All three reels rolled " .. b.name .. " (same rarity). Every reel went up one step.")
                end
                if E.window and E.window:IsShown() then E.Refresh() end
            end
        end
    end

    local done = STOP_AT[3] + HOLD_FOR
    if anim.t >= done then
        strip:Hide()
        StartNext()
    elseif anim.t >= done - 0.5 then
        strip:SetAlpha((done - anim.t) / 0.5)
    end
end)

local function Enqueue(spin)
    if not E.toldPassive then
        -- Once per session, in chat: the question every new player has about the lever.
        E.toldPassive = true
        Print("Lever bonuses are permanent and already on your character the moment the reels stop. Nothing to click. /echoes shows them all.")
    end
    if UncappedEchoesDB and UncappedEchoesDB.strip == false then
        -- Strip off: the result still has to reach the player, so it goes to chat.
        Print((E.bossName[spin.boss] or "Boss") .. " +" .. spin.level .. ":  " .. Summary(spin))
        for i = 1, 3 do
            if spin.reels[i].echo then
                Print("|cffe6cc80Echo of " .. (E.bossName[spin.boss] or "the boss") .. " unlocked|r for your whole account. Open /echoes to wear it.")
            end
        end
        return
    end
    E.queue[#E.queue + 1] = spin
end

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------
local WIN_W, WIN_H = 520, 430
local win, tabs, pages = nil, {}, {}

local function Button(parent, label, w, h)
    local kit = _G.UncappedUIKit
    if kit and kit.CreateButton then return kit.CreateButton(parent, label, w, h) end
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetWidth(w); b:SetHeight(h); b:SetText(label)
    return b
end

local function SetLabel(button, text)
    if button.text and button.text.SetText then button.text:SetText(text) else button:SetText(text) end
end

local function ShowTab(index)
    E.tab = index
    for i, page in ipairs(pages) do
        if i == index then page:Show() else page:Hide() end
    end
    local kit = _G.UncappedUIKit
    for i, b in ipairs(tabs) do
        if kit and kit.SetButtonActive then kit.SetButtonActive(b, i == index) end
    end
    E.Refresh()
end

-- ---- page 1: the lever ------------------------------------------------------
local function BuildLever(page)
    page.head = page:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    page.head:SetPoint("TOP", 0, -6)
    page.count = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    page.count:SetPoint("TOP", page.head, "BOTTOM", 0, -3)

    page.prev = Button(page, "<", 26, 20)
    page.prev:SetPoint("TOPLEFT", 8, -6)
    page.prev:SetScript("OnClick", function()
        if E.viewIndex > 1 then E.viewIndex = E.viewIndex - 1; E.hold = { false, false, false }; E.Refresh() end
    end)
    page.next = Button(page, ">", 26, 20)
    page.next:SetPoint("TOPRIGHT", -8, -6)
    page.next:SetScript("OnClick", function()
        if E.viewIndex < #E.spins then E.viewIndex = E.viewIndex + 1; E.hold = { false, false, false }; E.Refresh() end
    end)

    page.reels, page.holds = {}, {}
    for i = 1, 3 do
        local r = CreateReel(page, 64, true)
        r:SetPoint("TOP", page, "TOP", (i - 2) * 160, -52)
        page.reels[i] = r

        local cb = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
        cb:SetWidth(22); cb:SetHeight(22)
        cb:SetPoint("TOP", r, "BOTTOM", -18, -62)
        cb.label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        cb.label:SetPoint("LEFT", cb, "RIGHT", 0, 1)
        cb.label:SetText("Hold")
        cb:SetScript("OnClick", function(self)
            E.hold[i] = self:GetChecked() and true or false
            E.Refresh()
        end)
        cb:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Hold", 0.90, 0.80, 0.50)
            GameTooltip:AddLine("Only matters if you pay for a re-spin.", 1, 1, 1, true)
            GameTooltip:AddLine("Ticked: this reel stays exactly as it is.", 0.25, 1, 0.25, true)
            GameTooltip:AddLine("Not ticked: the re-spin throws this reel's bonus away and rolls a new spell and rarity in its place. The new one can be worse.", 1, 0.55, 0.25, true)
            GameTooltip:AddLine("Holding one reel costs nothing extra. Holding two doubles the price.", 1, 1, 1, true)
            GameTooltip:AddLine("You never need Hold to keep a bonus. If you do not re-spin, everything shown is already yours.", 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
        end)
        cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
        page.holds[i] = cb
    end

    page.respin = Button(page, "Re-spin", 220, 24)
    page.respin:SetPoint("BOTTOM", 0, 52)
    page.respin:HookScript("OnEnter", function(self)
        local spin = E.spins[E.viewIndex]
        if not spin then return end
        local held = 0
        for i = 1, 3 do
            if E.hold[i] then held = held + 1 end
        end
        local left = math.max((E.cfg.respinMax or 5) - (spin.respins or 0), 0)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Re-spin (optional)", 0.90, 0.80, 0.50)
        GameTooltip:AddLine("Pay Anima to roll this spin again.", 1, 1, 1, true)
        GameTooltip:AddLine("Reels with Hold ticked stay as they are.", 0.25, 1, 0.25, true)
        GameTooltip:AddLine("Every other reel loses its current bonus and gets a new roll, which can be better or worse.", 1, 0.55, 0.25, true)
        GameTooltip:AddLine("Price now: " .. Comma((spin.cost or 0) * math.max(held, 1))
            .. " Anima. It doubles after each re-spin of this spin.", 1, 1, 1, true)
        GameTooltip:AddLine("Re-spins left on this spin: " .. left .. " of " .. (E.cfg.respinMax or 5) .. ".", 1, 1, 1, true)
        GameTooltip:AddLine("Skip it and you lose nothing: the bonuses shown are already on your character.", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    page.respin:HookScript("OnLeave", function() GameTooltip:Hide() end)

    -- The one line that answers "do I have to do anything?", right above the button.
    page.owned = page:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    page.owned:SetPoint("BOTTOM", page.respin, "TOP", 0, 14)
    page.owned:SetWidth(WIN_W - 40)
    page.respin:SetScript("OnClick", function()
        local spin = E.spins[E.viewIndex]
        if not spin then return end
        local mask = 0
        for i = 1, 3 do
            if E.hold[i] then mask = mask + 2 ^ (i - 1) end
        end
        Send("ECHORESPIN:" .. spin.id .. ":" .. mask)
    end)

    page.hint = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    page.hint:SetPoint("BOTTOM", 0, 10)
    page.hint:SetWidth(WIN_W - 40)
    page.hint:SetTextColor(0.72, 0.72, 0.72)
    page.hint:SetText("Every keystone boss kill spins the lever. Three reels of the same rarity raise each one a step.\nGo deeper for more: Descent floor 2 spins twice per boss, floor 3 three times, and so on.\nHover a reel, Hold or Re-spin to see exactly what it does.")
end

local function RefreshLever(page)
    local spin = E.spins[E.viewIndex]
    if not spin then
        page.head:SetText("No spins yet")
        page.count:SetText("Kill a boss in a keystone.")
        for i = 1, 3 do PaintReel(page.reels[i], nil); page.holds[i]:Hide() end
        page.respin:Hide()
        page.owned:SetText("")
        return
    end

    local canRespin = spin.cost and spin.cost > 0

    page.head:SetText((E.bossName[spin.boss] or "Boss") .. "  |cffffffff+" .. spin.level .. "|r")
    page.count:SetText("Spin " .. E.viewIndex .. " of " .. #E.spins
        .. (spin.clear and "  (clear bonus)" or "")
        .. (spin.respins > 0 and ("  re-spun " .. spin.respins .. "x") or ""))

    local held = 0
    for i = 1, 3 do
        local reel = spin.reels[i]
        PaintReel(page.reels[i], reel)
        local cb = page.holds[i]
        if reel.echo or not canRespin then
            -- Nothing to hold against: an Echo reel is always kept, and a spin with no
            -- re-spins left cannot change at all.
            cb:Hide()
            E.hold[i] = false
        else
            cb:Show()
            cb:SetChecked(E.hold[i])
            if E.hold[i] then held = held + 1 end
        end
    end

    local yours = "|cff40ff40Already yours.|r Permanent bonuses apply in keystones only.\n"
    if canRespin then
        local cost = spin.cost * math.max(held, 1)
        local left = math.max((E.cfg.respinMax or 5) - (spin.respins or 0), 0)
        SetLabel(page.respin, "Re-spin for " .. Comma(cost) .. " Anima")
        page.respin:Show()
        page.owned:SetText(yours .. "Re-spinning is optional. Re-spins left on this spin: " .. left .. ".")
    else
        page.respin:Hide()
        page.owned:SetText(yours .. "This spin has no re-spins left.")
    end
end

-- ---- page 2: Echoes ---------------------------------------------------------
local ROWS = 7

local function TreeName(tab)
    if tab == 0 then return "Auto" end
    return GetTalentTabInfo(tab) or ("Tree " .. tab)
end

local function CurrentTree()
    if E.spec == 3 then return TreeName(2) .. " (Bear)" end
    return TreeName(E.spec + 1)
end

local function OwnedSorted()
    local list = {}
    for boss, e in pairs(E.owned) do list[#list + 1] = { boss = boss, e = e } end
    table.sort(list, function(a, b) return (a.e.name or "") < (b.e.name or "") end)
    return list
end

local function EchoStatus(boss, e)
    if e.on == 0 then return "Switched off for now." end
    for i = 1, 3 do
        if E.load[i] == boss then
            if bit.band(E.load.dormant or 0, 2 ^ (i - 1)) ~= 0 then
                return "Dormant. Check your spec and earlier slots for the same kind of Echo."
            end
            if not IsInInstance() or E.keyLevel == 0 then
                return "Equipped but inactive. Enter a keystone to use it."
            end
            if E.keyLevel then return "Active in this +" .. E.keyLevel .. " keystone.", true end
            return "Equipped. Works only in keystones."
        end
    end
    return "Equip this Echo to use it in keystones."
end

local function EchoTooltip(owner, boss)
    local e = E.owned[boss]
    if not e then return end
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Echo of " .. (e.name or "?"), 0.90, 0.80, 0.50)
    GameTooltip:AddLine((THEME[e.theme] or "Echo") .. "   Rank " .. (e.rank or 0), 0.8, 0.8, 0.8)
    if E.spec then GameTooltip:AddLine("Echo tree: " .. CurrentTree(), 0.65, 0.82, 1) end
    local status, active = EchoStatus(boss, e)
    if active then GameTooltip:AddLine(status, 0.25, 1, 0.25, true)
    else GameTooltip:AddLine(status, 1, 0.76, 0.35, true) end
    if e.text and e.text ~= "" then GameTooltip:AddLine(e.text, 1, 1, 1, true) end
    if e.theme == 9 then
        GameTooltip:AddLine("Look for the delayed hit under the original spell in the combat log.", 0.72, 0.72, 0.72, true)
    elseif e.theme == 7 then
        GameTooltip:AddLine("Requires Multicast. Look for the same spell hitting other enemies already in combat.", 0.72, 0.72, 0.72, true)
    end
    GameTooltip:Show()
end

local function BuildEchoes(page)
    page.slots = {}
    for i = 1, 3 do
        local b = CreateFrame("Button", nil, page)
        b:SetWidth(158); b:SetHeight(54)
        b:SetPoint("TOPLEFT", 8 + (i - 1) * 166, -6)
        b:SetBackdrop(BACKDROP)
        b:SetBackdropColor(0.05, 0.04, 0.08, 0.92)
        b.name = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        b.name:SetPoint("TOP", 0, -9); b.name:SetWidth(146)
        b.sub = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.sub:SetPoint("BOTTOM", 0, 9); b.sub:SetWidth(146)
        b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        b:SetScript("OnClick", function(_, mouse)
            E.slot = i
            if mouse == "RightButton" then Send("ECHOWEAR:" .. i .. ":0") end
            E.Refresh()
        end)
        b:SetScript("OnEnter", function(self) if (E.load[i] or 0) ~= 0 then EchoTooltip(self, E.load[i]) end end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        page.slots[i] = b
    end

    page.treeLabel = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    page.treeLabel:SetPoint("TOPLEFT", 10, -74)
    page.treeLabel:SetText("Echo tree")
    page.trees = {}
    for tab = 0, 3 do
        local b = Button(page, TreeName(tab), 101, 24)
        b:SetPoint("TOPLEFT", 76 + tab * 105, -67)
        b:SetScript("OnClick", function()
            if E.tree ~= nil and E.tree ~= tab then Send("ECHOTREE:" .. tab) end
        end)
        b:HookScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(tab == 0 and "Auto" or TreeName(tab), 0.90, 0.80, 0.50)
            if tab == 0 then
                GameTooltip:AddLine("Follow the talent tree with the most points.", 1, 1, 1, true)
            else
                GameTooltip:AddLine("Use this tree's effects for all Echoes on this character.", 1, 1, 1, true)
            end
            GameTooltip:AddLine("Change out of combat. Your talents and learned spells stay the same.", 0.8, 0.8, 0.8, true)
            GameTooltip:Show()
        end)
        b:HookScript("OnLeave", function() GameTooltip:Hide() end)
        page.trees[tab] = b
    end

    page.help = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    page.help:SetPoint("TOPLEFT", 10, -97)
    page.help:SetText("Keystones only. Pick a slot, then an Echo. Right-click a slot to clear it.")

    page.rows, page.offset = {}, 0
    for i = 1, ROWS do
        local r = CreateFrame("Button", nil, page)
        r:SetWidth(WIN_W - 36); r:SetHeight(30)
        r:SetPoint("TOPLEFT", 8, -115 - (i - 1) * 32)
        r:SetBackdrop(BACKDROP)
        r:SetBackdropColor(0.05, 0.04, 0.08, 0.80)
        r:SetBackdropBorderColor(0.35, 0.30, 0.45)
        r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        r.name:SetPoint("LEFT", 10, 0)
        r.info = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.info:SetPoint("RIGHT", -10, 0)
        r:SetScript("OnClick", function(self)
            if self.boss then Send("ECHOWEAR:" .. E.slot .. ":" .. self.boss) end
        end)
        r:SetScript("OnEnter", function(self) if self.boss then EchoTooltip(self, self.boss) end end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        page.rows[i] = r
    end

    page:EnableMouseWheel(true)
    page:SetScript("OnMouseWheel", function(self, delta)
        self.offset = math.max(0, self.offset - delta)
        E.Refresh()
    end)

    page.empty = page:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    page.empty:SetPoint("CENTER", 0, -30)
    page.empty:SetWidth(WIN_W - 80)
    page.empty:SetText("No Echoes yet. A reel that lands on Artifact unlocks the Echo of the boss you just killed, for every character on your account.")
end

local function RefreshEchoes(page)
    local kit = _G.UncappedUIKit
    for tab = 0, 3 do
        local b = page.trees[tab]
        if E.tree == nil then
            b:Hide() -- older servers do not advertise the selector
        else
            b:Show()
            if kit and kit.SetButtonActive then
                kit.SetButtonActive(b, E.tree == tab)
            else
                SetLabel(b, E.tree == tab and ("|cffffd100[" .. TreeName(tab) .. "]|r") or TreeName(tab))
            end
        end
    end
    if E.tree == nil then page.treeLabel:Hide() else page.treeLabel:Show() end
    for i = 1, 3 do
        local b = page.slots[i]
        local boss = E.load[i] or 0
        local e = boss ~= 0 and E.owned[boss] or nil
        local dormant = bit.band(E.load.dormant or 0, 2 ^ (i - 1)) ~= 0
        if i > (E.cfg.slots or 3) then
            b:Hide()
        else
            b:Show()
            if e then
                b.name:SetText((dormant and "|cff808080" or "|cffe6cc80") .. (e.name or "?") .. "|r")
                b.sub:SetText(dormant and "|cffff5555Dormant|r" or (THEME[e.theme] or ""))
            else
                b.name:SetText("|cff808080Empty|r")
                b.sub:SetText("Slot " .. i)
            end
            if E.slot == i then b:SetBackdropBorderColor(1.0, 0.82, 0.0) else b:SetBackdropBorderColor(0.4, 0.4, 0.4) end
        end
    end

    local list = OwnedSorted()
    page.offset = math.min(page.offset, math.max(0, #list - ROWS))
    if #list == 0 then page.empty:Show() else page.empty:Hide() end
    for i = 1, ROWS do
        local row = page.rows[i]
        local item = list[i + page.offset]
        if item then
            row.boss = item.boss
            row.name:SetText((item.e.on == 0 and "|cff808080" or "") .. (item.e.name or "?"))
            row.info:SetText((THEME[item.e.theme] or "") .. "   Rank " .. (item.e.rank or 0))
            row:Show()
        else
            row.boss = nil
            row:Hide()
        end
    end
end

-- ---- page 3: bonuses --------------------------------------------------------
local BROWS = 11

local function BuildBonuses(page)
    page.total = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    page.total:SetPoint("TOPLEFT", 10, -8)
    page.note = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    page.note:SetPoint("BOTTOMLEFT", 10, 8)
    page.note:SetWidth(WIN_W - 40); page.note:SetJustifyH("LEFT")

    page.rows, page.offset = {}, 0
    for i = 1, BROWS do
        local r = CreateFrame("Frame", nil, page)
        r:SetWidth(WIN_W - 36); r:SetHeight(24)
        r:SetPoint("TOPLEFT", 8, -30 - (i - 1) * 26)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetWidth(20); r.icon:SetHeight(20)
        r.icon:SetPoint("LEFT", 4, 0)
        r.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
        r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        r.name:SetPoint("LEFT", r.icon, "RIGHT", 8, 0)
        r.value = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        r.value:SetPoint("RIGHT", -10, 0)
        page.rows[i] = r
    end

    page:EnableMouseWheel(true)
    page:SetScript("OnMouseWheel", function(self, delta)
        self.offset = math.max(0, self.offset - delta)
        E.Refresh()
    end)
end

local function RefreshBonuses(page)
    local list = {}
    for spell, permille in pairs(E.bonus) do
        if permille > 0 then list[#list + 1] = { spell = spell, permille = permille } end
    end
    table.sort(list, function(a, b) return a.permille > b.permille end)

    page.total:SetText(#list == 0 and "No bonuses yet." or (#list .. " spells carry a lever bonus."))
    page.note:SetText("Bonuses work inside keystones. A spin from a +" .. 10 .. " key can raise a spell to +"
        .. Pct((E.cfg.capPerLevel or 50) * 10) .. "; deeper keys raise the ceiling by "
        .. Pct(E.cfg.capPerLevel or 50) .. " per level.")

    page.offset = math.min(page.offset, math.max(0, #list - BROWS))
    for i = 1, BROWS do
        local row = page.rows[i]
        local item = list[i + page.offset]
        if item then
            row.icon:SetTexture(SpellIcon(item.spell))
            row.name:SetText(SpellName(item.spell))
            row.value:SetText("+" .. Pct(item.permille))
            row:Show()
        else
            row:Hide()
        end
    end
end

-- ---- assembly ---------------------------------------------------------------
local function Build()
    if win then return end
    UncappedEchoesDB.window = UncappedEchoesDB.window or {}

    local kit = _G.UncappedUIKit
    if kit and kit.CreateWindow then
        win = kit.CreateWindow({ name = "UncappedEchoesWindow", title = "Boss Echoes", width = WIN_W, height = WIN_H,
            strata = "HIGH", db = UncappedEchoesDB.window })
    else
        win = CreateFrame("Frame", "UncappedEchoesWindow", UIParent)
        win:SetWidth(WIN_W); win:SetHeight(WIN_H)
        win:SetPoint("CENTER")
        win:SetBackdrop(BACKDROP)
        win:SetBackdropColor(0.04, 0.03, 0.07, 0.95)
        win:SetFrameStrata("HIGH")
        win:EnableMouse(true); win:SetMovable(true)
        win:RegisterForDrag("LeftButton")
        win:SetScript("OnDragStart", win.StartMoving)
        win:SetScript("OnDragStop", win.StopMovingOrSizing)
        local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        title:SetPoint("TOP", 0, -10); title:SetText("Boss Echoes")
        local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -4, -4)
        tinsert(UISpecialFrames, "UncappedEchoesWindow")
    end
    win:SetWidth(WIN_W); win:SetHeight(WIN_H)
    E.window = win

    local names = { "The Lever", "Echoes", "Bonuses" }
    local builders = { BuildLever, BuildEchoes, BuildBonuses }
    for i = 1, 3 do
        local b = Button(win, names[i], 110, 22)
        b:SetPoint("TOPLEFT", 18 + (i - 1) * 116, -34)
        b:SetScript("OnClick", function() ShowTab(i) end)
        tabs[i] = b

        local page = CreateFrame("Frame", nil, win)
        page:SetPoint("TOPLEFT", 10, -62)
        page:SetPoint("BOTTOMRIGHT", -10, 12)
        builders[i](page)
        pages[i] = page
    end

    win:Hide()
end

function E.Refresh()
    if not win or not win:IsShown() then return end
    if E.tab == 1 then RefreshLever(pages[1])
    elseif E.tab == 2 then RefreshEchoes(pages[2])
    else RefreshBonuses(pages[3]) end
end

function E.Toggle(forceShow)
    Build()
    if win:IsShown() and not forceShow then
        win:Hide()
        return
    end
    E.keyLevel = nil
    win:Show()
    Send("ECHOOPEN")
    ShowTab(E.tab)
end

-- ---------------------------------------------------------------------------
-- Protocol
-- ---------------------------------------------------------------------------
local staging    -- owned Echoes being rebuilt between ECHOOPEN and ECHOOWNEND

local function ParseSpin(body)
    local f = Split(body, ":")
    if #f < 7 then return end
    local flags = tonumber(f[4]) or 0
    local spin = { id = tonumber(f[1]) or 0, boss = tonumber(f[2]) or 0, level = tonumber(f[3]) or 0,
        live = bit.band(flags, 1) ~= 0, clear = bit.band(flags, 2) ~= 0, pity = bit.band(flags, 4) ~= 0,
        triple = bit.band(flags, 8) ~= 0, respun = bit.band(flags, 16) ~= 0,
        respins = tonumber(f[5]) or 0, cost = tonumber(f[6]) or 0, reels = {} }
    local reels = Split(f[7], ";")
    for i = 1, 3 do
        local r = Split(reels[i] or "", ",")
        spin.reels[i] = { spell = tonumber(r[1]) or 0, base = tonumber(r[2]) or 0, result = tonumber(r[3]) or 0,
            applied = tonumber(r[4]) or 0, anima = tonumber(r[5]) or 0, echo = (tonumber(r[6]) or 0) ~= 0 }
    end
    return spin
end

local function Handle(msg)
    local colon = string.find(msg, ":", 1, true)
    local cmd = colon and string.sub(msg, 1, colon - 1) or msg
    local body = colon and string.sub(msg, colon + 1) or ""

    if cmd == "ECHOSPIN" then
        local spin = ParseSpin(body)
        if not spin then return end
        local _, index = SpinById(spin.id)
        if index then
            E.spins[index] = spin
        else
            E.spins[#E.spins + 1] = spin
            while #E.spins > 10 do table.remove(E.spins, 1) end
            index = #E.spins
        end
        if spin.live then
            E.viewIndex = index
            E.hold = { false, false, false }
            Enqueue(spin)
        elseif E.viewIndex == 0 or E.viewIndex > #E.spins then
            E.viewIndex = #E.spins
        end
        E.Refresh()

    elseif cmd == "ECHOBOSS" then
        local boss, theme, name = string.match(body, "^(%d+):(%d+):(.*)$")
        if boss then
            E.bossName[tonumber(boss)] = name
            E.bossTheme[tonumber(boss)] = tonumber(theme)
        end

    elseif cmd == "ECHOBONCLR" then
        E.bonus = {}
    elseif cmd == "ECHOBON" then
        for spell, permille in string.gmatch(body, "(%d+),(%d+);") do
            local p = tonumber(permille)
            E.bonus[tonumber(spell)] = (p > 0) and p or nil
        end
        E.Refresh()
    elseif cmd == "ECHOBONEND" then
        staging = {}

    elseif cmd == "ECHOTREE" then
        local tree, spec = string.match(body, "^([0-3]):([0-3])$")
        if tree then
            E.tree, E.spec = tonumber(tree), tonumber(spec)
            staging = {}
        end
    elseif cmd == "ECHOOWN" then
        local boss, rank, theme, on, name = string.match(body, "^(%d+):(%d+):(%d+):(%d+):(.*)$")
        if boss then
            local rec = { rank = tonumber(rank), theme = tonumber(theme), on = tonumber(on), name = name }
            local prev = E.owned[tonumber(boss)]
            rec.text = prev and prev.text or ""
            E.owned[tonumber(boss)] = rec
            if staging then staging[tonumber(boss)] = true end
            -- No chat line here: this arrives BEFORE the spin that paid it, and saying so
            -- now would give the result away while the reels are still turning. The reel
            -- that lands on the Echo announces it (LandReel).
            if not staging then E.Refresh() end
        end
    elseif cmd == "ECHOTXT" then
        local boss, text = string.match(body, "^(%d+):(.*)$")
        if boss and E.owned[tonumber(boss)] then E.owned[tonumber(boss)].text = text end
    elseif cmd == "ECHOTX2" then
        -- The sentence did not fit one line; this is the next piece of it.
        local boss, text = string.match(body, "^(%d+):(.*)$")
        local rec = boss and E.owned[tonumber(boss)]
        if rec then rec.text = (rec.text or "") .. text end
    elseif cmd == "ECHOOWNEND" then
        -- A full list just ended: anything not in it is no longer owned.
        if staging then
            for boss in pairs(E.owned) do
                if not staging[boss] then E.owned[boss] = nil end
            end
            staging = nil
        end
        E.Refresh()

    elseif cmd == "ECHOKEY" then
        E.keyLevel = tonumber(body)
    elseif cmd == "ECHOLOAD" then
        local a, b, c, dormant = string.match(body, "^(%d+):(%d+):(%d+):(%d+)$")
        if a then
            E.load = { tonumber(a), tonumber(b), tonumber(c), dormant = tonumber(dormant) }
            E.Refresh()
        end

    elseif cmd == "ECHOCFG" then
        local on, slots, cap, respinMax, permille = string.match(body, "^(%d+):(%d+):(%d+):(%d+):(.*)$")
        if on then
            E.cfg.on, E.cfg.slots, E.cfg.capPerLevel, E.cfg.respinMax =
                tonumber(on), tonumber(slots), tonumber(cap), tonumber(respinMax)
            local p = Split(permille, ",")
            for i = 1, 5 do E.cfg.permille[i] = tonumber(p[i]) or E.cfg.permille[i] end
        end

    elseif cmd == "ECHOERR" then
        Print(ERRORS[body] or ("Request refused (" .. body .. ")."))
    end
end

-- ---------------------------------------------------------------------------
-- Events and slash commands
-- ---------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("CHAT_MSG_ADDON")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event, a1, a2)
    if event == "ADDON_LOADED" then
        if a1 == ADDON then
            UncappedEchoesDB = UncappedEchoesDB or {}
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        E.keyLevel = nil
    elseif a1 == PIPE_PREFIX and a2 then
        if string.sub(a2, 1, 4) == "ECHO" then
            Handle(a2)
        elseif a2 == "UMZ" or string.sub(a2, 1, 4) == "UMX:" then
            E.keyLevel = 0
        elseif string.sub(a2, 1, 4) == "UMS:" then
            E.keyLevel = tonumber(a2:match("^UMS:%d+:(%d+):"))
        end
    end
end)

SLASH_UNCAPPEDECHOES1 = "/echoes"
SLASH_UNCAPPEDECHOES2 = "/echo"
SLASH_UNCAPPEDECHOES3 = "/lever"
SlashCmdList["UNCAPPEDECHOES"] = function(arg)
    arg = string.lower(arg or "")
    UncappedEchoesDB = UncappedEchoesDB or {}
    if arg == "strip" then
        UncappedEchoesDB.strip = (UncappedEchoesDB.strip == false)
        Print("The spin strip is " .. (UncappedEchoesDB.strip == false and "off." or "on."))
    elseif arg == "sound" then
        UncappedEchoesDB.sound = (UncappedEchoesDB.sound == false)
        Print("Spin sounds are " .. (UncappedEchoesDB.sound == false and "off." or "on."))
    else
        E.Toggle()
    end
end
