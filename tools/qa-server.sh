#!/bin/bash
# Isolated OpenMausBot test server for MyMaus QA (Android emulator reaches it at 10.0.2.2).
#
#   tools/qa-server.sh start [--client] [--ttl-min N]   new temp data dir + server + fake engines + pairing code
#   tools/qa-server.sh start --demo [...]               the same, staged with the README's demo agents (tools/demo)
#   tools/qa-server.sh pair <datadir> [--client] [--ttl-min N]   mint another pairing code for that server
#   tools/qa-server.sh status <datadir>                  is it up? prints qa.env
#   tools/qa-server.sh stop <datadir>                    SIGTERM exactly the PID this script started
#
# It never touches the real OpenMausBot (OpenMausBot.app, ~/.openmausbot, ~/Library/Application Support/openmausbot,
# ports 8799/8800/8810/8811): the server runs from the installed app bundle with OMB_DATA_DIR, HOME, TMPDIR in a
# fresh mktemp dir, on free ports, bound to 127.0.0.1 (the emulator's 10.0.2.2 is the host's loopback), with
# OMB_TEST_SEALED_PATH=1 and a minimal PATH so it cannot find or run the real engine CLIs (codex, hermes, claude…).
# Env overrides: OMB_APP (default /Applications/OpenMausBot.app), NODE_BIN (node >= 23.6 for the .ts fakes),
# OMB_SRC (an OpenMausBot checkout of the server's version, with node_modules: its own fake AI plays the bots, which
# 0.1.223 needs), QA_FAKES (without OMB_SRC: dir with fake-claude.ts & co, default tools/qa-fakes),
# QA_PORT (default: a free port).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OMB_APP="${OMB_APP:-/Applications/OpenMausBot.app}"
HELPER="$OMB_APP/Contents/Frameworks/OpenMausBot Helper.app/Contents/MacOS/OpenMausBot Helper"
SERVER_JS="$OMB_APP/Contents/Resources/server/index.js"
QA_FAKES="${QA_FAKES:-$SCRIPT_DIR/qa-fakes}"
DEMO=0
REAL_PORTS=" 8799 8800 8810 8811 "

die() { echo "qa-server: $*" >&2; exit 1; }

free_port() {
  python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

json_field() { # json_field FILE KEY  (top-level string/number)
  python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else v)' "$1" "$2"
}

load_env() { # load_env DATADIR
  local dir="${1:-}"
  [ -n "$dir" ] || die "name the data dir: $0 $CMD /tmp/mymaus-qa.XXXXXX"
  [ -f "$dir/qa.env" ] || die "$dir/qa.env not found (not a dir made by this script?)"
  # shellcheck disable=SC1090,SC1091
  . "$dir/qa.env"
  [ "$QA_DATA_DIR" = "$(cd "$dir" && pwd -P)" ] || [ "$QA_DATA_DIR" = "$dir" ] || die "qa.env belongs to $QA_DATA_DIR"
}

# Mint a pairing code through loopback (the server trusts loopback requests with a loopback Host as its owner).
mint_pairing() { # mint_pairing PORT DATADIR CLIENT(0|1) TTL_MIN -> writes $DATADIR/pairing-latest.json
  local port="$1" dir="$2" client="$3" ttl_min="$4" body
  if [ "$client" = 1 ]; then
    body="{\"label\":\"MyMaus QA (chat only)\",\"scopes\":[\"client\"],\"ttlMs\":$((ttl_min * 60000))}"
  else
    body="{\"label\":\"MyMaus QA\",\"ttlMs\":$((ttl_min * 60000))}"
  fi
  curl -sS -m 10 -X POST -H 'content-type: application/json' "http://127.0.0.1:$port/api/auth/pairing" -d "$body" \
    > "$dir/pairing-latest.json"
  local code
  code="$(json_field "$dir/pairing-latest.json" code)"
  [ -n "$code" ] || die "server refused to mint a pairing code: $(cat "$dir/pairing-latest.json")"
}

