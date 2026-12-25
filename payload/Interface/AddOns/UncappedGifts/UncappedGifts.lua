-- Uncapped Gifts. Preview is local. The realm verifies every point, cost and cast.
BINDING_HEADER_WISHING = "The Wishing Tree"
BINDING_NAME_WISHING_A = "Gift A"
BINDING_NAME_WISHING_B = "Gift B"
BINDING_NAME_WISHING_C = "Combined Star"
BINDING_NAME_WISHING_TREE = "Open Gifts"

local branch = {
    {{"Snowstorm","Call down the Mage's Blizzard for 4s. Four waves chill up to six enemies in an 8-yard circle. Keep moving and casting."}, {"Whiteout","Hold a wider, 11-yard storm at the target's feet."}, {"Walking Winter","A 6-yard Blizzard follows you as you run."}, {"Cold Snap","Root the first two eligible foes for 2s."}, {"Sleet","Interrupt the first eligible cast in the storm."}, {"Frostbite","Root the first ordinary enemy to land a melee hit on you for 2s."}},
    {{"Snowball","Bowl a giant snowball through your target. Stagger up to six enemies in a 24-yard lane."}, {"Catch!","The ball rolls back to your new position."}, {"Packed Snow","Stop at your target and burst in a 6-yard circle."}, {"Icebreaker","Remove one Enrage from the first eligible foe."}, {"Snow Fort","Hit three foes to gain an 8% shield for 4s."}, {"Snowshoes","An ordinary movement slow falls off after 1s."}},
    {{"Jack-in-the-Box","Throw a parcel under a target. After 1s, pull up to five nearby enemies together and burst. Only tanks can pull in groups."}, {"Tin Hound","The toy chases its target for 2s before popping."}, {"Tripwire","Set a trap at your feet. It springs on contact or after 4s."}, {"Safety Catch","Cancel pulls. Stun up to three eligible foes for 2s."}, {"Spare Parts","Drop a wind-up heart. Collect it within 6s to heal 8%."}, {"Spring Lining","Heal 5% when a hit breaks your last shield and you survive."}},
    {{"Spirit Stag","Draw a route with your footsteps for 4s. A spectral stag runs it, trampling up to six foes. Stand still to send it at your target."}, {"Headlong","Charge straight at your target immediately."}, {"Switchback","Run your trail backwards, striking at the start."}, {"Breakaway","Shed one removable movement slow."}, {"Antlers","Stun the first eligible enemy hit for 2s."}, {"Second Wind","Run 20 yards in combat, then stop for 1s to heal 6%."}},
    {{"Hearthfire","Light a 6-yard fire at your feet. Enter to gain a 12% shield for 6s. The coals burst against nearby foes after 4s."}, {"Lantern","Carry a smaller 4-yard hearth with you."}, {"Bonfire","Place a 9-yard hearth under a friend or foe."}, {"Open House","Shield up to three party members for 6% each."}, {"Hot Coals","Heal for half the shield left when it expires."}, {"Banked Ember","A hit that leaves you alive below 35% health grants an 8% shield for 6s."}},
    {{"Midnight Bell","Mark one foe. The bell tolls in 3s for full power. Press again to ring early at 75% if the target is about to vanish."}, {"High Noon","Ring now at 80% power."}, {"Long Night","Stay within 5 yards for 5s to ring at 120%. Leave early for 75%."}, {"Hush","Strip one dispellable magic buff on impact."}, {"Peal","Share a quarter of the blow with up to three nearby foes."}, {"Perfect Pitch","A successful class interrupt also strips one dispellable magic buff from that enemy."}},
}
local stars = {
    {{"Rolling Blizzard","A snowball carries Blizzard down a lane for 2s. The storm lasts 2s more where the ball stops."},{"Twin Fronts","Two smaller storms sweep in from opposite sides and collide on your target."}},
    {{"Snow Globe","Gather the pack in a glass globe. Blizzard rages inside for 4s before the last wave shatters it."},{"Shake It!","Carry the blizzard globe with you for 4s. Press again to shatter it early. No pull."}},
    {{"White Stag","Run for 3s. A spectral stag follows your trail with Blizzard falling behind its antlers."},{"Polar Express","The stag charges through your target and brings the storm back to your new position."}},
    {{"Eye of Winter","Light a sheltering hearth at your feet. A wide Blizzard strikes enemies all the way to its center."},{"Storm Lantern","A smaller storm and the hearth follow a chosen party member or yourself."}},
    {{"Thirteenth Bell","Blizzard closes in on a marked enemy. The final wave crashes down as one giant icicle."},{"Avalanche Warning","Strike the marked foe first. The storm spreads out for 3s to catch incoming enemies."}},
    {{"Pinball","Spring a snowball from a box. It ricochets between up to six enemies and bursts."},{"Bumper","Bounce the ball between the box and one foe, clipping enemies that cross the line."}},
    {{"Sleigh Ride","Steer a stag pushing a giant snowball for 3s by turning your character. Move freely."},{"Broadside","The stag rolls the ball sideways across the target's flank. No steering required."}},
    {{"Hot Potato","A molten snowball bowls through the pack, cracks open and leaves a hearth at the far end."},{"Homecoming","The ball returns before it cracks. The hearth appears under your feet."}},
    {{"Wrecking Bell","Swing a huge frozen bell across the target in a wide arc and back."},{"Gong Shot","Fire down a narrow lane. The first enemy stops the snowball and takes the heavy impact."}},
    {{"Special Delivery","Run for 3s. A stag carries a spring-loaded parcel to your endpoint and gathers the pack there."},{"Return to Sender","Lead the pack away. The stag takes the parcel back and springs it at your starting point."}},
    {{"Toy Fort","Wind-up soldiers guard your hearth and fire one volley at nearby enemies."},{"Siege Engine","One clockwork cannon on your hearth fires down a lane at the selected enemy."}},
    {{"Cuckoo Clock","On the third chime a clockwork bird punches one foe and interrupts an eligible cast."},{"Alarm Clock","Ring now to interrupt up to three ordinary casters. Split the hit among them."}},
    {{"Northern Lights","A stag traces your footsteps in fire. Cross the glowing trail to claim your shield."},{"Guiding Light","Light a bridge to a party member, or to an enemy when solo. Step across it for shelter."}},
    {{"Wild Hunt","At the toll, three spectral riders converge on one enemy from three directions."},{"Stampede","Send the riders charging side by side through a broad front of enemies."}},
    {{"Borrowed Time","Light a hearth. After 4s strike one foe and recover up to 12% health lost during the wait."},{"Advance","Ring immediately. The hearth gives an 18% shield instead of restoring health later."}},
}

