#!/bin/bash
# Uses the finished app in real Mac programs, with a stand-in for Google. For a test Mac only.
cd "$(dirname "$0")"; ( sleep ${LIMIT:-1200}; echo "TOOK TOO LONG"; pkill -x Dictator; pkill -f practice.py; kill $$ ) & export T=/tmp/dt; rm -rf $T; mkdir -p $T/set $T/shots; OUT=$(cd ../../out; pwd); APP=$OUT/Dictator.app; BAD=0
swiftc -O -o $T/poke poke.swift 2>/dev/null; P=$T/poke; $P trust
say -o $T/say.wav --data-format=LEI16@16000 "Hi Mark, the cabinets are ready for you now. Can you come by on Wednesday at three? That would be good for me, thank you."
python3 practice.py $T >$T/practice.out 2>&1 & sleep 1
export DICTATOR_TEST_FOLDER=$T/set DICTATOR_TEST_SECRET=test-only DICTATOR_TEST_API=http://127.0.0.1:8765 DICTATOR_TEST_LIVE=ws://127.0.0.1:8766 DICTATOR_TEST_SOUND=$T/say.wav DICTATOR_TEST_UPDATE=http://127.0.0.1:8765
echo '{"mode":"own","autoUpdate":false}' > $T/set/settings.json
shot() { screencapture -x -t jpg $T/shots/$1.jpg; }
shows() { cat $T/set/shows.txt 2>/dev/null; }
ok() { if [ "$2" = "$3" ]; then echo "ok      $1"; else BAD=$((BAD+1)); echo "FAILED  $1"; echo "   got    [$2]"; echo "   wanted [$3]"; shows | head -1; shot "failed-$1"; fi; }
has() { case "$2" in *"$3"*) echo "ok      $1";; *) BAD=$((BAD+1)); echo "FAILED  $1"; echo "   got    [$2]"; echo "   wanted [$3] in it"; shot "failed-$1";; esac; }
wait4() { for i in $(seq 1 ${2:-80}); do shows | head -1 | grep -q "$1" && return 0; sleep .1; done; echo "   waited for [$1], it shows: $(shows | head -1)"; return 1; }
chip() { at=$(shows | grep "^$1=" | cut -d= -f2); [ -n "$at" ] && $P click ${at/,/ } || echo "   no button $1: $(shows | head -1)"; }
text() { $P read; }
put() { open -a TextEdit; sleep .4; [ "$(shows | cut -c1-4 | head -1)" = idle ] || { $P key 53; sleep .5; }; $P write "$1"; sleep .2; $P key 125 cmd; sleep .2; }
start() { "$APP/Contents/MacOS/Dictator" >$T/app.out 2>&1 & disown; sleep 2.5; }
SAID="Hi Mark, the cabinets are ready for you now. Can you come by on Wednesday at 3 PM?"

defaults write com.apple.TextEdit RichText -int 0; defaults write com.apple.TextEdit NSAutomaticSpellingCorrectionEnabled -bool false
touch $T/note.txt; open -a TextEdit $T/note.txt; sleep 4; $P window 200 120 700 400; sleep 1
start; shows; shot 00start; $P move 500 300

echo "--- talking"
put ""; $P press; wait4 "^talking"; sleep 2.4; shot 01talking; has "types while you talk" "$(text | tr M m)" "Hi mark"
sleep 3.8; $P press; wait4 "^tones" 100; ok "all the words" "$(text)" "$SAID"; shot 02tones
chip Professional; wait4 "^working" 20; shot 03working; wait4 "^tones"; sleep .3; has "changes the tone" "$(text)" "[clear] Mark, your cabinets"; shot 04professional
chip "As I said it"; sleep 1.6; ok "back to my words" "$(text)" "$SAID"
$P press; sleep 3; $P press; wait4 "^tones" 100; has "carries on after the first words" "$(text)" "$SAID Hi Mark"
$P key 0; sleep .5; has "bar closes when you type" "$(shows|head -1)" "idle"