print_pairing() { # print_pairing PORT DATADIR
  local port="$1" dir="$2" code cred exp name
  code="$(json_field "$dir/pairing-latest.json" code)"
  cred="$(json_field "$dir/pairing-latest.json" credential)"
  exp="$(json_field "$dir/pairing-latest.json" expiresAt)"
  name="$(json_field "$dir/pairing-latest.json" serverName)"
  local enc_name; enc_name="$(python3 -I -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$name")"
  QA_PAIR_CODE="$code"
  QA_PAIR_CREDENTIAL="$cred"
  QA_PAIR_EXPIRES_AT="$exp"
  QA_PAIR_LINK="http://10.0.2.2:$port/pair#code=$code"
  QA_PAIR_APP_LINK="openmausbot://pair?address=10.0.2.2:$port&token=$cred&name=$enc_name"
  echo "Pairing code       : $code   (single use, expires $(date -r $((exp / 1000)) '+%H:%M:%S'))"
  echo "Pairing link       : $QA_PAIR_LINK"
  echo "App link (QR/deep) : $QA_PAIR_APP_LINK"
}

write_env() { # write_env DATADIR
  local dir="$1"
  {
    echo "# written by tools/qa-server.sh $(date '+%Y-%m-%d %H:%M:%S')"
    for k in QA_DATA_DIR QA_PID QA_PORT QA_WEBHOOK_PORT QA_ORIGIN_HOST QA_ORIGIN_EMULATOR QA_BOT_ECHO QA_THREAD_ECHO \
      QA_BOT_CARDS QA_THREAD_CARDS QA_BOT_CHIEF QA_PAIR_CODE QA_PAIR_CREDENTIAL QA_PAIR_EXPIRES_AT QA_PAIR_LINK \
      QA_PAIR_APP_LINK QA_LOG; do
      printf '%s=%q\n' "$k" "${!k:-}"
    done
  } > "$dir/qa.env"
}