local icons = {"Spell_Frost_IceStorm","INV_Ammo_Snowball","INV_Misc_Gift_01",
    "Ability_Druid_Dash","Spell_Fire_Fire","INV_Misc_Bell_01"}
local starIcon, giftIcon = "Spell_Holy_HolyNova","INV_Holiday_Christmas_Present_01"
local gold, frost, mint, white, dim = "|cffffcf70","|cff88dfff","|cff75edc8","|cffeffaff","|cffabbfd3"
local empty = "00000000"
local data = {known=string.rep("0",66),code=empty,points=0,total=0,dry=0,luck=0,anima=0,cd={0,0}}
local plan, slot, selected, db = empty,1,1,{}
local refresh, renderBar, loadPlan
local function say(msg)
    DEFAULT_CHAT_FRAME:AddMessage(gold.."Gifts   "..white..msg.."|r")
end
local function send(msg)
    SendAddonMessage("REAGENTBANK","GIFT:"..msg,"WHISPER",UnitName("player"))
end
local function digit(code,n) return tonumber(code:sub(n,n)) end
local function put(n,v) plan=plan:sub(1,n-1)..v..plan:sub(n+1) end
local function pair(code)
    local a,b=digit(code,1),digit(code,4)
    if a==0 or b==0 or a==b then return end
    if a>b then a,b=b,a end
    return (a-1)*(12-a)/2+b-a
