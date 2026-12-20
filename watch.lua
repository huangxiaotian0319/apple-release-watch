-- Apple release watcher for OpenWrt / iStoreOS. No external Lua modules needed
-- beyond the router's existing luci.jsonc. All network requests verify TLS.
local json = require('luci.jsonc')
local ROOT = os.getenv('APPLE_WATCH_ROOT') or '/root/apple-release-watch'
local TMP = os.getenv('APPLE_WATCH_TMP') or '/tmp/apple-release-watch'
local FIXTURES = os.getenv('APPLE_WATCH_FIXTURES')
local DRY = arg and arg[1] == '--dry-run'
-- The release feed is a list with history, not one current build. An entry is news only for a while:
-- when Apple republishes the feed (2026-12-01: new address, 272 entries instead of 51), older entries are
-- recorded without a push, and more new entries than MAX_BURST in one run are announced as one summary.
local NOW = tonumber(os.getenv('APPLE_WATCH_NOW')) or os.time()   -- the tests replay captures from a known day
local MAX_AGE = 7*86400
local MAX_BURST = 20
-- Systems that can be watched. Each is queried as one reference device that still receives current updates.
-- iPadOS uses the iOS audiences with an iPad as the device.
local SYSTEMS = {'iOS','iPadOS','macOS','watchOS','tvOS','visionOS','audioOS'}
local DEVICE = {
  iOS      = {aud='iOS',      asset='com.apple.MobileAsset.SoftwareUpdate',    product='iPhone16,1',       board='D83AP',   version='18.0', build='22A3354', min=18},
  iPadOS   = {aud='iOS',      asset='com.apple.MobileAsset.SoftwareUpdate',    product='iPad16,3',         board='J717AP',  version='18.0', build='22A3354', min=18},
  macOS    = {aud='macOS',    asset='com.apple.MobileAsset.MacSoftwareUpdate', product='Mac14,2',          board='J413AP',  version='15.0', build='24A335',  min=15},
  watchOS  = {aud='watchOS',  asset='com.apple.MobileAsset.SoftwareUpdate',    product='Watch7,8',         board='N217sAP', version='11.0', build='22R349',  min=11},
  tvOS     = {aud='tvOS',     asset='com.apple.MobileAsset.SoftwareUpdate',    product='AppleTV14,1',      board='J473AP',  version='18.0', build='22J357',  min=26},
  visionOS = {aud='visionOS', asset='com.apple.MobileAsset.SoftwareUpdate',    product='RealityDevice14,1',board='N301AP',  version='2.0',  build='22N320',  min=26},
  audioOS  = {aud='audioOS',  asset='com.apple.MobileAsset.SoftwareUpdate',    product='AudioAccessory5,1',board='B520AP',  version='18.0', build='22J357',  min=26},
}
-- Systems that ship from the same train: a release of one is stable evidence for the other.
local PAIR = {iOS='iPadOS',iPadOS='iOS',tvOS='audioOS',audioOS='tvOS'}
local function read(p) local f=io.open(p,'rb'); if not f then return nil end; local s=f:read('*a'); f:close(); return s end
local function write(p,s) local f=assert(io.open(p,'wb')); assert(f:write(s)); assert(f:close()) end
local function decode(s) local ok,d=pcall(json.parse,s or ''); if ok and type(d)=='table' then return d end end
local function load(p) return decode(read(p)) end
local function save(p,d) write(p..'.new',json.stringify(d)); assert(os.rename(p..'.new',p)) end
-- settings.json {"systems": {"iOS": true, "watchOS": false, ...}}; a system that is not mentioned is watched.
local function enabled_systems()
  local settings=load(ROOT..'/settings.json') or {}
  local chosen=type(settings.systems)=='table' and settings.systems or {}
  local enabled,names={}, {}
  for _,s in ipairs(SYSTEMS) do
    enabled[s]=chosen[s]~=false
    if enabled[s] then names[#names+1]=s end
  end
  return enabled,names
end
local function quote(s) return "'"..tostring(s):gsub("'", "'\\''").."'" end
local function valid_aud(v) return type(v)=='string' and v:match('^[%x%-]+$')~=nil end
local function log(s) print(os.date('%Y-%m-%d %H:%M:%S')..' '..s); os.execute('logger -t apple-release-watch '..quote(s)) end
local function vtuple(v) local t={}; for n in tostring(v or ''):gmatch('%d+') do t[#t+1]=tonumber(n) end; return t end
local function vle(a,b)  -- a <= b
  for i=1,math.max(#a,#b) do
    local x,y=a[i] or 0,b[i] or 0
    if x~=y then return x<y end
  end
  return true
end
local histpath = ROOT..'/history.log'
local function hist(text)
  if DRY then return end
  pcall(function()
    local old = read(histpath) or ''
    if #old > 262144 then pcall(os.rename, histpath, histpath..'.1') end
    local f = assert(io.open(histpath, 'ab')); f:write(os.date('%Y-%m-%d %H:%M:%S')..' '..text..'\n'); f:close()
  end)
end
local function http(url,body,push)
  -- Only a Bark server the user configured may be plain http (self-hosted in the LAN).
  local proto=(push and url:match('^http://')) and '=http,https' or '=https'
  local command='curl --silent --show-error --location --proto '..proto..' --proto-redir '..proto..' --connect-timeout 3 --max-time 7 --max-filesize 2097152'
  if url=='https://gdmf.apple.com/v2/assets' then command=command..' --cacert '..quote(ROOT..'/apple-root.pem') end
  if push then command=command..' --connect-timeout 8 --max-time 15' end
  if body then write(TMP..'/request.json',json.stringify(body)); command=command..' -H '..quote('Content-Type: application/json')..' --data-binary @'..quote(TMP..'/request.json') end
  local p=assert(io.popen(command..' -o '..quote(TMP..'/response').." -w '%{http_code}' "..quote(url)..' 2>'..quote(TMP..'/curl-error')))
  local status=p:read('*a'); p:close()
  if status~='200' then
    local err=(read(TMP..'/curl-error') or ''):match('^([^\n]*)') or ''
    error('HTTP '..tostring(status)..(err~='' and (' '..err) or ''))
  end
  return assert(read(TMP..'/response'))
end
local function b64(s)
  local alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local values={}; for i=1,#alphabet do values[alphabet:sub(i,i)]=i-1 end
  s=s:gsub('-','+'):gsub('_','/')
  local output,buffer,bits={},0,0
  for c in s:gmatch('.') do
    local v=values[c]
    if v then buffer=buffer*64+v; bits=bits+6
      if bits>=8 then bits=bits-8; output[#output+1]=string.char(math.floor(buffer/2^bits)%256); buffer=buffer%2^bits end
    end
  end
  return table.concat(output)
end
local function xml(s)
  return (s or ''):gsub('<!%[CDATA%[(.-)%]%]>','%1'):gsub('&lt;','<'):gsub('&gt;','>'):gsub('&quot;','"'):gsub('&apos;',"'"):gsub('&amp;','&')
end
local MONTHS={Jan=1,Feb=2,Mar=3,Apr=4,May=5,Jun=6,Jul=7,Aug=8,Sep=9,Oct=10,Nov=11,Dec=12}
local ZONES={UT=0,UTC=0,GMT=0,Z=0,EST=-5,EDT=-4,CST=-6,CDT=-5,MST=-7,MDT=-6,PST=-8,PDT=-7}
-- "Mon, 30 Nov 2026 10:00:00 PST" -> seconds since 1970; nil when the date cannot be read
local function pubtime(text)
  local d,mon,y,h,mi,sec,zone=tostring(text or ''):match('(%d+)%s+(%a+)%s+(%d%d%d%d)%s+(%d+):(%d+):?(%d*)%s*(%S*)')
  local m=MONTHS[mon or '']
  if not m then return nil end
  local offset=ZONES[zone]
  if not offset then
    local sign,zh,zm=zone:match('^([+-])(%d%d):?(%d%d)$')
    if not sign then return nil end
    offset=(tonumber(zh)+tonumber(zm)/60)*(sign=='-' and -1 or 1)
  end
  local a=math.floor((14-m)/12)
  local yy,mm=tonumber(y)+4800-a,m+12*a-3
  local day=tonumber(d)+math.floor((153*mm+2)/5)+365*yy+math.floor(yy/4)-math.floor(yy/100)+math.floor(yy/400)-32045-2440588
  return day*86400+tonumber(h)*3600+tonumber(mi)*60+(tonumber(sec) or 0)-offset*3600
end
local function rss_records(raw,enabled)
  assert(raw:find('<rss') and raw:find('</rss>'),'invalid RSS')
  local records,stable,known,released,index={}, {},0,{},{}
  for _,name in ipairs(SYSTEMS) do stable[name]={} end
  for item in raw:gmatch('<item[^>]*>(.-)</item>') do
    local title=xml(item:match('<title[^>]*>(.-)</title>'))
    local system
    for _,name in ipairs(SYSTEMS) do
      if title:match('^'..name..'%s') then system=name; break end
    end
    if system then
      known=known+1
      local beta=title:lower():find('beta')~=nil
      local rc=title:match('%sRC[%s%(]')~=nil
      local idstable,channel
      if beta then idstable,channel='dev','开发者测试版'
      elseif rc then idstable,channel='dev','开发者 RC'
      else idstable,channel='stable','正式版' end
      local build=title:match('%(([^()]+)%)%s*$') or title
      if idstable=='stable' then
        stable[system][build]=true
        local pair=PAIR[system]
        if pair then stable[pair][build]=true end
      end
      if enabled[system] then
        local released=xml(item:match('<pubDate[^>]*>(.-)</pubDate>'))
        local id=system..'|'..idstable..'|'..build
        local published=pubtime(released)
        local i=index[id] or #records+1
        if not records[i] or (published and published>(records[i].published or 0)) then
          index[id]=i
          records[i]={id=id,system=system,channel=channel,title=title,build=build,
            released=released,published=published,url='https://developer.apple.com/news/releases/'}
        end
      end
      if idstable=='stable' then released[#released+1]={system=system,version=title:match('^%S+%s+([%d%.]+)')} end
    end
  end
  assert(known>0,'RSS has no system release items')
  return records,stable,released
end
local function ota_records(raw,system,kind,stable)
  local data=decode(raw)
  if not data then
    local payload=raw:match('^[%w_%-]+%.([%w_%-]+)%.')
    data=payload and decode(b64(payload))
  end
  assert(data and type(data.Assets)=='table','invalid OTA response')
  local records,seen,deferred={},{},0
  for _,asset in ipairs(data.Assets) do
    local build,version=asset.Build,asset.OSVersion
    assert(type(build)=='string' and type(version)=='string','invalid OTA asset')
    if not seen[build] then
      seen[build]=true
      version=version:gsub('^9%.9%.','')
      local rvi=asset.RestoreVersionInfo or {}
      local doc=tostring(asset.SUDocumentationID or asset.DocumentationID or '')
      local isseed=rvi.IsSeed==true or build:match('%l$')~=nil or doc:lower():find('beta')~=nil
      if kind=='release' then
        if not isseed then
          records[#records+1]={id=system..'|stable|'..build,system=system,channel='正式版',build=build,version=version,
            title=system..' '..version..' ('..build..')',released=tostring(data.PostingDate or ''),
            url='https://developer.apple.com/news/releases/'}
        end
      elseif isseed then
        if kind=='developer' then
          local n=doc:match('[Bb]eta(%d+)')
          records[#records+1]={id=system..'|dev|'..build,system=system,channel='开发者测试版',build=build,
            title=system..' '..version..' beta'..(n and (' '..n) or '')..' ('..build..')',
            released=tostring(data.PostingDate or ''),url='https://developer.apple.com/news/releases/'}
        else
          local n=doc:match('[Pp]ublic[Bb]eta(%d+)')
          records[#records+1]={id=system..'|public|'..build,system=system,channel='公测版',build=build,
            title=system..' '..version..' 公测版'..(n and (' '..n) or '')..' ('..build..')',
            released=tostring(data.PostingDate or ''),url='https://beta.apple.com/'}
        end
      else
        local st=stable(build,version)
        if st==false then
          if kind=='developer' then
            records[#records+1]={id=system..'|dev|'..build,system=system,channel='开发者 RC',build=build,
              title=system..' '..version..' RC ('..build..')',released=tostring(data.PostingDate or ''),
              url='https://developer.apple.com/news/releases/'}
          else
            records[#records+1]={id=system..'|public|'..build,system=system,channel='公测 RC',build=build,
              title=system..' '..version..' 公测 RC ('..build..')',released=tostring(data.PostingDate or ''),
              url='https://beta.apple.com/'}
          end
        elseif st==nil then deferred=deferred+1 end
        -- st==true: a released build, no record. st==nil: unknown, deferred to a later run.
      end
    end
  end
  return records,deferred
end
local function fetch_all(requests)
  local results={}
  if FIXTURES then
    for _,r in ipairs(requests) do
      local raw=read(FIXTURES..'/'..r.id)
      results[r.id]=raw and {ok=true,raw=raw} or {ok=false,error='fixture missing'}
    end
    return results
  end
  for _,r in ipairs(requests) do os.remove(TMP..'/resp-'..r.id) end
  local blocks={}
  for _,r in ipairs(requests) do
    if r.body then write(TMP..'/req-'..r.id..'.json',json.stringify(r.body)) end
    local b={'url = "'..r.url..'"','silent','location','proto = "=https"','proto-redir = "=https"',
      'connect-timeout = 5','max-time = 10','max-filesize = 2097152',
      'output = "'..TMP..'/resp-'..r.id..'"','write-out = "'..r.id..' %{http_code} %{exitcode} %{errormsg}\\n"'}
    if r.gdmf then
      b[#b+1]='cacert = "'..ROOT..'/apple-root.pem"'
      b[#b+1]='header = "Content-Type: application/json"'
      b[#b+1]='data-binary = "@'..TMP..'/req-'..r.id..'.json"'
    end
    blocks[#blocks+1]=table.concat(b,'\n')
  end
  write(TMP..'/batch.conf',table.concat(blocks,'\nnext\n')..'\n')
  local p=assert(io.popen('curl --silent --show-error --parallel --parallel-max 5 --config '..quote(TMP..'/batch.conf')..' 2>'..quote(TMP..'/curl-parallel-error')))
  local out=p:read('*a'); p:close()
  for line in ((out or '')..'\n'):gmatch('(.-)\n') do
    local id,code,exit,err=line:match('^(%S+)%s+(%d+)%s+(%d+)%s*(.-)%s*$')
    if id then
      local resp=read(TMP..'/resp-'..id)
      local ok=code=='200' and exit=='0' and resp~=nil
      local error='HTTP '..code
      if exit~='0' then error=error..' curl '..exit..': '..err end
      results[id]={ok=ok,raw=resp,error=error}
    end
  end
  for _,r in ipairs(requests) do
    if not results[r.id] then results[r.id]={ok=false,error='curl returned no result'} end
  end
  return results
end
local function migrate(state,sources)
  if state.version==2 then return 0,{} end
  local added=0
  local pending_keys={}
  for id in pairs(state.seen) do
    local s,ch,title=id:match('^([^|]+)|([^|]+)|(.*)$')
    if s and (s=='iOS' or s=='macOS') then
      local nk
      if ch=='正式版' then nk=s..'|stable|'..(title:match('%(([^()]+)%)%s*$') or title)
      elseif ch=='开发者测试版' or ch=='开发者 RC' then nk=s..'|dev|'..(title:match('%(([^()]+)%)%s*$') or title) end
      if nk then pending_keys[#pending_keys+1]=nk end
    end
  end
  for _,nk in ipairs(pending_keys) do
    if not state.seen[nk] then state.seen[nk]=true; added=added+1 end
  end
  state.version=2
  state.baseline_wait=state.baseline_wait or {}
  local baseline={}
  for _,src in ipairs(sources) do
    if not state.sources[src.id] then state.baseline_wait[src.id]=true; baseline[#baseline+1]=src.id end
  end
  return added,baseline
end
-- Bark targets from config.json: "bark_urls" (links such as https://api.day.app/KEY, or bare keys for the
-- official server) or the older single "bark_key". Anything after the key in a pasted link is ignored.
local function bark_link(v)
  if type(v)~='string' then return end
  v=v:gsub('^%s+',''):gsub('%s+$','')
  local scheme,authority,key=v:match('^(https?)://([^/?#%s]+)/([^/?#]+)')
  if not scheme then scheme,authority,key='https','api.day.app',v end
  -- Validate the entire first segment. Never turn a typo into a different device's key.
  if #key<9 or #key>64 or not key:match('^[%w_%-]+$') then return end
  local host,port=authority:match('^(.+):(%d+)$')
  if port and (tonumber(port)<1 or tonumber(port)>65535) then return end
  host=host or authority
  if not host:match('^[%w_][%w._%-]*$') and not host:match('^%[[%x:.]+%]$') then return end
  return scheme..'://'..authority:lower(),key
end
-- Check all installer inputs before touching an existing config. Read keys from stdin.
if arg[1]=='--check-bark-urls' then
  local links=decode(io.read('*a'))
  if not links or #links==0 then os.exit(1) end
  for _,link in ipairs(links) do if not bark_link(link) then os.exit(1) end end
  return
end
-- Targets come from "bark_keys" entries {"url","name","systems"}: a key can carry a note name and
-- choose per system; a system that is not mentioned (or no systems table at all) receives everything.
-- The older "bark_urls" list and the single "bark_key" still work and mean "receives everything".
local function bark_targets(config)
  local list,seen={}, {}
  local function add(v,name,systems)
    local base,key=bark_link(v)
    if base and not seen[base..'/'..key] then
      seen[base..'/'..key]=true
      list[#list+1]={base=base,key=key,name=type(name)=='string' and name or '',systems=type(systems)=='table' and systems or {}}
    end
  end
  config=config or {}
  if type(config.bark_keys)=='table' then
    for _,e in ipairs(config.bark_keys) do
      if type(e)=='table' then add(e.url,e.name,e.systems) end
    end
  end
  if #list==0 and type(config.bark_urls)=='table' then for _,v in ipairs(config.bark_urls) do add(v) end end
  if #list==0 then add(config.bark_key) end
  return list
end
local function summary_body(records)
  return function(systems)
    local n,titles=0,{}
    for _,r in ipairs(records) do
      if systems[r.system]~=false then
        n=n+1
        if n<=5 then titles[n]=r.title end
      end
    end
    if n>0 then
      return 'Apple 的发布源一次列出了 '..n..' 个没有记录过的版本，通常是 Apple 重建了发布源。为避免刷屏没有逐条推送，已全部记录。最新的几条：\n'..table.concat(titles,'\n')
    end
  end
end
-- Cache one snapshot per run. A key can move or be renamed, so identify it by its
-- normalized link, without copying the link into state, logs or a command line.
local destinations
local function targets()
  if destinations then return destinations end
  local list=bark_targets(load(ROOT..'/config.json'))
  for _,t in ipairs(list) do
    local path=TMP..'/target-id'
    local pipe=assert(io.popen('sha256sum > '..quote(path),'w'))
    assert(pipe:write(t.base,'/',t.key)); pipe:close()
    t.id=(read(path) or ''):match('^(%x+)')
    os.remove(path)
    assert(t.id and #t.id==64,'cannot identify Bark target')
  end
  destinations=list
  return list
end
local function send_target(t,title,body,url)
  if FIXTURES then
    if read(TMP..'/push-fail') or read(TMP..'/push-fail-'..t.key) or t.key:find('fail',1,true) then error('fixture push failure') end
    local f=assert(io.open(TMP..'/pushes.log','ab'))
    f:write(json.stringify({title=title,body=body,url=url,target=t.base..'/'..t.key})..'\n'); f:close()
    return
  end
  local response=decode(http(t.base..'/push',{device_key=t.key,title=title,body=body,group='Apple 系统更新',url=url,isArchive='1'},true))
  assert(response and tonumber(response.code)==200,'Bark rejected push')
end
local function push(title,body,url,system,only)
  local all=targets()
  if #all==0 and not only then error('no Bark link configured',0) end
  local accepted,total,failures,missing=0,0,{},{}
  for i,t in ipairs(all) do
    if (not only or only[t.id]) and (not system or t.systems[system]~=false) then
      local text=body
      if type(body)=='function' then text=body(t.systems) end
      if text then
        total=total+1
        local ok,err=pcall(send_target,t,title,text,url)
        if ok then accepted=accepted+1
        else
          missing[t.id]=true
          failures[#failures+1]=(t.name~='' and t.name or ('地址 '..i))..'：'..tostring(err):gsub('^.-:%d+: ','')
        end
      end
    end
  end
  return accepted,total,failures,missing
end
local function backoff(job)
  job.delay=math.min(3600,(job.delay or 30)*2)
  job.due=NOW+job.delay
end
local function selftest()
  assert(b64('eyJvayI6dHJ1ZX0')=='{"ok":true}')
  local feed='<rss><item><title>iOS 27.2 beta 4 (24B5110a)</title></item><item><title>iPadOS 27.2 (24A1)</title></item><item><title>macOS 27.1 (26A1)</title></item><item><title>watchOS 27.2 RC (24S1)</title></item><item><title>tvOS 27.2 (24K1)</title></item></rss>'
  local r,stable=rss_records(feed,{iOS=true,macOS=true})
  assert(#r==2 and r[1].id=='iOS|dev|24B5110a' and r[1].channel=='开发者测试版' and r[2].id=='macOS|stable|26A1' and r[2].channel=='正式版')
  -- an iPadOS release is stable evidence for iOS too, whether or not iPadOS is watched
  assert(stable.iOS['24A1']==true and stable.iPadOS['24A1']==true and stable.macOS['26A1']==true and stable.iOS['24B5110a']==nil and stable.watchOS['24S1']==nil)
  r=rss_records(feed,{iOS=true,iPadOS=true,macOS=true,watchOS=true})
  assert(#r==4 and r[2].id=='iPadOS|stable|24A1' and r[2].title=='iPadOS 27.2 (24A1)' and r[4].id=='watchOS|dev|24S1' and r[4].channel=='开发者 RC')
  assert(#rss_records(feed,{})==0)
  assert(pubtime('Mon, 30 Nov 2026 10:00:00 PST')==1796061600 and pubtime('Mon, 11 May 2026 10:00:00 PDT')==1778518800
    and pubtime('Thu, 01 Jan 1970 00:00:00 GMT')==0 and pubtime('Tue, 29 Feb 2028 23:59:59 +0000')==1835481599
    and pubtime('Mon, 30 Nov 2026 19:00:00 +0100')==1796061600 and pubtime('30 Nov 2026 10:00 -0800')==1796061600)
  assert(pubtime('')==nil and pubtime(nil)==nil and pubtime('yesterday')==nil and pubtime('Mon, 30 Foo 2026 10:00:00 PST')==nil and pubtime('Mon, 30 Nov 2026 10:00:00 XYZ')==nil)
  local dated=rss_records('<rss><item><title>iOS 27.3 beta 3 (24C5058a)</title><pubDate>Mon, 30 Nov 2026 10:00:00 PST</pubDate></item><item><title>iOS 1 (1A1)</title></item></rss>',{iOS=true})
  assert(dated[1].published==1796061600 and dated[2].published==nil)
  assert(not pcall(rss_records,'<rss><item><title>Xcode 27 (27A1)</title></item></rss>',{iOS=true}))
  local w=ota_records('{"Assets":[{"Build":"22U95","OSVersion":"11.6.2","SUDocumentationID":"watchOS1162Short"},{"Build":"24S132","OSVersion":"27.2.1","SUDocumentationID":"watchOS2721Long"},{"Build":"24S132","OSVersion":"27.2.1"}]}','watchOS','release',function() return nil end)
  assert(#w==2 and w[1].id=='watchOS|stable|22U95' and w[2].title=='watchOS 27.2.1 (24S132)')
  assert(vle(vtuple('11.6.1'),vtuple('11.6.2')) and vle(vtuple('27.2'),vtuple('27.2.0')) and not vle(vtuple('27.10'),vtuple('27.9.9')) and #vtuple('x')==0)
  local _,_,rel=rss_records(feed,{})
  assert(#rel==3 and rel[1].system=='iPadOS' and rel[1].version=='27.2' and rel[2].system=='macOS' and rel[2].version=='27.1' and rel[3].system=='tvOS' and rel[3].version=='27.2')
  -- tvOS / visionOS / audioOS feed entries are classified like the others when watched
  local tv=rss_records('<rss><item><title>tvOS 27.2 (24K1)</title></item><item><title>visionOS 27.3 beta 2 (24N5298d)</title></item><item><title>audioOS 27.2 (24K1)</title></item></rss>',{tvOS=true,visionOS=true,audioOS=true})
  assert(#tv==3 and tv[1].id=='tvOS|stable|24K1' and tv[2].id=='visionOS|dev|24N5298d' and tv[3].system=='audioOS')
  local t=bark_targets({bark_key='key-123456789'})
  assert(#t==1 and t[1].base=='https://api.day.app' and t[1].key=='key-123456789')
  t=bark_targets({bark_key='ignored-when-urls-exist',bark_urls={' https://api.day.app/AbCdEf123456/ ','https://api.day.app/AbCdEf123456/标题/内容','http://bark.lan:8080/selfhosted-key-1','bare-key-12345','https://api.day.app/short','ftp://x/y-123456789',42}})
  assert(#t==3 and t[1].base=='https://api.day.app' and t[1].key=='AbCdEf123456' and t[2].base=='http://bark.lan:8080' and t[2].key=='selfhosted-key-1' and t[3].key=='bare-key-12345')
  assert(#bark_targets({})==0 and #bark_targets(nil)==0)
  -- bark_keys entries: url normalization, note name, per-system choice; they win over the old formats
  t=bark_targets({bark_urls={'https://api.day.app/old-000000001'},bark_keys={
    {url=' https://api.day.app/AbCdEf123456/标题 ',name='主力机',systems={macOS=false}},
    {url='bare-key-12345'},
    {url='https://api.day.app/AbCdEf123456',name='重复的去重'},
    {url='bad'},42}})
  assert(#t==2 and t[1].key=='AbCdEf123456' and t[1].name=='主力机' and t[1].systems.macOS==false and t[2].key=='bare-key-12345' and t[2].name=='' and t[2].systems.macOS==nil)
  local ota=ota_records('{"Assets":[{"Build":"24B156","OSVersion":"9.9.27.2.1","SUDocumentationID":"iOS2721Long"}]}','iOS','release',function() return nil end)
  assert(#ota==1 and ota[1].id=='iOS|stable|24B156' and ota[1].title=='iOS 27.2.1 (24B156)')
  local function kinds(isseed,doc,st,expect_n)
    local asset={Build='24C1',OSVersion='9.9.27.3',SUDocumentationID=doc}
    if isseed~=nil then asset.RestoreVersionInfo={IsSeed=isseed} end
    local d=ota_records(json.stringify({Assets={asset}}),'iOS','developer',function() return st end)
    local p=ota_records(json.stringify({Assets={asset}}),'iOS','public',function() return st end)
    return d,p
  end
  local d,p=kinds(true,'iOS273Beta2',nil); assert(#d==1 and d[1].channel=='开发者测试版' and d[1].title=='iOS 27.3 beta 2 (24C1)' and #p==1 and p[1].channel=='公测版' and p[1].title=='iOS 27.3 公测版 (24C1)')
  d,p=kinds(nil,'iOS273PublicBeta2',nil); assert(#d==1 and d[1].title=='iOS 27.3 beta 2 (24C1)' and #p==1 and p[1].title=='iOS 27.3 公测版 2 (24C1)')
  d,p=kinds(nil,'iOS273Short',true); assert(#d==0 and #p==0)
  d,p=kinds(nil,'iOS273Short',false); assert(#d==1 and d[1].channel=='开发者 RC' and d[1].title=='iOS 27.3 RC (24C1)' and #p==1 and p[1].channel=='公测 RC' and p[1].title=='iOS 27.3 公测 RC (24C1)')
  d,p=kinds(nil,'iOS273Short',nil); assert(#d==0 and #p==0) -- unknown stability defers
  -- the old bug: a non-seed iOS asset with a 9.9. version offered by a public audience that is stable gives no record
  local bug=ota_records('{"Assets":[{"Build":"23H131","OSVersion":"9.9.26.7.3","SUDocumentationID":"iOS2673Short"}]}','iOS','public',function(b) return b=='23H131' end)
  assert(#bug==0)
  assert(#ota_records('{"Assets":[]}','iOS','release',function() return nil end)==0)
  assert(not pcall(ota_records,'{"oops":true}','iOS','release',function() return nil end))
  -- migration v2
  local ms={seen={['iOS|正式版|iOS 27.2.1 (24B156)']=true,['macOS|开发者 RC|macOS 26.7.4 RC (25G422)']=true,['iOS|public|24B5110a']=true},sources={['apple-releases']=true},initialized=true}
  local fake_sources={{id='apple-releases'},{id='iOS-release'},{id='iOS-public-27'}}
  local added,baseline=migrate(ms,fake_sources)
  assert(added==2 and ms.version==2 and ms.seen['iOS|stable|24B156']==true and ms.seen['macOS|dev|25G422']==true
    and ms.seen['iOS|public|24B5110a']==true and ms.seen['iOS|正式版|iOS 27.2.1 (24B156)']==true
    and #baseline==2 and ms.baseline_wait['iOS-release']==true and ms.baseline_wait['iOS-public-27']==true)
  print('SELFTEST PASS: base64, RSS ids/stable set/systems, OTA kinds seed/stable/RC/defer, 9.9 strip, Bark links, migration keys')
end
if arg[1]=='--self-test' then selftest(); return end
local enabled,enabled_names=enabled_systems()
local function manual_push(title,body,url,label)
  local ok,accepted,total,failures=pcall(push,title,body,url)
  if not ok then print('BARK '..label..' FAILED: '..tostring(accepted)); os.exit(1) end
  if accepted>0 then print(string.format('BARK %s ACCEPTED %d/%d',label,accepted,total)) end
  for _,f in ipairs(failures) do print('BARK '..label..' FAILED: '..f) end
  if #failures>0 then os.exit(1) end
end
if arg[1]=='--test-push' then
  local which=#enabled_names>0 and table.concat(enabled_names,' / ') or '（没有开启任何系统）'
  manual_push('Apple 更新监控已启用',which..'：正式版、开发者测试版、RC、公测版。\n北京时间 00:00–08:59 每分钟、其余时间每 5 分钟检查，首次建立基线不刷历史版本。','https://developer.apple.com/news/releases/','TEST')
  return
end
if arg[1]=='--sample-push' then
  local records=rss_records(http('https://developer.apple.com/news/releases/rss/releases.rss'),enabled)
  local r=assert(records[1],'no current release found')
  manual_push('Apple 版本抓取测试 · '..r.channel,r.title..'\n构建号：'..r.build..'\n发布时间：'..r.released..'\n来源：Apple 官方发布源\n这是一条手动测试通知。',r.url,'SAMPLE')
  return
end
local t0=os.time()
local statepath=ROOT..'/state.json'
local state=load(statepath)
assert(state or not read(statepath),'state.json is corrupt; refusing to reset dedup state')
state=state or {seen={},sources={},started=os.time(),version=2,first={}}
state.seen=state.seen or {}; state.sources=state.sources or {}; state.first=state.first or {}
local before=json.stringify(state)
local fresh=not state.initialized
local audiences=assert(load(ROOT..'/audiences.json'),'missing audiences.json')
local lastrefresh=tonumber(read(TMP..'/audiences-refresh')) or 0
if not FIXTURES and os.time()-lastrefresh>86400 then
  local ok,result=pcall(function()
    local d=decode(http('https://raw.githubusercontent.com/littlebyteorg/appledb/main/tasks/audiences.json'))
    assert(d and d.iOS and d.macOS,'invalid audience registry')
    assert(valid_aud(d.iOS.release) and valid_aud(d.macOS.release),'invalid audience registry')
    for _,name in ipairs({'iOS','macOS','watchOS'}) do
      local a=d[name]
      if a~=nil then
        assert(type(a)=='table' and valid_aud(a.release),'invalid audience registry')
        for _,t in ipairs({a.developer,a.public}) do
          for _,id in pairs(t or {}) do assert(valid_aud(id),'invalid audience ID') end
        end
      end
    end
    if d.iOS.alternate and d.iOS.alternate.release~=nil then assert(valid_aud(d.iOS.alternate.release),'invalid audience ID') end
    return d
  end)
  if ok then
    audiences=result
    if not DRY and json.stringify(audiences)~=json.stringify(load(ROOT..'/audiences.json')) then save(ROOT..'/audiences.json',audiences) end
    if not DRY then write(TMP..'/audiences-refresh',tostring(os.time())) end
  else
    if not DRY then write(TMP..'/audiences-refresh',tostring(os.time()-82800)) end -- retry in ~1 h
    log('Audience registry refresh failed; using saved registry')
  end
end
local stableset,stableok,stablever={},{},{}
for _,name in ipairs(SYSTEMS) do stableset[name]={}; stableok[name]=true; stablever[name]={} end
-- highest released version seen in this run, per system and major version
local function note_released(system,version)
  local t=vtuple(version)
  if not t[1] then return end
  for _,name in ipairs({system,PAIR[system]}) do
    local cur=stablever[name][t[1]]
    if not cur or vle(cur,t) then stablever[name][t[1]]=t end
  end
end
local function stable_for(system)
  local pair=PAIR[system]
  return function(build,version)
    if state.seen[system..'|stable|'..build] or stableset[system][build] then return true end
    if pair and (state.seen[pair..'|stable|'..build] or stableset[pair][build]) then return true end
    if stableok[system] then
      -- A beta channel that still offers an older release of the same major version is not offering an RC.
      local t=vtuple(version)
      local top=t[1] and stablever[system][t[1]]
      if top and vle(t,top) then return true end
      return false
    end
  end
end
local sources={}
if #enabled_names>0 then
  sources[1]={id='apple-releases',kind='rss',url='https://developer.apple.com/news/releases/rss/releases.rss?t='..os.time()}
end
local function add_ota(id,system,kind,audience)
  if not valid_aud(audience) then return end
  local d=DEVICE[system]
  sources[#sources+1]={id=id,system=system,kind=kind,url='https://gdmf.apple.com/v2/assets',gdmf=true,
    body={ClientVersion=2,AssetType=d.asset,AssetAudience=audience,ProductType=d.product,HWModelStr=d.board,
      ProductVersion=d.version,Build=d.build,BuildVersion=d.build}}
end
for _,system in ipairs(SYSTEMS) do
  local d=DEVICE[system]
  local aud=audiences[d.aud]
  if enabled[system] and type(aud)=='table' then
    add_ota(system..'-release',system,'release',aud.release)
    if type(aud.alternate)=='table' then add_ota(system..'-alternate-release',system,'release',aud.alternate.release) end
    local majors,list={}, {}
    for major in pairs(aud.developer or {}) do majors[major]=true end
    for major in pairs(aud.public or {}) do majors[major]=true end
    for major in pairs(majors) do if (tonumber(major) or 0)>=d.min then list[#list+1]=major end end
    table.sort(list,function(a,b) return tonumber(a)<tonumber(b) end)
    for _,major in ipairs(list) do
      local dev=aud.developer and aud.developer[major]
      local pub=aud.public and aud.public[major]
      if dev then add_ota(system..'-developer-'..major,system,'developer',dev) end
      if pub then add_ota(system..'-public-'..major,system,'public',pub) end
    end
  end
end
-- state migration to version 2: build-based dedup keys for the old title-based ones
local migrated_keys,migrated_baseline=migrate(state,sources)
if migrated_keys>0 or #migrated_baseline>0 then
  hist('MIGRATED v2 | +'..migrated_keys..' keys | baseline: '..table.concat(migrated_baseline,','))
end
state.baseline_wait=state.baseline_wait or {}
if fresh then
  for _,src in ipairs(sources) do state.baseline_wait[src.id]=true end
end
-- Installations from before the per-system switches watched iOS and macOS.
if type(state.systems)~='table' then state.systems=state.initialized and {iOS=true,macOS=true} or {} end
-- A system that was just switched on starts with a silent baseline: what Apple offers now is recorded,
-- only later builds are announced. Switching it off forgets that, so switching it on again starts over.
local switched_on={}
for _,system in ipairs(SYSTEMS) do
  if enabled[system] and not state.systems[system] then
    state.systems[system]=true
    if not fresh then
      switched_on[#switched_on+1]=system
      state.baseline_wait['apple-releases|'..system]=true
      for _,src in ipairs(sources) do if src.system==system then state.baseline_wait[src.id]=true end end
    end
  elseif not enabled[system] and state.systems[system] then
    state.systems[system]=nil
    state.baseline_wait['apple-releases|'..system]=nil
    for id in pairs(state.baseline_wait) do if id:sub(1,#system+1)==system..'-' then state.baseline_wait[id]=nil end end
    hist('SYSTEM-OFF '..system)
  end
end
if #switched_on>0 then hist('SYSTEM-ON '..table.concat(switched_on,',')..' | baseline') end
local requests={}
for _,s in ipairs(sources) do requests[#requests+1]={id=s.id,url=s.url,body=s.body,gdmf=s.gdmf} end
local results=fetch_all(requests)
-- Apple's update catalog now and then answers a single connection with a TLS error. Failed sources are
-- asked again on new connections, twice at most, before they count as failed for this round.
local retried_ids,retried={}, {}
for attempt=1,2 do
  local retry,parts={}, {}
  for _,s in ipairs(sources) do
    if not results[s.id].ok then
      retry[#retry+1]={id=s.id,url=s.url,body=s.body,gdmf=s.gdmf}
      parts[#parts+1]=s.id..'='..tostring(results[s.id].error)
      if not retried[s.id] then retried[s.id]=true; retried_ids[#retried_ids+1]=s.id end
    end
  end
  if #retry==0 then break end
  print('RETRY '..table.concat(parts,'; '))
  if attempt==2 and not FIXTURES then os.execute('sleep 1') end
  for id,res in pairs(fetch_all(retry)) do results[id]=res end
end
local health=load(TMP..'/health.json') or {}
health.down=health.down or {}; health.recovered=health.recovered or {}
health.pushfail=nil  -- older versions only kept a boolean; pending builds now live in state.json
do
  local active={}
  for _,s in ipairs(sources) do active[s.id]=true end
  for id in pairs(health.down) do if not active[id] then health.down[id]=nil end end
  for id in pairs(health.recovered) do if not active[id] then health.recovered[id]=nil end end
end
local function health_down(id,err)
  health.recovered[id]=nil
  err=(err or 'unknown'):gsub(ROOT,'[root]')
  local d=health.down[id]
  if not d then health.down[id]={since=NOW,error=err,alerted=false}; hist('SOURCE-DOWN '..id..' | '..err)
  else d.error=err end
end
local function health_up(id)
  local d=health.down[id]
  if not d then return end
  health.down[id]=nil
  hist('SOURCE-UP '..id..' | down '..math.max(0,math.floor((NOW-d.since)/60))..' min')
  if d.delivered then
    if next(d.delivered) then health.recovered[id]={targets=d.delivered} end
  elseif d.alerted then health.recovered[id]={} end  -- a pre-upgrade alert
end
local status={checked_at=os.date('%Y-%m-%d %H:%M:%S'),sources={},new=0,errors=0,systems=enabled}
if #retried_ids>0 then status.retried=retried_ids end
-- Queue the notification, not individual pushes. A withdrawn build is still
-- retryable and a summary stays one summary even when only one entry remains.
local pending,retry,attempted=state.pending or {},{},{}
for key,job in pairs(pending) do
  local keep={}
  for _,r in ipairs(job.records) do
    if enabled[r.system] then
      if NOW-job.at>MAX_AGE or (r.published and NOW-r.published>MAX_AGE) then
        state.seen[r.id]=true
      else
        attempted[r.id]=true
        keep[#keep+1]=r
      end
    end
  end
  if #keep==0 then pending[key]=nil
  else
    job.records=keep
    if NOW>=job.due then retry[key]=job end
  end
end
local function deliver(key,job)
  local source,list=job.source,job.records
  local r=list[1]
  local label=job.summary and '发布源变动' or r.title
  if DRY then
    if job.summary then print('WOULD SUMMARIZE: '..#list..' feed entries in one push')
    else print('WOULD NOTIFY: '..r.channel..' | '..r.title..' | '..source) end
    return 0
  end
  local title,body,system
  if job.summary then
    title,body='Apple 更新监控 · 发布源变动',summary_body(list)
  else
    title,system='Apple 系统更新 · '..r.channel,r.system
    body=r.title..'\n渠道：'..r.channel..'\n构建号：'..r.build..'\n发现时间：'..os.date('%Y-%m-%d %H:%M:%S',job.at)..' 北京时间\n来源：'..source
  end
  local ok,accepted,total,failures,missing=pcall(push,title,body,r.url,system,job.targets)
  if not ok or (total>0 and accepted==0) then
    -- Even a total failure has an audience. Never forward their queue to a new key.
    if ok then job.targets=missing end
    if not job.due then hist('PUSH-FAIL '..source..' | '..label) end
    status.errors=status.errors+1
    log('Push failed: '..label..' (will retry)')
    backoff(job)
    pending[key]=job
    state.pending=pending
    return 0
  end
  local partial_retry=state.seen[r.id]
  if accepted<total then
    hist('PUSH-PARTIAL '..label..' | '..accepted..'/'..total..' 个地址收到：'..table.concat(failures,'；'))
    job.targets=missing
    backoff(job)
    pending[key]=job
    state.pending=pending
  else
    pending[key]=nil
    if not next(pending) then state.pending=nil end
  end
  for _,item in ipairs(list) do state.seen[item.id]=true end
  if accepted==0 then return 0 end  -- no subscribers: remember silently
  local delivered=0
  if partial_retry then
    hist('PUSH-RETRY '..label..' | 补发成功 '..accepted..' 个地址')
  elseif job.summary then
    hist('FLOOD '..source..' | '..#list..' new entries in one run announced as one summary')
  else
    state.first[r.id]={at=job.at,by=source}
    status.new=status.new+1; delivered=1
    hist('NOTIFY '..source..' | '..r.channel..' | '..r.title)
    log('Notified: '..r.title)
  end
  save(statepath,state)
  return delivered
end
local function announce(source,list)
  for _,r in ipairs(list) do attempted[r.id]=true end
  if source=='apple-releases' and #list>MAX_BURST then
    return deliver(list[1].id,{source=source,at=NOW,records=list,summary=true})
  end
  local delivered=0
  for _,r in ipairs(list) do
    delivered=delivered+deliver(r.id,{source=source,at=NOW,records={r}})
  end
  return delivered
end
local function source_failed(source,err)
  err=(err or 'unknown'):gsub(ROOT,'[root]')
  status.errors=status.errors+1
  status.sources[source.id]={ok=false,error=err,system=source.system}
  health_down(source.id,err)
  if source.kind=='release' then stableok[source.system]=false end
  log('Source failed: '..source.id..' (will retry)')
end
local function process(source)
  local res=results[source.id]
  if not res or not res.ok then source_failed(source,res and res.error or 'no result'); return end
  local okp,records,rs,extra=pcall(function()
    if source.kind=='rss' then return rss_records(res.raw,enabled) end
    return ota_records(res.raw,source.system,source.kind,stable_for(source.system))
  end)
  if not okp then source_failed(source,tostring(records)); return end
  health_up(source.id)
  if source.kind=='rss' then
    for sys,set in pairs(rs or {}) do for b in pairs(set) do stableset[sys][b]=true end end
    for _,rel in ipairs(extra or {}) do note_released(rel.system,rel.version) end
  elseif source.kind=='release' then
    for _,r in ipairs(records) do stableset[source.system][r.build]=true; note_released(source.system,r.version) end
  end
  local whole=fresh or state.baseline_wait[source.id]
  -- the feed covers every system: a system that was just switched on is baselined on its own
  local quiet={}
  if source.kind=='rss' then
    for _,system in ipairs(SYSTEMS) do
      quiet[system]=state.baseline_wait['apple-releases|'..system]
      state.baseline_wait['apple-releases|'..system]=nil
    end
  end
  -- A silent baseline is complete only once every build of the source could be classified.
  local deferred=source.kind~='rss' and rs or 0
  if deferred==0 then state.baseline_wait[source.id]=nil end
  local list={}
  for _,r in ipairs(records) do
    if whole or quiet[r.system] then
      state.seen[r.id]=true
      if DRY then print('WOULD BASELINE: '..source.id..' | '..r.title) end
    elseif state.seen[r.id] then
      local f=state.first[r.id]
      if f and f.by and f.by~=source.id and not f[source.id] then
        f[source.id]=true
        hist('ALSO '..source.id..' | '..r.title..' | +'..math.max(0,math.floor((NOW-(f.at or NOW))/60))..' min after '..f.by)
      end
    elseif not attempted[r.id] then
      list[#list+1]=r
    end
  end
  local stale=0
  if source.kind=='rss' then
    local recent={}
    for _,r in ipairs(list) do
      if r.published and NOW-r.published>MAX_AGE then
        stale=stale+1
        state.seen[r.id]=true
        if DRY then print('WOULD RECORD (published '..r.released..'): '..r.title) end
      else recent[#recent+1]=r end
    end
    if stale>0 then hist('STALE '..source.id..' | '..stale..' entries published more than '..(MAX_AGE/86400)..' days ago recorded without a push') end
    list=recent
  end
  local delivered=announce(source.id,list)
  local latest={}; for _,r in ipairs(records) do latest[#latest+1]=r.title end
  status.sources[source.id]={ok=true,records=#records,notified=delivered,available=latest,system=source.system}
  if stale>0 then status.sources[source.id].stale=stale end
  state.sources[source.id]=true
end
-- Classify beta builds only after seeing releases on both halves of a paired train.
for _,s in ipairs(sources) do if s.kind=='rss' or s.kind=='release' then process(s) end end
for _,s in ipairs(sources) do if s.kind=='developer' or s.kind=='public' then process(s) end end
for key,job in pairs(retry) do
  local n=deliver(key,job)
  local src=status.sources[job.source]
  if src and src.ok then src.notified=src.notified+n end
end
if not next(pending) then state.pending=nil end
status.pending=0
for _ in pairs(pending) do status.pending=status.pending+1 end
-- Batch by recipient: a recovery only goes to devices that received the outage.
local function alerts(up)
  local events=up and health.recovered or health.down
  local due={}
  for id,d in pairs(events) do
    if d==true then d={}; events[id]=d end
    if (up or (not d.alerted and NOW-d.since>=1800)) and NOW>=(d.due or 0) then
      due[#due+1]=id
    end
  end
  if #due==0 then return end
  table.sort(due)
  local all=targets()
  if #all==0 then status.errors=status.errors+1; return end
  local missing={}
  for _,t in ipairs(all) do
    local ids,lines={},{}
    for _,id in ipairs(due) do
      local d,system=events[id],status.sources[id].system
      if (not d.targets or d.targets[t.id]) and (not system or t.systems[system]~=false) then
        ids[#ids+1]=id
        lines[#lines+1]=up and id or id..'：'..d.error
      end
    end
    if #ids>0 then
      local title=up and 'Apple 更新监控 · 已恢复' or 'Apple 更新监控 · 抓取异常'
      local body=(up and '以下源已恢复：' or '以下源已连续失败超过 30 分钟：\n')..table.concat(lines,up and ' ' or '\n')
      local ok=pcall(send_target,t,title,body,'https://developer.apple.com/news/releases/')
      if ok then hist('ALERT '..(up and 'recovered ' or 'down ')..table.concat(ids,','))
      else status.errors=status.errors+1 end
      for _,id in ipairs(ids) do
        if not ok then
          missing[id]=missing[id] or {}
          missing[id][t.id]=true
        elseif not up then
          local d=events[id]
          d.delivered=d.delivered or {}
          d.delivered[t.id]=true
        end
      end
    end
  end
  for _,id in ipairs(due) do
    local d=events[id]
    d.targets=missing[id]
    if d.targets then backoff(d)
    elseif up then events[id]=nil
    else d.alerted=true; d.delivered=d.delivered or {} end
  end
end
if not DRY then alerts(true); alerts(false) end
-- drop first entries older than 30 days
local cutoff=NOW-30*86400
for id,f in pairs(state.first) do if type(f)=='table' and f.at and f.at<cutoff then state.first[id]=nil end end
state.initialized=true
if not DRY and before~=json.stringify(state) then save(statepath,state) end
if not DRY then save(TMP..'/health.json',health) end
status.duration=os.time()-t0
status.finished_at=os.date('%Y-%m-%d %H:%M:%S')
save(TMP..(DRY and '/dry-status.json' or '/status.json'),status)
-- One line per run, in memory: shows afterwards whether the watcher was checking at a given time and what failed.
if not DRY then
  pcall(function()
    local failed={}
    for id,st in pairs(status.sources) do if not st.ok then failed[#failed+1]=id end end
    table.sort(failed)
    local old=read(TMP..'/runs.log') or ''
    if #old>131072 then old=old:sub(-65536):gsub('^[^\n]*\n','') end
    write(TMP..'/runs.log',old..string.format('%s sources=%d failed=%d new=%d %ds%s\n',status.finished_at,#sources,#failed,status.new,status.duration,
      #failed>0 and (' '..table.concat(failed,',')) or ''))
  end)
end
print(string.format('CHECK COMPLETE sources=%d errors=%d new=%d baseline=%s duration=%ds',#sources,status.errors,status.new,tostring(fresh),status.duration))
if status.errors>0 then os.exit(1) end
