-- SPDX-License-Identifier: AGPL-3.0-or-later
local socket = require('socket')
local DocumentRegistry = require('document/documentregistry')
local ok,lfs = pcall(require,'lfs')
if not ok then lfs = require('libs/libkoreader-lfs') end
local S = {}
S.__index = S
local MAX = 200*1024*1024
local MAX_LIST = 4096
local function check(v,msg) if not v then error(msg or 'Operation failed',0) end return v end
local function valid(n)
    return type(n)=='string' and #n>0 and #n<=240 and n:sub(1,1)~='.' and not n:lower():match('%.sdr$') and not n:find('[%z\1-\31/\\:<>"|?*]') and not n:match('[ .]$')
end
-- Use the registered document providers, including compound extensions.
-- ACSM is a fulfillment ticket handled by the separate ACSM plugin.
local function supported(n)
    local lower=n:lower()
    if lower:match('%.acsm$') then return true end
    if DocumentRegistry.getProviders then
        return DocumentRegistry:getProviders(lower) ~= nil
    end
    return DocumentRegistry:hasProvider(lower) == true
end
local function mode(p) return lfs.symlinkattributes(p,'mode') end
local function folder(root,path)
    check(type(path)=='string' and path:sub(1,1)=='/', 'Invalid path')
    check(mode(root)=='directory','Root unavailable')
    for n in path:gmatch('[^/]+') do
        check(valid(n),'Invalid folder name'); root=root..'/'..n
        check(mode(root)=='directory','Folder unavailable')
    end
    return root
end
local function exists(dir,name)
    for n in lfs.dir(dir) do if n:lower()==name:lower() then return true end end
    return false
end
local function quote(s)
    return '"'..s:gsub('[%z\1-\31\\"]',function(c) return string.format('\\u%04x',c:byte()) end)..'"'
end
local function decode(s) return (s:gsub('%+',' '):gsub('%%(%x%x)',function(h) return string.char(tonumber(h,16)) end)) end
local function query(url)
    local route,qs=url:match('^([^?]*)%??(.*)$'); local args={}
    for k,v in qs:gmatch('([^&=]+)=([^&]*)') do args[decode(k)]=decode(v) end
    return route,args
end
local function headers(s)
    local h={}
    for line in (s..'\r\n'):gmatch('(.-)\r\n') do
        local k,v=line:match('^([^:]+):%s*(.-)%s*$')
        check(k and not h[k:lower()],'Invalid headers'); h[k:lower()]=v
    end
    return h
