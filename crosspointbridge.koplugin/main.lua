-- SPDX-License-Identifier: AGPL-3.0-or-later
local WidgetContainer=require('ui/widget/container/widgetcontainer')
local UIManager=require('ui/uimanager')
local InfoMessage=require('ui/widget/infomessage')
local logger=require('logger')
local dir=debug.getinfo(1,'S').source:match('@(.+)/[^/]+$') or '.'
local Bridge=WidgetContainer:extend{name='crosspointbridge',is_doc_only=false}
local ROOT='/mnt/us/documents/CrossPoint'
local PORT=8085
local ROOT_KEY='crossbridge_destination'
local RESUME_KEY='crossbridge_resume'
local UDP_KEY='crossbridge_udp_discovery'
local MDNS_KEY='crossbridge_mdns'
local ok,lfs=pcall(require,'lfs'); if not ok then lfs=require('libs/libkoreader-lfs') end
local DOCS='/mnt/us/documents'
local function safeRoot(path)
    if type(path)~='string' then return end
    path=path:gsub('/+$','')
    if path:sub(1,#DOCS+1)~=DOCS..'/' then return end
    local current=DOCS
    if lfs.symlinkattributes(current,'mode')~='directory' then return end
    for part in path:sub(#DOCS+2):gmatch('[^/]+') do
        if part:sub(1,1)=='.' or part:lower():match('%.sdr$') or part:find('[%c\\]') then return end
        current=current..'/'..part
        local mode=lfs.symlinkattributes(current,'mode')
        if mode~='directory' and not (current==ROOT and mode==nil) then return end
    end
    return current
end
local function root() return safeRoot(G_reader_settings:readSetting(ROOT_KEY) or ROOT) end
local AUTOSTART_KEY="crossbridge_autostart"
local function notify(s) UIManager:show(InfoMessage:new{text=s}) end
local function command(s) local a=os.execute(s); return a==0 or a==true end
-- Kindle Wi-Fi only for this experimental release. Fail closed on unknown networks.
local function octets(s)
    local a,b,c,d=s:match('^(%d+)%.(%d+)%.(%d+)%.(%d+)$')
    if not a then return end
    local t={tonumber(a),tonumber(b),tonumber(c),tonumber(d)}
    for _,v in ipairs(t) do if v>255 then return end end
    return t
end
local function ipaddress()
    local f=io.popen('ifconfig wlan0 2>/dev/null'); if not f then return end
    local out=f:read('*a'); f:close()
    local ip=out:match('inet addr:(%d+%.%d+%.%d+%.%d+)') or out:match('inet%s+(%d+%.%d+%.%d+%.%d+)')
    local t=ip and octets(ip)
    if not t then return end
    if not (t[1]==10 or (t[1]==172 and t[2]>=16 and t[2]<=31) or (t[1]==192 and t[2]==168)) then return end
    local mask=out:match('Mask:(%d+%.%d+%.%d+%.%d+)') or out:match('netmask%s+(%d+%.%d+%.%d+%.%d+)')
    local m=mask and octets(mask); if not m then return end
    local prefix=0; local zero=false; local net={}
    for i=1,4 do
        local n=0
        for bit=7,0,-1 do
            local v=2^bit
            if math.floor(m[i]/v)%2==1 then
                if zero then return end
                prefix=prefix+1
                if math.floor(t[i]/v)%2==1 then n=n+v end
            else zero=true end
        end
        net[i]=n
    end
    -- Do not expose an unexpectedly broad network.
    if prefix<16 or prefix>30 then return end
    return ip,table.concat(net,'.')..'/'..prefix
end
function Bridge:cancelAutostart()
    if self.auto_task then UIManager:unschedule(self.auto_task); self.auto_task=nil end
    self.auto_pending=false
end
function Bridge:tryAutostart()
    if not self.auto_pending or self.suspended then return end
    if not ipaddress() then return end -- Wait for Wi-Fi, without enabling it ourselves.
    self:cancelAutostart()
    self:start(true)
end
function Bridge:init()
    self.ui.menu:registerToMainMenu(self)
    if G_reader_settings:isTrue(AUTOSTART_KEY) then
        self.auto_pending=true
        self.auto_task=function() self.auto_task=nil; self:tryAutostart() end
        UIManager:scheduleIn(1,self.auto_task)
    end
end
function Bridge:armResume()
    self:cancelAutostart()
    self.auto_pending=true
    local remaining=12
    local function retry()
        self.auto_task=nil
        if not self.auto_pending or self.suspended then return end
        self:tryAutostart()
        remaining=remaining-1
        if self.auto_pending and remaining>0 then self.auto_task=retry; UIManager:scheduleIn(5,retry) end
    end
    self.auto_task=retry; UIManager:scheduleIn(1,retry)
end
function Bridge:onNetworkConnected() self:tryAutostart() end
function Bridge:addRule(rule)
    if not command('iptables -C INPUT '..rule..' 2>/dev/null') then
        if not command('iptables -I INPUT 1 '..rule) then return false end
        self.rules[#self.rules+1]=rule
    end
    return true
end
function Bridge:stop()
    self.resume_intent=false
    self:cancelAutostart()
    if self.tick then UIManager:unschedule(self.tick); self.tick=nil end
    if self.server then self.server:stop(); self.server=nil end
    if self.discovery then self.discovery:stop(); self.discovery=nil end
    for _,rule in ipairs(self.rules or {}) do
        if not command('iptables -D INPUT '..rule..' 2>/dev/null') then logger.warn('CrossBridge: firewall removal failed') end
    end
    self.rules={}

end
function Bridge:start(quiet)
    self:cancelAutostart()
    if self.server then return end
    local ip,subnet=ipaddress(); if not ip then if not quiet then notify('Connect to a trusted private Wi-Fi network first.') end; return end
    local destination=root(); if not destination then notify('CrossBridge: invalid destination folder. Choose a folder under documents.'); return end
    self.rules={}
    local ok,err=pcall(function()
        local Server=dofile(dir..'/server.lua')
        self.server=Server:new(destination,ip,PORT); self.server:start()
        local rule='-i wlan0 -s '..subnet..' -d '..ip..' -p tcp --dport '..PORT..' -m conntrack --ctstate NEW -j ACCEPT'
        assert(self:addRule(rule),'Cannot open firewall port')
        local Discovery=dofile(dir..'/discovery.lua')
        self.discovery=Discovery:new(ip,subnet)
        local function optional(kind, rules)
            local ok,e=self.discovery:start(kind)
            if not ok then logger.warn('CrossBridge '..kind..':',e); return end
            local before=#self.rules
            for _,r in ipairs(rules) do
                if not self:addRule(r) then
                    self.discovery[kind]:close(); self.discovery[kind]=nil
                    for i=#self.rules,before+1,-1 do
                        if command('iptables -D INPUT '..self.rules[i]..' 2>/dev/null') then table.remove(self.rules,i) end
                    end
                    logger.warn('CrossBridge: discovery firewall failed'); return
                end
            end
        end
        local udpbase='-i wlan0 -s '..subnet..' -p udp --dport '
        if G_reader_settings:readSetting(MDNS_KEY)~=false then
            optional('mdns',{udpbase..'5353 -d 224.0.0.251 -j ACCEPT',udpbase..'5353 -d '..ip..' -j ACCEPT'})
        end
        if G_reader_settings:isTrue(UDP_KEY) then optional('udp',{udpbase..'8134 -j ACCEPT'}) end
        self.tick=function()
            if not self.server then return end
            local success,e=pcall(self.server.poll,self.server)
            if not success then logger.warn('CrossBridge:',e); self:stop(); return end
            if self.discovery then local good,de=pcall(self.discovery.poll,self.discovery); if not good then logger.warn('CrossBridge discovery:',de) end end
            UIManager:scheduleIn(#self.server.clients>0 and 0.01 or 0.25,self.tick)
        end
        UIManager:scheduleIn(0.05,self.tick)
    end)
    if not ok then self:stop(); notify('CrossBridge failed: '..tostring(err)); return end
    if not quiet then notify('CrossBridge running\n'..ip..':'..PORT..'\nBooks: '..destination..'\nTrusted home Wi-Fi only.') end
end
function Bridge:chooseFolder()
    if self.server then notify('Stop CrossBridge before changing the destination.'); return end
    local PathChooser=require('ui/widget/pathchooser')
    UIManager:show(PathChooser:new{select_directory=true,select_file=false,show_files=false,
        path=(root() and lfs.symlinkattributes(root(),'mode')=='directory') and root() or DOCS,onConfirm=function(path)
            local selected=safeRoot(path)
            if not selected then notify('Choose an existing, non-hidden subfolder of /mnt/us/documents.'); return end
            G_reader_settings:saveSetting(ROOT_KEY,selected); G_reader_settings:flush()
            notify('CrossBridge destination:\n'..selected)
        end})
end
function Bridge:addToMainMenu(items)
    items.crosspointbridge={text='CrossBridge',sorting_hint='network',checked_func=function() return self.server~=nil end,sub_item_table={
        {text_func=function() return self.server and 'Stop server' or 'Start server' end,callback=function() if self.server then self:stop(); notify('CrossBridge stopped') else self:start() end end},
        {text='Start automatically with KOReader',checked_func=function() return G_reader_settings:isTrue(AUTOSTART_KEY) end,
            callback=function()
                local enabled=not G_reader_settings:isTrue(AUTOSTART_KEY)
                G_reader_settings:saveSetting(AUTOSTART_KEY,enabled)
                G_reader_settings:flush()
                if not enabled then self:cancelAutostart() end
            end},
        {text='Resume server after sleep',checked_func=function() return G_reader_settings:isTrue(RESUME_KEY) end,
            callback=function() local enabled=not G_reader_settings:isTrue(RESUME_KEY); G_reader_settings:saveSetting(RESUME_KEY,enabled); G_reader_settings:flush(); if not enabled then self.resume_intent=false; self:cancelAutostart() end end},
        {text='Destination folder',callback=function() self:chooseFolder() end},
        {text='Reset destination to default',callback=function() if self.server then notify('Stop CrossBridge first.'); return end; G_reader_settings:saveSetting(ROOT_KEY,ROOT); G_reader_settings:flush(); notify(ROOT) end},
        {text='Local hostname (crossbridge.local)',checked_func=function() return G_reader_settings:readSetting(MDNS_KEY)~=false end,
            callback=function() if self.server then notify('Stop CrossBridge first.'); return end; G_reader_settings:saveSetting(MDNS_KEY,G_reader_settings:readSetting(MDNS_KEY)==false); G_reader_settings:flush() end},
        {text='Experimental UDP discovery',checked_func=function() return G_reader_settings:isTrue(UDP_KEY) end,
            callback=function() if self.server then notify('Stop CrossBridge first.'); return end; G_reader_settings:saveSetting(UDP_KEY,not G_reader_settings:isTrue(UDP_KEY)); G_reader_settings:flush() end},
        {text='Server information',callback=function()
            local s=self.server; local d=self.discovery
            notify(s and ('Running: '..s.ip..':'..PORT..'\n'..s.root..'\nHostname: '..(d and d.mdns and 'crossbridge.local:8085' or 'unavailable')..'\nUDP discovery: '..(d and d.udp and 'on' or 'off')) or ('Server stopped\nDestination: '..(root() or 'invalid'))) end},
    }}
end
function Bridge:onSuspend()
    local intent=G_reader_settings:isTrue(RESUME_KEY) and (self.server~=nil or self.resume_intent or self.auto_pending)
    self:stop(); self.suspended=true; self.resume_intent=intent
end
function Bridge:onEnterStandby() self:onSuspend() end
function Bridge:onResume()
    self.suspended=false
    if self.resume_intent and G_reader_settings:isTrue(RESUME_KEY) then self.resume_intent=false; self:armResume() end
end
function Bridge:onLeaveStandby() self:onResume() end
function Bridge:onNetworkDisconnected()
    local intent=G_reader_settings:isTrue(RESUME_KEY) and (self.server~=nil or self.resume_intent or self.auto_pending)
    self:stop(); self.resume_intent=intent
    if intent and not self.suspended then self:armResume() end
end
function Bridge:onExit() self:stop() end
-- KOReader replaces the plugin instance when switching between the reader and file browser.
function Bridge:onCloseWidget() self:stop() end
function Bridge:stopPlugin() self:stop(); return true end
return Bridge
