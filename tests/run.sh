#!/usr/bin/env bash
# Tests for watch.lua. Needs a Lua 5.1 interpreter (LUA=..., default /tmp/arw-lua/src/lua), python3, curl.
# Each case prints PASS/FAIL; exit non-zero on any failure. SKIP_NETWORK=1 leaves out the last case,
# which sends read-only requests to Apple.
set -u
LUA=${LUA:-/tmp/arw-lua/src/lua}
HERE=$(cd "$(dirname "$0")" && pwd)
PROJ=$(dirname "$HERE")
LIVE=$HERE/fixtures/live
STATE_FIXTURE=$HERE/fixtures/state-router.json
SNAP=$(mktemp -d) || exit 1
trap 'rm -rf "$SNAP"' EXIT
export LUA_PATH="$HERE/?.lua;;"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "PASS $1"; }
no(){ FAIL=$((FAIL+1)); echo "FAIL $1 ${2:-}"; }

R= T= FIX=
newroot(){
  unset NOWT
  R=$(mktemp -d)/root; T=$(mktemp -d)/tmp
  mkdir -p "$R" "$T"
  echo '{"bark_key":"test-key-123456"}' > "$R/config.json"
  # the older cases describe an installation that watches iOS and macOS only
  echo '{"systems":{"iPadOS":false,"watchOS":false,"tvOS":false,"visionOS":false,"audioOS":false}}' > "$R/settings.json"
  cp "$PROJ/audiences.json" "$PROJ/apple-root.pem" "$R/"
  FIX=$LIVE
}
advance(){ NOWT=$(( ${NOWT:-1794268800} + ${1:-60} )); }
cleanup(){ [ -n "$R" ] && rm -rf "$(dirname "$R")"; [ -n "$T" ] && rm -rf "$(dirname "$T")"; R= T= FIX=; }
runw(){
  if [ -n "$FIX" ]; then export APPLE_WATCH_FIXTURES="$FIX"; else unset APPLE_WATCH_FIXTURES; fi
  # The clock the watcher uses to judge the age of feed entries: the captures are from November 2026.
  env APPLE_WATCH_ROOT="$R" APPLE_WATCH_TMP="$T" APPLE_WATCH_NOW="${NOWT:-1794268800}" "$LUA" "$PROJ/watch.lua" "$@" >"$T/out" 2>"$T/err"
  RC=$?
  return $RC
}
pcount(){ [ -f "$T/pushes.log" ] && grep -c '' "$T/pushes.log" || echo 0; }
py(){ python3 "$@"; }
state_has(){ python3 - "$R/state.json" "$@" <<'PY'
import json,sys
s=json.load(open(sys.argv[1]))
for k in sys.argv[2:]:
    assert s['seen'].get(k), 'missing seen key '+k
print('ok')
PY
}

