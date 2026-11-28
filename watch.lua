-- Apple release watcher for OpenWrt / iStoreOS. No external Lua modules needed
-- beyond the router's existing luci.jsonc. All network requests verify TLS.
local json = require('luci.jsonc')
local ROOT = os.getenv('APPLE_WATCH_ROOT') or '/root/apple-release-watch'
local TMP = os.getenv('APPLE_WATCH_TMP') or '/tmp/apple-release-watch'
local FIXTURES = os.getenv('APPLE_WATCH_FIXTURES')
local DRY = arg and arg[1] == '--dry-run'
local function read(p) local f=io.open(p,'rb'); if not f then return nil end; local s=f:read('*a'); f:close(); return s end
local function write(p,s) local f=assert(io.open(p,'wb')); f:write(s); f:close() end
local function decode(s) local ok,d=pcall(json.parse,s or ''); if ok and type(d)=='table' then return d end end
local function load(p) return decode(read(p)) end
local function save(p,d) write(p..'.new',json.stringify(d)); assert(os.rename(p..'.new',p)) end
local function quote(s) return "'"..tostring(s):gsub("'", "'\\''").."'" end
local function valid_aud(v) return type(v)=='string' and v:match('^[%x%-]+$')~=nil end
local function log(s) print(os.date('%Y-%m-%d %H:%M:%S')..' '..s); os.execute('logger -t apple-release-watch '..quote(s)) end
local histpath = ROOT..'/history.log'
local function hist(text)
  if DRY then return end
  pcall(function()
    local old = read(histpath) or ''
    if #old > 262144 then pcall(os.rename, histpath, histpath..'.1') end
    local f = assert(io.open(histpath, 'ab')); f:write(os.date('%Y-%m-%d %H:%M:%S')..' '..text..'\n'); f:close()
  end)