end
local function valid(code)
    if type(code)~="string" or not code:match("^[0-6][0-2][0-2][0-6][0-2][0-2][0-6][0-2]$") then return false end
    if digit(code,1)>0 and digit(code,1)==digit(code,4) then return false end
    for i=1,4,3 do
        if digit(code,i)==0 and digit(code,i+1)>0 then return false end
        if digit(code,i+1)==0 and (digit(code,i+2)>0 or digit(code,8)>0) then return false end
    end
    return true
end
local prices={1,2,2,5,5,10}
local function learned(n) return data.known:sub(n,n)=="1" end
local function price(code)
    local count,seen=0,{}
    local function add(n,cost)
        if not seen[n] and not learned(n) then count=count+cost end
        seen[n]=true
    end
    for i=1,4,3 do
        local b,f,t=digit(code,i),digit(code,i+1),digit(code,i+2)
        if b>0 then
            local base=6*(b-1)+1
            add(base,1)
            if f>0 then add(base+f,2) end
            if t>0 then add(base+2+t,5) end
        end
    end
    local k=digit(code,7)
    if k>0 then add(6*k-5,1) add(6*k,10) end
    if digit(code,8)>0 then add(36+pair(code),2) end
    if digit(code,8)==2 then add(51+pair(code),100) end
    return count
end
local function tip(b,title,body)
    b.title,b.body=title,body
    b:SetScript("OnEnter",function(self)
        GameTooltip:SetOwner(self,"ANCHOR_RIGHT")
        GameTooltip:SetText(self.title,1,.83,.44)
        GameTooltip:AddLine(self.body,.85,.94,1,true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave",function() GameTooltip:Hide() end)
end
local function label(p,x,y,w,font,align)
    local t=p:CreateFontString(nil,"OVERLAY",font or "GameFontHighlight")
    t:SetPoint("TOPLEFT",x,-y) t:SetWidth(w) t:SetJustifyH(align or "LEFT")
    return t
end
local function fill(p,x,y,w,h,r,g,b,a)
    local t=p:CreateTexture(nil,"BACKGROUND")
    t:SetPoint("TOPLEFT",x,-y) t:SetSize(w,h) t:SetTexture(r,g,b,a or 1)
    return t
end
local function skin(p)
    p:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize=13,insets={left=3,right=3,top=3,bottom=3}})
    p:SetBackdropColor(.025,.065,.115,.98) p:SetBackdropBorderColor(.65,.53,.31,1)
end
local function button(p,x,y,w,h,name,fn)
    local b=CreateFrame("Button",nil,p)
    b:SetSize(w,h) b:SetPoint("TOPLEFT",x,-y)
    b.bg=fill(b,0,0,w,h,.09,.18,.26)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight","ADD")
    b.text=label(b,3,(h-13)/2,w-6,"GameFontNormal","CENTER")
    b.text:SetText(name)
    b:SetScript("OnClick",fn)
    return b
end
local function light(b,on)
    if on then b.bg:SetTexture(.12,.37,.38,1) else b.bg:SetTexture(.075,.155,.235,1) end
end
local function image(b,id,size)
    local t=b:CreateTexture(nil,"ARTWORK")
    t:SetSize(size,size) t:SetPoint("CENTER")
    t:SetTexture("Interface\\Icons\\"..id) t:SetTexCoord(.07,.93,.07,.93)
    return t
end
local function move(p)
    p:EnableMouse(true) p:SetMovable(true) p:SetClampedToScreen(true) p:RegisterForDrag("LeftButton")
    p:SetScript("OnDragStart",function(self) self:StartMoving() end)
    p:SetScript("OnDragStop",function(self) self:StopMovingOrSizing() end)
