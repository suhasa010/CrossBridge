-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Small IPv4-only responder. No DNS-SD service browsing or conflict probing.
local socket=require('socket')
local D={}; D.__index=D
local GROUP='224.0.0.251'
local NAME='\11crossbridge\5local\0'
local function u16(n) return string.char(math.floor(n/256)%256,n%256) end
local function u32(n) return u16(math.floor(n/65536))..u16(n%65536) end
local function r16(s,p) local a,b=s:byte(p,p+1); if b then return a*256+b end end
local function name(s,p)
    local labels,seen,nextpos={}, {},nil
    for _=1,40 do
        local n=s:byte(p); if not n or seen[p] then return end; seen[p]=true
        if n==0 then return table.concat(labels,'.'):lower(),nextpos or p+1 end
        if n>=192 then
            local b=s:byte(p+1); if not b then return end
            nextpos=nextpos or p+2; p=(n-192)*256+b+1
        elseif n<=63 and p+n<=#s then
            labels[#labels+1]=s:sub(p+1,p+n); p=p+n+1
        else return end
    end
end
local function ipbytes(ip)
    local a={}; for n in ip:gmatch('%d+') do a[#a+1]=tonumber(n) end
    return string.char(a[1],a[2],a[3],a[4])
end
local function packet(ip,ttl,id,question,legacy)
    return u16(id or 0)..u16(0x8400)..u16(question and 1 or 0)..u16(1)..u16(0)..u16(0)..(question or '')..
        NAME..u16(1)..u16(legacy and 1 or 0x8001)..u32(ttl)..u16(4)..ipbytes(ip)
end
function D.response(s,ip,port)
    if #s<12 or #s>1500 then return end
    local flags=r16(s,3); local count=r16(s,5)
    if math.floor(flags/2048)~=0 or count<1 or count>16 then return end
    local p=13
    for _=1,count do
        local n,q=name(s,p); if not q then return end
        local typ,cls=r16(s,q),r16(s,q+2); if not cls then return end
        if n=='crossbridge.local' and (typ==1 or typ==255) and cls%32768==1 then
            local legacy=port~=5353
            local question=legacy and (NAME..u16(typ)..u16(1)) or nil
            return packet(ip,legacy and 10 or 120,legacy and r16(s,1) or 0,question,legacy),legacy or cls>=32768
        end
        p=q+4
    end
end
local function numeric(ip)
    local a,b,c,d=ip:match('^(%d+)%.(%d+)%.(%d+)%.(%d+)$')
    if not a then return end
    return ((tonumber(a)*256+tonumber(b))*256+tonumber(c))*256+tonumber(d)
end
function D:new(ip,subnet)
    local network,prefix=subnet:match('^([^/]+)/(%d+)$')
    return setmetatable({ip=ip,network=numeric(network),span=2^(32-tonumber(prefix))},self)
end
function D:localPeer(ip)
    local n=numeric(ip)
    return n and n>=self.network and n<self.network+self.span
end
function D:start(kind)
    local u,err=(socket.udp4 or socket.udp)(); if not u then return nil,err end
    local ok,e=pcall(function()
        if kind=='mdns' then
            assert(u:setoption('reuseaddr',true)); pcall(u.setoption,u,'reuseport',true)
            assert(u:setsockname('*',5353))
            assert(u:setoption('ip-add-membership',{multiaddr=GROUP,interface=self.ip}))
            assert(u:setoption('ip-multicast-if',self.ip)); assert(u:setoption('ip-multicast-ttl',255))
        else assert(u:setsockname('*',8134)) end
        assert(u:settimeout(0))
    end)
    if not ok then u:close(); return nil,e end
    self[kind]=u
    if kind=='mdns' then u:sendto(packet(self.ip,120),GROUP,5353) end
    return true
end
function D:poll()
    for _,kind in ipairs({'mdns','udp'}) do
        local u=self[kind]
        if u then for _=1,4 do
            local s,ip,p=u:receivefrom(1500); if not s then break end
            if self:localPeer(ip) and kind=='mdns' then
                local answer,unicast=D.response(s,self.ip,p)
                if answer then u:sendto(answer,unicast and ip or GROUP,unicast and p or 5353) end
            elseif self:localPeer(ip) and kind=='udp' and s=='hello' then
                -- Legacy firmware discovery includes a WS port hint. We only implement HTTP.
                u:sendto('crosspoint (on crossbridge);8086',ip,p)
            end
        end end
    end
end
function D:stop()
    if self.mdns then pcall(self.mdns.sendto,self.mdns,packet(self.ip,0),GROUP,5353) end
    for _,k in ipairs({'mdns','udp'}) do if self[k] then self[k]:close(); self[k]=nil end end
end
return D