echo "--- mending words Google changes"
put "Before."; $P press; sleep 6; $P press; wait4 "^tones" 100; ok "adds a space first" "$(text)" "Before. $SAID"
touch $T/proof; put ""; $P press; sleep 6; $P press; wait4 "^tones" 100; sleep 2.5; ok "last look fixes it" "$(text)" "Hi Mark, the cabinets are ready for you. Can you come by on Wednesday at 3 PM?"; rm $T/proof
put ""; $P press; sleep 6; $P press; wait4 "^tones" 100; $P write "My own words that must stay."; chip Friendly; wait4 "^message" 60; ok "never touches other text" "$(text)" "My own words that must stay."; has "says so" "$(shows|head -1)" "left it alone"; chip x; sleep .5

echo "--- hold, twice, no live words"
put ""; $P press 2500; wait4 "^tones" 100; ok "hold to explain" "$(text)" "Hey Mark! Good news, your cabinets are all done."; $P key 53; sleep .4
touch $T/livebad; put ""; $P press; sleep 3; shot 05nolive; $P press; wait4 "^tones" 120; ok "without live words" "$(text)" "$(printf 'Hi Mark, the cabinets are ready.\nCan you come by on Wednesday at 3 PM?')"; rm $T/livebad; $P key 53; sleep .4
touch $T/badkey; put ""; $P press 1200; wait4 "^message" 60; has "bad key" "$(shows|head -1)" "did not accept your key"; shot 06badkey; rm $T/badkey; chip x; sleep .5

echo "--- selected text"
put "The kitchen is ready and Mark still owes 4,500."; printf 'keep me' | pbcopy
$P key 0 cmd; sleep .3; $P press; wait4 "^tones" 40; has "offers reading" "$(shows|head -1)" "Read it/Read a summary/Suggest reply"; shot 07selected
chip Friendly; wait4 "^working" 20; wait4 "^tones" 60; sleep .4; has "tone of selected text" "$(text)" "[warm] Mark"; ok "clipboard is put back" "$(pbpaste)" "keep me"
$P key 53; sleep .4; put "The kitchen is ready for Mark, and the handles come tomorrow. He still owes 4,500."; $P key 0 cmd; sleep .3; $P press; wait4 "^tones" 40
chip "Read it"; wait4 "^reading" 40; sleep 2.5; shot 08reading; shows | head -1; chip Pause; sleep .6; has "pause" "$(shows|head -1)" "Play"; chip Play; wait4 "^idle" 150; has "reads to the end" "$(shows|head -1)" "idle"
$P key 0 cmd; sleep .3; $P press; wait4 "^tones" 40; chip "Read a summary"; wait4 "^reading" 60; sleep 4; shot 09summary; wait4 "Read again" 250; has "summary stays open" "$(shows|head -1)" "Read again/Copy"; shot 10ended; $P click 600 480; sleep .3; $P press; wait4 "^talking" 30; has "button takes over" "$(shows|head -1)" "talking"; chip x; sleep .8
touch $T/novoice; $P key 0 cmd; sleep .3; $P press; wait4 "^tones" 40; chip "Read it"; sleep 3; has "falls back to the Mac voice" "$(shows|head -1)" "reading"; rm $T/novoice; chip x; sleep .5
$P key 0 cmd; sleep .3; $P press; wait4 "^tones" 40; chip "Suggest reply"; wait4 "^placing" 60; sleep .5; shot 11reply; $P write ""; $P click 500 300; wait4 "^tones" 60; ok "reply goes where I click" "$(text)" "Yes, it is ready! Come by any time."; $P key 53; sleep .4

echo "--- settings"
chip x; pkill -x Dictator; sleep 1; rm $T/set/settings.json; start; sleep 1.5; shot 12settings; pkill -x Dictator; sleep 1

echo "--- looking at the conversation"
echo '{"mode":"own","autoUpdate":false,"lookAtConversation":true}' > $T/set/settings.json; start; put ""; $P twice; wait4 "^tones" 80; ok "suggests a reply" "$(text)" "Sure, Wednesday works for me!"; [ -f $T/got.jpeg ] && cp $T/got.jpeg $T/shots/13picture.jpg; $P key 53
pkill -x Dictator; sleep 1