end
local win=CreateFrame("Frame","UncappedWishingTree",UIParent)
win:SetSize(850,556) win:SetPoint("CENTER") win:SetFrameStrata("DIALOG")
win:SetScale(math.min(1,UIParent:GetWidth()/870,UIParent:GetHeight()/580))
skin(win) move(win) win:Hide()
tinsert(UISpecialFrames,"UncappedWishingTree")
local close=CreateFrame("Button",nil,win,"UIPanelCloseButton")
close:SetPoint("TOPRIGHT",-5,-5)
label(win,22,17,300,"GameFontNormalLarge"):SetText(gold.."The Wishing Tree")
local header=label(win,260,18,538,"GameFontHighlight","RIGHT")
fill(win,19,45,812,1,.77,.62,.34)
local info=label(win,23,56,807)
local tabs,ornaments,choices,keeps,combos,plans={},{},{},{},{},{}
local function choose(i)
    selected=i
    local other=slot==1 and 4 or 1
    if digit(plan,other)==i then slot=other
    elseif digit(plan,slot)~=i then
        put(slot,i) put(slot+1,0) put(slot+2,0) put(8,0)
    end
    refresh()
end
for n=1,2 do
    local i=3*n-2
    tabs[i]=button(win,20+(n-1)*152,83,147,30,"",function()
        slot=i
        if digit(plan,i)>0 then selected=digit(plan,i) end
        refresh()
    end)
end
local crown=button(win,88,125,161,33,"",function()
    if pair(plan) then
        if digit(plan,2)==0 or digit(plan,5)==0 then say("Pick one form on each branch first.") return end
        put(8,digit(plan,8)==0 and 1 or 0) refresh()
    else say("Equip two skills and choose a form for each.") end
end)
fill(win,167,158,3,226,.32,.54,.51)
for i=1,6 do
    local n=i
    local row=math.floor((n-1)/2)
    local x=168+(n%2==1 and -1 or 1)*(48+26*row)
    local y=176+78*row
    fill(win,math.min(x,168),y+22,math.abs(x-168),2,.35,.55,.51)
    local b=button(win,x-23,y,46,46,"",function() choose(n) end)
    b.pic=image(b,icons[n],40)
    b.name=label(win,x-66,y+49,132,"GameFontNormalSmall","CENTER")
    tip(b,branch[n][1][1],branch[n][1][2].."\n\nClick to put this skill in the selected slot.  1 point.")
    ornaments[n]=b
end
local keepTitle=label(win,20,401,298,"GameFontHighlight","CENTER")
for i=1,6 do
    local n=i
    local b=button(win,28+48*(n-1),422,40,40,"",function()
        put(7,digit(plan,7)==n and 0 or n) refresh()
    end)
    image(b,icons[n],32)
    tip(b,branch[n][6][1],branch[n][6][2].."\n\nOne Keepsake. 30s cooldown. Requires its skill. 10 points.")
    keeps[n]=b
end
fill(win,332,83,1,377,.24,.35,.42)
local title=label(win,350,85,345,"GameFontNormalLarge")
local about=label(win,350,112,476)
local function clearSlot()
    put(slot,0) put(slot+1,0) put(slot+2,0) put(8,0) refresh()
end
button(win,709,82,117,25,"Clear slot",clearSlot)
for row=1,2 do
    local fork=row
    label(win,350,152+row*68-68,450,"GameFontNormalSmall"):SetText(row==1 and "FORM     /     2 points" or "TRICK     /     5 points     •     requires a form")
    for col=1,2 do
        local pick=col
        local index=1+(row-1)*2+col
        local b=button(win,350+(col-1)*241,170+(row-1)*68,235,40,"",function()
            if digit(plan,slot)==0 then choose(selected) end
            if fork==2 and digit(plan,slot+1)==0 then say("Choose a form first.") return end
            put(slot+fork,digit(plan,slot+fork)==pick and 0 or pick)
            if digit(plan,slot+1)==0 then put(slot+2,0) put(8,0) end
            refresh()
        end)
        choices[index]=b
    end
