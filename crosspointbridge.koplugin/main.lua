-- SPDX-License-Identifier: AGPL-3.0-or-later
local WidgetContainer=require('ui/widget/container/widgetcontainer')
local UIManager=require('ui/uimanager')
local InfoMessage=require('ui/widget/infomessage')
local logger=require('logger')
local dir=debug.getinfo(1,'S').source:match('@(.+)/[^/]+$') or '.'
local Bridge=WidgetContainer:extend{name='crosspointbridge',is_doc_only=false}
local ROOT='/mnt/us/documents/CrossPoint'
local PORT=8085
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
    if not self.auto_pending or not G_reader_settings:isTrue(AUTOSTART_KEY) then return end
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
function Bridge:onNetworkConnected() self:tryAutostart() end
function Bridge:stop()
    self:cancelAutostart()
    if self.tick then UIManager:unschedule(self.tick); self.tick=nil end
    if self.server then self.server:stop(); self.server=nil end
    if self.rule then
        if not command('iptables -D INPUT '..self.rule..' 2>/dev/null') then logger.warn('CrossBridge: firewall removal failed') end
        self.rule=nil
    end
end
function Bridge:start(quiet)
    self:cancelAutostart()
    if self.server then return end
    local ip,subnet=ipaddress(); if not ip then notify('Connect to a trusted private Wi-Fi network first.'); return end
    local ok,err=pcall(function()
        local Server=dofile(dir..'/server.lua')
        self.server=Server:new(ROOT,ip,PORT); self.server:start()
        local rule='-i wlan0 -s '..subnet..' -d '..ip..' -p tcp --dport '..PORT..' -m conntrack --ctstate NEW -j ACCEPT'
        if not command('iptables -C INPUT '..rule..' 2>/dev/null') then
            assert(command('iptables -I INPUT 1 '..rule),'Cannot open firewall port')
            self.rule=rule -- Remove only a rule inserted by this instance.
        end
        self.tick=function()
            if not self.server then return end
            local success,e=pcall(self.server.poll,self.server)
            if not success then logger.warn('CrossBridge:',e); self:stop(); return end
            UIManager:scheduleIn(#self.server.clients>0 and 0.01 or 0.25,self.tick)
        end
        UIManager:scheduleIn(0.05,self.tick)
    end)
    if not ok then self:stop(); notify('CrossBridge failed: '..tostring(err)); return end
    if not quiet then notify('CrossBridge running\n'..ip..':'..PORT..'\nBooks: '..ROOT..'\nTrusted home Wi-Fi only.') end
end
function Bridge:addToMainMenu(items)
    items.crosspointbridge={text='CrossBridge',sorting_hint='network',sub_item_table={
        {text_func=function() return self.server and 'Stop server' or 'Start server' end,callback=function() if self.server then self:stop(); notify('CrossBridge stopped') else self:start() end end},
        {text='Start automatically with KOReader',checked_func=function() return G_reader_settings:isTrue(AUTOSTART_KEY) end,
            callback=function()
                local enabled=not G_reader_settings:isTrue(AUTOSTART_KEY)
                G_reader_settings:saveSetting(AUTOSTART_KEY,enabled)
                G_reader_settings:flush()
                if not enabled then self:cancelAutostart() end
            end},
        {text='Server information',callback=function() notify(self.server and ('Running: '..self.server.ip..':'..PORT..'\n'..ROOT) or 'Server stopped') end},
    }}
end
function Bridge:onSuspend() self:stop() end
function Bridge:onEnterStandby() self:stop() end
function Bridge:onNetworkDisconnected() self:stop() end
function Bridge:onExit() self:stop() end
function Bridge:stopPlugin() self:stop(); return true end
return Bridge