echo "--- updating itself"
V=1.5.0.7; rm -rf $T/app $T/new $T/update; mkdir -p $T/app $T/new $T/update; cp -R "$APP" $T/app/; cp -R "$APP" $T/new/
plutil -replace CFBundleShortVersionString -string $V $T/new/Dictator.app/Contents/Info.plist; codesign --force --options runtime --entitlements ../Dictator.entitlements --sign - $T/new/Dictator.app 2>/dev/null
pack() { rm -f $T/update/*.zip; ditto -c -k --keepParent $T/new/Dictator.app $T/update/Dictator-Mac.zip; printf '{"version":"%s","sha256":"%s"}' $V ${1:-$(shasum -a 256 $T/update/Dictator-Mac.zip | cut -d' ' -f1)} > $T/update/version-mac.json; }
now() { plutil -extract CFBundleShortVersionString raw $T/app/Dictator.app/Contents/Info.plist; }
up() { echo '{"mode":"own","autoUpdate":true}' > $T/set/settings.json; "$T/app/Dictator.app/Contents/MacOS/Dictator" >$T/app.out 2>&1 & disown; }
pack 00; up; sleep 32; ok "refuses a damaged download" "$(now)" 1.5.0.0; pkill -x Dictator; sleep 1
pack; up; for i in $(seq 1 50); do [ "$(now)" = $V ] && break; sleep 1; done; sleep 12; ok "updates itself" "$(now)" $V; ok "one copy is running" "$(pgrep -x Dictator | wc -l | tr -d ' ')" 1; ps -axo command | grep "[D]ictator --updated"; pkill -x Dictator; sleep 1
V=1.5.0.9; plutil -replace CFBundleShortVersionString -string $V $T/new/Dictator.app/Contents/Info.plist; printf '#!/bin/bash\nexit 1\n' > $T/new/Dictator.app/Contents/MacOS/Dictator; codesign --force --sign - $T/new/Dictator.app 2>/dev/null; pack
up; sleep 75; ok "comes back when the new one will not start" "$(now)" 1.5.0.7; ok "and is running" "$(pgrep -x Dictator | wc -l | tr -d ' ')" 1; has "and skips that one" "$(cat $T/set/settings.json)" '"skipVersion":"1.5.0.9"'; pkill -x Dictator; sleep 1

echo "--- does the Mac still trust it after an update"
cat > $T/c.cnf <<'C'
[req]
distinguished_name=d
x509_extensions=e
prompt=no
[d]
CN=Dictator test
[e]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config $T/c.cnf -keyout $T/k.pem -out $T/c.pem 2>/dev/null; /usr/bin/openssl pkcs12 -export -inkey $T/k.pem -in $T/c.pem -out $T/c.p12 -passout pass:test
K=$T/t.keychain-db; security create-keychain -p test $K; security unlock-keychain -p test $K; security import $T/c.p12 -k $K -P test -T /usr/bin/codesign >/dev/null; security set-key-partition-list -S apple-tool:,apple: -s -k test $K >/dev/null; security list-keychains -d user -s $K $(security list-keychains -d user | tr -d '"')
SHA=$(/usr/bin/openssl x509 -in $T/c.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
DB="/Library/Application Support/com.apple.TCC/TCC.db"
trust() { # name, how to seal, wanted
  pkill -x Dictator; sleep 1; rm -rf $T/tr; mkdir $T/tr; cp -R "$APP" $T/tr/; S=$T/tr/Dictator.app
  codesign --force --options runtime --entitlements ../Dictator.entitlements --keychain $K --sign "$2" $S || echo "seal failed"
  R=$(codesign -d -r- $S 2>/dev/null | sed -n 's/^.*designated => //p'); echo "   seal: $R" | cut -c1-160; echo "$R" | csreq -r- -b $T/req
  sudo sqlite3 "$DB" "DELETE FROM access WHERE client='com.dreambuildsjoinery.dictator'; INSERT INTO access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,indirect_object_identifier) VALUES('kTCCServiceAccessibility','com.dreambuildsjoinery.dictator',0,2,4,1,X'$(xxd -p $T/req | tr -d '\n')','UNUSED');"
  run1() { rm -f $T/set/shows.txt; open -n --env DICTATOR_TEST_FOLDER=$T/set --env DICTATOR_TEST_SECRET=test-only $S; sleep 5; shows | grep trusted; pkill -x Dictator; sleep 1; }
  ok "$1: first version" "$(run1)" trusted=true
  plutil -replace CFBundleShortVersionString -string 1.5.0.8 $S/Contents/Info.plist; echo x > $S/Contents/Resources/new; codesign --force --options runtime --entitlements ../Dictator.entitlements --keychain $K --sign "$2" $S
  ok "$1: after an update" "$(run1)" "trusted=$3"
}
echo '{"mode":"own","autoUpdate":false}' > $T/set/settings.json
trust "own free seal" $SHA true; trust "no seal" - false
for s in Accessibility ScreenCapture Microphone; do sudo sqlite3 "$DB" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier) VALUES('kTCCService$s','com.dreambuildsjoinery.dictator',0,2,4,1,'UNUSED');"; done

if command -v "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" >/dev/null; then
echo "--- a web page in Chrome"
cat > $T/p.html <<'H'
<title>box</title><body style="font:20px sans-serif"><textarea id=a autofocus style="width:600px;height:120px;font:20px sans-serif"></textarea><div id=b contenteditable style="width:600px;height:120px;border:1px solid;margin-top:20px"></div><p id=c>Can you send me the price for the kitchen?</p>
<script>setInterval(()=>fetch('http://127.0.0.1:8767/',{method:'POST',mode:'no-cors',body:a.value+'|'+b.innerText}),150)</script>
H
python3 - <<'H' &
import http.server,os
class H(http.server.BaseHTTPRequestHandler):
    def log_message(s,*a): pass
    def do_POST(s):
        b=s.rfile.read(int(s.headers['content-length'])); open('/tmp/dt/web','wb').write(b); s.send_response(204); s.end_headers()
    def do_GET(s): s.send_response(200); s.send_header('content-type','text/html'); s.end_headers(); s.wfile.write(open('/tmp/dt/p.html','rb').read())
http.server.ThreadingHTTPServer(('127.0.0.1',8767),H).serve_forever()
H
echo '{"mode":"own","autoUpdate":false}' > $T/set/settings.json; start
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --user-data-dir=$T/chrome --no-first-run --no-default-browser-check --window-position=150,80 --window-size=900,620 http://127.0.0.1:8767/ >/dev/null 2>&1 & disown; for i in $(seq 1 60); do [ -f $T/web ] && break; sleep 1; done; sleep 2; $P click 456 340; sleep 1; shot 14chrome
$P click 400 250; sleep .5; $P press; sleep 6; $P press; wait4 "^tones" 100; ok "web box" "$(cat $T/web)" "$SAID|"; shot 15chrome
chip Friendly; wait4 "^working" 20; wait4 "^tones" 60; sleep .6; has "web box tone" "$(cat $T/web)" "[warm] Mark"
$P click 400 390; sleep .5; $P press; sleep 6; $P press; wait4 "^tones" 100; has "web page editor" "$(cat $T/web)" "|$SAID"; shot 16chrome; chip Friendly; wait4 "^working" 20; wait4 "^tones" 60; sleep .6; has "web page editor tone" "$(cat $T/web)" "|[warm] Mark"
fi
echo "--- errors the app wrote"; cat $T/set/errors.txt 2>/dev/null | cut -c21- | cut -c1-420; tail -5 $T/app.out; echo "--- what Google was asked"; cut -c1-160 $T/log | tail -40
pkill -x Dictator
echo "--- the app"; base64 -i $OUT/Dictator-Mac.zip | fold -w 8000 | sed "s/^/ZIP /"; echo "--- pictures"
for f in $T/shots/*.jpg; do sips -Z 900 -s formatOptions 45 "$f" --out $T/small.jpg >/dev/null 2>&1; echo "PIC $(basename "$f" .jpg | tr ' ' _) $(base64 -i $T/small.jpg | tr -d '\n')"; done
echo; [ $BAD = 0 ] && echo "ALL GOOD" || echo "$BAD FAILED"; kill %1 2>/dev/null; exit $BAD