end
label(win,350,288,474,"GameFontNormalSmall"):SetText("STAR     /     uses both 24s cooldowns     •     requires both forms")
for i=1,2 do
    local n=i
    combos[i]=button(win,350+(i-1)*241,306,235,36,"",function()
        if not pair(plan) or digit(plan,2)==0 or digit(plan,5)==0 then say("Choose a form on each skill first.") return end
        put(8,digit(plan,8)==n and 0 or n) refresh()
    end)
end
local summary=label(win,350,351,477,"GameFontHighlightSmall")
fill(win,350,388,475,1,.24,.35,.42)
local drop=label(win,350,401,475)
local function confirm(text,cmd)
    StaticPopup_Show("UNCAPPED_GIFT_CONFIRM",text,nil,cmd)
end
StaticPopupDialogs.UNCAPPED_GIFT_CONFIRM={
    text="%s",button1=ACCEPT,button2=CANCEL,timeout=0,whileDead=false,hideOnEscape=true,
    OnAccept=function(self,cmd) send(cmd or self.data) end
}
for i=1,2 do
    local n=i==1 and 1 or 10
    local b=button(win,350+(i-1)*241,424,235,34,i==1 and "+0.1%   /   1M Anima" or "+1%   /   10M Anima",function()
        if data.luck+n>990 then say("This purchase would exceed 100% chance.") return end
        if data.anima<1000000*n then send("OPEN") say("Check your Anima balance.") return end
        confirm(("Spend %dM Anima on this character?\nPermanent account drop chance   %.1f%% → %.1f%%"):format(n,1+data.luck/10,1+(data.luck+n)/10),"BUY:"..n..":"..data.luck)
    end)
    tip(b,"Permanent luck","Each 1,000,000 Anima adds 0.1 percentage points to this account's Gift chance. Stops at 100%.")
end
fill(win,19,472,812,1,.77,.62,.34)
for i=1,3 do
    local n=i
    local b=button(win,20+(i-1)*72,485,67,26,"Plan "..n,function()
        if IsShiftKeyDown() or not db[n] then
            db[n]=plan say("Saved plan "..n..".") refresh()
        else loadPlan(db[n]) end
    end)
    plans[n]=b
end
button(win,236,485,80,26,"Share",function() ChatFrame_OpenChat("Wishing Tree   /gifts "..plan) end)
label(win,20,520,322,"GameFontHighlightSmall"):SetText("Click to load   •   Shift-click to save   •   /gifts CODE")
local quote=label(win,350,487,290)
local help=label(win,350,515,470,"GameFontHighlightSmall")
local reset=button(win,601,483,80,28,"Revert",function() loadPlan(data.code) end)
local apply=button(win,688,483,138,28,"Equip",function()
    if not data.loaded or not valid(plan) then return end
    local cost=price(plan)
    if cost>data.points then say("You need "..(cost-data.points).." more Gift Points.") return end
    local cmd="SET:"..plan..":"..cost
    if cost>0 then confirm("Permanently learn this plan for "..cost.." Gift Points?\nYour damage bonus stays the same.",cmd)
    else send(cmd) end
end)

local function badge(n,cost)
    return learned(n) and mint.."learned" or gold..cost.." pt"