end
local function http(url,body,headers)
  local command='curl --silent --show-error --location --proto =https --proto-redir =https --connect-timeout 3 --max-time 7 --max-filesize 2097152'
  if url=='https://gdmf.apple.com/v2/assets' then command=command..' --cacert '..quote(ROOT..'/apple-root.pem') end
  if url=='https://api.day.app/push' then command=command..' --connect-timeout 8 --max-time 15' end
  if body then write(TMP..'/request.json',json.stringify(body)); command=command..' -H '..quote('Content-Type: application/json')..' --data-binary @'..quote(TMP..'/request.json') end
  for _,h in ipairs(headers or {}) do command=command..' -H '..quote(h) end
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
local function rss_records(raw)
  assert(raw:find('<rss') and raw:find('</rss>'),'invalid RSS')
  local records,stable={}, {iOS={},macOS={}}
  for item in raw:gmatch('<item[^>]*>(.-)</item>') do
    local title=xml(item:match('<title[^>]*>(.-)</title>'))
    local system=title:match('^(iOS)%s') or title:match('^(macOS)%s') or title:match('^(iPadOS)%s')
    if system then
      local beta=title:lower():find('beta')~=nil
      local rc=title:match('%sRC[%s%(]')~=nil
      if system=='iPadOS' then
        -- iPadOS ships with iOS: a release item is stable evidence for iOS, never a record.
        if not beta and not rc then stable.iOS[title:match('%(([^()]+)%)%s*$') or title]=true end
      else
        local idstable,channel
        if beta then idstable,channel='dev','开发者测试版'
        elseif rc then idstable,channel='dev','开发者 RC'
        else idstable,channel='stable','正式版' end
        local build=title:match('%(([^()]+)%)%s*$') or title
        if idstable=='stable' then stable[system][build]=true end
        records[#records+1]={id=system..'|'..idstable..'|'..build,system=system,channel=channel,title=title,build=build,
          released=xml(item:match('<pubDate[^>]*>(.-)</pubDate>')),url='https://developer.apple.com/news/releases/'}
      end
    end
  end
  assert(#records>0,'RSS has no iOS/macOS records')
  return records,stable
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
          records[#records+1]={id=system..'|stable|'..build,system=system,channel='正式版',build=build,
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
        local st=stable(build)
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
        -- st==true: known stable, no record. st==nil: unknown, deferred to a later run.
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
local function push(title,body,url)
  if FIXTURES then
    if read(TMP..'/push-fail') then error('fixture push failure') end
    local f=assert(io.open(TMP..'/pushes.log','ab'))
    f:write(json.stringify({title=title,body=body,url=url})..'\n'); f:close()
    return
  end
  local config=assert(load(ROOT..'/config.json'),'missing config.json')
  assert(config.bark_key and #config.bark_key>8,'missing Bark key')
  local response=decode(http('https://api.day.app/push',{device_key=config.bark_key,title=title,body=body,group='Apple 系统更新',url=url,isArchive='1'}))
  assert(response and tonumber(response.code)==200,'Bark rejected push')
end
local function selftest()
  assert(b64('eyJvayI6dHJ1ZX0')=='{"ok":true}')
  local r,stable=rss_records('<rss><item><title>iOS 27.2 beta 4 (24B5110a)</title></item><item><title>iPadOS 27.2 (24A1)</title></item><item><title>macOS 27.1 (26A1)</title></item><item><title>watchOS 27</title></item></rss>')
  assert(#r==2 and r[1].id=='iOS|dev|24B5110a' and r[1].channel=='开发者测试版' and r[2].id=='macOS|stable|26A1' and r[2].channel=='正式版')
  assert(stable.iOS['24A1']==true and stable.macOS['26A1']==true and stable.iOS['24B5110a']==nil)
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
  print('SELFTEST PASS: base64, RSS ids/stable set/iPadOS, OTA kinds seed/stable/RC/defer, 9.9 strip, migration keys')
end
if arg[1]=='--self-test' then selftest(); return end
if arg[1]=='--test-push' then
  push('Apple 更新监控已启用','iOS / macOS：正式版、开发者测试版、RC、公测版。\n北京时间 00:00–08:59 每分钟、其余时间每 5 分钟检查，首次建立基线不刷历史版本。','https://developer.apple.com/news/releases/')
  print('BARK TEST ACCEPTED'); return
end
if arg[1]=='--sample-push' then
  local records=rss_records(http('https://developer.apple.com/news/releases/rss/releases.rss'))
  local r=assert(records[1],'no current release found')
  push('Apple 版本抓取测试 · '..r.channel,r.title..'\n构建号：'..r.build..'\n发布时间：'..r.released..'\n来源：Apple 官方发布源\n这是一条手动测试通知。',r.url)
  print('SAMPLE PUSH ACCEPTED: '..r.title); return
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
    for _,t in ipairs({d.iOS.developer,d.macOS.developer,d.iOS.public,d.macOS.public}) do
      for _,id in pairs(t or {}) do assert(valid_aud(id),'invalid audience ID') end
    end
    if d.iOS.alternate and d.iOS.alternate.release~=nil then assert(valid_aud(d.iOS.alternate.release),'invalid audience ID') end
    return d
  end)
  if ok then
    audiences=result
    if not DRY and json.stringify(audiences)~=json.stringify(load(ROOT..'/audiences.json')) then save(ROOT..'/audiences.json',audiences) end
    write(TMP..'/audiences-refresh',tostring(os.time()))
  else
    write(TMP..'/audiences-refresh',tostring(os.time()-82800)) -- retry in ~1 h, not every run
    log('Audience registry refresh failed; using saved registry')
  end
end
local stableset={iOS={},macOS={}}
local stableok={iOS=true,macOS=true}
local function stable_for(system)
  return function(build)
    if state.seen[system..'|stable|'..build] or stableset[system][build] then return true end
    if stableok[system] then return false end
  end
end
local sources={{id='apple-releases',kind='rss',url='https://developer.apple.com/news/releases/rss/releases.rss?t='..os.time()}}
local function add_ota(id,system,kind,audience)
  if not valid_aud(audience) then return end
  local phone=system=='iOS'
  sources[#sources+1]={id=id,system=system,kind=kind,url='https://gdmf.apple.com/v2/assets',gdmf=true,
    body={ClientVersion=2,AssetType=phone and 'com.apple.MobileAsset.SoftwareUpdate' or 'com.apple.MobileAsset.MacSoftwareUpdate',
      AssetAudience=audience,ProductType=phone and 'iPhone16,1' or 'Mac14,2',HWModelStr=phone and 'D83AP' or 'J413AP',
      ProductVersion=phone and '18.0' or '15.0',Build=phone and '22A3354' or '24A335',BuildVersion=phone and '22A3354' or '24A335'}}
end
add_ota('iOS-release','iOS','release',audiences.iOS.release)
if audiences.iOS.alternate and audiences.iOS.alternate.release then add_ota('iOS-alternate-release','iOS','release',audiences.iOS.alternate.release) end
add_ota('macOS-release','macOS','release',audiences.macOS.release)
for _,system in ipairs({'iOS','macOS'}) do
  local majors={}
  for major in pairs(audiences[system].developer or {}) do majors[major]=true end
  for major in pairs(audiences[system].public or {}) do majors[major]=true end
  local list={}
  for major in pairs(majors) do if tonumber(major)>=(system=='iOS' and 18 or 15) then list[#list+1]=major end end
  table.sort(list,function(a,b) return tonumber(a)<tonumber(b) end)
  for _,major in ipairs(list) do
    local dev=audiences[system].developer and audiences[system].developer[major]
    local pub=audiences[system].public and audiences[system].public[major]
    if dev then add_ota(system..'-developer-'..major,system,'developer',dev) end
    if pub then add_ota(system..'-public-'..major,system,'public',pub) end
  end
end
-- state migration to version 2: build-based dedup keys for the old title-based ones
local migrated_keys,migrated_baseline=migrate(state,sources)
if migrated_keys>0 or #migrated_baseline>0 then
  hist('MIGRATED v2 | +'..migrated_keys..' keys | baseline: '..table.concat(migrated_baseline,','))
end
if fresh then
  state.baseline_wait=state.baseline_wait or {}
  for _,src in ipairs(sources) do state.baseline_wait[src.id]=true end
end
local requests={}
for _,s in ipairs(sources) do requests[#requests+1]={id=s.id,url=s.url,body=s.body,gdmf=s.gdmf} end
local results=fetch_all(requests)
local retry={}
for _,s in ipairs(sources) do if not results[s.id].ok then retry[#retry+1]={id=s.id,url=s.url,body=s.body,gdmf=s.gdmf} end end
local retried_ids={}
if #retry>0 then
  local parts={}
  for _,r in ipairs(retry) do retried_ids[#retried_ids+1]=r.id; parts[#parts+1]=r.id..'='..tostring(results[r.id].error) end
  print('RETRY '..table.concat(parts,'; '))
  local again=fetch_all(retry)
  for id,res in pairs(again) do results[id]=res end
end
local health=load(TMP..'/health.json') or {}
health.down=health.down or {}; health.pushfail=health.pushfail or {}
local function health_down(id,err)
  err=(err or 'unknown'):gsub(ROOT,'[root]')
  local d=health.down[id]
  if not d then health.down[id]={since=os.time(),error=err,alerted=false}; hist('SOURCE-DOWN '..id..' | '..err)
  else d.error=err end
end
local recovered={}
local function health_up(id)
  local d=health.down[id]
  if not d then return end
  health.down[id]=nil
  hist('SOURCE-UP '..id..' | down '..math.max(0,math.floor((os.time()-d.since)/60))..' min')
  if d.alerted then recovered[#recovered+1]=id end
end
local status={checked_at=os.date('%Y-%m-%d %H:%M:%S'),sources={},new=0,errors=0}
if #retried_ids>0 then status.retried=retried_ids end
local function source_failed(source,err)
  err=(err or 'unknown'):gsub(ROOT,'[root]')
  status.errors=status.errors+1
  status.sources[source.id]={ok=false,error=err}
  health_down(source.id,err)
  if source.kind=='release' then stableok[source.system]=false end
  log('Source failed: '..source.id..' (will retry)')
end
local function process(source)
  local res=results[source.id]
  if not res or not res.ok then source_failed(source,res and res.error or 'no result'); return end
  local okp,records,rs=pcall(function()
    if source.kind=='rss' then return rss_records(res.raw) end
    return ota_records(res.raw,source.system,source.kind,stable_for(source.system))
  end)
  if not okp then source_failed(source,tostring(records)); return end
  health_up(source.id)
  if source.kind=='rss' then
    for sys,set in pairs(rs or {}) do for b in pairs(set) do stableset[sys][b]=true end end
  elseif source.kind=='release' then
    for _,r in ipairs(records) do stableset[source.system][r.build]=true end
  end
  local baseline=fresh or (state.baseline_wait and state.baseline_wait[source.id])
  -- A silent baseline is complete only once every build of the source could be classified.
  local deferred=source.kind~='rss' and rs or 0
  if state.baseline_wait and deferred==0 then state.baseline_wait[source.id]=nil end
  local list,delivered={},0
  for _,r in ipairs(records) do
    if baseline then
      state.seen[r.id]=true
      if DRY then print('WOULD BASELINE: '..source.id..' | '..r.title) end
    elseif state.seen[r.id] then
      local f=state.first[r.id]
      if f and f.by and f.by~=source.id and not f[source.id] then
        f[source.id]=true
        hist('ALSO '..source.id..' | '..r.title..' | +'..math.max(0,math.floor((os.time()-(f.at or os.time()))/60))..' min after '..f.by)
      end
    else
      list[#list+1]=r
    end
  end
  for _,r in ipairs(list) do
    local body=r.title..'\n渠道：'..r.channel..'\n构建号：'..r.build..'\n发现时间：'..os.date('%Y-%m-%d %H:%M:%S')..' 北京时间\n来源：'..source.id
    if DRY then
      print('WOULD NOTIFY: '..r.channel..' | '..r.title..' | '..source.id)
      state.seen[r.id]=true
    else
      local sent=pcall(push,'Apple 系统更新 · '..r.channel,body,r.url)
      if sent then
        state.seen[r.id]=true
        state.first[r.id]={at=os.time(),by=source.id}
        status.new=status.new+1; delivered=delivered+1
        hist('NOTIFY '..source.id..' | '..r.channel..' | '..r.title)
        health.pushfail[r.id]=nil
        save(statepath,state)
        log('Notified: '..r.title)
      else
        status.errors=status.errors+1
        if not health.pushfail[r.id] then
          health.pushfail[r.id]=true
          hist('PUSH-FAIL '..source.id..' | '..r.title)
        end
        log('Push failed: '..r.title..' (will retry)')
      end
    end
  end
  local latest={}; for _,r in ipairs(records) do latest[#latest+1]=r.title end
  status.sources[source.id]={ok=true,records=#records,notified=delivered,available=latest}
  state.sources[source.id]=true
end
for _,source in ipairs(sources) do process(source) end
-- alerts: recovered sources get one push; sources down >= 30 min get one push
if not DRY then
  if #recovered>0 then
    table.sort(recovered)
    if pcall(push,'Apple 更新监控 · 已恢复','以下源已恢复：'..table.concat(recovered,' '),'https://developer.apple.com/news/releases/') then
      hist('ALERT recovered '..table.concat(recovered,','))
    end
  end
  local downlist={}
  for id,d in pairs(health.down) do
    if not d.alerted and os.time()-d.since>=1800 then downlist[#downlist+1]={id=id,error=d.error} end
  end
  table.sort(downlist,function(a,b) return a.id<b.id end)
  if #downlist>0 then
    local body='以下源已连续失败超过 30 分钟：'
    local ids={}
    for _,d in ipairs(downlist) do body=body..'\n'..d.id..'：'..d.error; ids[#ids+1]=d.id end
    if pcall(push,'Apple 更新监控 · 抓取异常',body,'https://developer.apple.com/news/releases/') then
      for _,d in ipairs(downlist) do health.down[d.id].alerted=true end
      hist('ALERT down '..table.concat(ids,','))
    else status.errors=status.errors+1 end
  end
end
-- drop first entries older than 30 days
local cutoff=os.time()-30*86400
for id,f in pairs(state.first) do if type(f)=='table' and f.at and f.at<cutoff then state.first[id]=nil end end
state.initialized=true
if not DRY and before~=json.stringify(state) then save(statepath,state) end
if not DRY then save(TMP..'/health.json',health) end
status.duration=os.time()-t0
status.finished_at=os.date('%Y-%m-%d %H:%M:%S')
save(TMP..'/status.json',status)
print(string.format('CHECK COMPLETE sources=%d errors=%d new=%d baseline=%s duration=%ds',#sources,status.errors,status.new,tostring(fresh),status.duration))
if status.errors>0 then os.exit(1) end