end
local function boundary(h)
    local ct=h['content-type'] or ''
    check(ct:lower():match('^multipart/form%-data%s*;'),'Expected multipart/form-data')
    local b=ct:match('boundary%s*=%s*"([^"\r\n]+)"') or ct:match('boundary%s*=%s*([^;%s]+)')
    check(b and #b<=70 and not b:find('[%z\1-\31]'),'Invalid boundary'); return b
end
local function part(h)
    local d=h['content-disposition'] or ''
    check(d:lower():match('^form%-data%s*;'),'Invalid part')
    return d:match('[;%s]name%s*=%s*"([^"]*)"'),d:match('[;%s]filename%s*=%s*"([^"]*)"')
end
local function cleanup(c)
    if c.file then pcall(c.file.close,c.file); c.file=nil end
    if c.tmp then os.remove(c.tmp); c.tmp=nil end
end
local reasons={[200]='OK',[400]='Bad Request',[403]='Forbidden',[404]='Not Found',[409]='Conflict',[413]='Payload Too Large',[500]='Internal Server Error'}
local function reply(c,code,body,json)
    cleanup(c)
    c.out='HTTP/1.1 '..code..' '..reasons[code]..'\r\nConnection: close\r\nContent-Type: '..(json and 'application/json' or 'text/plain; charset=utf-8')..'\r\nContent-Length: '..#body..'\r\n\r\n'..body
    c.phase='send'; c.buf=''; c.sent=0
end
function S:new(root,ip,port)
    return setmetatable({root=root,ip=ip,port=port,clients={},seq=0},self)
end
function S:start()
    if not mode(self.root) then check(lfs.mkdir(self.root),'Cannot create destination') end
    check(mode(self.root)=='directory','Invalid destination')
    local listener,err=socket.bind(self.ip,self.port); check(listener,err)
    self.listener=listener; listener:settimeout(0); self.started=socket.gettime()
end
function S:stop()
    if self.listener then self.listener:close(); self.listener=nil end
    for _,c in ipairs(self.clients) do cleanup(c); c.sock:close() end
    self.clients={}
end
function S:list(path)
    local dir=folder(self.root,path); local entries={}
    for n in lfs.dir(dir) do
        if valid(n) then
            local a=lfs.symlinkattributes(dir..'/'..n)
            if a and (a.mode=='directory' or (a.mode=='file' and supported(n))) then
                check(#entries<MAX_LIST,'Directory listing too large')
                entries[#entries+1]='{"name":'..quote(n)..',"size":'..(a.mode=='directory' and 0 or a.size)..',"isDirectory":'..tostring(a.mode=='directory')..'}'
            end
        end
    end
    table.sort(entries); return '['..table.concat(entries,',')..']'
end
function S:request(c,head)
    local line,rest=head:match('^(.-)\r\n(.*)$'); check(line,'Invalid request')
    local method,url=line:match('^(%u+) (%S+) HTTP/1%.[01]$'); check(method,'Invalid request')
    local h=headers(rest); local route,args=query(url); c.path=args.path or '/'
    if method=='GET' then
        if route=='/api/status' then
            reply(c,200,'{"device":"Kindle KOReader","version":"0.9.0","ip":'..quote(self.ip)..',"mode":"STA","rssi":0,"freeHeap":0,"uptime":'..math.floor((socket.gettime()-self.started)*1000)..'}',true)
        elseif route=='/api/files' then reply(c,200,self:list(c.path),true)
        else reply(c,404,'Not implemented') end
        return
    end
    if method~='POST' or (route~='/upload' and route~='/mkdir') then reply(c,403,'Operation disabled'); return end
    check(not h['transfer-encoding'],'Transfer encoding unsupported')
    local length=h['content-length']; check(length and length:match('^%d+$'),'Content-Length required')
    c.remaining=tonumber(length); check(c.remaining>0,'Empty request')
    if c.remaining>(route=='/mkdir' and 32768 or MAX+65536) then reply(c,413,'Request too large'); return end
    c.boundary=boundary(h); c.route=route; c.phase=route=='/mkdir' and 'mkdir' or 'part'
    if route=='/upload' then c.dir=folder(self.root,c.path) end
    if h.expect and h.expect:lower()=='100-continue' then c.interim='HTTP/1.1 100 Continue\r\n\r\n'; c.interim_sent=0 end
end
function S:mkdir(c)
    local b='--'..c.boundary; local s=c.buf; local fields={}
    check(s:sub(1,#b+2)==b..'\r\n','Invalid form')
    local pos=#b+3
    while true do
        local e=s:find('\r\n\r\n',pos,true); check(e,'Invalid form')
        local name=part(headers(s:sub(pos,e-1)))
        local nextpos=s:find('\r\n'..b,e+4,true); check(nextpos,'Invalid form')
        if name=='name' or name=='path' then fields[name]=s:sub(e+4,nextpos-1) end
        local after=nextpos+2+#b
        if s:sub(after,after+1)=='--' then check(s:sub(after+2)=='' or s:sub(after+2)=='\r\n','Invalid form ending'); break end
        check(s:sub(after,after+1)=='\r\n','Invalid form'); pos=after+2
    end
    local n=fields.name; check(valid(n),'Invalid name'); local dir=folder(self.root,fields.path or '/')
    if exists(dir,n) then reply(c,409,'Folder already exists'); return end
    check(lfs.mkdir(dir..'/'..n),'Cannot create folder'); reply(c,200,'Folder created')
end
function S:write(c,data)
    if #data==0 then return end
    c.written=c.written+#data; check(c.written<=MAX,'File too large')
    check(c.file:write(data),'Disk write failed')
end
function S:body(c)
    if c.phase=='mkdir' then
        if #c.buf==c.remaining then self:mkdir(c) end
        return
    end
    if c.phase=='part' then
        local e=c.buf:find('\r\n\r\n',1,true)
        if not e then check(#c.buf<32768 and #c.buf<c.remaining,'Invalid multipart headers'); return end
        local first='--'..c.boundary..'\r\n'; check(c.buf:sub(1,#first)==first,'Invalid multipart opening')
        local _,n=part(headers(c.buf:sub(#first+1,e-1)))
        check(valid(n) and supported(n),'Unsupported document format')
        if exists(c.dir,n) then reply(c,409,'File already exists'); return end
        c.target=c.dir..'/'..n; self.seq=self.seq+1
        local tmp=c.dir..'/.crosspoint-'..os.time()..'-'..self.seq..'.part'
        check(not mode(tmp),'Temporary file exists'); c.file=check(io.open(tmp,'wb'),'Cannot create temporary file'); c.tmp=tmp
        c.written=0; c.marker='\r\n--'..c.boundary; c.ending=c.marker..'--'; c.phase='upload'
        c.remaining=c.remaining-(e+3); c.buf=c.buf:sub(e+4)
    end
    if c.phase=='upload' then
        check(#c.buf<=c.remaining,'Unexpected extra data')
        if #c.buf==c.remaining then
            local tail=c.ending; local data
            if c.buf:sub(-#tail-2)==tail..'\r\n' then data=c.buf:sub(1,-#tail-3)
            elseif c.buf:sub(-#tail)==tail then data=c.buf:sub(1,-#tail-1) end
            check(data and not data:find(c.marker,1,true),'Invalid final multipart boundary')
            self:write(c,data); check(c.written>0,'Empty file')
            check(c.file:close(),'Disk close failed'); c.file=nil
            if exists(c.dir,c.target:match('[^/]+$')) then reply(c,409,'File already exists'); return end
            check(os.rename(c.tmp,c.target),'Cannot save file'); c.tmp=nil
            reply(c,200,'File uploaded successfully: '..c.target:match('[^/]+$')); return
        end
        local keep=#c.ending+2; local n=#c.buf-keep
        if n>0 then
            local m=c.buf:find(c.marker,1,true); check(not m or m>n,'Unexpected multipart delimiter')
            self:write(c,c.buf:sub(1,n)); c.buf=c.buf:sub(n+1); c.remaining=c.remaining-n
        end
    end
end
function S:step(c)
    if socket.gettime()-c.last>20 then return false end
    if c.interim then
        local n,err,last=c.sock:send(c.interim,c.interim_sent+1); c.interim_sent=n or last or c.interim_sent
        if n then c.interim=nil elseif err~='timeout' then return false end
        return true
    end
    if c.phase=='send' then
        local n,err,last=c.sock:send(c.out,c.sent+1); c.sent=n or last or c.sent
        return not n and err=='timeout'
    end
    local data,err,partial=c.sock:receive(16384); data=data or partial or ''
    if #data>0 then c.last=socket.gettime(); c.buf=c.buf..data end
    if c.phase=='headers' then
        local e=c.buf:find('\r\n\r\n',1,true)
        if e then
            check(e<=32768,'Headers too large'); local head=c.buf:sub(1,e-1); c.buf=c.buf:sub(e+4); self:request(c,head)
        else check(#c.buf<=32768,'Headers too large') end
    end
    if c.phase=='part' or c.phase=='upload' or c.phase=='mkdir' then
        check(#c.buf<=c.remaining,'Unexpected extra data'); self:body(c)
    end
    if c.phase=='send' then return true end
    return not err or err=='timeout'
end
function S:poll()
    if not self.listener then return end
    for _=1,2 do
        if #self.clients>=4 then break end
        local s=self.listener:accept(); if not s then break end
        s:settimeout(0); self.clients[#self.clients+1]={sock=s,phase='headers',buf='',last=socket.gettime()}
    end
    local start=socket.gettime()
    for i=#self.clients,1,-1 do
        local c=self.clients[i]; local ok,keep=pcall(self.step,self,c)
        if not ok then reply(c,400,tostring(keep)); keep=true end
        if not keep then cleanup(c); c.sock:close(); table.remove(self.clients,i) end
        if socket.gettime()-start>0.012 then break end
    end
end
return S