end
refresh=function()
    header:SetText(mint..data.points.." points     "..frost..data.total.." lifetime     "..gold..("+%.1f%% PvE damage"):format(data.total/10))
    info:SetText(dim.."Account-wide   •   Every Gift adds +0.1% damage forever.   "..white..
        (data.total==0 and "First eligible kill guaranteed!" or ("Guaranteed within "..(250-data.dry).." eligible kills.")))
    for i=1,4,3 do
        local n=digit(plan,i)
        tabs[i].text:SetText((i==1 and "A   " or "B   ")..white..(n>0 and branch[n][1][1] or "Pick a skill"))
        light(tabs[i],slot==i)
    end
    local k,star=digit(plan,7),digit(plan,8)
    keepTitle:SetText(gold.."Keepsake    "..white..(k>0 and branch[k][6][1] or "Choose one passive"))
    for i=1,6 do
        local b=ornaments[i]
        local a=digit(plan,1)==i and "A  " or digit(plan,4)==i and "B  " or ""
        b.name:SetText((a~="" and mint..a or learned(6*i-5) and gold or white)..branch[i][1][1])
        light(b,a~="") light(keeps[i],k==i)
        b.pic:SetAlpha(a~="" and 1 or .72)
    end
    local skill=branch[selected]
    title:SetText(skill[1][1].."    "..badge(6*selected-5,1))
    about:SetText(skill[1][2])
    for i=2,5 do
        local b=choices[i]
        local f=i<=3 and 1 or 2
        light(b,digit(plan,slot)==selected and digit(plan,slot+f)==(i-2)%2+1)
        b.text:SetText(white..skill[i][1].."    "..badge(6*(selected-1)+i,prices[i]))
        tip(b,skill[i][1],skill[i][2])
    end
    local id=pair(plan)
    local options=id and stars[id]
    for i=1,2 do
        local b=combos[i]
        light(b,star==i)
        b.text:SetText(options and (white..options[i][1].."   "..badge(36+id+(i-1)*15,i==1 and 2 or 100)) or (i==1 and "Star   /   2 points" or "Wild Star   /   +100"))
        tip(b,options and options[i][1] or "Combine your skills",options and options[i][2] or "Pick two different skills to preview this pair.")
    end
    crown.text:SetText(star>0 and options[star][1] or "Combine at the Star")
    light(crown,star>0)
    summary:SetText(options and options[math.max(star,1)][2] or dim.."Preview all six skills. Hold the pointer over a choice for details.")
    drop:SetText(frost..("Gift chance   %.1f%%"):format(1+data.luck/10)..white.."       Anima   "..data.anima)
    local cost=price(plan)
    quote:SetText(gold..cost.." points   "..(cost>data.points and "|cffff9f80"..(cost-data.points).." missing" or mint..(data.points-cost).." left"))
    apply.text:SetText(cost>0 and "Learn & equip" or plan==data.code and "Equipped" or "Equip free")
    help:SetText(dim.."Includes prerequisites   •   Swaps are free outside combat.")
    for i=1,3 do light(plans[i],db[i]~=nil) end
end
loadPlan=function(code)
    if not valid(code) then say("Invalid plan code.") return end
    plan=code
    slot=digit(plan,1)>0 and 1 or digit(plan,4)>0 and 4 or 1
    selected=math.max(1,digit(plan,slot))
    refresh()
end

local bar=CreateFrame("Frame","UncappedGiftBar",UIParent)
bar:SetSize(174,49) bar:SetPoint("CENTER",0,-178)
skin(bar) move(bar)
local opener=button(bar,6,6,36,37,"",function() UncappedGiftToggle() end)
image(opener,giftIcon,30)
tip(opener,"The Wishing Tree","Open /gifts. Drag the frame edge to move. Use /gifts bar to hide or restore. Bind keys under The Wishing Tree.")
local buttons={}
for i=1,3 do
    local key=({"A","B","C"})[i]
    local b=button(bar,7+i*41,6,37,37,"",function() UncappedGiftCast(key) end)
    b.pic=image(b,starIcon,33)
    b.key=label(b,2,1,29,"GameFontNormalSmall") b.key:SetText(key)
    b.text:SetFontObject("GameFontNormalLarge")
    buttons[i]=b
end
function UncappedGiftCast(key)
    if not data.loaded then send("OPEN") return end
    if key=="C" and digit(data.code,8)==0 or key=="A" and digit(data.code,1)==0 or key=="B" and digit(data.code,4)==0 then
        UncappedGiftToggle() return
    end
    send(key)