seed() { # seed DATADIR
  local dir="$1" node="$2"
  mkdir -p "$dir/home" "$dir/bin" "$dir/fakes" "$dir/tmp" "$dir/qa"
  local f
  for f in fake-claude.ts stream-script.ts launch-note.ts claude-hook-matcher.ts room-handoff-agent.ts cleanup.ts; do
    [ -f "$QA_FAKES/$f" ] || die "missing fake $QA_FAKES/$f"
    cp "$QA_FAKES/$f" "$dir/fakes/$f"
  done
  if [ -n "${OMB_SRC:-}" ]; then
    local cli="$OMB_SRC/server/testing/fake-claude-cli.ts"
    [ -f "$cli" ] || die "no fake AI at $cli (set OMB_SRC to an OpenMausBot checkout)"
    printf 'import "%s";\n' "$cli" > "$dir/fakes/fake-claude.ts"
  fi
  ln -s "$node" "$dir/bin/node" # fakes start child node processes via process.execPath; this is for `#!/usr/bin/env node`

  # Streaming bot (QA Echo): markers pick a scripted stream; anything else streams the reply file in chunks.
  cat > "$dir/qa/stream-script.json" <<'JSON'
{
  "qa-think": [
    { "think": "The person wants to see thinking first. I will reason for a moment, then answer." },
    { "say": "Thinking finished. This answer was streamed after a thinking block." }
  ],
  "qa-tool": [
    { "say": "Let me look at the folder first." },
    { "tool": "ls -la" },
    { "say": "Done: the folder listing came back fine (tool row above)." }
  ],
  "qa-fail": [
    { "say": "Starting the job" },
    { "fail": "Simulated model failure (qa-fail): the provider is overloaded right now." }
  ],
  "qa-long": [
    { "say": "## Long streamed reply\n\nThis is a **long** reply to test scrolling, markdown and streaming.\n\n1. First item with `inline code`\n2. Second item with a [link](https://example.com)\n3. Third item\n\n| Column | Value |\n| --- | --- |\n| alpha | 1 |\n| beta | 2 |\n\n```dart\nvoid main() {\n  print('hello from the QA fake');\n}\n```\n\n> A quote block at the end. 한국어 문장도 섞어서 줄바꿈과 글자 깨짐을 확인합니다. 이모지 없이 끝.\n\nLorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat." }
  ]
}
JSON
  printf '%s' "Hello from the QA fake engine. This reply is streamed a few characters at a time so you can watch the bubble grow. Send qa-think, qa-tool, qa-fail or qa-long for other shapes." \
    > "$dir/qa/echo-reply.txt"

  # Cards bot (QA Cards): markers make the fake call OpenMausBot's own permission MCP server (`ogb`), which is what
  # turns into approval / question cards. The call blocks until answered (the fake gives up after 120 s).
  cat > "$dir/qa/tool-calls.json" <<'JSON'
{
  "qa-html": [{"name": "show_html", "server": "agents", "input": {"title": "QA 카운터 앱", "height": 220, "html": "<style>body{font-family:var(--font-sans);color:var(--color-text-primary);margin:12px}button{font-size:16px;padding:10px 14px;margin:4px 4px 0 0;border-radius:10px;border:1px solid var(--color-border-primary);background:var(--color-background-secondary);color:inherit}</style>\n<h3 style=\"margin:0 0 6px\">QA 카운터</h3><p id=\"n\">0</p>\n<button id=\"plus\">+1</button><button id=\"send\">대화에 보내기</button><button id=\"link\">링크 열기</button>\n<p id=\"out\" style=\"color:var(--color-text-secondary)\"></p>\n<script>let n=0;const out=document.getElementById('out');\nplus.onclick=()=>{n++;document.getElementById('n').textContent=n;mausbot.setContext('카운터 '+n).catch(e=>out.textContent=e.message)};\nsend.onclick=()=>mausbot.send('앱에서 보낸 카운터: '+n).then(()=>out.textContent='보냈어요').catch(e=>out.textContent=e.message);\nlink.onclick=()=>mausbot.open('https://example.com').catch(e=>out.textContent=e.message);</script>", "fallback_text": "카운터 앱"}}],
  "qa-widget-form": [{"name": "show_widget", "server": "agents", "input": {"widget": {"type": "Card", "title": "New routine: release check", "caption": "Scout proposes this. Change anything before you create it.", "children": [{"type": "Row", "align": "center", "children": [{"type": "Label", "value": "Runs on", "fieldName": "days"}, {"type": "Spacer"}, {"type": "DayPicker", "name": "days", "defaultValue": "mon,tue,wed,thu,fri"}]}, {"type": "Divider"}, {"type": "Row", "align": "center", "children": [{"type": "Label", "value": "Starts", "fieldName": "starts"}, {"type": "Spacer"}, {"type": "DatePicker", "name": "starts", "defaultValue": "2026-10-14", "min": "2026-10-13", "clearable": true}]}, {"type": "Divider"}, {"type": "Row", "align": "center", "children": [{"type": "Label", "value": "At", "fieldName": "at"}, {"type": "Spacer"}, {"type": "TimePicker", "name": "at", "defaultValue": "09:00", "step": 15, "required": true}]}, {"type": "Divider"}, {"type": "Row", "align": "center", "children": [{"type": "Label", "value": "Report to", "fieldName": "report"}, {"type": "Spacer"}, {"type": "Select", "name": "report", "placeholder": "Choose a channel", "options": [{"label": "Discord · #releases", "value": "discord:releases"}, {"label": "This chat", "value": "chat"}]}]}, {"type": "Divider"}, {"type": "Checkbox", "name": "stopOnRed", "label": "Stop if any check is red", "defaultChecked": true}], "confirm": {"label": "Create routine", "action": {"type": "routine.create", "payload": {"name": "release-check"}}}, "cancel": {"label": "Discard", "action": {"type": "routine.discard"}}}, "fallback_text": "루틴 폼"}}],
  "qa-widget-chart": [{"name": "show_widget", "server": "agents", "input": {"widget": {"type": "Card", "title": "Token spend", "caption": "Last 7 days · all bots", "meta": "$42.10", "children": [{"type": "Chart", "height": 160, "xAxis": "day", "series": [{"type": "bar", "dataKey": "opus", "label": "Opus", "stack": "spend"}, {"type": "bar", "dataKey": "sonnet", "label": "Sonnet", "stack": "spend"}], "data": [{"day": "Wed", "opus": 4.1, "sonnet": 1.9}, {"day": "Thu", "opus": 5.6, "sonnet": 2.2}, {"day": "Fri", "opus": 9.4, "sonnet": 2.4}, {"day": "Sat", "opus": 4.9, "sonnet": 2.1}, {"day": "Sun", "opus": 0, "sonnet": 2.3}, {"day": "Mon", "opus": 2.6, "sonnet": 1.6}, {"day": "Tue", "opus": 1.7, "sonnet": 1.3}]}, {"type": "Caption", "value": "Friday is the peak. The weekend ran on Sonnet only."}]}}}, {"name": "show_widget", "server": "agents", "input": {"widget": {"type": "Card", "title": "Spend by bot", "caption": "Last 7 days", "meta": "$42.10", "children": [{"type": "Table", "children": [{"type": "Table.Row", "header": true, "children": [{"type": "Table.Cell", "children": [{"type": "Text", "value": "Bot", "size": "sm", "color": "secondary"}]}, {"type": "Table.Cell", "children": [{"type": "Text", "value": "Runs", "size": "sm", "color": "secondary"}]}, {"type": "Table.Cell", "align": "end", "children": [{"type": "Text", "value": "Cost", "size": "sm", "color": "secondary"}]}]}, {"type": "Table.Row", "children": [{"type": "Table.Cell", "children": [{"type": "Text", "value": "Scout", "size": "sm"}]}, {"type": "Table.Cell", "children": [{"type": "Text", "value": "38", "size": "sm"}]}, {"type": "Table.Cell", "align": "end", "children": [{"type": "Text", "value": "$21.40", "size": "sm"}]}]}, {"type": "Table.Row", "children": [{"type": "Table.Cell", "children": [{"type": "Text", "value": "Chief of Staff", "size": "sm"}]}, {"type": "Table.Cell", "children": [{"type": "Text", "value": "7", "size": "sm"}]}, {"type": "Table.Cell", "align": "end", "children": [{"type": "Text", "value": "$9.85", "size": "sm"}]}]}, {"type": "Table.Row", "children": [{"type": "Table.Cell", "children": [{"type": "Text", "value": "Kiwi", "size": "sm"}]}, {"type": "Table.Cell", "children": [{"type": "Text", "value": "52", "size": "sm"}]}, {"type": "Table.Cell", "align": "end", "children": [{"type": "Text", "value": "$6.35", "size": "sm"}]}]}, {"type": "Table.Row", "children": [{"type": "Table.Cell", "children": [{"type": "Text", "value": "Jev", "size": "sm"}]}, {"type": "Table.Cell", "children": [{"type": "Text", "value": "11", "size": "sm"}]}, {"type": "Table.Cell", "align": "end", "children": [{"type": "Text", "value": "$4.50", "size": "sm"}]}]}]}]}}}],
  "qa-widget": [{"name": "show_widget", "server": "agents", "input": {"widget": {"type": "ListView", "name": "dish", "title": "Dinner tonight", "caption": "Pick one and I'll plan the rest.", "children": [{"type": "ListViewItem", "value": "butter-chicken", "children": [{"type": "Col", "flex": 1, "children": [{"type": "Text", "value": "Butter chicken with naan", "weight": "medium"}, {"type": "Caption", "value": "Rich, creamy, classic comfort food"}]}, {"type": "Caption", "value": "45 min", "color": "tertiary"}]}, {"type": "ListViewItem", "value": "veggie-bowl", "children": [{"type": "Col", "flex": 1, "children": [{"type": "Text", "value": "Grilled veggie bowl with quinoa", "weight": "medium"}, {"type": "Caption", "value": "Light, healthy, quick to prepare"}]}, {"type": "Caption", "value": "20 min", "color": "tertiary"}]}, {"type": "ListViewItem", "value": "pizza", "children": [{"type": "Col", "flex": 1, "children": [{"type": "Text", "value": "Margherita pizza", "weight": "medium"}, {"type": "Caption", "value": "Easy, crowd-pleasing, order-in friendly"}]}, {"type": "Caption", "value": "Order in", "color": "tertiary"}]}], "confirm": {"label": "Pick this", "action": {"type": "dinner.pick"}}, "cancel": {"label": "None of these", "action": {"type": "dinner.none"}}}}}],
  "qa-approve": [
    { "name": "approve", "server": "ogb",
      "input": { "tool_name": "Bash", "input": { "command": "rm -rf ./build-cache", "description": "Delete the build cache folder" } } }
  ],
  "qa-ask-multi": [
    { "name": "ask_user", "server": "ogb",
      "input": { "question": "Which platforms should the QA build cover?", "choices": ["Android", "iOS", "Web"], "multiSelect": true } }
  ],
  "qa-ask-text": [
    { "name": "ask_user", "server": "ogb", "input": { "question": "What should I name the release branch?" } }
  ],
  "qa-login-complete": [
    { "name": "request_sign_in", "server": "agents",
      "input": { "site": "example.com", "reason": "격리 QA 완료 응답을 확인해요. 로그인 정보는 입력하지 않아요." } }
  ],
  "qa-login-cancel": [
    { "name": "request_sign_in", "server": "agents",
      "input": { "site": "example.org", "reason": "격리 QA 취소 응답을 확인해요." } }
  ],
  "qa-ask": [
    { "name": "ask_user", "server": "ogb",
      "input": { "question": "Which theme color should the QA build use?", "choices": ["Coral", "Mint", "Midnight"] } }
  ],
  "qa-both": [
    { "name": "approve", "server": "ogb",
      "input": { "tool_name": "Write", "input": { "file_path": "notes/qa.txt", "content": "hello" } } },
    { "name": "ask_user", "server": "ogb",
      "input": { "question": "Approved or not, which follow-up do you want?", "choices": ["Summary", "Nothing"] } }
  ]
}
JSON
  cat > "$dir/qa/cards-replies.json" <<'JSON'
{
  "qa-approve": "Approval card finished; the tool result above says whether you allowed or denied it.",
  "qa-ask-multi": "Multi-select question finished; your answer is in the tool result above.",
  "qa-ask-text": "Free-text question finished; your answer is in the tool result above.",
  "qa-ask": "Question card finished; your answer is in the tool result above.",
  "qa-both": "Approval and question both finished."
}
JSON
  printf '%s' "QA Cards is here. Send qa-approve, qa-ask, qa-ask-multi, qa-ask-text or qa-both to get cards." \
    > "$dir/qa/cards-reply.txt"

  cat > "$dir/bin/claude-echo" <<EOF
#!/bin/sh
# QA Echo engine: streamed replies (FAKE_* knobs are documented at the top of fakes/fake-claude.ts).
export FAKE_STREAM_SCRIPT="$dir/qa/stream-script.json"
export FAKE_STREAM_CADENCE="\${QA_STREAM_CADENCE:-4:40}"
export FAKE_CLAUDE_STREAM_CADENCE="\${QA_STREAM_CADENCE:-4:40}"
export FAKE_CLAUDE_REPLY_FILE="$dir/qa/echo-reply.txt"
export FAKE_CLAUDE_DUMP="$dir/qa/last-turn-echo.json"
exec "$node" "$dir/fakes/fake-claude.ts" "\$@"
EOF
  cat > "$dir/bin/claude-cards" <<EOF
#!/bin/sh
# QA Cards engine: scripted MCP calls to the permission server -> approval / question cards.
export FAKE_CLAUDE_TOOL_CALLS_FILE="$dir/qa/tool-calls.json"
export FAKE_CLAUDE_MARKER_REPLIES="$dir/qa/cards-replies.json"
export FAKE_CLAUDE_REPLY_FILE="$dir/qa/cards-reply.txt"
export FAKE_CLAUDE_MARKERS_LATEST=1
export FAKE_CLAUDE_DUMP="$dir/qa/last-turn-cards.json"
exec "$node" "$dir/fakes/fake-claude.ts" "\$@"
EOF
  cat > "$dir/bin/claude-approvals" <<EOF
#!/bin/sh
# QA Approvals engine: asks for one real permission on every message (needs OMB_SRC).
export FAKE_CLAUDE_PERMISSION_ASKS='[{"tool_name":"Bash","input":{"command":"rm -rf ./build-cache","description":"Delete the build cache folder"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm:*"}],"behavior":"allow","destination":"session"}]}]'
export FAKE_CLAUDE_EXIT_AFTER_TURN=1
exec "$node" "$dir/fakes/fake-claude.ts" "\$@"
EOF
  chmod 700 "$dir/bin/claude-echo" "$dir/bin/claude-cards" "$dir/bin/claude-approvals"

  if [ "$DEMO" = 1 ]; then
    # Demo engine: tools/demo/stage.py writes its scripts into demo/ from tools/demo/scenes.json before any bot talks.
    mkdir -p "$dir/demo"
    cat > "$dir/bin/claude-demo" <<EOF
#!/bin/sh
# Demo engine: every bot shares it, and each user message picks its own scripted work, cards and reply.
export FAKE_STREAM_SCRIPT="$dir/demo/stream-script.json"
export FAKE_STREAM_CADENCE="\${QA_STREAM_CADENCE:-3:30}"
export FAKE_CLAUDE_TOOL_CALLS_FILE="$dir/demo/tool-calls.json"
export FAKE_CLAUDE_MARKER_REPLIES="$dir/demo/replies.json"
export FAKE_CLAUDE_REPLY_FILE="$dir/demo/reply.txt"
export FAKE_CLAUDE_MARKERS_LATEST=1
export FAKE_CLAUDE_TEXT_ROUTES="$dir/demo/text-routes.json"
export FAKE_CLAUDE_TEXT_LOG="$dir/demo/one-shots.jsonl"
export FAKE_CLAUDE_MCP_TIMEOUT_MS=1800000
# A card's MCP server reads files that exist only while its launch is fresh, so every message gets a new launch.
export FAKE_CLAUDE_EXIT_AFTER_TURN=1
exec "$node" "$dir/fakes/fake-claude.ts" "\$@"
EOF
    chmod 700 "$dir/bin/claude-demo"
    cat > "$dir/config.json" <<EOF
{"features":{"smartSetupChoices":false},"computerName":"MacBook Pro","instances":{
 "claude":{"driver":"claudeAgent","displayName":"Claude","config":{"cli":"$dir/bin/claude-demo"}}}}
EOF
    chmod 600 "$dir/config.json"
    return
  fi

  cat > "$dir/config.json" <<EOF
{"features":{"smartSetupChoices":false},"computerName":"MyMaus QA","instances":{
 "claude":{"driver":"claudeAgent","displayName":"QA fake Claude (streaming)","config":{"cli":"$dir/bin/claude-echo"}},
 "claude-cards":{"driver":"claudeAgent","displayName":"QA fake Claude (cards)","config":{"cli":"$dir/bin/claude-cards"}},
 "claude-approvals":{"driver":"claudeAgent","displayName":"QA fake Claude (approvals)","config":{"cli":"$dir/bin/claude-approvals"}}}}
EOF
  chmod 600 "$dir/config.json"
}