# fixture dir = symlinks of LIVE minus/plus overrides: $1=outdir, rest=name:file pairs "name" or "name=!src"
mkfix(){
  local out=$1; shift; mkdir -p "$out"
  for f in "$LIVE"/*; do ln -s "$f" "$out/$(basename "$f")"; done
  for spec in "$@"; do
    local n=${spec%%=*} src=${spec#*=}
    rm -f "$out/$n"
    [ "$src" = MISSING ] || ln -s "$src" "$out/$n" 2>/dev/null || cp "$src" "$out/$n"
  done
}

# ---------- 1. self-test ----------
newroot
TMPD=$(mktemp -d)
env APPLE_WATCH_ROOT="$TMPD/r" APPLE_WATCH_TMP="$TMPD/t" LUA_PATH="$LUA_PATH" "$LUA" "$PROJ/watch.lua" --self-test >"$TMPD/out" 2>&1
if [ $? -eq 0 ] && grep -q 'SELFTEST PASS' "$TMPD/out"; then ok selftest; else no selftest; cat "$TMPD/out"; fi
rm -rf "$TMPD"; cleanup

# ---------- 2. upgrade is silent ----------
newroot
cp "$STATE_FIXTURE" "$R/state.json"
runw
RC=$?
NP=$(pcount)
if [ $RC -eq 0 ] && [ "$NP" = 0 ] && [ ! -s "$T/pushes.log" ]; then
  if python3 - "$R/state.json" "$STATE_FIXTURE" <<'PY'
import json,sys
s=json.load(open(sys.argv[1])); old=json.load(open(sys.argv[2]))
assert s.get('version')==2,'version'
seen=s['seen']
for k in ['iOS|stable|24B156','iOS|stable|23H131','macOS|stable|26B131','macOS|stable|23J631','macOS|dev|25G422']:
    assert seen.get(k),'missing '+k
missing=[k for k in old['seen'] if k not in seen]
assert not missing,'lost keys '+str(missing)
print('ok')
PY
  then
    MIG=$(grep -c 'MIGRATED v2' "$R/history.log" 2>/dev/null || echo 0)
    [ "$MIG" = 1 ] && ok upgrade-silent || no upgrade-silent "MIGRATED lines=$MIG"
  else no upgrade-silent state; fi
else no upgrade-silent "rc=$RC pushes=$NP"; cat "$T/out" "$T/err"; fi
# snapshot quiet migrated state for later cases
cp "$R/state.json" "$SNAP/quiet.json"
cp "$R/history.log" "$SNAP/history.log" 2>/dev/null || true
cleanup

# ---------- 3. second run identical ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
cp "$SNAP/history.log" "$R/history.log" 2>/dev/null || true
BEFORE=$(md5 -q "$R/state.json" 2>/dev/null || md5sum "$R/state.json" | cut -d' ' -f1)
INO1=$(ls -i "$R/state.json" | awk '{print $1}')
HBEFORE=$([ -f "$R/history.log" ] && wc -l < "$R/history.log" | tr -d ' ' || echo 0)
runw
RC=$?
AFTER=$(md5 -q "$R/state.json" 2>/dev/null || md5sum "$R/state.json" | cut -d' ' -f1)
INO2=$(ls -i "$R/state.json" | awk '{print $1}')
HAFTER=$([ -f "$R/history.log" ] && wc -l < "$R/history.log" | tr -d ' ' || echo 0)
NP=$(pcount)
if [ $RC -eq 0 ] && [ "$NP" = 0 ] && [ "$BEFORE" = "$AFTER" ] && [ "$HBEFORE" = "$HAFTER" ] && [ "$INO1" = "$INO2" ]; then ok second-run; else no second-run "rc=$RC pushes=$NP state=$BEFORE/$AFTER inode=$INO1/$INO2 hist=$HBEFORE/$HAFTER"; fi
cp "$R/state.json" "$SNAP/quiet.json"   # refresh snapshot (should equal)
cleanup

# ---------- 4. new stable release ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in ['iOS|stable|24B156','iOS|正式版|iOS 27.2.1 (24B156)']: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
runw
NP=$(pcount)
if [ "$NP" = 1 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
assert len(ps)==1
p=ps[0]
assert '正式版' in p['title'] and 'iOS 27.2.1 (24B156)' in p['body'] and '来源：apple-releases' in p['body'],p
print('ok')
PY
then ok new-stable; else no new-stable "pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; fi
cleanup

# ---------- 5. OTA first, then RSS ALSO ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in ['iOS|stable|24B156','iOS|正式版|iOS 27.2.1 (24B156)']: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
# RSS without the two 24B156 items
FD=$(mktemp -d); for f in "$LIVE"/*; do ln -s "$f" "$FD/$(basename "$f")"; done; rm "$FD/apple-releases"
python3 - "$LIVE/apple-releases" "$FD/apple-releases" <<'PY'
import re,sys
raw=open(sys.argv[1]).read()
raw=re.sub(r'<item[^>]*>(?:(?!</item>).)*24B156(?:(?!</item>).)*</item>','',raw,flags=re.S)
open(sys.argv[2],'w').write(raw)
PY
FIX=$FD
runw
NP=$(pcount)
if [ "$NP" = 1 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
assert len(ps)==1 and '来源：iOS-release' in ps[0]['body'] and 'iOS 27.2.1 (24B156)' in ps[0]['body'],ps
print('ok')
PY
then ok ota-first; else no ota-first "pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; cat "$T/out"; fi
# now full RSS -> ALSO line, no pushes
FIX=$LIVE
: > "$T/pushes.log" 2>/dev/null || true; rm -f "$T/pushes.log"
HBEFORE=$([ -f "$R/history.log" ] && wc -l < "$R/history.log" | tr -d ' ' || echo 0)
runw
NP=$(pcount)
ALSO=$(grep -c 'ALSO apple-releases' "$R/history.log" || true)
if [ "$NP" = 0 ] && [ "$ALSO" -ge 1 ]; then ok rss-also; else no rss-also "pushes=$NP also=$ALSO"; fi
rm -rf "$FD"; cleanup

# ---------- 6. old mislabel fixed ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p)); s['seen'].pop('iOS|public|23H131',None); json.dump(s,open(p,'w'))
PY
runw
NP=$(pcount)
if [ "$NP" = 0 ]; then ok old-mislabel; else no old-mislabel "pushes=$NP"; cat "$T/pushes.log"; fi
cleanup

# ---------- 7. RC pair ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in ['macOS|public|25G422','macOS|dev|25G422']: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
runw
NP=$(pcount)
if [ "$NP" = 2 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
assert len(ps)==2,ps
dev=[p for p in ps if '开发者 RC' in p['title']]
pub=[p for p in ps if '公测 RC' in p['title']]
assert len(dev)==1 and len(pub)==1,ps
assert 'macOS 26.7.4 RC (25G422)' in dev[0]['body'] and '来源：macOS-developer-26' in dev[0]['body'],dev
assert 'macOS 26.7.4 公测 RC (25G422)' in pub[0]['body'] and '来源：macOS-public-26' in pub[0]['body'],pub
print('ok')
PY
then ok rc-pair; else no rc-pair "pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; fi
cleanup

# ---------- 8. deferral while macOS-release down ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in ['macOS|public|25G422','macOS|dev|25G422']: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
FD=$(mktemp -d); for f in "$LIVE"/*; do ln -s "$f" "$FD/$(basename "$f")"; done; rm "$FD/macOS-release"
FIX=$FD
runw
RC=$?; NP=$(pcount)
python3 - "$R/state.json" <<'PY'
import json,sys
s=json.load(open(sys.argv[1])); seen=s['seen']
assert 'macOS|dev|25G422' not in seen and 'macOS|public|25G422' not in seen,'keys leaked'
print('ok')
PY
KEYSOK=$?
if [ "$NP" = 0 ] && [ $RC -eq 1 ] && [ $KEYSOK -eq 0 ]; then ok deferral; else no deferral "pushes=$NP rc=$RC keysok=$KEYSOK"; cat "$T/out"; fi
FIX=$LIVE
runw
NP=$(pcount)
if [ "$NP" = 2 ]; then ok deferral-restore; else no deferral-restore "pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; fi
rm -rf "$FD"; cleanup

# ---------- 9. failed push stays pending ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p)); s['seen'].pop('iOS|dev|24C5049f',None); json.dump(s,open(p,'w'))
PY
touch "$T/push-fail"
runw; runw
NP=$(pcount)
PF=$(grep -c 'PUSH-FAIL' "$R/history.log" 2>/dev/null || echo 0)
python3 - "$R/state.json" <<'PY'
import json,sys
assert 'iOS|dev|24C5049f' not in json.load(open(sys.argv[1]))['seen']
print('ok')
PY
KEYGONE=$?
if [ "$NP" = 0 ] && [ "$PF" = 1 ] && [ $KEYGONE -eq 0 ]; then ok push-pending; else no push-pending "pushes=$NP pushfail=$PF keygone=$KEYGONE"; fi
rm -f "$T/push-fail"
advance
runw
NP=$(pcount)
if [ "$NP" = 1 ]; then ok push-retry; else no push-retry "pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; fi
cleanup

# A build can disappear from the catalog between a failed push and the next poll.
newroot
cp "$SNAP/quiet.json" "$R/state.json"
echo '{"Assets":[{"Build":"24D5048a","OSVersion":"27.4"}]}' > "$T/offer"
mkfix "$T/fx" "iOS-public-27=$T/offer"; FIX="$T/fx"
touch "$T/push-fail"; runw; FAILED=$?
echo '{"Assets":[]}' > "$T/offer"
rm -f "$T/push-fail"
advance
runw --dry-run; DRY_COUNT=$(pcount)
runw; RETRIED=$?; runw
if [ "$FAILED" = 1 ] && [ "$DRY_COUNT" = 0 ] && [ "$RETRIED" = 0 ] && [ "$(pcount)" = 1 ] \
   && grep -q '24D5048a' "$T/pushes.log" && state_has 'iOS|public|24D5048a' >/dev/null; then
  ok withdrawn-build-retry-once
else no withdrawn-build-retry-once; fi
# A failed delivery belongs to the original recipient, not to a replacement
# in the same slot. A later, genuinely new build still goes to the new phone.
echo '{"Assets":[{"Build":"24D5050a","OSVersion":"27.4"}]}' > "$T/offer"
touch "$T/push-fail"; runw; FAILED=$?
echo '{"Assets":[]}' > "$T/offer"
echo '{"bark_urls":["fixture-replacement"]}' > "$R/config.json"
rm "$T/push-fail"; advance; runw; AFTER=$(pcount)
echo '{"Assets":[{"Build":"24D5051a","OSVersion":"27.4"}]}' > "$T/offer"
advance; runw
if [ "$FAILED/$AFTER/$RC/$(pcount)" = 1/1/0/2 ] && ! grep -q '24D5050a' "$T/pushes.log" \
   && grep 'fixture-replacement' "$T/pushes.log" | grep -q '24D5051a' \
   && ! grep -q '"pending"' "$R/state.json" && state_has 'iOS|public|24D5050a' 'iOS|public|24D5051a' >/dev/null; then
  ok withdrawn-build-not-forwarded
else no withdrawn-build-not-forwarded; fi
cleanup

# ---------- 10. beta pair ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in ['iOS|dev|24C5049f','iOS|开发者测试版|iOS 27.3 beta 2 v2 (24C5049f)','iOS|public|24C5049f']: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
runw
NP=$(pcount)
if [ "$NP" = 2 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
assert len(ps)==2,ps
dev=[p for p in ps if '开发者测试版' in p['title']]
pub=[p for p in ps if '公测版' in p['title']]
assert len(dev)==1 and len(pub)==1,ps
assert 'iOS 27.3 beta 2 v2 (24C5049f)' in dev[0]['body'] and '来源：apple-releases' in dev[0]['body'],dev
assert 'iOS 27.3 公测版 2 (24C5049f)' in pub[0]['body'] and '来源：iOS-public-27' in pub[0]['body'],pub
print('ok')
PY
then ok beta-pair; else no beta-pair "pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; fi
cleanup

# ---------- 11. source-down alert + recovery ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
NOW=1794268800
python3 - "$T/health.json" "$NOW" <<'PY'
import json,sys
json.dump({'down':{'iOS-public-27':{'since':int(sys.argv[2])-1900,'error':'fixture missing','alerted':False}},'pushfail':{}},open(sys.argv[1],'w'))
PY
FD=$(mktemp -d); for f in "$LIVE"/*; do ln -s "$f" "$FD/$(basename "$f")"; done; rm "$FD/iOS-public-27"
FIX=$FD
rm -f "$T/pushes.log"
runw
NP=$(pcount)
ALERT=$(python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
a=[p for p in ps if '抓取异常' in p['title'] and 'iOS-public-27' in p['body']]
print(len(a))
PY
)
if [ "$NP" = 1 ] && [ "$ALERT" = 1 ]; then ok alert-down; else no alert-down "pushes=$NP alert=$ALERT"; cat "$T/pushes.log" 2>/dev/null; cat "$T/out"; fi
# second run: no further alert
rm -f "$T/pushes.log"
runw
NP=$(pcount)
if [ "$NP" = 0 ]; then ok alert-once; else no alert-once "pushes=$NP"; cat "$T/pushes.log"; fi
# restore -> recovery push
FIX=$LIVE
rm -f "$T/pushes.log"
touch "$T/push-fail"; runw; FAILED=$?
rm -f "$T/push-fail"
advance
runw
runw
NP=$(pcount)
if [ "$FAILED" = 1 ] && [ "$NP" = 1 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
assert len(ps)==1 and '已恢复' in ps[0]['title'] and 'iOS-public-27' in ps[0]['body'],ps
print('ok')
PY
then ok alert-recovery; else no alert-recovery "pushes=$NP"; cat "$T/pushes.log"; fi
rm -rf "$FD"; cleanup

# ---------- 12. fresh install ----------
newroot
runw
RC=$?
NP=$(pcount)
if [ $RC -eq 0 ] && [ "$NP" = 0 ] && state_has iOS\|stable\|24B156 iOS\|dev\|24C5049f macOS\|stable\|26B131 >/dev/null 2>&1; then
  V=$(python3 -c "import json;print(json.load(open('$R/state.json'))['version'])")
  [ "$V" = 2 ] && ok fresh-install || no fresh-install "version=$V"
else no fresh-install "rc=$RC pushes=$NP"; cat "$T/out" "$T/err"; fi
cleanup

# ---------- 12b. fresh install, source fails first run ----------
newroot
FD=$(mktemp -d); for f in "$LIVE"/*; do ln -s "$f" "$FD/$(basename "$f")"; done; rm "$FD/macOS-release"
FIX=$FD
runw
RC=$?; NP=$(pcount)
if [ $RC -eq 1 ] && [ "$NP" = 0 ]; then ok fresh-source-down; else no fresh-source-down "rc=$RC pushes=$NP"; fi
FIX=$LIVE
runw
RC=$?; NP=$(pcount)
# Everything is baselined silently, including the RC builds that could not be classified
# while macOS-release was down (their sources stay in baseline_wait until then).
if [ $RC -eq 0 ] && [ "$NP" = 0 ] && state_has 'macOS|stable|26B131' 'macOS|dev|25G422' 'macOS|public|25G422' 'macOS|dev|24H319' >/dev/null 2>&1
then ok fresh-source-up; else no fresh-source-up "rc=$RC pushes=$NP"; cat "$T/pushes.log" 2>/dev/null; cat "$T/out"; fi
rm -rf "$FD"; cleanup

# ---------- 13. dry-run ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
python3 - "$R/state.json" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in ['iOS|stable|24B156','iOS|正式版|iOS 27.2.1 (24B156)']: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
SBEFORE=$(md5 -q "$R/state.json" 2>/dev/null || md5sum "$R/state.json" | cut -d' ' -f1)
HBEFORE=$([ -f "$R/history.log" ] && wc -l < "$R/history.log" | tr -d ' ' || echo 0)
echo '{"last":"keep"}' > "$T/status.json"
runw --dry-run
WN=$(grep -c 'WOULD NOTIFY' "$T/out" || true)
SAFTER=$(md5 -q "$R/state.json" 2>/dev/null || md5sum "$R/state.json" | cut -d' ' -f1)
HAFTER=$([ -f "$R/history.log" ] && wc -l < "$R/history.log" | tr -d ' ' || echo 0)
if [ "$WN" = 1 ] && [ "$SBEFORE" = "$SAFTER" ] && [ "$HBEFORE" = "$HAFTER" ] && [ ! -f "$T/pushes.log" ] \
   && grep -q '"keep"' "$T/status.json" && [ -s "$T/dry-status.json" ]; then ok dry-run; else no dry-run "wn=$WN state=$SBEFORE/$SAFTER hist=$HBEFORE/$HAFTER pushes=$(pcount)"; cat "$T/out"; fi
cleanup

# ---------- 16. iPadOS and watchOS switched on for a running installation ----------
allsystems(){ rm -f "$R/settings.json"; }   # no settings file: every system is watched
drop_seen(){ python3 - "$R/state.json" "$@" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p))
for k in sys.argv[2:]: s['seen'].pop(k,None)
json.dump(s,open(p,'w'))
PY
}
newroot; allsystems
cp "$SNAP/quiet.json" "$R/state.json"
runw; RC=$?
if [ $RC -eq 0 ] && [ "$(pcount)" = 0 ] && grep -q 'CHECK COMPLETE sources=40 errors=0 new=0 baseline=false' "$T/out" \
   && grep -q 'SYSTEM-ON iPadOS,watchOS,tvOS,visionOS,audioOS | baseline' "$R/history.log" && python3 - "$R/state.json" "$T/status.json" <<'PY'
import json,sys
s=json.load(open(sys.argv[1])); st=json.load(open(sys.argv[2]))
seen=s['seen']
for k in ['iPadOS|stable|24B156','iPadOS|stable|23H131','iPadOS|dev|24C5049f','iPadOS|public|24C5049f','iPadOS|stable|22H390',
          'watchOS|stable|24S132','watchOS|stable|22U95','watchOS|dev|24S5296d','watchOS|public|24S5296d','watchOS|stable|24R365']:
    assert seen.get(k),'missing '+k
# watchOS 11.6.1 is still offered by the watchOS 11 beta channels although 11.6.2 is released: an old release, not an RC
assert not any('22U90' in k for k in seen),[k for k in seen if '22U90' in k]
assert s['systems']=={'iOS':True,'iPadOS':True,'macOS':True,'watchOS':True,'tvOS':True,'visionOS':True,'audioOS':True},s['systems']
assert not s.get('baseline_wait'),s.get('baseline_wait')
assert st['systems']=={'iOS':True,'iPadOS':True,'macOS':True,'watchOS':True,'tvOS':True,'visionOS':True,'audioOS':True}
assert st['sources']['watchOS-release']['available']==['watchOS 11.6.2 (22U95)','watchOS 27.2.1 (24S132)'],st['sources']['watchOS-release']
assert st['sources']['watchOS-developer-11']['available']==[] or st['sources']['watchOS-developer-11'].get('records')==0
assert st['sources']['iPadOS-public-27']['system']=='iPadOS'
print('ok')
PY
then ok systems-on-silent; else no systems-on-silent "rc=$RC pushes=$(pcount)"; cat "$T/out" "$T/err" | tail -5; fi
B1=$(md5 -q "$R/state.json" 2>/dev/null || md5sum "$R/state.json" | cut -d' ' -f1)
runw
B2=$(md5 -q "$R/state.json" 2>/dev/null || md5sum "$R/state.json" | cut -d' ' -f1)
if [ "$(pcount)" = 0 ] && [ "$B1" = "$B2" ]; then ok systems-on-second-run; else no systems-on-second-run "pushes=$(pcount)"; fi
cp "$R/state.json" "$SNAP/four.json"
# a watchOS release and an iPadOS beta appear: one push per record, nothing for the other systems
drop_seen 'watchOS|stable|24S132' 'iPadOS|dev|24C5049f' 'iPadOS|public|24C5049f'
runw
if [ "$(pcount)" = 3 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
got=sorted((p['title'].split(' · ')[1], p['body'].split('\n')[0], p['body'].split('来源：')[1]) for p in ps)
want=sorted([('正式版','watchOS 27.2.1 (24S132)','apple-releases'),('开发者测试版','iPadOS 27.3 beta 2 v2 (24C5049f)','apple-releases'),('公测版','iPadOS 27.3 公测版 2 (24C5049f)','iPadOS-public-27')])
assert got==want,got
print('ok')
PY
then ok new-watchos-and-ipados; else no new-watchos-and-ipados "pushes=$(pcount)"; cat "$T/pushes.log" 2>/dev/null; fi
cleanup

# ---------- 17. a system switched off, and on again ----------
newroot
cp "$SNAP/four.json" "$R/state.json"
echo '{"systems":{"iOS":true,"iPadOS":true,"macOS":true,"watchOS":false,"tvOS":true,"visionOS":true,"audioOS":true}}' > "$R/settings.json"
drop_seen 'watchOS|stable|24S132'          # a watchOS build that would be new
runw; RC=$?
if [ $RC -eq 0 ] && [ "$(pcount)" = 0 ] && grep -q 'CHECK COMPLETE sources=33 ' "$T/out" && grep -q 'SYSTEM-OFF watchOS' "$R/history.log" && python3 - "$R/state.json" "$T/status.json" <<'PY'
import json,sys
s=json.load(open(sys.argv[1])); st=json.load(open(sys.argv[2]))
assert 'watchOS' not in s['systems'] and st['systems']['watchOS'] is False
assert not [k for k in st['sources'] if k.startswith('watchOS')]
assert 'watchOS|stable|24S132' not in s['seen']
print('ok')
PY
then ok system-off; else no system-off "rc=$RC pushes=$(pcount)"; tail -3 "$T/out"; fi
allsystems
runw
if [ "$(pcount)" = 0 ] && [ "$(grep -c 'SYSTEM-ON watchOS | baseline' "$R/history.log")" = 1 ] && state_has 'watchOS|stable|24S132' >/dev/null; then ok system-on-again-silent; else no system-on-again-silent "pushes=$(pcount)"; fi
# the feed fails in the round in which a system is switched on: its feed items are still baselined later
echo '{"systems":{"macOS":false}}' > "$R/settings.json"; runw
drop_seen 'macOS|stable|26B131' 'macOS|dev|26C5047e'
allsystems
mkfix "$T/fx-norss" "apple-releases=MISSING"; FIX="$T/fx-norss"; runw; FIX=$LIVE
P1=$(pcount); runw
if [ "$P1" = 0 ] && [ "$(pcount)" = 0 ] && state_has 'macOS|stable|26B131' 'macOS|dev|26C5047e' >/dev/null; then ok system-on-feed-down; else no system-on-feed-down "pushes=$P1/$(pcount)"; fi
cleanup

# ---------- 18. every system switched off ----------
newroot
cp "$SNAP/four.json" "$R/state.json"
echo '{"systems":{"iOS":false,"iPadOS":false,"macOS":false,"watchOS":false,"tvOS":false,"visionOS":false,"audioOS":false}}' > "$R/settings.json"
runw; RC=$?
if [ $RC -eq 0 ] && grep -q 'CHECK COMPLETE sources=0 errors=0 new=0' "$T/out" && [ "$(pcount)" = 0 ]; then ok all-systems-off; else no all-systems-off "rc=$RC"; cat "$T/out" "$T/err" | tail -3; fi
cleanup

# ---------- 19. Bark links: several targets, one failing, all failing ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
echo '{"bark_urls":["https://api.day.app/key-aaaaaaaa1/","https://bark.example.net/key-bbbbbbbb2/标题/内容","key-aaaaaaaa1"]}' > "$R/config.json"
drop_seen 'iOS|stable|24B156'
runw
if [ "$(pcount)" = 2 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
assert sorted(p['target'] for p in ps)==['https://api.day.app/key-aaaaaaaa1','https://bark.example.net/key-bbbbbbbb2'],ps
assert all('iOS 27.2.1 (24B156)' in p['body'] for p in ps)
print('ok')
PY
   [ "$(grep -c 'NOTIFY' "$R/history.log")" = 1 ] && ! grep -q 'PUSH-PARTIAL' "$R/history.log"; then ok bark-two-targets; else no bark-two-targets "pushes=$(pcount)"; fi
echo '{"bark_urls":["https://api.day.app/key-fail-00001","https://api.day.app/key-good-00002"]}' > "$R/config.json"
rm -f "$T/pushes.log"; drop_seen 'iOS|stable|24B156'
runw; RC=$?
if [ $RC -eq 0 ] && [ "$(pcount)" = 1 ] && grep -q 'key-good-00002' "$T/pushes.log" && grep -q 'PUSH-PARTIAL iOS 27.2.1 (24B156) | 1/2 个地址收到：地址 1' "$R/history.log" \
   && state_has 'iOS|stable|24B156' >/dev/null && ! grep -q 'key-' "$R/history.log" "$T/out"; then ok bark-one-target-fails; else no bark-one-target-fails "rc=$RC pushes=$(pcount)"; fi
runw --test-push; RC=$?
if [ $RC -eq 1 ] && grep -q '^BARK TEST ACCEPTED 1/2$' "$T/out" && grep -q '^BARK TEST FAILED: 地址 1：' "$T/out" && ! grep -q 'key-' "$T/out"; then ok bark-test-push-partial; else no bark-test-push-partial "rc=$RC"; cat "$T/out"; fi
echo '{"bark_urls":["fixture-original-one","fixture-original-two"]}' > "$R/config.json"
cp "$SNAP/quiet.json" "$R/state.json"
rm -f "$T/pushes.log"; drop_seen 'iOS|stable|24B156'
touch "$T/push-fail"; runw; RC=$?; rm "$T/push-fail"
PF=$(grep -c 'PUSH-FAIL' "$R/history.log")
if [ $RC -eq 1 ] && [ "$(pcount)" = 0 ] && [ "$PF" = 1 ] && ! state_has 'iOS|stable|24B156' >/dev/null 2>&1; then
  echo '{"bark_urls":["fixture-original-two","fixture-new-device"]}' > "$R/config.json"
  advance
  runw
  if [ "$(pcount)" = 1 ] && grep -q 'fixture-original-two' "$T/pushes.log" && state_has 'iOS|stable|24B156' >/dev/null \
     && ! grep -q 'fixture-' "$R/state.json" "$R/history.log" && grep -q ' new=1 ' "$T/out"; then
    ok bark-all-fail-then-retry
  else no bark-all-fail-then-retry "retry pushes=$(pcount)"; fi
else no bark-all-fail-then-retry "rc=$RC pushes=$(pcount) pushfail=$PF"; fi
echo '{}' > "$R/config.json"
runw --test-push; RC=$?
if [ $RC -eq 1 ] && grep -q 'BARK TEST FAILED: no Bark link configured' "$T/out"; then ok bark-not-configured; else no bark-not-configured "rc=$RC"; cat "$T/out" "$T/err"; fi
echo '{"bark_urls":["https://api.day.app/fixture-key.bad","https://:9090/fixture-key","http://bark.lan:bad/fixture-key","http://bark.lan:65536/fixture-key"]}' > "$R/config.json"
rm -f "$T/pushes.log"; runw --test-push
if [ "$RC" = 1 ] && [ "$(pcount)" = 0 ] && grep -q 'no Bark link configured' "$T/out"; then
  ok bark-invalid-links-not-truncated
else no bark-invalid-links-not-truncated; fi
echo '{"bark_key":"legacy-key-123456"}' > "$R/config.json"; rm -f "$T/pushes.log"
runw --test-push; RC=$?
if [ $RC -eq 0 ] && grep -q '^BARK TEST ACCEPTED 1/1$' "$T/out" && grep -q 'https://api.day.app/legacy-key-123456' "$T/pushes.log" && grep -q 'iOS / macOS：' "$T/pushes.log"; then ok bark-legacy-key; else no bark-legacy-key "rc=$RC"; cat "$T/out"; fi
cleanup

# ---------- 19b. per-key system subscriptions ----------
newroot
cp "$SNAP/quiet.json" "$R/state.json"
# 主力机 receives everything, 备用机 only macOS
cat > "$R/config.json" <<'EOF'
{"bark_keys":[{"url":"https://api.day.app/key-good-allday","name":"主力机"},{"url":"https://api.day.app/key-good-mac001","name":"备用机","systems":{"iOS":false,"iPadOS":false,"watchOS":false,"tvOS":false,"visionOS":false,"audioOS":false}}]}
EOF
drop_seen 'iOS|stable|24B156' 'macOS|stable|26B131'
runw; RC=$?
python3 - "$T/pushes.log" <<'PY' >/dev/null 2>&1
import json,sys
ps=[json.loads(l) for l in open(sys.argv[1])]
ios=[p for p in ps if 'iOS 27.2.1 (24B156)' in p['body']]
mac=[p for p in ps if 'macOS 27.2.1 (26B131)' in p['body']]
# iOS goes to 主力机 only; macOS to both
assert len(ios)==1 and ios[0]['target']=='https://api.day.app/key-good-allday',ios
assert sorted(p['target'] for p in mac)==['https://api.day.app/key-good-allday','https://api.day.app/key-good-mac001'],mac
print('ok')
PY
SUBSCRIPTIONS=$?
if [ $RC -eq 0 ] && [ "$SUBSCRIPTIONS" -eq 0 ] && [ "$(pcount)" = 3 ]; then ok per-key-subscriptions; else no per-key-subscriptions "rc=$RC pushes=$(pcount)"; cat "$T/pushes.log" 2>/dev/null; fi
# every key opts out of iOS: the iOS push goes nowhere, quietly, and is still recorded
cat > "$R/config.json" <<'EOF'
{"bark_keys":[{"url":"https://api.day.app/key-good-noios1","name":"不收iOS","systems":{"iOS":false}}]}
EOF
rm -f "$T/pushes.log"
cp "$SNAP/quiet.json" "$R/state.json"
drop_seen 'iOS|stable|24B156'
N0=$(grep -c ' NOTIFY ' "$R/history.log")
runw; RC=$?
N1=$(grep -c ' NOTIFY ' "$R/history.log")
if [ $RC -eq 0 ] && [ "$(pcount)" = 0 ] && state_has 'iOS|stable|24B156' >/dev/null && [ "$N1" = "$N0" ] && grep -q ' new=0 ' "$T/out"; then ok per-key-no-eligible-quiet; else no per-key-no-eligible-quiet "rc=$RC pushes=$(pcount)"; tail -3 "$R/history.log"; fi
# the failure message uses the note name instead of the position
cat > "$R/config.json" <<'EOF'
{"bark_keys":[{"url":"https://api.day.app/key-fail-00001","name":"坏掉的手机"},{"url":"https://api.day.app/key-good-00002"}]}
EOF
rm -f "$T/pushes.log"
cp "$SNAP/quiet.json" "$R/state.json"
drop_seen 'macOS|stable|26B131'
runw
if grep -q 'PUSH-PARTIAL macOS 27.2.1 (26B131) | 1/2 个地址收到：坏掉的手机' "$R/history.log" && ! grep -q 'key-' "$R/history.log"; then ok per-key-failure-named; else no per-key-failure-named; grep 'PUSH-PARTIAL' "$R/history.log" | tail -1; fi
cleanup

# A temporary failure should not cost the other devices another push. Reordering
# the keys, changing a note or removing the build doesn't change the destination.
newroot
cp "$SNAP/quiet.json" "$R/state.json"
echo '{"bark_urls":["fixture-first","fixture-second"]}' > "$R/config.json"
echo '{"Assets":[{"Build":"24D5048a","OSVersion":"27.4"}]}' > "$T/offer"
mkfix "$T/fx" "iOS-public-27=$T/offer"; FIX="$T/fx"
touch "$T/push-fail-fixture-second"
runw; P1=$(pcount)
echo '{"Assets":[]}' > "$T/offer"
echo '{"bark_keys":[{"url":"fixture-second","name":"renamed"},{"url":"fixture-other"},{"url":"fixture-first"}]}' > "$R/config.json"
advance; runw; P2=$(pcount)
rm "$T/push-fail-fixture-second"
advance; runw
if [ "$P1/$P2/$(pcount)" = 1/1/1 ] && grep -q '"pending"' "$R/state.json" && ! grep -q 'fixture-' "$R/state.json" "$R/history.log" "$T/status.json"; then
  ok partial-retry-backoff
else no partial-retry-backoff; fi
advance; runw; advance 600; runw
if [ "$RC" = 0 ] && [ "$(pcount)" = 2 ] && [ "$(grep -c '24D5048a' "$T/pushes.log")" = 2 ] \
   && [ "$(grep -c 'fixture-first' "$T/pushes.log")" = 1 ] && [ "$(grep -c 'fixture-second' "$T/pushes.log")" = 1 ] \
   && [ "$(grep -c ' NOTIFY ' "$R/history.log")" = 1 ] && grep -q ' PUSH-RETRY ' "$R/history.log" && ! grep -q '"pending"' "$R/state.json"; then
  ok partial-retry-only-missing-device
else no partial-retry-only-missing-device; fi
cleanup

# Cancelling a subscription or replacing a failed address cancels that partial delivery.
newroot
cp "$SNAP/quiet.json" "$R/state.json"; drop_seen 'iOS|stable|24B156'
echo '{"bark_urls":["fixture-first","fixture-second","fixture-third"]}' > "$R/config.json"
touch "$T/push-fail-fixture-second" "$T/push-fail-fixture-third"; runw
rm "$T/push-fail-fixture-second" "$T/push-fail-fixture-third"
echo '{"bark_keys":[{"url":"fixture-first"},{"url":"fixture-second","systems":{"iOS":false}},{"url":"fixture-other"}]}' > "$R/config.json"
advance; runw
if [ "$RC" = 0 ] && [ "$(pcount)" = 1 ] && grep -q 'fixture-first' "$T/pushes.log" && ! grep -q '"pending"' "$R/state.json"; then
  ok partial-retry-honours-edits
else no partial-retry-honours-edits; fi
cleanup

newroot
cp "$SNAP/quiet.json" "$R/state.json"; drop_seen 'iOS|stable|24B156'
touch "$T/push-fail"; runw
rm "$T/push-fail"; advance 604801; runw
if [ "$RC" = 0 ] && [ "$(pcount)" = 0 ] && ! grep -q '"pending"' "$R/state.json" && state_has 'iOS|stable|24B156' >/dev/null; then
  ok expired-build-not-retried
else no expired-build-not-retried; fi
cleanup

# Each device receives a single alert and recovery, even when a different key fails each time.
newroot
cp "$SNAP/quiet.json" "$R/state.json"
echo '{"bark_urls":["fixture-first","fixture-second"]}' > "$R/config.json"
mkfix "$T/down" "iOS-public-27=MISSING"; FIX="$T/down"
runw; advance 1801; touch "$T/push-fail-fixture-first"; runw; P1=$(pcount)
rm "$T/push-fail-fixture-first"; advance; runw; P2=$(pcount)
FIX=$LIVE; touch "$T/push-fail-fixture-second"; runw; P3=$(pcount)
rm "$T/push-fail-fixture-second"; advance; runw; advance 300; runw
if [ "$P1/$P2/$P3/$(pcount)" = 1/2/3/4 ] && ! grep -q 'fixture-' "$T/health.json" && python3 - "$T/pushes.log" <<'PY'
import json,sys
events=[json.loads(line) for line in open(sys.argv[1])]
assert len({(e['title'],e['target']) for e in events})==4
assert all('iOS-public-27' in e['body'] for e in events)
PY
then ok partial-source-alerts; else no partial-source-alerts; fi
cleanup

# A release on the other half of a paired train must be known before classifying an RC.
newroot; allsystems; runw
echo '{"Assets":[{"Build":"24D101","OSVersion":"27.4"}]}' > "$T/stable"
mkfix "$T/fx" "iOS-developer-27=$T/stable" "iPadOS-release=$T/stable"; FIX="$T/fx"
runw
if [ "$RC" = 0 ] && [ "$(pcount)" = 1 ] && grep -q 'iPadOS 27.4 (24D101)' "$T/pushes.log" \
   && ! grep -q 'iOS|dev|24D101' "$R/state.json"; then ok paired-release-before-rc; else no paired-release-before-rc; fi
cleanup

newroot
cp "$SNAP/quiet.json" "$R/state.json"
echo '<rss><item><title>iOS 27.4 beta (24D5001a)</title></item><item><title>iOS 27.4 beta v2 (24D5001a)</title></item></rss>' > "$T/feed"
mkfix "$T/fx" "apple-releases=$T/feed"; FIX="$T/fx"
runw
if [ "$RC" = 0 ] && [ "$(pcount)" = 1 ] && grep -q '24D5001a' "$T/pushes.log"; then ok same-feed-dedup; else no same-feed-dedup; fi
cleanup

# One summary per interested key, counting and showing only its subscribed systems.
newroot
cp "$SNAP/quiet.json" "$R/state.json"
echo '{"bark_keys":[{"url":"fixture-ios","systems":{"macOS":false}},{"url":"fixture-mac","systems":{"iOS":false}},{"url":"fixture-none","systems":{"iOS":false,"macOS":false}}]}' > "$R/config.json"
python3 - "$T/feed" <<'PY'
import sys
with open(sys.argv[1], 'w') as f:
    print('<rss>', file=f)
    for i in range(21):
        print(f'<item><title>iOS 27.4 beta {i} (24D51{i:02}a)</title></item>', file=f)
    print('<item><title>macOS 27.4 (26D107)</title></item></rss>', file=f)
PY
mkfix "$T/fx" "apple-releases=$T/feed"; FIX="$T/fx"
runw; runw
if [ "$RC" = 0 ] && [ "$(pcount)" = 2 ] && python3 - "$T/pushes.log" <<'PY'
import json,sys
ps = [json.loads(line) for line in open(sys.argv[1])]
by_key = {p['target'].split('/')[-1]:p['body'] for p in ps}
assert set(by_key) == {'fixture-ios','fixture-mac'}
assert ' 21 ' in by_key['fixture-ios'] and 'iOS' in by_key['fixture-ios'] and 'macOS' not in by_key['fixture-ios']
assert ' 1 ' in by_key['fixture-mac'] and 'macOS' in by_key['fixture-mac'] and 'iOS' not in by_key['fixture-mac']
PY
then ok flood-subscriptions; else no flood-subscriptions; fi
cp "$SNAP/quiet.json" "$R/state.json"; rm -f "$T/pushes.log"
touch "$T/push-fail-fixture-mac"; runw; P1=$(pcount)
rm "$T/push-fail-fixture-mac"
echo '{"systems":{"iOS":false,"macOS":true,"iPadOS":false,"watchOS":false,"tvOS":false,"visionOS":false,"audioOS":false}}' > "$R/settings.json"
advance; runw; advance; runw
if [ "$P1/$(pcount)" = 1/2 ] && [ "$(grep -c '发布源变动' "$T/pushes.log")" = 2 ] \
   && [ "$(grep -c 'fixture-mac' "$T/pushes.log")" = 1 ] && grep -q 'fixture-ios' "$T/pushes.log" && ! grep -q '"pending"' "$R/state.json"; then
  ok flood-retry-filtered
else no flood-retry-filtered; fi
cleanup

# ---------- 20. Apple republishes its feed with months of history ----------
# 2026-12-01 06:50 Beijing time: the feed moved to a new address and listed 272 entries instead of 51.
# The feed is the real one from that morning, the state is what the router had one minute earlier.
REBUILT=$HERE/fixtures/feed-rebuilt/apple-releases
newroot; allsystems
cp "$HERE/fixtures/state-before-feed-rebuild.json" "$R/state.json"
mkfix "$T/fx-rebuilt" "apple-releases=$REBUILT"; FIX="$T/fx-rebuilt"
NOWT=1796079000; runw; RC=$?
if [ $RC -eq 0 ] && [ "$(pcount)" = 0 ] && grep -q 'CHECK COMPLETE sources=40 errors=0 new=0 ' "$T/out" \
   && grep -q 'STALE apple-releases | 112 ' "$R/history.log" && [ "$(grep -c ' NOTIFY ' "$R/history.log")" = 0 ] \
   && [ "$(grep -c ' ALSO apple-releases ' "$R/history.log")" = 4 ] \
   && state_has 'iPadOS|dev|24C5049d' 'watchOS|dev|24S5284h' 'iOS|stable|23F77' 'macOS|stable|26A428' 'iOS|dev|24A437' >/dev/null; then
  ok feed-rebuilt-old-entries-are-not-news
else no feed-rebuilt-old-entries-are-not-news "rc=$RC pushes=$(pcount)"; tail -3 "$T/out"; tail -3 "$R/history.log"; fi
runw; RC=$?
if [ $RC -eq 0 ] && [ "$(pcount)" = 0 ] && [ "$(grep -c ' STALE ' "$R/history.log")" = 1 ]; then ok feed-rebuilt-second-run-quiet; else no feed-rebuilt-second-run-quiet "rc=$RC pushes=$(pcount)"; fi
cleanup

# A feed that suddenly lists dozens of entries that are all recent is announced once, not entry by entry.
# (Same capture, with the clock set before any of it was published.)
newroot; allsystems
cp "$HERE/fixtures/state-before-feed-rebuild.json" "$R/state.json"
mkfix "$T/fx-rebuilt" "apple-releases=$REBUILT"; FIX="$T/fx-rebuilt"
NOWT=1777593600
touch "$T/push-fail"; runw; RC=$?
if [ $RC -ne 0 ] && [ "$(pcount)" = 0 ] && ! state_has 'iOS|stable|23F77' >/dev/null 2>&1; then ok feed-flood-summary-pending; else no feed-flood-summary-pending "rc=$RC pushes=$(pcount)"; fi
rm -f "$T/push-fail"; advance; runw; RC=$?
if [ $RC -eq 0 ] && [ "$(pcount)" = 1 ] && grep -q 'FLOOD apple-releases | 112 ' "$R/history.log" && [ "$(grep -c ' NOTIFY ' "$R/history.log")" = 0 ] \
   && state_has 'iOS|stable|23F77' 'iPadOS|dev|24C5049d' >/dev/null && python3 - "$T/pushes.log" <<'PY'
import json,sys
p=[json.loads(l) for l in open(sys.argv[1])][0]
assert '发布源' in p['title'] and '112' in p['body'] and 'iPadOS 27.3 beta 2 (24C5049d)' in p['body'], p
assert p['body'].count('\n') <= 8, p['body']
print('ok')
PY
then ok feed-flood-one-summary; else no feed-flood-one-summary "rc=$RC pushes=$(pcount)"; cat "$T/pushes.log" 2>/dev/null | cut -c1-300; fi
runw
if [ "$(pcount)" = 1 ]; then ok feed-flood-not-repeated; else no feed-flood-not-repeated "pushes=$(pcount)"; fi
cleanup

# An entry of the last days is still announced; the same entry weeks later is recorded without a push.
newroot
cp "$SNAP/quiet.json" "$R/state.json"; drop_seen 'iOS|stable|24B156' 'iOS|正式版|iOS 27.2.1 (24B156)'
NOWT=1794787200; runw     # six days after it was published
A=$(pcount)
cp "$SNAP/quiet.json" "$R/state.json"; drop_seen 'iOS|stable|24B156' 'iOS|正式版|iOS 27.2.1 (24B156)'
NOWT=1795478400; runw     # two weeks after
if [ "$A" = 1 ] && [ "$(pcount)" = 1 ] && grep -q 'STALE apple-releases | 1 ' "$R/history.log" && state_has 'iOS|stable|24B156' >/dev/null; then ok feed-entry-age; else no feed-entry-age "recent=$A after=$(pcount)"; tail -2 "$R/history.log"; fi
# every run leaves one line in the run log, kept in memory
if [ "$(grep -c ' sources=16 failed=0 new=' "$T/runs.log" 2>/dev/null)" = 2 ]; then ok run-log; else no run-log; cat "$T/runs.log" 2>/dev/null | tail -3; fi
cleanup
unset NOWT

# ---------- 14. run.sh schedule gate ----------
SHIM=$(mktemp -d); MARK=$SHIM/marker; STMP=$SHIM/tmpdir; mkdir -p "$STMP"
cat > "$SHIM/date" <<'EOF'
#!/bin/sh
case "$1" in
  +%H) printf '%s\n' "${FAKE_H:-00}" ;;
  +%M) printf '%s\n' "${FAKE_M:-00}" ;;
  *) /bin/date "$@" ;;
esac
EOF
cat > "$SHIM/lua" <<'EOF'
#!/bin/sh
echo "lua $@" >> "${LUA_MARKER:-/tmp/lua-marker}"
exit 0
EOF
chmod +x "$SHIM/date" "$SHIM/lua"
# patched copy: shim dir first in PATH, TMP redirected so /tmp/apple-release-watch is never created
sed -e "s|^export PATH=.*|export PATH=\"$SHIM\":/usr/sbin:/usr/bin:/sbin:/bin|" \
    -e "s|^TMP=.*|TMP=\"$STMP\"|" "$PROJ/run.sh" > "$SHIM/run.sh"
gate(){ # $1=hour $2=min -> 0 if lua ran
  rm -f "$MARK"
  env -i PATH="$SHIM:/usr/bin:/bin" FAKE_H=$1 FAKE_M=$2 LUA_MARKER=$MARK HOME=/tmp /bin/sh "$SHIM/run.sh" --scheduled >/dev/null 2>&1
  [ -f "$MARK" ]
}
GFAIL=0
for spec in "03 17 run" "09 17 skip" "09 20 run" "23 55 run" "00 01 run"; do
  set -- $spec; h=$1; m=$2; want=$3
  if gate $h $m; then got=run; else got=skip; fi
  if [ "$got" = "$want" ]; then ok "gate-$h:$m"; else no "gate-$h:$m" "got=$got want=$want"; GFAIL=1; fi
done
# paused from the LuCI page: scheduled runs stop, a manual run still works
PROOT=$SHIM/root; mkdir -p "$PROOT"; touch "$PROOT/disabled"
rm -f "$MARK"; env -i PATH="$SHIM:/usr/bin:/bin" FAKE_H=03 FAKE_M=17 LUA_MARKER=$MARK APPLE_WATCH_ROOT="$PROOT" HOME=/tmp /bin/sh "$SHIM/run.sh" --scheduled >/dev/null 2>&1
if [ ! -f "$MARK" ]; then ok gate-paused-scheduled-skips; else no gate-paused-scheduled-skips; fi
rm -f "$MARK"; env -i PATH="$SHIM:/usr/bin:/bin" LUA_MARKER=$MARK APPLE_WATCH_ROOT="$PROOT" HOME=/tmp /bin/sh "$SHIM/run.sh" --dry-run >/dev/null 2>&1
if grep -q -- '--dry-run' "$MARK" 2>/dev/null; then ok gate-paused-manual-runs; else no gate-paused-manual-runs; fi
rm -f "$PROOT/disabled" "$MARK"; env -i PATH="$SHIM:/usr/bin:/bin" FAKE_H=03 FAKE_M=17 LUA_MARKER=$MARK APPLE_WATCH_ROOT="$PROOT" HOME=/tmp /bin/sh "$SHIM/run.sh" --scheduled >/dev/null 2>&1
if [ -f "$MARK" ]; then ok gate-resumed; else no gate-resumed; fi
mkdir "$STMP/lock"
if gate 03 17; then no gate-fresh-lock; else ok gate-fresh-lock; fi
touch -t 202001010000 "$STMP/lock"
if gate 03 17; then ok gate-orphan-lock; else no gate-orphan-lock; fi
mkdir -p "$STMP/lock"; echo $$ > "$STMP/lock/pid"; touch -t 202001010000 "$STMP/lock"
if gate 03 17; then no gate-live-lock; else ok gate-live-lock; fi
rm -rf "$SHIM"

# ---------- installer (mock crontab, LuCI files under a scratch prefix) ----------
IROOT=$(mktemp -d); IPRE=$(mktemp -d); IBIN=$(mktemp -d)
printf '#!/bin/sh\nexec "%s" "$@"\n' "$LUA" > "$IBIN/lua"; chmod +x "$IBIN/lua"
sed -e "s|^export PATH=.*|export PATH=\"$IBIN\":/usr/sbin:/usr/bin:/sbin:/bin|" "$PROJ/run.sh" > "$IBIN/run.sh"
ISRC=$(mktemp -d); cp -R "$PROJ/watch.lua" "$PROJ/apple-root.pem" "$PROJ/audiences.json" "$PROJ/install.sh" "$PROJ/luci" "$ISRC/"; cp "$IBIN/run.sh" "$ISRC/run.sh"
echo '{"seen":{"keep":true},"sources":{},"initialized":true,"version":2}' > "$IROOT/state.json"
if PATH="$IBIN:$PATH" APPLE_WATCH_ROOT="$IROOT" APPLE_WATCH_PREFIX="$IPRE" APPLE_WATCH_TMP="$IROOT/tmp" LUA_PATH="$LUA_PATH" sh "$ISRC/install.sh" --no-cron >"$IROOT/out" 2>&1 \
   && [ -x "$IROOT/run.sh" ] && [ -f "$IROOT/watch.lua" ] && [ -f "$IROOT/audiences.json" ] && [ ! -f "$IROOT/config.json" ] \
   && grep -q '"keep"' "$IROOT/state.json" && grep -q 'No Bark link yet' "$IROOT/out" \
   && [ -f "$IPRE/usr/share/luci/menu.d/luci-app-apple-release-watch.json" ] && [ -f "$IPRE/usr/share/rpcd/acl.d/luci-app-apple-release-watch.json" ] \
   && [ -f "$IPRE/www/luci-static/resources/view/apple-release-watch.js" ]; then ok install-files; else no install-files; cat "$IROOT/out"; fi
cat > "$IBIN/crontab" <<'EOF'
#!/bin/sh
case "$1" in
  -l) [ ! -e "$APPLE_WATCH_TMP/unreadable" ] || { echo 'Permission denied' >&2; exit 1; }
      cat "$APPLE_WATCH_TMP/cron" ;;
  -) [ ! -e "$APPLE_WATCH_TMP/unwritable" ] || exit 1
     cat > "$APPLE_WATCH_TMP/next" && mv "$APPLE_WATCH_TMP/next" "$APPLE_WATCH_TMP/cron" ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$IBIN/crontab"
install_cron(){
  PATH="$IBIN:$PATH" APPLE_WATCH_ROOT="$IROOT" APPLE_WATCH_PREFIX="$IPRE" APPLE_WATCH_TMP="$IROOT/tmp" LUA_PATH="$LUA_PATH" sh "$ISRC/install.sh" --no-luci >"$IROOT/out" 2>&1
}
if install_cron && grep -qF "$IROOT/run.sh --scheduled" "$IROOT/tmp/cron"; then ok install-first-cron; else no install-first-cron; fi
echo '* * * * * other-job' > "$IROOT/tmp/cron"
if install_cron && install_cron && grep -q 'other-job' "$IROOT/tmp/cron" && [ "$(grep -cF "$IROOT/run.sh --scheduled" "$IROOT/tmp/cron")" = 1 ]; then
  ok install-preserve-cron
else no install-preserve-cron; fi
# Run the package hook too, stopping before any service changes.
sed -e "s|^ROOT=.*|ROOT=\"$IROOT\"|" -e 's|/etc/init.d/cron |true |' -e '/^# On upgrade/,$d' "$PROJ/packaging/postinst" > "$ISRC/postinst"
package_cron(){
  PATH="$IBIN:$PATH" APPLE_WATCH_TMP="$IROOT/tmp" sh "$ISRC/postinst" >"$IROOT/out" 2>&1
}
rm "$IROOT/tmp/cron"
if package_cron && package_cron && [ "$(grep -cF "$IROOT/run.sh --scheduled" "$IROOT/tmp/cron")" = 1 ]; then
  ok package-first-cron
else no package-first-cron; fi
for failure in unreadable unwritable; do
  echo '* * * * * other-job' > "$IROOT/tmp/cron"; touch "$IROOT/tmp/$failure"
  if ! install_cron && ! package_cron && [ "$(cat "$IROOT/tmp/cron")" = '* * * * * other-job' ]; then
    ok "install-cron-$failure"
  else no "install-cron-$failure"; fi
  rm "$IROOT/tmp/$failure"
done
# a new installation with a key: the first check records what is current and pushes nothing
rm -f "$IROOT/state.json"
if PATH="$IBIN:$PATH" APPLE_WATCH_ROOT="$IROOT" APPLE_WATCH_PREFIX="$IPRE" APPLE_WATCH_TMP="$IROOT/tmp" APPLE_WATCH_FIXTURES="$LIVE" LUA_PATH="$LUA_PATH" sh "$ISRC/install.sh" --no-cron --no-luci --bark-key test-key-123456 >"$IROOT/out" 2>&1 \
   && grep -q '{"bark_urls":\["https://api.day.app/test-key-123456"\]}' "$IROOT/config.json" && [ "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$IROOT/config.json")" = 600 ] \
   && grep -q 'CHECK COMPLETE sources=40 errors=0 new=0 baseline=true' "$IROOT/out" && [ ! -f "$IROOT/tmp/pushes.log" ] && grep -q '"iOS|stable|24B156"' "$IROOT/state.json" && grep -q '"watchOS|stable|24S132"' "$IROOT/state.json"; then ok install-with-key-first-check-silent; else no install-with-key-first-check-silent; cat "$IROOT/out"; fi
if PATH="$IBIN:$PATH" APPLE_WATCH_ROOT="$IROOT" sh "$ISRC/install.sh" --no-cron --no-luci --bark-key 'bad key;rm' >"$IROOT/out" 2>&1; then no install-rejects-bad-key; else ok install-rejects-bad-key; fi
cp "$IROOT/state.json" "$IPRE/pre-upgrade.json"; touch "$IROOT/disabled"
if PATH="$IBIN:$PATH" APPLE_WATCH_ROOT="$IROOT" APPLE_WATCH_PREFIX="$IPRE" APPLE_WATCH_TMP="$IROOT/tmp" APPLE_WATCH_FIXTURES="$LIVE" LUA_PATH="$LUA_PATH" sh "$ISRC/install.sh" --no-cron --no-luci \
     --bark-url https://api.day.app/key-one-000001 --bark-url http://bark.lan:8080/key-two-000002 --systems iOS,watchOS >"$IROOT/out" 2>&1 \
   && grep -q '{"bark_urls":\["https://api.day.app/key-one-000001","http://bark.lan:8080/key-two-000002"\]}' "$IROOT/config.json" \
   && grep -q '{"systems":{"iOS":true,"iPadOS":false,"macOS":false,"watchOS":true,"tvOS":false,"visionOS":false,"audioOS":false}}' "$IROOT/settings.json" \
   && cmp -s "$IROOT/state.json" "$IPRE/pre-upgrade.json" && [ -f "$IROOT/disabled" ] && ! grep -q 'CHECK COMPLETE' "$IROOT/out"; then ok install-urls-and-systems; else no install-urls-and-systems; cat "$IROOT/out"; fi
cp "$IROOT/config.json" "$IPRE/valid-config.json"; cp "$IROOT/settings.json" "$IPRE/valid-settings.json"
for bad in "--bark-url ftp://x/y" "--bark-url https://api.day.app/k\"x" "--bark-key short" "--bark-url https://api.day.app/" \
           "--bark-url http://bark.lan:bad/fixture-key" "--bark-url https://api.day.app/fixture-key.bad" "--systems iOS,harmonyOS" "--systems iOS,,watchOS"; do
  if PATH="$IBIN:$PATH" APPLE_WATCH_ROOT="$IROOT" APPLE_WATCH_TMP="$IROOT/tmp" sh "$ISRC/install.sh" --no-cron --no-luci $bad >"$IROOT/out" 2>&1; then no "install-rejects: $bad"; else ok "install-rejects: $bad"; fi
done
if cmp -s "$IROOT/config.json" "$IPRE/valid-config.json" && cmp -s "$IROOT/settings.json" "$IPRE/valid-settings.json"; then
  ok install-invalid-config-keeps-original
else no install-invalid-config-keeps-original; fi
rm -rf "$IROOT" "$IPRE" "$IBIN" "$ISRC"

# ---------- 15. real network dry-run x5 (all four systems) ----------
if [ -n "${SKIP_NETWORK:-}" ]; then
  echo "CASE 15 (real network) skipped"
  echo "=============================="
  echo "RESULT: $PASS passed, $FAIL failed"
  [ $FAIL -eq 0 ]
  exit
fi
echo "CASE 15 (real network) x5"
R=$(mktemp -d)/root; T=$(mktemp -d)/tmp
mkdir -p "$R" "$T"
echo '{"bark_key":"test-key-123456"}' > "$R/config.json"
cp "$PROJ/audiences.json" "$PROJ/apple-root.pem" "$STATE_FIXTURE" "$R/" 2>/dev/null
mv "$R/state-router.json" "$R/state.json" 2>/dev/null || cp "$STATE_FIXTURE" "$R/state.json"
C15PASS=1
for i in 1 2 3 4 5; do
  START=$(python3 -c 'import time;print(time.time())')
  env -u APPLE_WATCH_FIXTURES APPLE_WATCH_ROOT="$R" APPLE_WATCH_TMP="$T" LUA_PATH="$LUA_PATH" "$LUA" "$PROJ/watch.lua" --dry-run >"$T/out15.$i" 2>"$T/err15.$i"
  RC=$?
  cp "$T/dry-status.json" "$T/status15.$i.json" 2>/dev/null || true
  END=$(python3 -c 'import time;print(time.time())')
  ELAPSED=$(python3 -c "print(f'{$END-$START:.1f}')")
  ERRS=$(grep -o 'errors=[0-9]*' "$T/out15.$i" | tail -1)
  RT=$(grep '^RETRY' "$T/out15.$i" || true)
  WN=$(grep -c 'WOULD NOTIFY' "$T/out15.$i" || true)
  echo "case15 run$i rc=$RC $ERRS dur=${ELAPSED}s wouldnotify=$WN retry='${RT:-none}'"
  grep -q 'CHECK COMPLETE sources=40 ' "$T/out15.$i" || C15PASS=0
  if [ $RC -ne 0 ] || [ "$ERRS" != "errors=0" ]; then C15PASS=0; fi
  [ $i -lt 5 ] && sleep 2
done
echo "--- case15 last run output ---"; cat "$T/out15.5"
echo "--- batch.conf (first block) ---"; sed -n '1,13p' "$T/batch.conf" 2>/dev/null
if [ $C15PASS -eq 1 ]; then ok real-network; else
  no real-network "see above"
  echo "--- failing run details ---"
  for i in 1 2 3 4 5; do grep -l 'errors=[1-9]' "$T/out15.$i" >/dev/null 2>&1 && { echo "run$i:"; cat "$T/out15.$i"; python3 -c "
import json
s=json.load(open('$T/status15.$i.json'))
for k,v in s['sources'].items():
    if not v.get('ok'): print(' ',k,'->',v.get('error'))
"; }; done
fi
rm -rf "$(dirname "$R")" "$(dirname "$T")"
echo "=============================="
echo "RESULT: $PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]
