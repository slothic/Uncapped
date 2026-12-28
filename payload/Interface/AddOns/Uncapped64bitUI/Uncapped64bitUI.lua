-- Uncapped64bitUI -- shows the server's REAL 64-bit numbers past the 32-bit client wall.
--
-- Shows the server's REAL health numbers (past the 32-bit client wall) on the
-- default unit frames, plus the power (mana/rage/energy/runic) numbers, with
-- Blizzard's own bar text suppressed so nothing flashes in behind ours.
--
-- Wire (server -> client over CHAT_MSG_ADDON, prefix UNC):
--   UHP:S:<realCur>:<realMax>                     -- the player themselves
--   UHP:T:<realCur>:<realMax>:<visMax>:<guidLow>  -- current target (may be a boss)
--   UHP:U:<guidLow>:<realCur>:<realMax>           -- a group member (party/raid)
--
-- Health is proxied on the wire (proxy% == real%), so we reconstruct real from
-- the native bar: real = (nativeCur/nativeMax) * realMax. Power is NOT proxied
-- (it still fits 32-bit), so those numbers are read straight from the client.
--
-- The 4th field of UHP:T was <stacks>, a retired mechanism pinned to 0 (it used to
-- carry a boss's banked HP-overflow phases; creatures hold a true 64-bit pool now).
-- ★ [#998] It now carries the target's guidLow instead. A UHP:T line previously
-- identified nobody, so one still in flight when the player switched target painted
-- the new target at the old one's scale -- and the visMax comparison that was meant
-- to catch that is pinned to exactly 2e9 for every unit above the proxy budget, so it
-- could never reject anything for the units it existed to protect. Same field count,
-- so an older addon build still parses the line and ignores the value as it always did.
--
-- Targeting is deliberately NOT gated on the feed arriving. Below
-- HEALTH_PROXY_BUDGET the client's own max-health field is the real number
-- rather than a proxy, so for ordinary targets the readout is derived locally on
-- the same frame the target changes and the push that follows merely confirms
-- it. Only saturated units (deep-keystone creatures) and other players actually
-- need the server, and those answer instantly on re-target from a session cache
-- of what we last saw.

local ADDON_NAME = "Uncapped64bitUI"

-- Addon-message prefix for the server->client pipe. Must match
-- ReagentBankChannelProtocol::ADDON_MESSAGE_PREFIX on the server.
local ADDON_PIPE_PREFIX = "UNC"

-- Must match Unit::HEALTH_PROXY_BUDGET on the server (Unit.h).
--
-- Below this figure the client's own max-health field is the REAL value, not a
-- proxy -- HealthProxyOf passes it through untouched. At or above it the field
-- is pinned to the budget and the true number only exists server-side. That
-- boundary is what lets the target readout answer instantly in the common case
-- without ever inventing a number in the uncommon one.
local HEALTH_PROXY_BUDGET = 2000000000

-- ⚠ A whole-file dev-realm gate lived here until 2026-07-23. It bailed out before
-- anything below, so the addon showed as enabled, loaded without error, registered
-- no slash commands and showed no real numbers -- with nothing anywhere to say why.
-- If a realm ever needs it dormant again, gate the individual feeds, not the file.

-- ---------------------------------------------------------------------------
-- Number formatting
-- ---------------------------------------------------------------------------
-- Truncated/abbreviated: 1234 -> 1.23K, 2.80M, 4.53B, 9.99T, 5.17Qa, 9.22Qi.
-- Shared by HP, damage and stat displays so everything reads the same way.
--
-- ★★ [audit 2026-08-22 NC-04] THIS MIRRORS FormatMagnitude IN UncappedCT.dll,
--    AND MUST KEEP DOING SO. The DLL rewrites the number the ENGINE draws over a
--    mob's body; this formats the same number everywhere Lua paints it --
--    scrolling combat text, the chat log, health bars, the character sheet.
--
--    They disagreed. The DLL had Qa and Qi and truncated to two decimals; this
--    stopped at T, printed no decimals there, and ROUNDED. So a 9.22e18 hit read
--    "9.22Qi" on the body floater and "9223231T" in the chat log AT THE SAME
--    INSTANT, and 1,999,999,999 read "1.99B" in one place and "2.00B" in the
--    other. One hit, two numbers, on screen together.
--
--    Truncated and not rounded for the DLL's reason: 999.999T reads as 999.99T
--    rather than 1000.00T. The fraction is dropped entirely when it is zero, so
--    a flat two billion is "2B" and not "2.00B".
--
--    The fraction is floor(n / (scale/100)) % 100 rather than a subtraction of
--    the whole part -- the same expression the DLL uses, so the two cannot drift
--    apart on a rounding edge. And `whole` is always under 1000 within its own
--    tier, which matters: this client's Lua is a 32-bit build, so
--    string.format("%d", 9.2e18) would not survive the trip.
local function Abbrev(n)
    n = tonumber(n) or 0
    if n < 0 then return "-" .. Abbrev(-n) end
    if n >= 1e39 then return string.format("%.2e", n) end

    local scale, suffix
    -- [2026-12-10] Tiers past Qi. Damage lost its per-hit ceiling and the wire band
    -- now reaches ~1e37 (see CT_DecodeBand), and creature health past the first
    -- doubling was already larger than a Qi tier could say. The DLL's
    -- FormatMagnitude carries the same ladder; keep the two in step.
    if     n >= 1e36 then scale, suffix = 1e36, "Ud"
    elseif n >= 1e33 then scale, suffix = 1e33, "Dc"
    elseif n >= 1e30 then scale, suffix = 1e30, "No"
    elseif n >= 1e27 then scale, suffix = 1e27, "Oc"
    elseif n >= 1e24 then scale, suffix = 1e24, "Sp"
    elseif n >= 1e21 then scale, suffix = 1e21, "Sx"
    elseif n >= 1e18 then scale, suffix = 1e18, "Qi"
    elseif n >= 1e15 then scale, suffix = 1e15, "Qa"
    elseif n >= 1e12 then scale, suffix = 1e12, "T"
    elseif n >= 1e9  then scale, suffix = 1e9,  "B"
    elseif n >= 1e6  then scale, suffix = 1e6,  "M"
    elseif n >= 1e3  then scale, suffix = 1e3,  "K"
    else return string.format("%d", math.floor(n)) end

    local whole = math.floor(n / scale)
    local frac  = math.floor(n / (scale / 100)) % 100
    if frac > 0 then
        return string.format("%d.%02d%s", whole, frac, suffix)
    end
    return string.format("%d%s", whole, suffix)
end

-- Forward declarations for the combat-text plumbing, which lives with the rest of
-- the combat text at the bottom of the file. PLAYER_ENTERING_WORLD has to push the
-- hide-under threshold up and re-assert which of the client's surfaces are ours, so
-- both need names that exist by then.
local CT_PushHideUnder
local CT_ApplyBlizzardSurfaces

-- Forward declarations for the config/options plumbing at the bottom of the file
-- (referenced by the ADDON_LOADED handler and slash commands above them).
local InitSavedVars
local ApplyStatusTextDefaults
local ApplyCameraZoomDefaults
local ApplyFloatingCombatTextRepair

-- ---------------------------------------------------------------------------
-- Bar text: wrap Blizzard's formatter instead of overlaying it.
-- ---------------------------------------------------------------------------
-- This used to build our own FontString over every bar, blank Blizzard's, and
-- re-hide it each time it tried to Show -- three mechanisms fighting the default
-- UI for the same pixels, all of which had to be re-applied whenever a frame was
-- created or recycled (hence the SuppressBlizzardText calls scattered through the
-- event handler).
--
-- Blizzard already repaints every unit-frame bar's text through a single
-- function, TextStatusBar_UpdateTextString, on exactly the events that change the
-- value. Post-hooking that and rewriting the digits in place gets the same result
-- with none of the fighting: Blizzard keeps ownership of layout, font, colour,
-- anchoring and the statusText CVar modes, and we substitute only the number.
--
-- Three things fall out of this for free:
--   * every bar Blizzard drives is covered -- target, focus, pet, raid, boss --
--     not just the six frames the old hardcoded UNITS table listed;
--   * third-party unit frames built on the stock template work too;
--   * the 10Hz driver goes away, because Blizzard's own event cadence is already
--     the right one (see the note where the driver used to be).
--
-- hooksecurefunc is a post-hook, so none of this taints the secure path.

-- The bar's unit token. Blizzard sets .unit on unit-frame bars in
-- UnitFrame_Initialize; fall back to the parent's unit for bars belonging to a
-- custom frame built from the same template.
local function BarUnit(bar)
    if bar.unit then return bar.unit end
    local p = bar.GetParent and bar:GetParent()
    return p and p.unit or nil
end

-- The FontString a bar paints its value into. Most bars carry it as .TextString,
-- but some only have the globally-named one the template creates ("<bar>Text"),
-- so both are tried -- the overlay code this replaced made the same allowance and
-- dropping it would silently skip those bars.
local function BarTextString(bar)
    local fs = bar.TextString
    if not fs and bar.GetName and bar:GetName() then
        fs = _G[bar:GetName() .. "Text"]
    end
    return fs
end

-- Is this the parent frame's HEALTH bar rather than its power bar? Both are
-- painted by the same formatter, but only health is proxied, so only health needs
-- substituting -- power still fits 32-bit and Blizzard's own text is correct.
local function IsHealthBar(bar)
    local p = bar.GetParent and bar:GetParent()
    if p then
        if p.healthbar == bar then return true end
        if p.manabar == bar then return false end
    end
    -- Custom frame: fall back on the name, which the stock template derives from
    -- the parent ("...HealthBar" / "...ManaBar").
    local n = bar.GetName and bar:GetName()
    return n ~= nil and n:find("HealthBar") ~= nil
end

-- ---------------------------------------------------------------------------
-- State fed by the server.
-- ---------------------------------------------------------------------------
local selfData   = nil   -- { max }
local selfDataAt = 0     -- GetTime() of the last UHP:S, for UncappedHPTrace

local targetData = nil   -- { max, visMax, guid }   [#998] guid replaced the retired stacks
local byGuid     = {}    -- [guidLow] = { max }   (group members)

-- [absorb] Remaining shield on the player and on the current target, from UABS.
--
-- Server-fed and not derivable here: 3.3.5a has no client API for remaining
-- absorb at all (UnitAura gives duration and stacks, never the amount), so
-- unlike health there is no "the client already knows" case -- if the feed is
-- silent, we genuinely do not know, and show nothing rather than guess.
local absorbSelf, absorbTarget = 0, 0

-- [spell tooltips] Server-computed damage per spell, keyed by spellId, plus the
-- set already asked about so a hover storm sends one request rather than one per
-- frame. Declared up here because the message handler (above the tooltip code)
-- writes into them. Both are wiped on a gear change -- see spellDmgWatcher.
local spellDmgCache = {}
local spellDmgAsked = {}

-- What we last knew about a unit's real HP, keyed by full GUID string.
--
-- The server's target feed is a push, so on a fresh target there is always a
-- window where we have nothing to draw -- which is what players experienced as
-- "targeting is laggy". Re-targeting something we have already seen this session
-- should never pay that cost twice, so the last known figures are kept here and
-- restored the moment the target changes.
--
-- Creature GUIDs are per-spawn and a boss's stack count moves during a fight, so
-- this is deliberately session-only (never saved) and wiped on a world change,
-- where every cached creature GUID is dead anyway.
local hpCacheByGuid  = {}
local hpCacheCount   = 0
local HP_CACHE_LIMIT = 500

local function WipeHpCache()
    hpCacheByGuid = {}
    hpCacheCount = 0
end

local function RememberTargetHp(d)
    local g = UnitGUID("target")
    if not g then return end

    -- A push that was in flight while the player switched target describes the
    -- PREVIOUS unit. Storing it under the current GUID would mean confidently
    -- painting one mob's numbers onto another, so require the visible max the
    -- server measured to match the unit actually under the cursor now.
    if UnitHealthMax("target") ~= d.visMax then return end

    if hpCacheByGuid[g] == nil then
        if hpCacheCount >= HP_CACHE_LIMIT then WipeHpCache() end
        hpCacheCount = hpCacheCount + 1
    end
    hpCacheByGuid[g] = d
end

-- The low 32 bits of a unit's GUID -- the same number the server sends in UHP:U.
--
-- ★ [audit 2026-08-22 AN-10] TAKE THE LAST EIGHT HEX DIGITS, NEVER ALL SIXTEEN.
-- This used to parse the whole 16-digit string. Lua 5.1's based tonumber is
-- strtoul, and unsigned long is 32 bits in this client's build, so ANY guid with
-- a non-zero high half came back saturated at 4294967295 -- one value, shared by
-- every such unit. Player guids happen to carry no high bits, which is the only
-- reason it never misfired; the assumption was stated in a comment and defended
-- by nothing. Slicing the last eight digits is what the server actually computes
-- (GetRawValue() & 0xFFFFFFFF), so the key this file derives and the key the server
-- derives now agree by construction instead of by luck.
--
-- ⚠ [AN-04] The sibling this used to be kept in step with, CT_Low, is gone with the
--   correction feed. If a second guid->key helper is ever written, it slices the last
--   eight hex digits, and this is the reason.
local function GuidLow(unit)
    local g = UnitGUID(unit)
    if not g then return nil end
    return tonumber(g:sub(-8), 16)
end

-- Unit tokens that can be showing another player from the UHP:U feed. Used to
-- turn a GUID-keyed update back into the frames that need repainting. Party
-- frames only: raid frames are not driven by the stock unit-frame formatter, so
-- there is nothing here for them to refresh.
-- [#1153] "pet" is here for the same reason the others are: a UHP:U line arrives
-- keyed by guid, and this list is how that guid is turned back into the frames
-- that need repainting. The substitution itself already worked for the pet --
-- HpInfoFor falls through to the byGuid lookup for any unit that is not "player"
-- or "target", and health bars register themselves per unit token -- so the pet
-- frame was only ever missing the DATA, plus this nudge to repaint on arrival
-- rather than waiting for Blizzard's next natural update.
--
-- Reported as "pet ui is bugged hp wont go past 2000m / target works but pet
-- doesn't": both frames read the same saturating 32-bit field, and the target
-- looked right only because the target feed told us the real number.
local GROUP_UNITS = { "party1", "party2", "party3", "party4", "target", "focus", "pet" }

-- The client's own max-health field, but ONLY when it is provably the real
-- number rather than a proxy.
--
-- HealthProxyOf returns the value UNCHANGED whenever the real max fits under
-- HEALTH_PROXY_BUDGET, and above it pins the visible max to exactly the budget.
-- So a visible max STRICTLY below the budget is not a proxy at all: it IS the
-- real figure, already here, the instant the unit exists -- which covers
-- essentially everything anyone meets outside a deep keystone.
--
-- "Strictly" carries weight. A visible max of exactly the budget is ambiguous:
-- it is either a unit whose real max happens to land there, or ANY saturated
-- unit whatsoever. That case is not trusted, and the feed answers instead.
--
-- This applies to PLAYERS too. An earlier version excluded them, believing player
-- health to be "proxied regardless of size". SetRealMaxHealth says otherwise --
-- below the budget it writes the real value into the proxy field verbatim, for
-- players exactly as for creatures. That mistaken exclusion is the whole reason
-- the server still had to send a line for every unsaturated player in the group.
local function NativeMaxIfExact(unit)
    local vmax = UnitHealthMax(unit)
    if vmax and vmax > 0 and vmax < HEALTH_PROXY_BUDGET then return vmax end
    return nil
end

-- Returns realMax, realCur, visMax. realCur is nil when the server has not sent one
-- (an older worldserver pinned the field to 0) -- RealHealthPair falls back to the
-- ratio reconstruction in that case, so an old server and a new addon still agree.
local function HpInfoFor(unit)
    if unit == "player" then
        local vmax = NativeMaxIfExact(unit)
        if vmax then return vmax, nil, nil end
        if selfData then return selfData.max, selfData.cur, nil end
    elseif unit == "target" then
        -- [#998] targetData.stacks is gone (the slot carries a guid now); the middle
        -- return now carries the real current health instead. [#1387]
        if targetData then return targetData.max, targetData.cur, targetData.visMax end
        -- Fallback: a group member we already have HP for (UHP:T can lag by a
        -- tick, and a far player only resolves once the server catches up).
        local low = GuidLow(unit)
        if low then
            local d = byGuid[low]
            if d then return d.max, d.cur, nil end
        end

        local vmax = NativeMaxIfExact(unit)
        if vmax then return vmax, nil, nil end
    else
        local low = GuidLow(unit)
        if low then
            local d = byGuid[low]
            if d then return d.max, d.cur, nil end
        end

        local vmax = NativeMaxIfExact(unit)
        if vmax then return vmax, nil, nil end
    end
    return nil
end

-- The real current/max pair for a unit, or nil when there is nothing to
-- substitute -- either the server has not answered yet, or (the common case) the
-- client's own field is already the real number because the unit sits below the
-- proxy budget. Returning nil is what lets Blizzard's own text stand unmodified.
local function RealHealthPair(unit)
    -- [audit 2026-08-22 AN-05] The <stacks> banked-HP-overflow branch that used
    -- to sit here has been removed. It was unreachable in production: the only
    -- producer of the field hardcodes a literal 0 (mythic_plus_worldscript.cpp),
    -- and UHP:S / UHP:U carry no stacks field at all -- creatures hold a true
    -- 64-bit pool now, which is what the header comment at the top of this file
    -- means by "retired". The field is still parsed and still ignored, so a line
    -- from an older worldserver is accepted rather than rejected; only /dev64's
    -- smoke line ever put a non-zero value in it.
    local rmax, rcur = HpInfoFor(unit)
    if not rmax then return nil end

    -- [HP bounce 2026-10-04] Fresh does not mean current: Indeity healed from
    -- 31% to full while a UHP:S only 0.2s old still said 31%. The former 1.5s
    -- timeout let that old number replace the live one on every repaint.
    -- Match the server sample to the live proxy before using its extra precision.
    -- This also rejects a delayed UHP:S immediately, regardless of arrival order.
    if unit == "player" then
        local nmax = UnitHealthMax(unit) or 0
        local ncur = UnitHealth(unit) or 0
        if nmax <= 0 then return nil end
        if nmax < HEALTH_PROXY_BUDGET then return ncur, nmax end
        if ncur <= 0 then return 0, rmax end
        if rcur and rcur > 0 and rmax >= HEALTH_PROXY_BUDGET then
            -- Same rounding and living-at-least-one clamp as HealthProxyOf.
            local proxy = math.max(1, math.min(nmax, math.floor(rcur / rmax * nmax + 0.5)))
            if proxy == ncur then return rcur, rmax end
        end
        return math.min(1, ncur / nmax) * rmax, rmax
    end

    --[[
      ★★★ [#1387] PREFER THE SERVER'S REAL CURRENT HEALTH OVER THE RATIO.

      The reconstruction below is exact in PERCENT and coarse in ABSOLUTE terms: it
      can only resolve realMax/2e9 real health per displayed point, and the proxy
      floors at 1, so the bottom bucket covers [0, realMax/2e9). On a keystone boss
      that is tens of millions of health rendered as "1" -- Baltharus was measured
      sitting at a displayed 1% with 33.6 BILLION health left. That is this report:
      "HP shows as either 1 or 100%", and "can be hit at 1 HP and not die".

      The ratio is KEPT as the fallback, and deliberately: a worldserver that still
      pins <realCur> to 0 sends nothing to prefer, and this addon must keep working
      against it rather than start showing zero health to everybody.
    ]]
    if rcur and rcur > 0 then
        return rcur, rmax
    end

    local nmax = UnitHealthMax(unit)
    local frac = (nmax > 0) and (UnitHealth(unit) / nmax) or 0
    return frac * rmax, rmax
end

-- Read-only diagnostic view of the SAME selection used by the text formatter.
-- The old accessor returned raw selfData even when the formatter rejected it,
-- so HPT called a stale cache a stale display. Keep raw feed values separately.
function Uncapped64bitUI_SelfHealth()
    local cur, max = RealHealthPair("player")
    if not cur then return nil end
    return cur, max, selfData and (GetTime() - selfDataAt) or 0,
        selfData and selfData.cur, selfData and selfData.max
end

-- Bars we have seen Blizzard paint, grouped by unit token, so a feed update can
-- ask for a repaint of exactly the bars that show that unit. Weak keys: a frame
-- that goes away (a raid frame on group change) must not be pinned here.
--
-- Populated from inside the hook rather than from a fixed list, so a bar we have
-- never painted -- and which therefore has nothing to refresh -- is never in it.
local barsByUnit = setmetatable({}, { __mode = "k" })

local function RememberBar(unit, bar)
    local t = barsByUnit[unit]
    if not t then
        t = setmetatable({}, { __mode = "k" })
        barsByUnit[unit] = t
    end
    t[bar] = true
end

-- Substitute the real number into a bar Blizzard has just painted. Bails out
-- (leaving Blizzard's text exactly as written) for power bars, for units we have
-- no real figure for, and when the bar is not showing text at all.
local function ApplyRealBarText(bar)
    if type(bar) ~= "table" then return end
    local fs = BarTextString(bar)
    if not fs then return end
    if not IsHealthBar(bar) then return end

    local unit = BarUnit(bar)
    if not unit or not UnitExists(unit) then return end
    RememberBar(unit, bar)

    -- Percentage display needs no substitution at all. The proxy is proportional
    -- (proxy% == real%), so the percentage Blizzard already wrote is correct at
    -- any scale -- it is only the absolute numbers that saturate. Leaving this
    -- mode alone also means a player who prefers percentages keeps exactly the
    -- stock UI, which the old always-on overlay took away from them.
    -- Mirrors TextStatusBar_UpdateTextString's own condition verbatim (see
    -- FrameXML/TextStatusBar.lua): a single boolean CVar, which any individual
    -- bar may override in either direction. There is no "both" mode on 3.3.5a --
    -- an earlier version of this checked a "statusTextDisplay" CVar for
    -- "PERCENT"/"BOTH", and no such CVar exists on this client, so the guard
    -- never once fired.
    if (GetCVarBool("statusTextPercentage") or bar.showPercentage) and not bar.showNumeric then
        return
    end

    -- Absorb shield, appended as "(+12.4B)".
    --
    -- Text rather than a filled overlay on the bar. A retail-style overlay reads
    -- better, but it means positioning a texture against a bar whose width, art
    -- and anchoring differ across every unit frame and every third-party addon --
    -- a lot of ways to end up with a stray rectangle on someone's screen. The
    -- text rides the substitution that is already proven to work everywhere.
    --
    -- Shown on the player and target only, because those are the only two the
    -- feed carries; a party frame with no shield figure simply omits it rather
    -- than implying zero.
    local shield = 0
    if unit == "player" then shield = absorbSelf
    elseif unit == "target" then shield = absorbTarget end

    local cur, max = RealHealthPair(unit)
    if not cur then
        -- No real-health substitution needed, but there may still be a shield
        -- worth showing -- append it to whatever Blizzard already wrote rather
        -- than dropping the information.
        if shield > 0 then
            local t = fs:GetText()
            if t and t ~= "" and not t:find("(+", 1, true) then
                fs:SetText(t .. "  |cff40c0ff(+" .. Abbrev(shield) .. ")|r")
            end
        end
        return
    end

    local text = Abbrev(cur) .. "  /  " .. Abbrev(max)
    if shield > 0 then
        text = text .. "  |cff40c0ff(+" .. Abbrev(shield) .. ")|r"
    end
    fs:SetText(text)
end

if type(TextStatusBar_UpdateTextString) == "function" then
    hooksecurefunc("TextStatusBar_UpdateTextString", ApplyRealBarText)
end

-- Ask Blizzard to repaint a unit's bars.
--
-- The hook above only fires when Blizzard itself decides to repaint -- damage
-- taken, target switched, power spent. A line arriving on the feed changes a
-- number Blizzard has no reason to know changed, so the feed has to poke it.
-- This is the replacement for the old 10Hz driver: instead of re-rendering
-- everything 10 times a second on the chance something moved, we repaint the
-- affected unit at the moment we learn it moved.
local function RefreshUnitBars(unit)
    local t = unit and barsByUnit[unit]
    if not t then return end
    if type(TextStatusBar_UpdateTextString) ~= "function" then return end
    for bar in pairs(t) do
        if BarTextString(bar) then TextStatusBar_UpdateTextString(bar) end
    end
end

-- ---------------------------------------------------------------------------
-- Uncapped character sheet (AllStats integration).
--
-- The AllStats addon paints the whole paperdoll stat panel using the stock
-- client APIs, which read 32-bit wire fields -- so once a stat is inflated past
-- ~2.1e9 they show a low, capped number when you press C. The server feeds us
-- the REAL values over the addon pipe (UALLA/UALLB); right after AllStats repaints
-- its panel we overwrite the affected lines with the real, truncated numbers.
-- The percentage lines (crit/dodge/parry/block) and mana regen already carry
-- real values (they live in float fields), so those we just truncate in place.
-- ---------------------------------------------------------------------------
local realStats = {}   -- latest values from UALL
local allPending = {}  -- buffered UALLA/UALLB halves until both have arrived

-- The value FontString for an AllStats row: StatFrameTemplate names it
-- "<frameName>StatText" (e.g. AllStatsFrameStat1 -> AllStatsFrameStat1StatText).
local function AllStatsFS(row)
    return _G["AllStatsFrameStat" .. row .. "StatText"]
end

local WHITE = "|cffffffff"
local function W(v) return WHITE .. Abbrev(v or 0) .. "|r" end

local function SetRow(row, text)
    local fs = AllStatsFS(row)
    if fs and text then fs:SetText(text) end
end

-- Truncate any large number already present in a row's text (for the real-but-
-- huge percentage / regen lines). Values under 100k are left untouched.
local function AbbrevRow(row)
    local fs = AllStatsFS(row)
    if not fs then return end
    local t = fs:GetText()
    if not t then return end
    fs:SetText((t:gsub("%d+%.?%d*", function(n)
        local v = tonumber(n)
        if v and v >= 100000 then return Abbrev(v) end
        return n
    end)))
end

local function ApplyAllStatsReal()
    local r = realStats
    if not r.str or not AllStatsFS("1") then return end   -- no feed yet / AllStats not loaded

    SetRow("1", W(r.str)); SetRow("2", W(r.agi)); SetRow("3", W(r.sta))
    SetRow("4", W(r.int)); SetRow("5", W(r.spi))

    SetRow("MeleePower", W(r.map))
    SetRow("MeleeDamage", WHITE .. Abbrev(r.mmin) .. " - " .. Abbrev(r.mmax) .. "|r")
    SetRow("MeleeExpert", W(r.exp))

    SetRow("RangePower", W(r.rap))
    if r.rmax and r.rmax > 0 then
        SetRow("RangeDamage", WHITE .. Abbrev(r.rmin) .. " - " .. Abbrev(r.rmax) .. "|r")
    end

    SetRow("SpellDamage", W(r.sp))
    SetRow("SpellHeal", W(r.heal))

    SetRow("Armor", W(r.armor))
    SetRow("Defense", W(r.def))

    -- [Haste->CritDamage] Haste no longer speeds anything on this realm; it grants
    -- crit damage. Repurpose the now-inert "Spell Haste" row into a Crit Damage
    -- readout: relabel it and show the haste-derived crit-damage percent.
    local hLabel = _G["AllStatsFrameStatSpellHasteLabel"]
    if hLabel then hLabel:SetText("Crit Damage") end
    if r.critdmg then SetRow("SpellHaste", WHITE .. "+" .. r.critdmg .. "%|r") end

    -- Real-but-huge derived lines: truncate the client's own value in place.
    AbbrevRow("MeleeCrit"); AbbrevRow("RangeCrit"); AbbrevRow("SpellCrit")
    AbbrevRow("Dodge"); AbbrevRow("Parry"); AbbrevRow("Block")
    AbbrevRow("SpellRegen")
end

-- Hook AllStats' PrintStats so our overwrite runs immediately after each repaint.
local allStatsHooked = false
local function EnsureAllStatsHook()
    if allStatsHooked or type(PrintStats) ~= "function" then return end
    hooksecurefunc("PrintStats", ApplyAllStatsReal)
    allStatsHooked = true
end

-- [deep-keystone] The UHP real* fields are a MANTISSA; the server appends a health
-- EXPONENT so effective HP == mantissa * 2^exponent. Past keystone ~+45 the mantissa
-- alone reads as a boss at a small fraction of its real health.
--
-- The exponent field is OPTIONAL on the wire: an older worldserver omits it, so every
-- pattern below matches ":?(%d*)" and this treats an empty capture as 0. That keeps one
-- addon build working against both server versions.
local function ApplyHpExponent(value, exponent)
    local e = tonumber(exponent)
    if not e or e <= 0 then return value end
    return value * (2 ^ e)
end

local function OnLine(msg)
    -- Spell tooltip damage, answering a USPELLDMG request. Cached until gear
    -- changes; no reply at all is a valid answer and leaves the tooltip bare.
    -- ★ [audit 2026-08-22 NC-14] THREE CAPTURES, THREE VARIABLES. The pattern
    --   always had three and only two were bound, so the top of the range was
    --   matched and then silently thrown away. The server happens to send
    --   min == max today (spell_tooltip_comms_playerscript.cpp writes `total`
    --   twice), so nothing was visibly lost -- but the moment it sends a real
    --   range the tooltip would have shown the low end and called it the answer.
    local dmgSpell, dmgMin, dmgMax = msg:match("^USPELLDMGR:(%d+):(%d+):(%d+)$")
    if dmgSpell then
        spellDmgCache[tonumber(dmgSpell)] = { tonumber(dmgMin), tonumber(dmgMax) }
        return
    end

    -- Absorb shields: one line carries both ends. "0:0" arrives once when the
    -- last shield expires, which is what clears the readout -- the server's dedup
    -- then goes quiet until something changes.
    local aSelf, aTarget = msg:match("^UABS:(%d+):(%d+)$")
    if aSelf then
        absorbSelf   = tonumber(aSelf)   or 0
        absorbTarget = tonumber(aTarget) or 0
        RefreshUnitBars("player")
        RefreshUnitBars("target")
        return
    end

    local sCur, sMax, sExp = msg:match("^UHP:S:(%d+):(%d+):?(%d*)$")
    if sMax then
        -- [#1387] cur is kept now. The server used to pin it to 0 and we rebuilt it
        -- from the native bar ratio; that reconstruction resolves to realMax/2e9 real
        -- HP per point, which on a scaled pool is millions.
        selfData = {
            max = ApplyHpExponent(tonumber(sMax), sExp),
            cur = ApplyHpExponent(tonumber(sCur), sExp),
        }
        selfDataAt = GetTime()
        RefreshUnitBars("player")
        return
    end

    -- Comprehensive real character-sheet stats (past the 32-bit wire wall).
    -- UALL now arrives as two halves (UALLA + UALLB).
    --
    -- Sixteen 64-bit fields is ~277 bytes at trillion scale, past the client's
    -- 255-byte addon-message cap -- it would have truncated silently on exactly
    -- the scaled characters this feed exists for. The halves are buffered and
    -- applied together, so a dropped or reordered one never paints a half-filled
    -- stat panel.
    local function ApplyRealStats(p)
        realStats = {
            str = p[1], agi = p[2], sta = p[3], int = p[4], spi = p[5],
            map = p[6], rap = p[7], sp = p[8], heal = p[9], armor = p[10],
            def = p[11], exp = p[12], mmin = p[13], mmax = p[14], rmin = p[15], rmax = p[16],
            critdmg = p[17],
        }
        EnsureAllStatsHook()
        if CharacterFrame and CharacterFrame:IsShown() then ApplyAllStatsReal() end
    end

    local function Tokens(body)
        local t = {}
        for tok in body:gmatch("[^:]+") do t[#t + 1] = tonumber(tok) or 0 end
        return t
    end

    local defense, expertise = msg:match("^UALLR:([^:]+):([^:]+)$")
    if defense then
        allPending.defRating, allPending.expRating = tonumber(defense), tonumber(expertise)
        return
    end

    local bodyA = msg:match("^UALLA:(.+)$")
    if bodyA then
        allPending.a = Tokens(bodyA)
        if allPending.b then
            local p = {}
            for i = 1, 8 do p[i] = allPending.a[i] end
            for i = 1, 9 do p[8 + i] = allPending.b[i] end
            ApplyRealStats(p)
        end
        return
    end

    local bodyB = msg:match("^UALLB:(.+)$")
    if bodyB then
        allPending.b = Tokens(bodyB)
        if allPending.a then
            local p = {}
            for i = 1, 8 do p[i] = allPending.a[i] end
            for i = 1, 9 do p[8 + i] = allPending.b[i] end
            ApplyRealStats(p)
        end
        return
    end

    -- [#998] The 4th field used to be a retired, ignored <stacks> slot; it now carries
    -- the guid of the unit this line describes. Same field count, so this parse is
    -- unchanged in shape -- only the meaning of a value we were already reading.
    local tCur, tMax, tVis, tGuid, tExp = msg:match("^UHP:T:(%d+):(%d+):(%d+):(%d+):?(%d*)$")
    if tMax then
        --[[
          ★★ [#998] REJECT A LINE THAT IS ABOUT SOMEBODY ELSE.

          This assignment used to be unconditional, and the two guards downstream that
          were meant to catch a mismatch both compare UnitHealthMax("target") to visMax.
          Above 2 billion the server pins visMax to exactly 2e9 for EVERY unit, so both
          comparisons become 2e9 == 2e9 and never reject anything -- for exactly the
          units they exist to protect.

          The visible result is the reported one: an in-flight line about a mob with
          865 trillion health lands after you have switched to one with 874 billion, and
          the new target's bar is painted at the old target's scale until the next pass
          corrects it. Switch back and it lurches the other way. It only ever happens
          above 2e9, because below that the exact value is used and no substitution
          occurs.

          A guid comparison cannot degenerate. If the line is not about the unit we are
          currently looking at, it is dropped -- the server re-sends on target change, so
          nothing is lost by ignoring a stale one.
        ]]
        local low = tonumber(tGuid)
        if low and low ~= 0 and GuidLow("target") and low ~= GuidLow("target") then
            return
        end

        -- [#1387] cur kept -- see the note on the UHP:S branch above.
        targetData = { max = ApplyHpExponent(tonumber(tMax), tExp), visMax = tonumber(tVis),
                       guid = low, cur = ApplyHpExponent(tonumber(tCur), tExp) }
        RememberTargetHp(targetData)
        RefreshUnitBars("target")
        return
    end

    local uLow, uCur, uMax, uExp = msg:match("^UHP:U:(%d+):(%d+):(%d+):?(%d*)$")
    if uMax then
        local low = tonumber(uLow)
        -- [#1387] cur kept -- see the note on the UHP:S branch above.
        byGuid[low] = { max = ApplyHpExponent(tonumber(uMax), uExp),
                        cur = ApplyHpExponent(tonumber(uCur), uExp) }

        -- Repaint whichever frames currently show that player. The feed is keyed
        -- by GUID, not by unit token, and the same character can be on several
        -- frames at once (party3 and target and focus), so every token that
        -- resolves to this GUID is refreshed rather than just the first.
        for _, u in ipairs(GROUP_UNITS) do
            if GuidLow(u) == low then RefreshUnitBars(u) end
        end
        return
    end
end

-- No chat filter is needed any more: every feed arrives over CHAT_MSG_ADDON,
-- which the client never renders. (The CHAT_MSG_CHANNEL protocol filter went
-- 2026-09-03 with the per-player channel transport it existed for.)

local function OnTargetChanged()
    -- Restore what we already know about this unit instead of blanking and
    -- waiting for the next push. A boss we have targeted before this fight comes
    -- back with its real (overflow-inclusive) figures immediately; anything we
    -- have not seen falls through to the creature path in HpInfoFor, which needs
    -- no server data at all.
    targetData = nil

    local g = UnitGUID("target")
    if g then
        local c = hpCacheByGuid[g]
        -- Only trust the cached entry if the unit still measures the same. A
        -- recycled GUID, or a mob rescaled by a different keystone level, must
        -- not inherit stale numbers.
        if c and UnitHealthMax("target") == c.visMax then
            targetData = c
        end
    end

    -- Repaint on this frame rather than waiting. Blizzard repaints the target
    -- bars on its own for the target switch, but it does so with whatever it
    -- knew before the line above restored our cached figures, so the substitution
    -- would otherwise land one repaint late.
    RefreshUnitBars("target")
end

-- ===========================================================================
-- BANNED / MAP-RESTRICTED EFFECT MARKERS ON ITEM TOOLTIPS  (report #456)
-- ===========================================================================
--
-- A 3.3.5a item tooltip is assembled by the CLIENT out of its own cached copy
-- of item_template. The server never composes that text and physically cannot
-- append a line to it -- which is why a player holding an item whose effect the
-- realm has switched off reads a perfectly normal proc line, tries to extract
-- it, and gets a bare refusal with nothing to read. That was #456.
--
-- So the server sends the SET OF ITEMS and we draw the line. Two sets, because
-- the realm has two different rulings and they must not read the same:
--
--   banItems[entry]        the effect cannot be extracted or soulbound off it
--   restrictItems[entry]   = mapId; the effect only functions on that map
--
-- ★ Item entries, not spell ids. All this hook has is a link. There is no way
-- to get from a rendered "Equip: Increases spell damage by 325" line back to
-- the spell that produced it, so the item id is the only key the two sides can
-- share. The server derives the sets by walking item_template once at startup.
--
-- Declared HERE, above the listener, so both the message handler below and the
-- tooltip hook much further down capture the same upvalues.
local banItems       = {}    -- [itemId] = true
local partialItems   = {}    -- [itemId] = true; banned, but only SOME of its effects (#788)
local restrictItems  = {}    -- [itemId] = mapId
local restrictMaps   = {}    -- [mapId]  = map name, sent by the server
local banFeedLoaded  = false
local banFeedAskedAt = 0

local BAN_PIPE_PREFIX = "REAGENTBANK"   -- client -> server half of the UNC pipe

local function RequestBanFeed()
    if type(SendAddonMessage) ~= "function" then return end
    -- Throttled: a realm running an older worldserver simply never answers, and
    -- a tooltip-driven retry must not turn that into a message every hover.
    local now = GetTime()
    if banFeedAskedAt > 0 and (now - banFeedAskedAt) < 60 then return end
    banFeedAskedAt = now
    pcall(SendAddonMessage, BAN_PIPE_PREFIX, "ICBAN", "WHISPER", UnitName("player"))
end

-- Fill a set from one chunked "a,b,c" payload. The server splits the list
-- across as many messages as it needs to stay under the 255-byte addon-message
-- cap, and every chunk is independent -- order does not matter and a lost one
-- costs exactly the items it carried, never the whole feed.
local function AbsorbBanChunk(payload, mapId)
    for id in payload:gmatch("(%d+)") do
        local n = tonumber(id)
        if n then
            if mapId then restrictItems[n] = mapId else banItems[n] = true end
        end
    end
end

local function OnBanLine(msg)
    local body = msg:match("^ICBAN:(.*)$")
    if body then AbsorbBanChunk(body); return true end

    -- [#788] A subset of the ICBAN entries: items where only SOME of the effects are
    -- banned. No pattern collision with the line above -- "^ICBAN:" needs the colon
    -- immediately, and this has a P there.
    local pBody = msg:match("^ICBANP:(.*)$")
    if pBody then
        for id in pBody:gmatch("(%d+)") do
            local n = tonumber(id)
            if n then partialItems[n] = true end
        end
        return true
    end

    if msg:find("^ICBANEND:") then
        banFeedLoaded = true
        return true
    end

    local mapId, mapName = msg:match("^ICBANM:(%d+):(.+)$")
    if mapId then
        restrictMaps[tonumber(mapId)] = mapName
        return true
    end

    local rMap, rBody = msg:match("^ICBANR:(%d+):(.*)$")
    if rMap then
        AbsorbBanChunk(rBody, tonumber(rMap))
        return true
    end

    if msg:find("^ICBANREND:") then return true end
    return false
end

local listener = CreateFrame("Frame")
listener:RegisterEvent("ADDON_LOADED")
listener:RegisterEvent("PLAYER_ENTERING_WORLD")
listener:RegisterEvent("PARTY_MEMBERS_CHANGED")
listener:RegisterEvent("CHAT_MSG_ADDON")
listener:RegisterEvent("PLAYER_TARGET_CHANGED")
listener:SetScript("OnEvent", function(self, event, a1, a2)
    if event == "ADDON_LOADED" then
        if a1 == ADDON_NAME then
            InitSavedVars()   -- SavedVariables are guaranteed present now
        end
        return
    end

    if event == "PLAYER_ENTERING_WORLD" then
        -- Late enough that the client's own CVar load has finished and will not
        -- overwrite us (see the note on ApplyStatusTextDefaults).
        if ApplyStatusTextDefaults then ApplyStatusTextDefaults() end
        if ApplyCameraZoomDefaults then ApplyCameraZoomDefaults() end
        -- [#926] Same timing requirement as the two above: the client's own CVar load
        -- must have finished, or it overwrites the repair on the way in.
        if ApplyFloatingCombatTextRepair then ApplyFloatingCombatTextRepair() end
    end

    if event == "PLAYER_ENTERING_WORLD" or event == "PARTY_MEMBERS_CHANGED" then
        -- Nothing to re-apply as frames come and go: the formatter hook is
        -- installed once on the shared function, so a bar created later is
        -- covered the first time Blizzard paints it.
        --
        -- Creature GUIDs do not survive a world change, and a fresh keystone can
        -- rescale the same mobs, so start the cache clean rather than carry
        -- entries that can only ever be wrong or dead.
        if event == "PLAYER_ENTERING_WORLD" then
            WipeHpCache()
            -- The ban sets are static realm data; ask once a session and keep
            -- them. The throttle in RequestBanFeed absorbs the repeat entries
            -- (every zone-in fires this event).
            if not banFeedLoaded then RequestBanFeed() end
        end
        return
    end

    if event == "PLAYER_TARGET_CHANGED" then
        OnTargetChanged()
        return
    end

    -- CHAT_MSG_ADDON is the only transport left: a1 = prefix, a2 = body. The
    -- client never renders it, so the protocol cannot leak into chat.
    if a1 ~= ADDON_PIPE_PREFIX then return end
    local msg = a2
    if not msg then return end

    -- ★★ EVERY PREFIX OnLine PARSES MUST BE LISTED HERE. This is the only real
    -- call site (the definition is above; /dev64 below injects test lines), so a
    -- prefix missing from this list is a feed that arrives, is dropped, and
    -- leaves no trace anywhere: the server keeps sending, the parse branch never
    -- runs, and nothing on either end ever reports a fault.
    --
    -- UABS: and USPELLDMGR: were both omitted, and both features were dead from
    -- the day they shipped -- the shield suffix on the unit-frame bars never
    -- rendered once, and "Approx. N with your stats" was requested, computed,
    -- replied and binned on every single hover.
    --
    -- ⚠ Adding a branch to OnLine? Add its prefix here IN THE SAME EDIT.
    if msg:find("^UHP:") or msg:find("^UALL")
        or msg:find("^UABS:") or msg:find("^USPELLDMGR:") then
        OnLine(msg)
    elseif msg:find("^ICBAN") then
        OnBanLine(msg)
    end
end)

-- Local smoke test (no server): /dev64
SLASH_DEVUNCAPPED641 = "/dev64"
SlashCmdList["DEVUNCAPPED64"] = function()
    OnLine("UHP:S:1500000000:1500000000")
    OnLine("UHP:T:87500000000:90000000000:1000000000:170")
    DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[DEV] Uncapped64|r: injected test numbers.")
end

-- ===========================================================================
-- COMBAT TEXT
--
-- ★★ THIS ADDON DOES NOT DRAW COMBAT TEXT, and has not since 2026-08-08. The last of
--    the machinery was deleted 2026-08-31 (audit AN-04, owner's ruling).
--
--    UncappedCT.dll draws the ENGINE body floaters and corrects them itself: it hooks
--    the one function every floater passes through, decodes the wire band, and renders
--    the true magnitude as K / M / B / T. Strictly better than anything Lua can reach
--    -- over the body rather than off to the side, one renderer to keep in step with
--    the wire format instead of two, and it covers floaters this addon never owned.
--    See NativeCT/src/UncappedCT.c and docs/design/NATIVE_COMBAT_TEXT.md.
--
--    What survives in this section, and why each piece has to:
--      * CT_DecodeBand           -- the wire-band decoder, shared with the chat tab
--      * CT_RewriteChatLine      -- nothing outside Lua can rewrite a chat line
--      * CT_ApplyBlizzardSurfaces-- keeps Blizzard's SCROLLING region switched off
--      * CT_PushHideUnder        -- /hideunder, pushed to the server AND to the DLL
--
--    ⚠ The eleven bundled display fonts under fonts/ are now referenced by NOTHING.
--      They are kept on disk deliberately (owner's call 2026-08-31) in case a later
--      UI wants one. Do not read their presence as evidence a font picker exists.
-- ===========================================================================

-- The one surviving tunable, and it is still a table rather than a bare local because
-- InitSavedVars, the exported UncappedFCT_* setters and the Dashboard's settings tab
-- all round-trip it through Uncapped64bitUIDB.fct.
--   minFloat - hide any hit below this value (0 = show all). Enforced SERVER-side for
--              spells, periodics and heals (the packet is never sent); by
--              UncappedCT.dll for melee, whose packet also plays the weapon swing.
local CFG_DEFAULTS = {
    minFloat = 0,
}
local Cfg = {}
for k, v in pairs(CFG_DEFAULTS) do Cfg[k] = v end

-- Parse a human-written threshold into a number: "500k", "2.5M", "1b", "750000".
--
-- The inverse of Abbrev, and it has to exist because nobody is going to type
-- 500000000000 into a box -- the whole UI speaks in K/M/B/T, so the input must
-- too. Forgiving about case, spaces and thousands separators; strict about
-- everything else, returning nil so a typo is REJECTED rather than silently
-- becoming a threshold that hides every number in the game.
local function ParseAbbrev(s)
    if type(s) == "number" then return s end
    if type(s) ~= "string" then return nil end
    s = s:gsub("%s+", ""):gsub(",", "")
    if s == "" then return 0 end
    local num, suf = s:match("^(%d+%.?%d*)([KkMmBbTt]?)$")
    if not num then return nil end
    local v = tonumber(num)
    if not v then return nil end
    return v * (({ k = 1e3, m = 1e6, b = 1e9, t = 1e12 })[suf:lower()] or 1)
end

local CT_BAND_BASE_MIN = 2145386496   -- WireMagnitude::BAND_BASE
local CT_BAND_BASE_MAX = 2147483647   -- INT32_MAX

-- ★ [audit 2026-08-22 AN-14] The digits every encoded value necessarily starts
-- with ("214" today), used as a PLAIN-find rejection gate on the chat rewriter.
--
-- Every chat line the client prints -- guild, whisper, say, the lot -- passes
-- through CT_RewriteChatLine, and its first test was a Lua PATTERN find for a
-- ten-digit run. That runs the pattern engine over the whole line every time. A
-- plain find is a memchr-style scan with no engine at all, and since the whole
-- point of the band is that it sits just under INT32_MAX, any line carrying an
-- encoded number MUST contain this substring. So ordinary chat is rejected for a
-- fraction of the old cost and the pattern test only sees the few lines that
-- could plausibly match.
--
-- Derived from the two bounds rather than written as a literal, so widening the
-- band can never silently turn this gate into a filter that drops real lines.
-- Computed once at load; nil (gate disabled) if the bounds ever share no prefix.
local CT_BAND_DIGIT_HINT
do
    local lo, hi = tostring(CT_BAND_BASE_MIN), tostring(CT_BAND_BASE_MAX)
    local n = 0
    while n < #lo and n < #hi and lo:byte(n + 1) == hi:byte(n + 1) do n = n + 1 end
    CT_BAND_DIGIT_HINT = (#lo == #hi and n > 0) and lo:sub(1, n) or nil
end

-- ---------------------------------------------------------------------------
-- Decoding the wire band
-- ---------------------------------------------------------------------------
-- A saturated hit does not arrive as a number; it arrives as a mini-float packed
-- into the low 21 bits above BAND_BASE (server side: WireMagnitude in
-- Damage64Log.h). 6-bit exponent, 15-bit mantissa with an implicit leading 1:
--
--     wire = BAND_BASE + (exponent * 32768) + mantissa
--     real = (mantissa + 32768) * 2^exponent
--
-- ★ THIS IS WHY THE SERVER'S CORRECTION FEED WAS DELETED, AND WHY THAT IS FINE.
--
--   The feed used to send one addon message per saturated hit carrying the true
--   figure. It had already stopped being able to fire: every caller pinned on the
--   ENCODED value, which lives in [2145386496, 2147483647], while the server's own
--   send gate needed a value clearing 2147483520 -- i.e. exponent 63, which Encode
--   never emits (it caps at 47). The two sides disagreed in the same direction: this
--   addon's match floor was 2147483008, ABOVE BAND_BASE, so it would have refused to
--   look up an encoded hit even if one had been sent. Both halves went 2026-08-31.
--
--   Re-opening the feed would have been the wrong repair anyway. It puts one
--   message on the wire per saturated hit, and a 250-mob AoE tick produces 250
--   of them -- exactly the flood the band encoding was invented to remove.
--   Decoding here costs nothing, works for every hit including ones no feed
--   would have been allowed to cover, and cannot be rate-limited away.
--
-- ⚠ PRECISION. ~4.5 significant digits, by construction. The melee packet writes
--   each sub-damage as float32 as well as uint32, and float32 near 2^31 can only
--   represent multiples of 256, so the low 8 bits of the code may be lost in
--   transit. The mantissa is laid out LOW precisely so that costs ~0.4% of the
--   displayed figure instead of corrupting the exponent. These numbers are drawn
--   abbreviated ("4.7T"), so the error is invisible at the size it applies to.
--
-- Exponents above 47 are refused here exactly as they are on the server: the
-- mantissa carries 16 bits, so 63 - 16 = 47 is the largest shift that cannot
-- overflow, and a foreign value that merely happens to land in the band must be
-- passed through untouched rather than mangled into nonsense.
local CT_MANTISSA_STEP = 32768        -- 1 << WireMagnitude::MANTISSA_BITS
local CT_MAX_EXPONENT  = 47           -- WireMagnitude::MAX_EXPONENT

-- ★ [2026-12-10] THE EXTENDED BAND -- exponent codes 48..62.
--
--   The classic band stops at 9.22e18. Once damage lost its per-hit ceiling that was
--   the last cap left: the hit landed in full and was drawn as "9.22Qi". Codes 48..62
--   were refused on both sides and never sent, so they carry it now:
--
--       code  = eeeeee ss mmmmmmmmmmmmm            6 + 2 + 13 bits
--       shift = 48 + (e - 48) * 4 + ss             48 .. 107
--       real  = (m + 8192) * 4 * 2^shift           reaches 2^123, ~1e37
--
--   Continuous with the classic band: (e=48, ss=0, m=0) is exactly 2^63. Code 63 is
--   still refused -- the engine's own saturated values land there. Mirrors
--   WireMagnitude::DecodeD (Damage64Log.h) and DecodeWireMagnitude (UncappedCT.c).
local CT_EXT_FIRST     = 48           -- WireMagnitude::EXT_FIRST_EXPONENT
local CT_EXT_LAST      = 62           -- WireMagnitude::EXT_LAST_EXPONENT
local CT_EXT_STEP      = 8192         -- 1 << WireMagnitude::EXT_MANTISSA_BITS

local function CT_DecodeBand(wire)
    if type(wire) ~= "number" then return nil end
    if wire < CT_BAND_BASE_MIN or wire > CT_BAND_BASE_MAX then return nil end

    local code     = wire - CT_BAND_BASE_MIN
    local exponent = math.floor(code / CT_MANTISSA_STEP)
    local low      = code - exponent * CT_MANTISSA_STEP

    if exponent <= CT_MAX_EXPONENT then
        return (low + CT_MANTISSA_STEP) * (2 ^ exponent)
    end
    if exponent > CT_EXT_LAST then return nil end

    local sub = math.floor(low / CT_EXT_STEP)
    local mantissa = (low - sub * CT_EXT_STEP) + CT_EXT_STEP
    return mantissa * 4 * (2 ^ (48 + (exponent - CT_EXT_FIRST) * 4 + sub))
end

-- Assigned to the forward-declared InitSavedVars; runs once at ADDON_LOADED, when
-- Uncapped64bitUIDB is guaranteed loaded. Pulls the saved threshold over the default
-- and, on a brand-new install only, turns nameplates on once.
--
-- ⚠ The nameplate default is NOT about combat text any more -- the engine draws the
--   numbers over the unit's body and does not read a nameplate. It stays because
--   several Uncapped surfaces still key off them and most players expect them on.
--   Defaulted once, never re-forced: players disliked having it re-asserted.
InitSavedVars = function()
    Uncapped64bitUIDB = Uncapped64bitUIDB or {}
    local db = Uncapped64bitUIDB
    db.fct = db.fct or {}
    for k in pairs(Cfg) do
        if db.fct[k] ~= nil then Cfg[k] = db.fct[k] end
    end
    if not db.initialized then
        db.initialized = true
        pcall(SetCVar, "nameplateShowEnemies", "1")
        pcall(SetCVar, "nameplateShowFriends", "1")
    end

    -- The status-text migration is NOT run here -- see ApplyStatusTextDefaults
    -- below, which PLAYER_ENTERING_WORLD drives instead.
end

-- ★★ A ONE-SHOT MIGRATION MUST VERIFY, NOT ASSUME. [audit 2026-08-22 AN-02]
--
-- pcall(SetCVar, ...) proves only that the call did not raise, and every migration below
-- is guarded by a SavedVariables flag that never runs again. An unverified write plus an
-- eagerly-set flag is therefore a repair that marks itself successful while doing nothing,
-- on every account, permanently. That is exactly what happened to the #926 floater repair
-- (three CVars this client does not have, flag set on the way IN, pcall's answer thrown
-- away), and to two earlier attempts at the status-text one -- which is why its flag is
-- already at version 3.
--
-- So: write it, READ IT BACK, and let the caller decide what to do with the answer. The
-- read-back is what catches the case pcall cannot -- a name the client does not know
-- (GetCVar returns nil) and a value the client refuses and quietly leaves alone.
--
-- ⚠ Placement is load-bearing: ApplyFloatingCombatTextRepair captures this as an upvalue,
--   so a definition BELOW the call site would silently resolve to a global nil.
local function SetCVarVerified(name, want)
    if not pcall(SetCVar, name, want) then return false end
    local ok, got = pcall(GetCVar, name)
    if not ok or got == nil then return false end   -- no such CVar on this client
    return tostring(got) == tostring(want)
end


-- One-time status-text migration. Runs on PLAYER_ENTERING_WORLD, NOT ADDON_LOADED.
--
-- Bar text now rides on Blizzard's own status text rather than an overlay drawn
-- over it, so the text has to be switched on and in a numeric mode or there is
-- nothing for the hook to substitute into. Two things made earlier attempts at
-- this silently do nothing:
--
--   * Wrong CVar names. 3.3.5a has no single "statusText", and no
--     "statusTextDisplay" at all. Visibility is one CVar per frame type and
--     numeric-vs-percentage is a separate boolean. Every bad name was swallowed
--     by pcall, so there was no error to explain the non-effect. Names below are
--     taken from FrameXML/TextStatusBar.lua and InterfaceOptionsPanels.xml.
--   * Wrong timing. Setting them during ADDON_LOADED is too early -- the client
--     finishes loading its own saved CVars afterwards and overwrites them.
--
-- Flag is versioned because two earlier broken attempts already set flags of
-- their own on tester accounts; reusing a name would permanently skip exactly
-- the people who still need this to run.
ApplyStatusTextDefaults = function()
    local db = Uncapped64bitUIDB
    if not db or db.statusTextMigrated3 then return end
    db.statusTextMigrated3 = true

    for _, cv in ipairs({ "playerStatusText", "targetStatusText",
                          "partyStatusText", "petStatusText" }) do
        pcall(SetCVar, cv, "1")
    end
    pcall(SetCVar, "statusTextPercentage", "0")
end

-- One-time repair of the engine floater CVars (report #926, "Custom Battle text not
-- working -- the dmg numbers etc not working or showing at all").
--
-- ★★ THE ENGINE FLOATERS ARE THE ONLY RENDERER LEFT, SO ONE CVAR AT 0 IS A BLANK SCREEN.
--
-- This addon does not draw combat text (retired 2026-08-08, deleted 2026-08-31) and
-- CT_ApplyBlizzardSurfaces pins SHOW_COMBAT_TEXT to "0", so Blizzard's scrolling region is
-- off on purpose. Everything the player sees comes from UncappedCT.dll -- which detours
-- sub_7E6030, the world-text choke point, and therefore only ever rewrites a floater the
-- engine has ALREADY decided to emit. The decision is made upstream in sub_722340, which
-- reads CombatDamage / PetMeleeDamage / CombatHealing (NativeCT/notes/CLIENT_MAP.md:41-47,
-- :124-132). With one of those at 0 the engine emits nothing, the DLL has nothing to
-- correct, and the player has no combat numbers at all. That is exactly the report.
--
-- ⚠⚠ THE NAMES, AND THE MISTAKE THIS REPLACES. This client is 3.3.5a and has NO
--   floatingCombatText* CVars at all. The first attempt at this repair -- shipped
--   2026-08-18 as the answer to #926 -- set floatingCombatTextCombatDamage / ...Healing /
--   ...State, so it did nothing whatsoever. Those are the same three names the retired
--   DisableBlizzardFCT used, which means the premise the first attempt was written on --
--   "this addon turned them off, so it must turn them back on" -- was ALSO wrong: that
--   code never switched anything off either. Verified from the binary, not remembered:
--       grep -a -o -E "floatingCombatText[A-Za-z]*" Client\...\UncappedClient.dat
--   returns nothing, while CombatDamage / CombatHealing / PetMeleeDamage / PetSpellDamage
--   / CombatLogPeriodicSpells are all present with their description strings; and the
--   client's own options table -- Interface\FrameXML\InterfaceOptionsPanels.lua:1244-1247
--   -- names the same four as its Combat panel checkboxes. UncappedPerf.lua already had
--   them right. [audit 2026-08-22 AN-02 / NC-11]
--
-- ⚠ fctCombatState IS a real CVar on this client, and it is NOT the fix. It is the Lua
--   scrolling system's, not the engine's, and we pin that system off deliberately -- so
--   setting it either does nothing or drags back the second renderer 2026-08-08 removed.
--   Renaming the third name was the obvious move and it is the wrong one; it is DROPPED.
--   CombatLogPeriodicSpells is left alone too: a player with only that at 0 still sees
--   direct hits, so it is not the "nothing at all" case, and the /uperf checkbox does not
--   own it -- turning it on here would make the repair and the control disagree.
--
-- ★★ THE FLAG NOW RECORDS THE OUTCOME, NOT THE ATTEMPT, and that is the part worth
--   copying everywhere. Version 1 set its flag on the FIRST line and threw pcall's answer
--   away, so a repair that did nothing marked itself done on every account that logged in
--   -- and correcting the names alone would still have reached nobody. Each write is now
--   read back through SetCVarVerified, and the flag is set only once every one of them is
--   proven to have stuck. A repair that fails stays armed and tries again next login.
--
-- ⚠ The flag is versioned for the reason recorded on ApplyStatusTextDefaults: every
--   account that has logged in since 2026-08-18 already carries fctCVarRepaired1 from the
--   attempt that did nothing, so reusing that name would permanently skip precisely the
--   players who still have no numbers.
ApplyFloatingCombatTextRepair = function()
    local db = Uncapped64bitUIDB
    if not db or db.fctCVarRepaired2 then return end

    -- ★ A player who has actually used the /uperf checkbox has made this choice out loud.
    --   Record the repair as not-needed rather than leaving it armed to override them.
    if db.perf and db.perf.fctChoice then
        db.fctCVarRepaired2 = true
        return
    end

    -- The four the /uperf checkbox owns, so the repair and the control agree about what
    -- "damage numbers" means. PetSpellDamage has no checkbox anywhere in the stock client
    -- UI, which is exactly why it needs setting here.
    local GATES = { "CombatDamage", "CombatHealing", "PetMeleeDamage", "PetSpellDamage" }

    local changed, allTook = false, true
    for _, cv in ipairs(GATES) do
        local ok, before = pcall(GetCVar, cv)
        if ok and before == "0" then changed = true end
        if not SetCVarVerified(cv, "1") then allTook = false end
    end

    if not allTook then
        -- ⚠ DO NOT SET THE FLAG. This is the whole point of the rewrite: a repair that did
        --   not work must not claim it did. Count the failures so a later session finds
        --   evidence instead of silence -- version 1 left none.
        db.fctCVarRepairFailures = (db.fctCVarRepairFailures or 0) + 1
        -- Bounded on purpose. Retrying is right while it might yet work; retrying FOREVER
        -- would re-force these on every zone-in and take the choice away from a player who
        -- turned them off. Three logins covers a transient; after that we stop and SAY SO,
        -- because a silent give-up is how this bug survived a fix in the first place.
        if db.fctCVarRepairFailures >= 3 then
            db.fctCVarRepaired2 = true
            if DEFAULT_CHAT_FRAME then
                DEFAULT_CHAT_FRAME:AddMessage("|cffff4040[Uncapped]|r couldn't switch your combat "
                    .. "numbers back on -- this client refused the setting. Please report that, "
                    .. "and try Interface options -> Uncapped -> Performance in the meantime.")
            end
        end
        return
    end

    db.fctCVarRepaired2      = true
    db.fctCVarRepaired1      = nil   -- set by the attempt that did nothing; it means nothing
    db.fctCVarRepairFailures = nil

    if changed and DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r Your combat numbers were switched "
            .. "off in the client's own settings, so nothing was drawing them. Turned back on. "
            .. "If that was on purpose, the switch is Interface options -> Uncapped -> "
            .. "Performance -> \"Show damage numbers over enemies\".")
    end
end

-- Same shape and same reasoning as ApplyStatusTextDefaults directly above: driven by
-- PLAYER_ENTERING_WORLD rather than ADDON_LOADED, because the client finishes loading
-- its own saved CVars after ADDON_LOADED and would overwrite us; and gated on a
-- versioned SavedVariables flag, so a player who deliberately zooms back in keeps
-- their choice instead of having it re-forced on every login.
--
-- ★ WHY AN ADDON AND NOT A CLIENT PATCH: the ceiling is a CVar, not a compiled
--   constant, and the client's own options panel already exposes half of it.
--   Interface\FrameXML\InterfaceOptionsPanels.lua line 1440 -- extracted from
--   patch-enUS-3.MPQ with Launcher\tools\mpq\mpqlib.py, not remembered -- reads:
--       cameraDistanceMaxFactor = { text = "MAX_FOLLOW_DIST", minValue = 1, maxValue = 2, ... }
--   so 2.0 is the client's OWN maximum for the factor. Almost nobody has moved that
--   slider off its default of 1, which is why "let me zoom out further" reads as a
--   missing feature when half of it shipped with the game.
--
--   The other half is cameraDistanceMax, which the client registers with a default of
--   15.0 (the literal sits beside the CVar name in the client binary) and which has NO
--   slider at all -- there is no way for a player to raise it from the interface.
--   Effective maximum zoom is cameraDistanceMax x cameraDistanceMaxFactor.
--
-- ⚠ 50 IS A REQUEST, NOT A VERIFIED CEILING. The client keeps a registered range per
--   CVar ("Value out of range (%f - %f)" lives in the same string block in the binary)
--   and that upper bound was never proved. So the value is asked for and then READ
--   BACK: whatever the client actually granted is what gets recorded, and a refusal
--   degrades to "we kept the factor bump", never to a broken camera. Do NOT replace
--   this with a bare SetCVar and a remembered number -- that is precisely the mistake
--   the 777-versus-1277 farclip note exists to prevent.
ApplyCameraZoomDefaults = function()
    local db = Uncapped64bitUIDB
    if not db or db.cameraZoomMigrated1 then return end
    db.cameraZoomMigrated1 = true

    -- Factor first: 2.0 is proven from the client's own options panel, so if only one
    -- of the two takes, this is the one worth having.
    pcall(SetCVar, "cameraDistanceMaxFactor", "2")
    pcall(SetCVar, "cameraDistanceMax", "50")

    -- Record what the client actually accepted, so a later session can find out whether
    -- the 50 was honoured without having to guess at it again.
    local ok, granted = pcall(GetCVar, "cameraDistanceMax")
    db.cameraDistanceMaxGranted = ok and tonumber(granted) or nil
end

-- [audit 2026-08-22 AN-03] Commafy() and SCHOOL_COLOR were removed here. Both
-- were file-locals with no reader anywhere in the addon -- nothing outside the
-- file could ever have reached them. Commafy was also wrong above 1e15, where
-- tostring() (%.14g) emits scientific notation its comma loop cannot match, so
-- it would have printed "9.2233720368548e+18" untouched the first time a real
-- number reached it. Everything on screen goes through Abbrev(), which mirrors
-- the DLL's FormatMagnitude. If a grouped-digits format is ever wanted, write it
-- against that contract rather than restoring this.

-- ---------------------------------------------------------------------------
-- The combat log chat tab
-- ---------------------------------------------------------------------------
-- The one surface left to Lua, and the only one that needs it: a chat line is TEXT,
-- and nothing outside Lua can rewrite it. The floating numbers are the DLL's.
--
-- ★ [AN-04] The UCT correction feed and this addon's own floater renderer were
--   deleted 2026-08-31, and must not come back.
--
--   The feed was already dead in fact, not just in effect: every caller pinned on the
--   ENCODED wire value, which tops out below the server's own send gate, so nothing
--   could be sent -- and CT_MATCH_FLOOR sat ABOVE BAND_BASE, so this side would have
--   refused to look an encoded hit up even if one had arrived. Two halves that could
--   not meet. The band encoding replaced all of it: zero messages, no ordering
--   problem, no per-tick budget, and it covers a 250-target AoE tick at the same
--   cost as one hit. Do NOT re-open the feed to "improve" the chat tab -- that is one
--   addon message per saturated hit, which is the flood the band was invented to
--   remove. See docs/design/NATIVE_COMBAT_TEXT.md.
--
-- What this costs, stated plainly: a chat line names units, it does not carry their
-- GUIDs. But the magnitude now travels inside the number itself, so the rewrite needs
-- no keying at all -- it decodes what is written and puts it back. A line whose
-- number is not an encoding is left exactly as Blizzard wrote it.

local function CT_RewriteChatLine(msg)
    if type(msg) ~= "string" then return msg end

    -- Cheapest gate first: a PLAIN find (no pattern engine) for the digits every
    -- encoded value must begin with. See CT_BAND_DIGIT_HINT above -- on this
    -- realm the saturated band is the common case in the combat-log tab, so the
    -- ten-digit pattern test below was being paid on every guild line, whisper
    -- and emote to catch it. This rejects all of those first.
    if CT_BAND_DIGIT_HINT and not msg:find(CT_BAND_DIGIT_HINT, 1, true) then return msg end

    -- Second gate. Only a ten-digit run can possibly be a pinned combat number,
    -- so a line that merely mentions "214" costs one failed pattern find.
    if not msg:find("%d%d%d%d%d%d%d%d%d%d") then return msg end

    -- ⚠ NO CHEAP "IS THE CORRECTION QUEUE EMPTY" EARLY-OUT EXISTS ANY MORE, AND THAT
    --   IS NOT AN OVERSIGHT. There is no queue: the number carries its own magnitude
    --   in its low bits, so the only way to know whether a line is worth rewriting is
    --   to look at the digits. The two gates above are what pays for that.

    for numStr in msg:gmatch("%d+") do
        local n = tonumber(numStr)
        if n and n >= CT_BAND_BASE_MIN and n <= CT_BAND_BASE_MAX then
            -- The number is its own answer, or it is not ours. There is no second
            -- source to fall back to any more -- see the section header.
            local real = CT_DecodeBand(n)
            if real then
                -- Every occurrence of that digit run, not just the first: the
                -- same figure is repeated in the "(N overkill)" and "(N
                -- absorbed)" tails of the same line and they are the same hit.
                return (msg:gsub(numStr, Abbrev(real)))
            end
        end
    end

    return msg
end

-- Replace AddMessage on the frame rather than post-hooking it: hooksecurefunc
-- runs AFTER the call and cannot change what was printed, and there is nothing
-- secure about a chat frame to protect.
local function CT_HookChatFrame(frame)
    if type(frame) ~= "table" or frame.__uncappedCombatText then return end
    if type(frame.AddMessage) ~= "function" then return end
    frame.__uncappedCombatText = true

    local original = frame.AddMessage
    frame.AddMessage = function(self, message, ...)
        return original(self, CT_RewriteChatLine(message), ...)
    end
end

-- Every chat window, not just the combat-log tab. Players merge the combat log
-- into whichever window they like, and a hook that only covered ChatFrame2 would
-- quietly do nothing for most of them.
local function CT_InstallChatHooks()
    for i = 1, (NUM_CHAT_WINDOWS or 7) do
        CT_HookChatFrame(_G["ChatFrame" .. i])
    end
end

-- ---------------------------------------------------------------------------
-- Which of the client's combat-text surfaces are switched on
-- ---------------------------------------------------------------------------
CT_ApplyBlizzardSurfaces = function()
    -- The chat tab is still ours: it shows the same encoded number the floating
    -- text does, and nothing outside Lua rewrites chat.
    CT_InstallChatHooks()

    -- ⚠ THE ENGINE FLOATERS MUST BE LEFT ALONE.
    --
    --   This function used to force floatingCombatTextCombatDamage/Healing/State to
    --   "0", on the reasoning that engine floaters could only ever show the pinned
    --   value. That is now exactly backwards -- they are the ONLY renderer, corrected
    --   by UncappedCT.dll, so switching them off leaves a player with no floating
    --   numbers at all. (Those three names are Cataclysm-era and do nothing on this
    --   client anyway; the real gates are CombatDamage / CombatHealing /
    --   PetMeleeDamage / PetSpellDamage, owned by the /uperf checkbox and repaired by
    --   ApplyFloatingCombatTextRepair. See report #926, audit AN-02.)

    -- Blizzard's own scrolling region stays OFF. The DLL draws over the body; a
    -- scroll on the side would be the same hit reported twice, in two places, in
    -- two formats.
    if COMBAT_TEXT_TYPE_INFO then
        SHOW_COMBAT_TEXT = "0"
        if CombatText_UpdateDisplayedMessages then pcall(CombatText_UpdateDisplayedMessages) end
    end
end

-- ---------------------------------------------------------------------------
-- Pushing the hide-under threshold to the server
-- ---------------------------------------------------------------------------
-- The filtering itself now happens server-side: a spell, periodic or heal packet
-- under the threshold is not sent to this player at all. That is cheaper than
-- sending it for the client to discard, and unlike the old client-side test it
-- also silences combat text we do not own. (Melee stays client-side -- see the
-- note on /hideunder for why its packet cannot be withheld.)
--
-- Formatted with %.0f rather than %d ON PURPOSE. The client's Lua is a 32-bit
-- build, so string.format("%d", 5e12) wraps -- and on this realm a threshold in
-- the trillions is the ordinary case, not an edge one.
CT_PushHideUnder = function()
    local n = Cfg.minFloat or 0

    if type(SendAddonMessage) == "function" then
        pcall(SendAddonMessage, "REAGENTBANK", string.format("UHIDE:%.0f", n),
            "WHISPER", UnitName("player"))
    end

    -- ★ [#558 / #447] The DLL needs it too, and this is the only half that can
    -- filter MELEE.
    --
    -- The server drops spell, periodic and heal packets under the threshold
    -- before they are sent, but melee is exempt on purpose: its packet also
    -- drives the weapon-swing animation, so withholding it would stop characters
    -- swinging. That exemption was covered by this addon filtering melee itself
    -- -- right up until it stopped drawing floating combat text (2026-08-08) and
    -- UncappedCT.dll took over the engine's body floaters. The filter went with
    -- the renderer, so melee and pet auto-attacks have had none since.
    --
    -- Passed as a STRING for the same reason the UHIDE line above is formatted
    -- with %.0f: this client's Lua is a 32-bit build, and a threshold in the
    -- trillions is the ordinary case here rather than an edge one.
    --
    -- pcall'd and existence-checked because the DLL is optional -- a player
    -- running the stock exe has no such global, and must lose nothing but this.
    if type(UncappedCT_SetHideUnder) == "function" then
        pcall(UncappedCT_SetHideUnder, string.format("%.0f", n))
    end
end

local fctEv = CreateFrame("Frame")
fctEv:RegisterEvent("PLAYER_LOGIN")
fctEv:RegisterEvent("PLAYER_ENTERING_WORLD")
-- ★ [AN-04] COMBAT_LOG_EVENT_UNFILTERED IS NO LONGER REGISTERED AT ALL.
--   This was the only addon on the realm listening to it, and since 2026-08-08 every
--   handler returned on its first line. The frame now serves login and world-enter,
--   which is why the handler below takes no varargs.
fctEv:SetScript("OnEvent", function(self)
    -- Re-assert which combat-text surfaces are ours on every world-enter: the client
    -- reloads its own CVars behind us, and a UI reload drops the chat-frame hooks
    -- along with the frames they were installed on.
    CT_ApplyBlizzardSurfaces()

    -- The hide-under threshold lives client-side but is ENFORCED server-side, so
    -- it has to be re-sent whenever the session might be new to it: a fresh
    -- login, a zone change, a worldserver restart the client did not notice.
    -- Idempotent, and one message.
    CT_PushHideUnder()

    --[[ ★ ONE-TIME NOTICE, and it is not optional politeness.
         [audit 2026-08-22 NC-02, client half]

         The DLL-side filter compared the threshold against the ABBREVIATED label
         ("3.20B"), so it could not judge anything at or above a million -- which
         on this realm is every hit. Anyone who set a threshold weeks ago has been
         carrying a live setting that did nothing, and the build that fixes NC-02
         makes it bite for the first time. Being told beats rediscovering it as
         "my auto-attacks vanished and I don't know why".

         ⚠ SHIP THIS WITH THE DLL, NOT AFTER IT. Without the notice the fix takes
           numbers away from people who never asked again.

         Versioned flag, like statusTextMigrated3 above: reusing a name would
         permanently skip exactly the people who need to be told. Top-level on
         `db`, not under `db.fct`, so InitSavedVars' `for k in pairs(Cfg)` loop
         never touches it. ]]
    --[[ ★★ [#1165] THE FLAG WAS BURNED BEFORE THE DLL EVER SHIPPED. Two faults, and
         the first one alone would have made this warning reach NOBODY.

         1. `hideUnderFixNotice1` was set UNCONDITIONALLY, above the `m > 0` test --
            so every player who logged in since payload v66 (2026-08-24) consumed the
            flag whether or not they had a threshold set, i.e. whether or not there
            was anything to tell them. By the time the DLL was ready the entire
            population had already spent it.
         2. The DLL still has not shipped. The note above says "SHIP THIS WITH THE
            DLL, NOT AFTER IT", and NC-02 is one of thirteen NativeCT fixes still
            sitting at `built` -- the shipped UncappedCT-2026.08.21a.dll predates the
            whole 2026-08-22 audit. Verified by binary: the live DLL contains the old
            format string and none of the new one.

         Bumped to ...Notice2 for exactly the reason the note below already gives --
         reusing the name would permanently skip the people who need telling -- and
         the write is moved INSIDE the branch so only a player who actually sees the
         message spends their flag. ]]
    local db = Uncapped64bitUIDB
    if db and not db.hideUnderFixNotice2 then
        local m = Cfg.minFloat or 0
        if m > 0 then
            db.hideUnderFixNotice2 = true
            DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r your |cffffff00/hideunder|r "
                .. "threshold is " .. Abbrev(m) .. ", and it now hides auto-attacks too -- "
                .. "it had been failing on anything over a million. "
                .. "|cffffff00/hideunder 0|r shows everything again.")
        end
    end
end)

-- The one-time "you turned nameplates off" warning and its CVar poll lived here.
-- Both existed for the retired renderer -- it read a unit's screen position off its
-- nameplate, so losing nameplates cost you your outgoing numbers. The engine draws
-- over the body and does not care, so the warning was telling players something
-- that had stopped being true. /dev64font and /dev64dmg went with it: they tuned and
-- previewed the same renderer. [audit AN-04]
--
-- ⚠ This supersedes the AN-16 decline that kept npWatch's 0.5s poll alive "because
--   disarming it would silently delete the one-time nameplate warning". Correct at
--   the time; the warning itself is what is gone now, so the poll has nothing left
--   to back up. InitSavedVars still defaults nameplates ON for a fresh install.

-- ---------------------------------------------------------------------------
-- Stat panel hover repair. (Rationale on FixStatTooltips below.)
--
-- AllStats re-installs Blizzard's tooltip handlers on every repaint, so this has
-- to run after each one, not just once at load.
-- ---------------------------------------------------------------------------
local STAT_ROWS = {
    "1", "2", "3", "4", "5",
    "MeleeDamage", "MeleeSpeed", "MeleePower", "MeleeHit", "MeleeCrit", "MeleeExpert",
    "RangeDamage", "RangeSpeed", "RangePower", "RangeHit", "RangeCrit",
    "SpellDamage", "SpellHeal", "SpellHit", "SpellCrit", "SpellHaste", "SpellRegen",
    "Armor", "Defense", "Dodge", "Parry", "Block", "Resil",
}

-- Rows whose true value the server already sends in the UALL feed, with the
-- label to head the tooltip with. Only these can be stated truthfully; anything
-- not listed keeps whatever AllStats built.
local STAT_TOOLTIP_SOURCE = {
    ["1"]           = { key = "str",   label = STAT_STRENGTH  or "Strength"      },
    ["2"]           = { key = "agi",   label = STAT_AGILITY   or "Agility"       },
    ["3"]           = { key = "sta",   label = STAT_STAMINA   or "Stamina"       },
    ["4"]           = { key = "int",   label = STAT_INTELLECT or "Intellect"     },
    ["5"]           = { key = "spi",   label = STAT_SPIRIT    or "Spirit"        },
    ["MeleePower"]  = { key = "map",   label = MELEE_ATTACK_POWER  or "Attack Power" },
    ["RangePower"]  = { key = "rap",   label = RANGED_ATTACK_POWER or "Ranged Attack Power" },
    ["SpellDamage"] = { key = "sp",    label = "Spell Power"    },
    ["SpellHeal"]   = { key = "heal",  label = "Healing Power"  },
    ["Armor"]       = { key = "armor", label = ARMOR or "Armor" },
    ["Defense"]     = { key = "def",   label = DEFENSE or "Defense" },
    ["MeleeExpert"] = { key = "exp",   label = "Expertise"      },
}

-- Repair the stat-panel hover instead of deleting it.
--
-- This used to strip the tooltips outright: AllStats paints its rows with the
-- stock PaperDollFrame_Set* helpers, which also install Blizzard's tooltip
-- handlers, and those recompute from the 32-bit client fields. On a scaled
-- character the hover then flatly contradicted the row it was attached to --
-- Strength reading 3.45B in the panel while its tooltip claimed "Increases
-- Attack Power by -294967316", a plain int32 wrap.
--
-- Deleting them did stop the contradiction, but it also took away every stat
-- tooltip on the character sheet, permanently, for everyone. The panel itself is
-- repainted from the UALL feed and is correct -- so the same feed can supply the
-- hover, and the information comes back instead of going away.
--
-- Only rows the feed actually carries are rewritten. Blizzard's SECOND line
-- (tooltip2) is dropped for those rows rather than recomputed, because it states
-- a DERIVED effect ("increases attack power by N") whose formula is class- and
-- talent-specific. Replicating that here would create a second source of truth
-- that silently drifts from the server's. A true headline beats a plausible
-- guess, so the row states what the stat IS and stops there.
local function FixStatTooltips()
    local r = realStats
    for _, suffix in ipairs(STAT_ROWS) do
        local f = _G["AllStatsFrameStat" .. suffix]
        if f then
            local src = STAT_TOOLTIP_SOURCE[suffix]
            local v = src and r and r[src.key]
            if v then
                f.tooltip  = HIGHLIGHT_FONT_COLOR_CODE .. src.label .. " " .. Abbrev(v) .. FONT_COLOR_CODE_CLOSE
                f.tooltip2 = nil
            end
        end
    end
end

-- Hook PrintStats, NOT NewPaperDollFrame_UpdateStats.
--
-- AllStats_OnLoad does `PaperDollFrame_UpdateStats = NewPaperDollFrame_UpdateStats`,
-- which copies the function VALUE. Hooking the NewPaperDollFrame_UpdateStats global
-- afterwards therefore does nothing: every real call goes through the reference
-- captured at load and never sees the wrapper. AllStats.xml also calls PrintStats()
-- directly, a second path that would bypass it.
--
-- PrintStats is looked up globally at call time from both paths, so hooking it
-- catches every repaint.
local function InstallStatTooltipFixer()
    if type(PrintStats) ~= "function" then return false end
    hooksecurefunc("PrintStats", FixStatTooltips)
    return true
end

if not InstallStatTooltipFixer() then
    -- Load-order fallback: wait until AllStats is in, then hook.
    local waiter = CreateFrame("Frame")
    waiter:RegisterEvent("ADDON_LOADED")
    waiter:RegisterEvent("PLAYER_LOGIN")
    waiter:SetScript("OnEvent", function(self)
        if InstallStatTooltipFixer() then
            self:UnregisterAllEvents()
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Item tooltips (haste stat lines AND proc / equip-effect lines like Tempest
-- Keep's "chance to increase attack speed by N%") are handled by the unified
-- RewriteTooltipLines below, which also hooks OnTooltipSetItem. It substitutes
-- in place, so proc text keeps its "chance on hit..." context (a whole-line
-- rewrite would have destroyed it). See the spell / talent tooltip section.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Spell / talent tooltips: haste is Crit Damage now.
--
-- Rewrites POSITIVE haste on spell/talent tooltips into crit damage, on the
-- rendered text (real numbers): "attack and casting speed by 3%" -> "critical
-- strike damage by 3%" (1:1), and "haste rating by 340" -> "...by 0.34%" (/1000).
-- Slows (Curse of Tongues, Thunderclap: "reduces ... speed") and movement speed
-- are left untouched by the guard, so no debuff tooltip is mangled.
-- ---------------------------------------------------------------------------
local CDMG = "critical strike damage"
local function fmtCd(n)
    n = tonumber(n) or 0
    if n == math.floor(n) then return string.format("%d", n) end
    return string.format("%.2f", n)
end
-- ★ [audit 2026-08-22 AN-15] The guard finds are PLAIN finds (`, 1, true`) and
-- the substitution chain is split into a haste half and a speed half, each run
-- only when the line actually contains that word.
--
-- Every pattern below contains the literal "haste" or the literal "speed", so a
-- line with neither could not have matched any of them -- skipping them is a
-- cost saving with no behaviour change. The relative ORDER of the surviving
-- gsubs is unchanged, which is what matters: the chain runs most-specific first
-- ("20% melee haste" must become "20% critical strike damage", not "20% melee
-- critical strike damage"), so it must not be reordered or collapsed.
--
-- ⚠ Deliberately NOT "bail after the first substitution", which is what the
-- audit line suggested. One line can legitimately need two of these -- "increases
-- haste rating by 300 and attack speed by 5%" needs the first gsub AND one from
-- the speed half -- so an early bail would silently leave half of it relabelled.
-- The substituted text ("critical strike damage") contains neither guard word,
-- so the two flags stay valid for the whole chain.
local function rewriteHasteLine(t)
    local low = t:lower()
    if low:find("movement speed", 1, true) or low:find("run speed", 1, true) then return t end
    if low:find("reduc", 1, true) or low:find("slow", 1, true) or low:find("decreas", 1, true)
       or low:find("lower", 1, true) or low:find("cast time", 1, true)
       or low:find("casting time", 1, true) then return t end   -- slow -> leave
    if not (low:find("increas", 1, true) or low:find("improv", 1, true) or low:find("grant", 1, true)
            or low:find("gain", 1, true) or low:find("provid", 1, true) or low:find("boost", 1, true)
            or low:find("haste rating", 1, true)) then return t end

    local hasHaste = low:find("haste", 1, true) ~= nil
    local hasSpeed = low:find("speed", 1, true) ~= nil

    local s = t
    if hasHaste then
        s = s:gsub("[Hh]aste [Rr]ating by (%d+)", function(n) return CDMG .. " by " .. fmtCd(tonumber(n)/1000) .. "%" end)
        s = s:gsub("(%d+)%s+[Hh]aste [Rr]ating", function(n) return fmtCd(tonumber(n)/1000) .. "% " .. CDMG end)
        s = s:gsub("(%d+%%)%s*[Mm]elee [Hh]aste", "%1 " .. CDMG)
        s = s:gsub("(%d+%%)%s*[Ss]pell [Hh]aste",  "%1 " .. CDMG)
        s = s:gsub("(%d+%%)%s*[Rr]anged [Hh]aste", "%1 " .. CDMG)
        s = s:gsub("(%d+%%)%s*[Hh]aste",           "%1 " .. CDMG)
    end
    if hasSpeed then
        s = s:gsub("[Mm]elee, ranged, and spell casting speed", CDMG)
        s = s:gsub("[Mm]elee and ranged attack speed", CDMG)
        s = s:gsub("[Aa]ttack and casting speed", CDMG)
        s = s:gsub("[Mm]elee attack speed", CDMG)
        s = s:gsub("[Rr]anged attack speed", CDMG)
        s = s:gsub("[Aa]ttack speed", CDMG)
        s = s:gsub("[Cc]asting speed", CDMG)
    end
    if hasHaste then
        s = s:gsub("[Ss]pell [Hh]aste", CDMG)
        s = s:gsub("[Mm]elee [Hh]aste", CDMG)
        s = s:gsub("[Rr]anged [Hh]aste", CDMG)
        s = s:gsub("[Hh]aste [Rr]ating", CDMG)
        s = s:gsub("[Hh]aste", CDMG)
    end
    return s
end
-- Abbreviate any large number embedded in a line of tooltip text.
--
-- Threshold matches AbbrevRow's, and for the same reason: below 100k the raw
-- figure reads better than an abbreviation -- "45231" is perfectly legible and
-- "45.2K" throws away precision for nothing. Above it, an unabbreviated number on
-- a scaled realm is a wall of digits nobody parses at a glance.
--
-- Deliberately conservative about what it matches. Item level, required level,
-- durability, stack sizes and every other small integer fall under the threshold
-- and are left exactly alone, so this cannot quietly rewrite "Requires Level 80".
--
-- ★ [audit 2026-08-22 AN-15] The gsub callback is a FILE-LOCAL, not a closure
-- built on every call. This runs per line per column of every tooltip -- an
-- auction list or a full bag re-runs it for each item hovered -- and the old
-- shape allocated a fresh function object each time, straight into the string
-- and garbage churn the realm's FPS profile is dominated by.
local function AbbrevBigNumber(n)
    local v = tonumber(n)
    if v and v >= 100000 then return Abbrev(v) end
    return n
end

local function AbbrevNumbersIn(s)
    -- ★ Reject first, with one pattern find, before running a gsub with a
    -- callback over the whole string. The threshold is 100000, so nothing
    -- without six consecutive digits can ever be substituted -- and the vast
    -- majority of tooltip lines ("Binds when picked up", "Requires Level 80")
    -- have none. The test can only ever be a FALSE POSITIVE (leading zeros), so
    -- it cannot skip a line the gsub would have changed.
    if not s:find("%d%d%d%d%d%d") then return s end
    return (s:gsub("%d+%.?%d*", AbbrevBigNumber))
end

-- One pass over a tooltip's lines doing both jobs: the haste -> crit-damage
-- relabel (only on lines that mention it) and large-number abbreviation (on every
-- line, including the right-hand column, where item tooltips put armour values,
-- damage ranges and stat totals).
--
-- ★ [audit 2026-08-22 AN-15] Two allocations per line were removed here: the
-- `{ "TextLeft", "TextRight" }` table, which was built fresh for EVERY line of
-- EVERY tooltip and handed to ipairs, and one of the two name concatenations,
-- now hoisted so the frame-name prefix is built once per tooltip instead of
-- twice per line. The two columns are unrolled because they do different work
-- anyway -- only the left one carries prose the haste relabel can apply to.
local function RewriteTooltipLines(tt)
    if not tt or not tt.GetName then return end
    local name = tt:GetName()
    if not name then return end

    local leftPrefix  = name .. "TextLeft"
    local rightPrefix = name .. "TextRight"

    for i = 1, tt:NumLines() do
        -- Left column: prose. Haste relabel then abbreviation.
        local fs = _G[leftPrefix .. i]
        local t = fs and fs:GetText()
        if t and t ~= "" then
            local nt = t
            -- ★ Two PLAIN finds on the raw text before paying for :lower().
            -- "aste"/"peed" are the case-insensitive tails of Haste/Speed, so
            -- anything the guard below could match contains one of them; almost
            -- no tooltip line does, and those lines now allocate no lowercase
            -- copy at all.
            if t:find("aste", 1, true) or t:find("peed", 1, true) then
                local low = t:lower()
                if low:find("haste", 1, true) or low:find("attack speed", 1, true)
                   or low:find("casting speed", 1, true) then
                    nt = rewriteHasteLine(nt)
                end
            end
            nt = AbbrevNumbersIn(nt)
            if nt ~= t then fs:SetText(nt) end
        end

        -- Right column: bare values (armour, damage ranges, stat totals). Never
        -- a sentence, so no haste relabel -- abbreviation only.
        fs = _G[rightPrefix .. i]
        t = fs and fs:GetText()
        if t and t ~= "" then
            local nt = AbbrevNumbersIn(t)
            if nt ~= t then fs:SetText(nt) end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Spell tooltip damage.
-- ---------------------------------------------------------------------------
-- The $s placeholders were stripped from the spell descriptions in the MPQ, so
-- tooltips read "dealing Holy damage" with no figure. They had to go: the client
-- fills them from int32 spell data, which at this realm's scaling rendered as a
-- wrapped negative. The number is therefore injected here instead.
--
-- Request/reply rather than a push. Pushing a value for every spell in the book,
-- kept current as gear changes, is exactly the standing traffic just removed from
-- the HP feed; a tooltip is opened rarely and deliberately, so we ask only when
-- one is opened. The answer is cached and the cache is dropped when gear changes,
-- since that is what moves the number.
--
-- Fail-silent by design: no reply means the tooltip is left exactly as it is
-- today. A missing number is a non-improvement; a confidently wrong one is worse
-- than what we started with, on a realm where nobody can eyeball the magnitude.
local function RequestSpellDamage(spellId)
    if not spellId or spellDmgCache[spellId] or spellDmgAsked[spellId] then return end
    spellDmgAsked[spellId] = true
    SendAddonMessage("REAGENTBANK", "USPELLDMG:" .. spellId, "WHISPER", UnitName("player"))
end

-- Gear (or anything else that moves spell power) invalidates every cached
-- figure. Cheaper and far more reliable than trying to work out which spells a
-- given item affects.
local spellDmgWatcher = CreateFrame("Frame")
spellDmgWatcher:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
spellDmgWatcher:RegisterEvent("UNIT_INVENTORY_CHANGED")
spellDmgWatcher:SetScript("OnEvent", function()
    spellDmgCache = {}
    spellDmgAsked = {}
end)

local function AppendSpellDamage(tt)
    if not tt or not tt.GetSpell then return end

    local _, _, spellId = tt:GetSpell()
    if not spellId then return end

    local dmg = spellDmgCache[spellId]
    if not dmg then
        RequestSpellDamage(spellId)
        return          -- answer arrives asynchronously; next hover shows it
    end

    -- Guard against stacking the line if the tooltip is re-rendered without
    -- being cleared.
    local name = tt:GetName()
    if name then
        for i = 1, tt:NumLines() do
            local fs = _G[name .. "TextLeft" .. i]
            local t  = fs and fs:GetText()
            if t and t:find("Approx.", 1, true) then return end
        end
    end

    -- One figure when the server sent one, a range when it sent two. [NC-14]
    if dmg[2] and dmg[2] > dmg[1] then
        tt:AddLine("Approx. " .. Abbrev(dmg[1]) .. " - " .. Abbrev(dmg[2])
                   .. " with your stats", 1, 0.82, 0)
    else
        tt:AddLine("Approx. " .. Abbrev(dmg[1]) .. " with your stats", 1, 0.82, 0)
    end
    tt:Show()   -- re-fit; the tooltip has grown by a line
end

-- ---------------------------------------------------------------------------
-- The banned / map-restricted effect line (report #456; sets fed above).
-- ---------------------------------------------------------------------------
--
-- Says what is actually TRUE of the item, which is narrower than "disabled":
-- the blacklist stops an effect being MOVED (extraction, soulbind, the addable
-- catalogue), and the map restriction stops it FUNCTIONING off one map. A single
-- "disabled on this realm" line would be a lie about an effect the player can
-- watch working, and a tooltip that lies is worse than the silence #456 was
-- opened about.
--
-- Fail-silent by design: no feed, no line. An unmarked tooltip is exactly what
-- players have today, so a realm that never answers loses nothing.
local BAN_MARKER = "Uncapped:"   -- how the re-render guard recognises our own lines

local function AppendBanNote(tt)
    if not tt or not tt.GetItem then return end
    if not banFeedLoaded then RequestBanFeed() end

    local ok, _, link = pcall(tt.GetItem, tt)
    if not ok or not link then return end

    local id = tonumber(link:match("item:(%d+)"))
    if not id then return end

    local banned  = banItems[id]
    local mapId   = restrictItems[id]
    if not banned and not mapId then return end

    -- A tooltip that is re-rendered without being cleared would otherwise stack
    -- the line every pass (same guard AppendSpellDamage uses).
    local name = tt:GetName()
    if name then
        for i = 1, tt:NumLines() do
            local fs = _G[name .. "TextLeft" .. i]
            local t  = fs and fs:GetText()
            if t and t:find(BAN_MARKER, 1, true) then return end
        end
    end

    if mapId then
        local where = restrictMaps[mapId] or "one raid"
        tt:AddLine(BAN_MARKER .. " this effect only works in " .. where .. ".", 1, 0.5, 0.2, true)
    end
    if banned then
        -- [#788] Say WHICH is true. Val'anyr's cosmetic glow is banned and its real proc
        -- extracts fine, so the flat line was a lie about the effect the player actually
        -- wanted -- and a tooltip that lies is worse than one that says nothing. Amber
        -- rather than red: this is a caveat, not a refusal.
        if partialItems[id] then
            tt:AddLine(BAN_MARKER .. " one of this item's effects cannot be extracted or soulbound. The rest can.",
                1, 0.6, 0.3, true)
        else
            tt:AddLine(BAN_MARKER .. " this effect cannot be extracted or soulbound.", 1, 0.3, 0.3, true)
        end
    end
    tt:Show()   -- re-fit; the tooltip has grown
end

for _, tname in ipairs({ "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1", "ShoppingTooltip2" }) do
    local tt = _G[tname]
    if tt and tt.HookScript then
        tt:HookScript("OnTooltipSetSpell", RewriteTooltipLines)
        tt:HookScript("OnTooltipSetSpell", AppendSpellDamage)
        tt:HookScript("OnTooltipSetItem",  RewriteTooltipLines)   -- item stat + proc-effect lines
        tt:HookScript("OnTooltipSetItem",  AppendBanNote)         -- banned / map-restricted effects
        tt:HookScript("OnTooltipSetUnit",  RewriteTooltipLines)   -- creature hover: level, health
    end
end

-- ---------------------------------------------------------------------------
-- Pet stat panel.
-- ---------------------------------------------------------------------------
-- The pet sheet is computed entirely client-side from the pet's own fields, so
-- unlike the character sheet there is no feed to substitute from. The numbers it
-- shows are still true up to the cap -- they are simply long enough at this
-- realm's scale to run past the edge of their frames and become unreadable.
--
-- So this abbreviates in place and does not invent anything: purely a legibility
-- fix, which is exactly why it is safe to apply blind where the character sheet
-- needed the server to answer first. If pet stats ever saturate, that wants the
-- feed treatment instead, and this will not paper over it -- a capped number
-- abbreviates to a capped number.
--
-- Placed after AbbrevNumbersIn deliberately: it is a local, so anything above its
-- definition would capture nil.
local PET_STAT_FRAMES = {
    "PetStatFrame1", "PetStatFrame2", "PetStatFrame3", "PetStatFrame4", "PetStatFrame5",
    "PetArmorFrame", "PetAttackPowerFrame", "PetDamageFrame", "PetSpellDamageFrame",
    "PetMagicResFrame1", "PetMagicResFrame2", "PetMagicResFrame3",
    "PetMagicResFrame4", "PetMagicResFrame5", "PetMagicResFrame6",
}

local function AbbrevPetFrame(name)
    local f = _G[name]
    if not f then return end

    local fs = _G[name .. "StatText"]
    if fs then
        local t = fs:GetText()
        if t and t ~= "" then
            local nt = AbbrevNumbersIn(t)
            if nt ~= t then fs:SetText(nt) end
        end
    end

    -- The hover strings are rebuilt by PetPaperDollFrame_UpdateStats on every
    -- refresh, so rewriting them from a post-hook is safe: ours is always the
    -- last word, and never compounds on an already-abbreviated string.
    if f.tooltip  then f.tooltip  = AbbrevNumbersIn(f.tooltip)  end
    if f.tooltip2 then f.tooltip2 = AbbrevNumbersIn(f.tooltip2) end
end

local function FixPetStats()
    for _, n in ipairs(PET_STAT_FRAMES) do AbbrevPetFrame(n) end
end

if type(PetPaperDollFrame_UpdateStats) == "function" then
    hooksecurefunc("PetPaperDollFrame_UpdateStats", FixPetStats)
end

-- ---------------------------------------------------------------------------
-- Pet tab self-heal (report #151: "no pet tab, and no level 1 mount").
--
-- The Pet tab of the character sheet is CharacterFrameTab2. Blizzard's
-- PetPaperDollFrame_UpdateIsAvailable() hides it whenever, at the instant it
-- runs, the player has no pet UI and GetNumCompanions("CRITTER") and
-- GetNumCompanions("MOUNT") are both zero -- and the only things that ever call
-- it are the pet events and COMPANION_LEARNED / COMPANION_UNLEARNED.
--
-- That makes the hidden state LATCH. PLAYER_ENTERING_WORLD does not re-evaluate
-- it, a class with no combat pet gets no pet events to re-evaluate it either,
-- and once the tab is hidden ToggleCharacter() refuses to open the frame
-- (PetPaperDollFrame.hidden is set), so the one remaining path that would have
-- re-run the check -- showing the frame -- is closed off too. A player who is
-- unlucky about WHEN the client recounted its companions loses the tab for the
-- rest of the session, and with it the only place mounts are listed. Which
-- reads exactly like "I don't have a mount".
--
-- Re-running the check on login and whenever the spellbook changes costs
-- nothing and turns a stuck session into a self-correcting one.
-- Deliberately one-way: this only ever RESTORES the tab, it never hides one.
-- Calling UpdateIsAvailable() outright would also take the tab away on a
-- transient zero -- and its "nothing to show" branch would eject the player
-- from the frame they were reading. Hiding is still Blizzard's job, on its own
-- events; all we do is undo a latch that should not have happened.
local petTabWatcher = CreateFrame("Frame")
petTabWatcher:RegisterEvent("PLAYER_ENTERING_WORLD")
petTabWatcher:RegisterEvent("SPELLS_CHANGED")
petTabWatcher:SetScript("OnEvent", function()
    if not CharacterFrameTab2 or CharacterFrameTab2:IsShown() then return end
    if not (HasPetUI() or GetNumCompanions("CRITTER") > 0 or GetNumCompanions("MOUNT") > 0) then return end

    if type(PetPaperDollFrame_UpdateIsAvailable) == "function" then
        PetPaperDollFrame_UpdateIsAvailable()
    end
end)

-- ---------------------------------------------------------------------------
-- Spell tooltip: strip the computed damage / healing figures.
--
-- The client builds these itself from Spell.dbc tokens and its OWN capped stat
-- fields, so the number is wrong before it ever reaches us -- Exorcism advertises
-- "Causes 576761472 to 576761600 Holy damage" while actually hitting for 450
-- billion. There is no value we could substitute that the client would keep, and
-- no server field that feeds it, so the honest fix is to remove the figure and
-- say what the spell scales with instead.
--
-- Only lines that actually talk about damage or healing are touched; cast time,
-- range, cooldown and mana cost live on their own lines and are still correct.
-- ---------------------------------------------------------------------------

-- (The stat-guessing tables that used to live here were removed 2026-08-12 along
--  with the annotation they fed -- see RewriteSpellTooltip. We show the real
--  computed damage now, so guessing which stat produced it is both unnecessary
--  and, as reported for Ferocious Bite, wrong.)
local function StripComputedFigures(text)
    local changed = false
    local function drop(replacement)
        return function(captured)
            changed = true
            return replacement == "%1" and captured or replacement
        end
    end

    -- Integer figures only: [%d,] not [%d,%.]. Including '.' in the class made the
    -- match swallow the sentence's full stop along with the number.
    --
    -- "Causes 576761472 to 576761600 Holy damage" -> "Causes Holy damage"
    text = text:gsub("%d[%d,]*%s+to%s+%d[%d,]*%s+(%a*%s*damage)", drop("%1"))
    -- "Deals 12345 Fire damage" / "for 12345 damage" -> drops just the number
    text = text:gsub("%d[%d,]*%s+(%a+%s+damage)", drop("%1"))
    text = text:gsub("%d[%d,]*%s+(damage)", drop("%1"))
    -- Healing and restoration: "restoring 12345 health"
    text = text:gsub("%d[%d,]*%s+to%s+%d[%d,]*%s+(health)", drop("%1"))
    text = text:gsub("%d[%d,]*%s+(health)", drop("%1"))
    -- "Heals a friendly target for 12345." -- the "for" goes too, or the sentence
    -- ends on a dangling preposition.
    text = text:gsub("([Hh]eals?[%a%s]-)for%s+%d[%d,]*%s+to%s+%d[%d,]*", drop("%1"))
    text = text:gsub("([Hh]eals?[%a%s]-)for%s+%d[%d,]*", drop("%1"))

    if not changed then
        return text, false
    end

    -- Tidy the gaps the removals leave behind.
    text = text:gsub("%s%s+", " ")
    text = text:gsub("%s+([%.,])", "%1")
    text = text:gsub("^%s+", "")
    return text, true
end

local function RewriteSpellTooltip(tooltip)
    --[[
        ⚠⚠ THE ", based on your <stat>." ANNOTATION WAS REMOVED 2026-08-12.

        It existed for a world that no longer exists. When the $s placeholders were
        stripped from the descriptions, a tooltip read "dealing Holy damage" with no
        number at all, so the line was annotated with whichever stat the ability
        scaled from -- better than nothing when nothing was the alternative.

        We now send the REAL computed damage (USPELLDMG / USPELLDMGR), so the number
        is on the tooltip and the annotation is pure downside: it was a GUESS, and it
        guessed from the player's CLASS and the damage SCHOOL named in the text. That
        is wrong for any ability whose scaling disagrees with its class default --
        reported for a druid's Ferocious Bite, an energy finisher scaling off attack
        power, which the class default confidently labelled "based on your spell
        power". A player reading that builds the wrong character.

        ★ Do not reintroduce a stat label unless the SERVER supplies which stat it
          actually used. Inferring it client-side cannot be made correct: the same
          school, the same class and the same wording legitimately scale from
          different stats, which is exactly why this was wrong. The number is the
          honest thing to show, and we already show it.
    ]]
    for i = 2, tooltip:NumLines() do
        local fs = _G[tooltip:GetName() .. "TextLeft" .. i]
        if fs then
            local text = fs:GetText()
            if text then
                local stripped = StripComputedFigures(text)

                if stripped ~= text then
                    fs:SetText(stripped)
                end
            end
        end
    end

    tooltip:Show()   -- re-fit: our text is shorter than what it measured
end

for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
    if tt then
        tt:HookScript("OnTooltipSetSpell", RewriteSpellTooltip)
    end
end

-- ---------------------------------------------------------------------------
-- Load banner.
--
-- This addon is the only thing rendering real numbers past the 32-bit wall, so
-- "is it actually running on this realm?" needs a definite answer rather than an
-- inference from whether a health bar looks wrong. Addon state is per character
-- per realm, so it can differ between realms on the same client with nothing
-- else to show for it.
--
-- (It used to also claim "RB* protocol filtered". That filter existed for the
-- retired per-player CHAT_MSG_CHANNEL transport; the pipe is CHAT_MSG_ADDON now,
-- which the client never renders, so there is nothing left to filter.)
-- ---------------------------------------------------------------------------
local banner = CreateFrame("Frame")
banner:RegisterEvent("PLAYER_LOGIN")
banner:SetScript("OnEvent", function(self)
    local realm = GetRealmName and GetRealmName() or "?"
    DEFAULT_CHAT_FRAME:AddMessage(
        "|cff40ff40Uncapped 64-bit UI|r loaded on |cffffd100" .. realm ..
        "|r - real numbers active.")
    self:UnregisterAllEvents()
end)

-- ---------------------------------------------------------------------------
-- /fct
-- ---------------------------------------------------------------------------
-- There is no combat-text options page any more. [audit AN-04, owner 2026-08-31]
--
-- It configured a renderer this addon retired on 2026-08-08: ten sliders for text
-- size, crit pop, heal sway and scatter, a fifteen-entry font picker, a Preview
-- button and a greyed-out "classic floating numbers" checkbox -- every one of them
-- writing a saved variable that nothing read. That is report #766, and only the
-- page's header copy was fixed the first time; the controls stayed.
--
-- The slash command survives because players have it in muscle memory, and it now
-- lands where the real switches are: Uncapped > Performance owns "Show damage
-- numbers over enemies" (the CVar the engine floaters are actually gated on), and
-- /hideunder owns the threshold.
--
-- ⚠ Resolved at CALL time, not load time. UncappedPerf.lua builds that page and is
--   listed AFTER this file in the .toc, so the global does not exist yet while this
--   chunk runs -- and it never exists at all for a player who has disabled
--   UncappedOptions, which is why every step below is guarded.
SLASH_UNCAPPEDFCT1 = "/fct"
SlashCmdList["UNCAPPEDFCT"] = function()
    local panel = Uncapped64bitUI_PerfPanel
    if panel then
        if UncappedUI and type(UncappedUI.Open) == "function" then
            UncappedUI.Open(panel)
        elseif type(InterfaceOptionsFrame_OpenToCategory) == "function" then
            -- Called twice on purpose: a long-standing client quirk means the first
            -- call opens Interface options but doesn't scroll to the category.
            InterfaceOptionsFrame_OpenToCategory(panel)
            InterfaceOptionsFrame_OpenToCategory(panel)
        end
        return
    end

    DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r your damage numbers are drawn "
        .. "by the game engine over the enemy's body now, so there is nothing here to tune. "
        .. "Turn them on or off with |cffffff00/uperf|r, and hide small hits with "
        .. "|cffffff00/hideunder 500m|r.")
end

-- ---------------------------------------------------------------------------
-- Public API for the combat-text threshold.
-- ---------------------------------------------------------------------------
-- Exposed so other addons -- specifically the Dashboard's settings tab -- can read
-- and write this without reaching into Uncapped64bitUIDB. A second addon poking at
-- this one's SavedVariables layout would break silently the day that layout
-- changed, and neither side would be obviously at fault.
--
-- The parser and formatter are exported alongside the setter deliberately. A UI
-- that formatted or parsed the value its own way would drift from how every other
-- number in the game is written, which is the entire point of having one Abbrev.

function UncappedFCT_GetHideUnder()
    return Cfg.minFloat or 0
end

-- Returns the value actually stored, or nil when `v` could not be parsed. Callers
-- must treat nil as "reject the input" -- never as zero, which would turn a typo
-- into "show everything" silently.
function UncappedFCT_SetHideUnder(v)
    local n = ParseAbbrev(v)
    if not n then return nil end

    Cfg.minFloat = n
    Uncapped64bitUIDB = Uncapped64bitUIDB or {}
    Uncapped64bitUIDB.fct = Uncapped64bitUIDB.fct or {}
    Uncapped64bitUIDB.fct.minFloat = n
    -- The threshold is enforced server-side (the packet is never sent), so the
    -- setter is where it has to go up. Every route in -- the slash command, the
    -- Dashboard box, anything else that ever calls this -- lands here, which is
    -- why the push lives on the setter rather than beside any one of them.
    if CT_PushHideUnder then CT_PushHideUnder() end
    return n
end

function UncappedFCT_Abbrev(n)      return Abbrev(n)      end

-- ★ The real, uncapped stat totals from the UALL feed, for the rest of the suite.
--
-- Any addon that reads UnitStat / GetSpellBonusDamage / GetCombatRating is reading
-- an int32 wire field the server deliberately SATURATES at MAX_STAT_VALUE =
-- 2,000,000,000 (Unit.h:63) -- which is the whole reason this feed exists. Two
-- Uncapped windows quoting different Strengths for the same character is a worse
-- failure than one of them being capped, so the cache is published rather than
-- left private to the character sheet.
--
-- Keys are the UALL field names: str agi sta int spi map rap sp heal armor def
-- exp mmin mmax rmin rmax critdmg. ⚠ `def` is the defence SKILL and `exp` is
-- expertise POINTS -- neither is the RATING of the same name. Callers wanting a
-- rating must not use these two.
--
-- Returns nil -- never 0 -- when the feed has not arrived, so a caller can tell
-- "no feed yet" from "genuinely zero" and fall back instead of painting a blank.
function UncappedFCT_RealStat(key)
    if key == "defRating" or key == "expRating" then return allPending[key] end
    local v = realStats[key]
    if type(v) ~= "number" then return nil end
    return v
end

-- Hide combat text below a threshold: /hideunder 500m   (/hideunder 0 = show all)
--
-- Accepts the same K/M/B/T vocabulary the rest of the UI speaks, so the value can
-- be typed the way it is read. A malformed argument is refused outright rather
-- than coerced -- "hide under 0" and "hide under everything" are one typo apart,
-- and guessing between them would silently blank the player's combat text.
--
-- THE FILTER MOVED SERVER-SIDE, AND IT IS A DIFFERENT SETTING NOW.
--
-- It used to drop numbers after the packet had already arrived. The server now
-- declines to send the spell-damage, periodic-aura and heal packets at all,
-- which is what makes it cover combat text this addon does not own -- Blizzard's
-- included -- and what saves the bandwidth on a realm where an AoE pull is a
-- hundred packets a second.
--
-- Melee auto-attacks are the exception, because their packet is also what plays
-- the weapon swing on every client watching; filtering it would stop weapons
-- moving. Those are filtered on the CLIENT instead -- by UncappedCT.dll, which is
-- why CT_PushHideUnder sends the threshold to the DLL as well as to the server.
--
-- The other trade, stated because a player will notice it: the combat-log CHAT
-- TAB is fed by the same packets, so a filtered hit disappears from there too.
-- There is no way to have one without the other; they are the same message.
-- Anyone who wants the full log back sets /hideunder 0.
SLASH_UNCAPPEDHIDEUNDER1 = "/hideunder"
SlashCmdList["UNCAPPEDHIDEUNDER"] = function(msg)
    msg = (msg or ""):gsub("^%s+", ""):gsub("%s+$", "")

    if msg == "" then
        local cur = UncappedFCT_GetHideUnder()
        if cur > 0 then
            DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r hiding combat text under " ..
                Abbrev(cur) .. ".  /hideunder 0 to show everything.")
        else
            DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r showing all combat text. " ..
                "Try |cffffff00/hideunder 500m|r to hide small hits.")
        end
        return
    end

    local v = UncappedFCT_SetHideUnder(msg)
    if not v then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff4040[Uncapped]|r could not read \"" .. msg ..
            "\". Use a number, optionally with K, M, B or T -- e.g. |cffffff00500m|r.")
        return
    end

    if v > 0 then
        DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r hiding combat text under " .. Abbrev(v)
            .. ".  Spell and periodic hits that small also leave your combat log tab -- "
            .. "the server stops sending them, and it is the same message.")
    else
        DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40[Uncapped]|r showing all combat text.")
    end
end