api_owner() { # api_owner METHOD PATH [BODY]  (loopback owner trust)
  if [ $# -ge 3 ]; then
    curl -sS -m 15 -X "$1" -H 'content-type: application/json' "http://127.0.0.1:$QA_PORT$2" -d "$3"
  else
    curl -sS -m 15 -X "$1" "http://127.0.0.1:$QA_PORT$2"
  fi
}

create_bot() { # create_bot NAME TITLE INSTANCE APPROVAL -> "botId threadId"
  local made id thread
  made="$(api_owner POST /api/bots "{\"name\":\"$1\",\"title\":\"$2\",\"modelSelection\":{\"instanceId\":\"$3\",\"model\":\"claude-sonnet-5\"}}")"
  id="$(printf '%s' "$made" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["bot"]["id"])')" || die "could not create bot $1: $made"
  thread="$(printf '%s' "$made" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["bot"]["threadId"])')"
  api_owner PATCH "/api/bots/$id" "{\"approvalMode\":\"$4\"}" > /dev/null
  echo "$id $thread"
}

cmd_start() {
  local client=0 ttl_min=60
  while [ $# -gt 0 ]; do
    case "$1" in
      --client) client=1 ;;
      --ttl-min) ttl_min="$2"; shift ;;
      --demo) DEMO=1 ;;
      *) die "unknown option $1" ;;
    esac
    shift
  done
  [ -x "$HELPER" ] || die "OpenMausBot Helper not found at $HELPER (set OMB_APP)"
  [ -f "$SERVER_JS" ] || die "server bundle not found at $SERVER_JS"
  local node="${NODE_BIN:-$(command -v node || true)}"
  [ -x "$node" ] || die "node not found (set NODE_BIN to a node >= 23.6)"
  "$node" -e 'const [a,b]=process.versions.node.split(".").map(Number); process.exit(a>23||(a===23&&b>=6)?0:1)' \
    || die "$node is too old to run the .ts fakes (needs >= 23.6)"

  QA_DATA_DIR="$(mktemp -d /tmp/mymaus-qa.XXXXXX)"
  QA_DATA_DIR="$(cd "$QA_DATA_DIR" && pwd -P)"
  seed "$QA_DATA_DIR" "$node"

  QA_PORT="${QA_PORT:-$(free_port)}"
  QA_WEBHOOK_PORT="$(free_port)"
  while [ "$QA_WEBHOOK_PORT" = "$QA_PORT" ]; do QA_WEBHOOK_PORT="$(free_port)"; done
  case "$REAL_PORTS" in *" $QA_PORT "*|*" $QA_WEBHOOK_PORT "*) die "refusing a real OpenMausBot port" ;; esac
  QA_LOG="$QA_DATA_DIR/server.log"

  (
    cd "$QA_DATA_DIR"
    exec env -i \
      HOME="$QA_DATA_DIR/home" \
      PATH="$QA_DATA_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      TMPDIR="$QA_DATA_DIR/tmp/" \
      LANG="${LANG:-en_US.UTF-8}" \
      USER="${USER:-qa}" \
      ELECTRON_RUN_AS_NODE=1 \
      OMB_TEST_SEALED_PATH=1 \
      OMB_DATA_DIR="$QA_DATA_DIR" \
      OMB_PORT="$QA_PORT" \
      OMB_WEBHOOK_PORT="$QA_WEBHOOK_PORT" \
      OMB_SERVER_NAME="$([ "$DEMO" = 1 ] && echo "MacBook Pro" || echo "MyMaus QA")" \
      OMB_RESOURCES_PATH="$OMB_APP/Contents/Resources" \
      nohup "$HELPER" "$SERVER_JS" > "$QA_LOG" 2>&1 < /dev/null
  ) &
  QA_PID=$!
  QA_ORIGIN_HOST="http://127.0.0.1:$QA_PORT"
  QA_ORIGIN_EMULATOR="http://10.0.2.2:$QA_PORT"
  write_env "$QA_DATA_DIR"

  local up=0 i
  for i in $(seq 1 120); do
    kill -0 "$QA_PID" 2>/dev/null || { tail -40 "$QA_LOG" >&2; die "server exited during start (log: $QA_LOG)"; }
    if curl -s -m 2 -o /dev/null -w '%{http_code}' "$QA_ORIGIN_HOST/api/health" 2>/dev/null | grep -q 200; then up=1; break; fi
    sleep 0.5
  done
  [ "$up" = 1 ] || die "server did not answer /api/health in 60 s (PID $QA_PID, log $QA_LOG)"

  local pair
  if [ "$DEMO" = 1 ]; then
    python3 -I "$SCRIPT_DIR/demo/stage.py" setup "$QA_DATA_DIR" || die "could not stage the demo agents"
  else
    pair="$(create_bot "QA Echo" "Streams fake replies" claude ask)"; QA_BOT_ECHO="${pair% *}"; QA_THREAD_ECHO="${pair#* }"
    pair="$(create_bot "QA Cards" "Approval and question cards" claude-cards ask)"; QA_BOT_CARDS="${pair% *}"; QA_THREAD_CARDS="${pair#* }"
    [ -z "${OMB_SRC:-}" ] || create_bot "QA Approvals" "Asks permission on every message" claude-approvals ask > /dev/null
  fi
  QA_BOT_CHIEF="$(api_owner GET '/api/bots?messages=0' | python3 -I -c 'import json,sys