end
renderBar=function()
    local code=data.code
    for i,b in ipairs(buttons) do
        local n=digit(code,i==3 and 8 or i*3-2)
        local desc=n>0 and (i==3 and stars[pair(code)][n] or branch[n][1])
        b.pic:SetTexture("Interface\\Icons\\"..(i==3 and starIcon or icons[n] or giftIcon))
        b.pic:SetAlpha(n==0 and .18 or 1)
        tip(b,desc and desc[1] or "Choose a Gift",desc and (desc[2].."\n\n"..(i==3 and "Uses A and B together." or "24 second cooldown.")) or "Click to visit the Wishing Tree.")
    end
    if db.hidden or data.total==0 then bar:Hide() else bar:Show() end
end
bar:SetScript("OnUpdate",function(self,elapsed)
    self.elapsed=(self.elapsed or 0)+elapsed
    if self.elapsed<.1 then return end
    self.elapsed=0
    for i,b in ipairs(buttons) do
        local remain=math.ceil((data.cd[i] or math.max(data.cd[1],data.cd[2]))-GetTime())
        b.text:SetText(remain>0 and remain or "")
        b.pic:SetDesaturated(remain>0)
    end
end)
bar:Hide()
function UncappedGiftToggle(code)
    if win:IsShown() and not code then win:Hide() return end
    if InCombatLockdown() then say("Open the tree after combat.") return end
    loadPlan(code or data.code)
    win:Show()
    send("OPEN")
end
SLASH_UNCAPPEDGIFTS1="/gifts"
SLASH_UNCAPPEDGIFTS2="/gift"
SlashCmdList.UNCAPPEDGIFTS=function(args)
    args=strtrim(args or "")
    if args=="bar" then db.hidden=not db.hidden renderBar()
    elseif args=="mute" then db.mute=not db.mute say(db.mute and "Gift announcements off." or "Gift announcements on.")
    elseif args~="" then UncappedGiftToggle(args)
    else UncappedGiftToggle() end
end

local events=CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("CHAT_MSG_ADDON")
events:SetScript("OnEvent",function(self,event,prefix,msg,channel,sender)
    if event=="PLAYER_LOGIN" then
        UncappedGiftPlans=UncappedGiftPlans or {}
        db=UncappedGiftPlans
    elseif event=="PLAYER_ENTERING_WORLD" then
        self.delay=1
        self:SetScript("OnUpdate",function(self,elapsed)
            self.delay=self.delay-elapsed
            if self.delay<=0 then
                send("OPEN")
                if data.loaded then self:SetScript("OnUpdate",nil) else self.delay=8 end
            end
        end)
    elseif event=="PLAYER_REGEN_DISABLED" then win:Hide()
    elseif prefix=="UNC" and msg and msg:sub(1,5)=="GIFT:" and sender==UnitName("player") then
        local _,cmd,a,b,c,d,e,f,g,h,i,j,k=strsplit(":",msg)
        if cmd=="ERR" then say(a)
        elseif cmd=="OK" and valid(a) then loadPlan(a) say("Build equipped.")
        elseif cmd=="WARD" and not db.mute then say("Shield   "..a.."   /   "..(tonumber(b)/1000).."s")
        elseif cmd=="STATE" and valid(g) and f and #f==66 and tonumber(k) then
            local initial=not data.loaded
            data.loaded=true
            data.total,data.points,data.dry,data.luck,data.anima=tonumber(a),tonumber(b),tonumber(c),tonumber(d),tonumber(e)
            data.known,data.code=f,g
            data.cd={GetTime()+tonumber(h)/1000,GetTime()+tonumber(i)/1000}
            if tonumber(j)>0 and not db.mute then
                say(mint.."+"..j.." Gift    "..white..b.." banked    "..gold..("+%.1f%% damage"):format(data.total/10).."    "..frost.."/gifts")
                if data.total==tonumber(j) then PlaySound("LEVELUPSOUND") end
            end
            if initial and plan==empty then loadPlan(g) else refresh() end
            renderBar()
        end
    end
end)