for b in json.load(sys.stdin)["bots"]:
    if b.get("chiefOfStaff"): print(b["id"]); break')"

  mint_pairing "$QA_PORT" "$QA_DATA_DIR" "$client" "$ttl_min"
  echo "OpenMausBot QA server is up (isolated)."
  echo "Data dir           : $QA_DATA_DIR"
  echo "PID                : $QA_PID"
  echo "Origin (this Mac)  : $QA_ORIGIN_HOST"
  echo "Origin (emulator)  : $QA_ORIGIN_EMULATOR"
  if [ "$DEMO" = 1 ]; then
    echo "Bots               : demo agents from tools/demo/scenes.json (cards: python3 tools/demo/stage.py live $QA_DATA_DIR)"
  else
    echo "Bots               : QA Echo $QA_BOT_ECHO / QA Cards $QA_BOT_CARDS / MausBot $QA_BOT_CHIEF"
  fi
  print_pairing "$QA_PORT" "$QA_DATA_DIR"
  write_env "$QA_DATA_DIR"
  echo "Env file           : $QA_DATA_DIR/qa.env"
  echo "Stop               : $0 stop $QA_DATA_DIR"
}

cmd_pair() {
  local dir="${1:-}"; shift || true
  load_env "$dir"
  local client=0 ttl_min=60
  while [ $# -gt 0 ]; do
    case "$1" in
      --client) client=1 ;;
      --ttl-min) ttl_min="$2"; shift ;;
      *) die "unknown option $1" ;;
    esac
    shift
  done
  kill -0 "$QA_PID" 2>/dev/null || die "server PID $QA_PID is not running"
  mint_pairing "$QA_PORT" "$QA_DATA_DIR" "$client" "$ttl_min"
  print_pairing "$QA_PORT" "$QA_DATA_DIR"
  write_env "$QA_DATA_DIR"
}

cmd_status() {
  load_env "${1:-}"
  if kill -0 "$QA_PID" 2>/dev/null; then echo "running: PID $QA_PID"; else echo "not running (PID $QA_PID)"; fi
  curl -s -m 3 "$QA_ORIGIN_HOST/api/health" || true; echo
  cat "$QA_DATA_DIR/qa.env"
}

cmd_stop() {
  load_env "${1:-}"
  if ! kill -0 "$QA_PID" 2>/dev/null; then echo "PID $QA_PID is not running; nothing to stop."; return 0; fi
  # Only stop it if it is still the server this script started: same binary + bundle, and the data dir's lease
  # names this PID.
  local cmdline lease_pid
  cmdline="$(ps -o command= -p "$QA_PID" || true)"
  case "$cmdline" in *"OpenMausBot Helper"*"server/index.js"*) ;; *) die "PID $QA_PID is not our server any more ($cmdline); not killing" ;; esac
  lease_pid="$(json_field "$QA_DATA_DIR/openmausbot-server.lease" pid 2>/dev/null || true)"
  [ "$lease_pid" = "$QA_PID" ] || die "lease in $QA_DATA_DIR names PID '$lease_pid', not $QA_PID; not killing"
  kill -TERM "$QA_PID"
  local i
  for i in $(seq 1 40); do kill -0 "$QA_PID" 2>/dev/null || break; sleep 0.25; done
  if kill -0 "$QA_PID" 2>/dev/null; then echo "still running after 10 s; sending SIGKILL to $QA_PID"; kill -KILL "$QA_PID"; fi
  echo "stopped PID $QA_PID (data kept in $QA_DATA_DIR; delete it yourself when done)"
  local left
  # engine fakes and permission proxies the server started (they live under the data dir)
  left="$(ps -axo pid=,command= | grep -E "$QA_DATA_DIR/(fakes|bin|perm-)" | grep -v -e grep -e qa-server.sh || true)"
  [ -z "$left" ] || { echo "note: processes still referencing the data dir (not touched):"; echo "$left"; }
}

CMD="${1:-}"; shift || true
case "$CMD" in
  start) cmd_start "$@" ;;
  pair) cmd_pair "$@" ;;
  status) cmd_status "$@" ;;
  stop) cmd_stop "$@" ;;
  *) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
