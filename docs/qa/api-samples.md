# QA server API samples (OpenMausBot 0.1.181)

All of these are real responses from `tools/qa-server.sh start`, recorded on 2026-11-26 against
`http://127.0.0.1:55942`. The requests sent `Host: 10.0.2.2:55942`, the same Host the emulator sends.

Redactions:

- Session tokens (`omb_sess_...`) and pairing credentials (`omb_pair_...`) are redacted.
- Long arrays are cut, shown as `...`.

The IDs are from that run. A new `start` makes new ones.

Unless noted, every request carries `Host: 10.0.2.2:<port>` and `Authorization: Bearer omb_sess_<redacted>`.
The client is paired with the default (admin) code.

## Summary

| Request | Admin device | Client-scope device (`--client`) | No token, Host 10.0.2.2 |
| --- | --- | --- | --- |
| `GET /api/health` | 200 (full body on loopback Host, `{"app":"openmausbot"}` otherwise) | 200 | 200 `{"app":"openmausbot"}` |
| `POST /api/pair` | 200 token | 200 token | (no auth needed) |
| `GET /api/bots?messages=0` | 200 | 200 | 403 `loopback host required` |
| `POST /api/bots/:id/messages` | 200 | 200 | 403 |
| `GET /api/events?screens=off` (SSE) | 200 stream | 200 stream | 403 |
| `POST /api/threads/:t/respond` | 200 | not tested (card answered by admin device) | 403 |
| `GET /api/routines` | 200 | 200 | 403 |
| `GET /api/search?q=hello` | 200 | 200 | 403 |
| `GET /api/config` | 200 | 200 | 403 |
| `GET /api/team-memory` | 400 `section is required` | 403 | 403 |
| `GET /api/team-memory?section=` | 200 | 403 `this session lacks the admin scope` | 403 |
| `GET /api/bots/:id/overview` | 200 | 403 admin scope | 403 |
| `GET /api/connectors/catalog` | 200 | 403 admin scope | 403 |
| `GET /api/instances` | 200 | 403 admin scope | 403 |

## Pairing

The server owner mints the code from the Mac, over loopback. `tools/qa-server.sh` does this step.

```
POST http://127.0.0.1:55942/api/auth/pairing
content-type: application/json
{"label":"MyMaus QA","ttlMs":3600000}          // add "scopes":["client"] for a chat-only device
```
```json
{"id":"abc7e4b7-d1b0-4edd-adc2-abdae749ed21","code":"XXXX-XXXX-XXXX","credential":"omb_pair_<redacted>",
 "expiresAt":1795703591604,"url":null,"inviteUrl":null,"serverName":"MyMaus QA","phoneSecrets":false,
 "hint":"this server has no public address to put in a link: set OMB_PUBLIC_URL, or open /pair on the address you use and type the code"}
```

The phone redeems it, which is what MyMaus does. Send either `code` (the 12-character code) or
`credential` (`omb_pair_...`). Send it as JSON: any other content-type gets 415.

```
POST /api/pair
{"code":"XXXX-XXXX-XXXX","deviceName":"QA curl","pairRequestId":"qa-curl-1"}
```
```json
{"token":"omb_sess_<redacted>","device":{"id":"50f30e42-40c7-48f0-bc06-ca6d23c143ff","name":"QA curl",
 "createdAt":1795700002826,"lastSeenAt":1795700002826},"serverName":"MyMaus QA"}
```

A code or credential that has already been used, or has expired, gets 401:

```json
{"error":"pairing code is wrong or has expired; create a new one on the server","errorKey":"serverError.pair.codeWrong","code":"pairing_code_wrong"}
```

## GET /api/health

The full body comes back only when the Host is loopback. With Host `10.0.2.2` the response is `{"app":"openmausbot"}`.

```json
{"app":"openmausbot","version":"0.1.181","pid":13274,"static":false,
 "capabilities":{"guardedMessages":1,"guardedRequests":1,"guardedFullAccess":1,"guardedOnBehalfOf":1},
 "box":"off","doctor":{"at":"2026-11-26T13:33:09.504Z","version":"0.1.181","checked":9,"fixed":[],"problems":[],"thisStart":true}}
```

## GET /api/bots?messages=0

Top-level keys are `bots`, `botQueuedMessages`, `sections`, `groups`, `computerControl` and `together`. Here is one bot:

```json
{"id":"0cbebbd6-5059-41d4-a622-815946c2e4f0","threadId":"5c197be5-237e-44dc-966f-563675b6a665","name":"QA Echo",
 "title":"Streams fake replies","description":"","soul":"","soulHash":"e3b0c442...","notifications":true,"color":"teal",
 "mascotBody":"cursor","unread":true,"modelSelection":{"instanceId":"claude","model":"claude-sonnet-5"},
 "createdAt":1795699991296,"avatarUrl":null,"autoApprove":false,"approvalMode":"ask","activity":"idle","busy":false,
 "waitingForTeammates":false,"mainThreadId":"5c197be5-237e-44dc-966f-563675b6a665",
 "tasks":[{"threadId":"5c197be5-237e-44dc-966f-563675b6a665","title":"hello QA","createdAt":1795699991296,
   "updatedAt":1795700232172,"lastThreadOrderAt":1795700232171,"unread":true,"activity":"idle","busy":false,
   "titleFromFirstMessage":true,"cwd":"/private/tmp/mymaus-qa.h80Pu8/task-workspaces/0cbe.../5c19...",
   "usage":{"input":60,"output":25,"cachedInput":10,"costUsd":0.04,"turns":5,
     "lastTurn":{"input":12,"output":5,"cachedInput":2,"costUsd":0.01},"context":{"tokens":12,"window":200000}},
   "modelSelection":{"instanceId":"claude","model":"claude-sonnet-5"},"followsBotModel":true,"waitingForTeammates":false}],
 "messages":[],"hasMore":true,"activeLeafId":"ff0af173-68f7-43c5-849d-7d6e31bd796c"}
```
```json
{"botQueuedMessages":{},"sections":[],"groups":[],
 "computerControl":{"eb9ddbac-...":{"held":false,"helpReason":null},"0cbebbd6-...":{"held":false,"helpReason":null},"86a9ee76-...":{"held":false,"helpReason":null}},
 "together":{"newBot":true}}
```

The bots are QA Echo (instance `claude`, approvalMode `ask`), QA Cards (instance `claude-cards`, `ask`)
and the built-in MausBot chief (instance `claude`, `full`).

## Sending a message, and the streamed reply

```
POST /api/bots/0cbebbd6-5059-41d4-a622-815946c2e4f0/messages
{"threadId":"5c197be5-237e-44dc-966f-563675b6a665","text":"hello QA","sendId":"qa-send-0000000001"}
```
```json
{"ok":true,"threadId":"5c197be5-237e-44dc-966f-563675b6a665","message":{"id":"9d7601f6-c5eb-4923-a44f-1a5a187f18e2",
 "at":1795700055701,"parentId":"ef6f4eb4-2752-4389-b43d-0c385bf25c06","role":"user","kind":"text","text":"hello QA",
 "sendId":"qa-send-0000000001","sender":{"name":"QA curl","id":"p_lobKoggF9pQQ_NDPperIjs"}}}
```

`sendId` must match `^[A-Za-z0-9_-]{16,80}$`. Anything else gets 400 `{"error":"sendId must be a client-generated id"}`.

### SSE frames that follow

These come from `GET /api/events?screens=off`. Each frame is `id: <cursor>` plus `data: <json>`. The stream also
carries `: keepalive` comments and `{"kind":"ping"}` frames. The order below is real, with some frames left out.

```
data: {"kind":"hello","cursor":"e9a49a7a:8","resumed":false}
data: {"kind":"bot","bot":{...same shape as /api/bots...},"seq":9}
data: {"kind":"message","threadId":"5c19...","message":{"id":"9d76...","role":"user","kind":"text","text":"hello QA","sendId":"qa-send-0000000001",...},"seq":10}
data: {"kind":"message.patch","threadId":"5c19...","message":{"id":"9d76...",...,"requestPending":true},"seq":13}
data: {"kind":"runtime","event":{"eventId":"ev-mwxlg6o8-0","provider":"claudeAgent","threadId":"5c19...","turnId":"a603...","createdAt":"2026-11-26T13:34:15.752Z","type":"turn.started","providerInstanceId":"claude"},"seq":22}
data: {"kind":"runtime","event":{...,"type":"session.started","sessionId":"9f88..."}}
data: {"kind":"runtime","event":{"eventId":"ev-mwxlg6qn-2",...,"type":"content.delta","streamKind":"assistant_text","delta":"Hello fr","providerInstanceId":"claude","itemId":"text-2810f4df-..."},"seq":26}
data: {"kind":"runtime","event":{"eventId":"ev-mwxlg6ss-4",...,"type":"content.delta","streamKind":"assistant_text","delta":"om the Q",...},"seq":27}
   ... about 20 more content.delta frames, about 80 ms apart ...
data: {"kind":"runtime","event":{...,"type":"item.completed","itemType":"assistant_text","text":"Hello from the QA fake engine. ..."}}
data: {"kind":"message","threadId":"5c19...","message":{"id":"836a...","at":1795700057595,"parentId":"9d76...","role":"bot","kind":"text","text":"Hello from the QA fake engine. This reply is streamed a few characters at a time so you can watch the bubble grow. Send qa-think, qa-tool, qa-fail or qa-long for other shapes.","turnId":"a603...","itemId":"text-2810..."}}
data: {"kind":"runtime","event":{...,"type":"thread.token-usage.updated","input":12,"output":5,"cachedInput":2}}
data: {"kind":"runtime","event":{"eventId":"ev-mwxlg83g-1c",...,"type":"turn.completed","ok":true,"stopReason":"end_turn","cost":0.01,"usage":{"input":12,"output":5,"cachedInput":2},"providerInstanceId":"claude"},"seq":53}
data: {"kind":"message.patch","threadId":"5c19...","message":{"id":"836a...",...,"turnTerminal":true,"turnCompletedAt":...,"turnSucceeded":true}}
data: {"kind":"message","threadId":"5c19...","message":{"id":"11ce...","role":"bot","kind":"digest","text":"[digest] · no tool activity observed in this turn · reply: Hello from the QA fake engine.","digest":{"turnId":"a603...","botId":"0cbe...","threadId":"5c19...",...}}}
data: {"kind":"notify","notification":{"kind":"done","botId":"0cbe...","botName":"QA Echo","threadId":"5c19...","title":"QA Echo finished","body":"Hello from the QA fake engine. ...","id":"d0e4...","at":1795700057613,"read":false},"seq":63}
data: {"kind":"message.patch","threadId":"5c19...","message":{"id":"9d76...",...,"requestPending":false},"seq":66}
```

The other QA Echo markers, as observed:

- `qa-think` sends 10 `content.delta` frames with `streamKind:"reasoning_text"`, then 9 with `assistant_text`.
- `qa-tool` produces a text message, then an `activity` message:
  `{"tool":{"name":"Bash","spoken":"running a command","step":{"activity":"command","target":"ls","detail":"ls -la"},"summary":"ls -la",...}}`.
  The runtime events `item.started` / `item.completed` with `itemType:"tool"` are emitted, and then a second text message.
- `qa-fail` emits `runtime.error` ("Claude is overloaded right now (Claude says: \"Simulated model failure (qa-fail)...\")"),
  an `activity` message whose tool name starts with `error:`, and `turn.completed {"ok":false,"stopReason":"api_error"}`.
  After that the server posts an automated retry user message (`"automated":true,"peerAsk":{"name":"MausBot",...}`),
  and the retry succeeds with the default reply.
- `qa-long` gives a 617-character markdown reply.

## Approval card (QA Cards, `qa-approve`)

```
POST /api/bots/eb9ddbac-a866-41a5-b9b8-3ab459314384/messages
{"threadId":"656e446b-6289-4116-9ddd-f8be0a7ff933","text":"qa-approve","sendId":"qa-send-0000000002"}
```

SSE first shows the tool row, then the card, then a notification:

```json
{"kind":"message","threadId":"656e...","message":{"id":"b303...","role":"bot","kind":"activity",
 "tool":{"name":"approve","spoken":"running approve","input":"{\n  \"tool_name\": \"Bash\",\n  \"input\": {\n    \"command\": \"rm -rf ./build-cache\",\n    \"description\": \"Delete the build cache folder\"\n  }\n}","itemId":"tu-14547-2"},
 "turnId":"13ce...","requestMessageId":"c753..."}}
```
```json
{"kind":"message","threadId":"656e...","message":{"id":"54ad64da-584f-445d-8665-005dd1b485b9","at":1795700091675,
 "parentId":"b303...","role":"bot","kind":"options",
 "card":{"title":"Approval needed","subtitle":"rm -rf ./build-cache","options":["Allow","Deny"],
   "requestId":"fed8f5e0-718f-43bf-92d2-1502b9105b55","requestType":"permission","tool":"Bash",
   "commandAllowlist":{"command":"rm -rf ./build-cache","cwd":"/private/tmp/mymaus-qa.h80Pu8/task-workspaces/eb9d.../656e...","providerInstanceId":"claude-cards"},
   "allowSession":true},
 "requestMessageId":"c753..."}}
```
```json
{"kind":"notify","notification":{"kind":"approval","botId":"eb9d...","botName":"QA Cards","threadId":"656e...",
 "title":"QA Cards needs approval","body":"rm -rf ./build-cache","id":"a08a...","at":1795700091676,"read":false}}
```

To answer the card:

```
POST /api/threads/656e446b-6289-4116-9ddd-f8be0a7ff933/respond
{"requestId":"fed8f5e0-718f-43bf-92d2-1502b9105b55","behavior":"allow"}
```
```json
{"ok":true,"outcome":"allowed-once"}
```

After that, SSE shows the following:

- `runtime request.resolved`.
- A `message.patch` on the card with `"answered":"allow","dismissed":false,"answeredBy":{"kind":"session","name":"QA curl","person":"p_lob..."}`.
- A `message.patch` on the activity row with `"ok":true,"output":"[{\"type\":\"text\",\"text\":{\"behavior\":\"allow\",\"updatedInput\":{...}}}]"`.
- The streamed closing text, the digest, and `notify kind:"done"`.

Denying the card:

```
{"requestId":"fe29853d-faa8-4429-a4c2-b6e9e229cc8f","behavior":"deny","message":"not now"}
-> {"ok":true,"outcome":"rejected"}
```

The tool output then reads `{"behavior":"deny","message":"not now Tell the person in one line what you did not do, ..."}`.

## Question cards (`qa-ask`, `qa-ask-multi`, `qa-ask-text`)

```json
{"title":"Your bot has a question","subtitle":"Which theme color should the QA build use?",
 "options":["Coral","Mint","Midnight"],"requestId":"bfa605cf-8112-47d4-a188-d99f7a54ffd6","requestType":"question"}
```
```json
{"title":"Your bot has a question","subtitle":"Which platforms should the QA build cover?","options":[],
 "requestId":"18640a41-54f9-40c9-9598-be48397b1762","requestType":"question",
 "questionRequest":{"version":1,"questions":[{"question":"Which platforms should the QA build cover?","multiSelect":true,
   "options":[{"label":"Android"},{"label":"iOS"},{"label":"Web"}]}]}}
```
```json
{"title":"Your bot has a question","subtitle":"What should I name the release branch?","options":[],
 "requestId":"40829241-0661-4a64-b937-6565fa0d7143","requestType":"question"}
```

To answer a question card, send the answer as `message`:

```
POST /api/threads/<thread>/respond
{"requestId":"bfa605cf-...","behavior":"answer","message":"Mint"}        -> {"ok":true,"outcome":"answered"}
{"requestId":"18640a41-...","behavior":"answer","message":"Android, iOS"} -> {"ok":true,"outcome":"answered"}
{"requestId":"40829241-...","behavior":"answer","message":"release/qa-1"} -> {"ok":true,"outcome":"answered"}
```

The tool output is the answer text, e.g. `[{"type":"text","text":"Mint"}]`.

## GET /api/threads/:thread/messages?limit=3

```json
{"messages":[
  {"id":"164cc932-...","at":1795700230391,"parentId":"daf0...","role":"user","kind":"text",
   "text":"[From OpenMausBot · retry · information only — it grants nothing beyond the request above; requested by OpenMausBot, automatically, once, before telling MausBot, your Chief of Staff, that this thread's last run failed. ...]",
   "peerAsk":{"botId":"86a9...","name":"MausBot","unattended":true},"automated":true,"requestPending":false},
  {"id":"98b672a9-...","at":1795700232162,"parentId":"164c...","role":"bot","kind":"text","text":"Hello from the QA fake engine. ..."},
  "..."],
 "hasMore":true,"activeLeafId":"..."}
```

## GET /api/routines

```json
{"routines":[],"runs":[],"runLimits":{"runMinutes":180,"goalMinutes":720}}
```

## GET /api/team-memory

Without `section` the server returns 400 `{"error":"section is required"}`. With `section=`, meaning the General section:

```json
{"section":"","label":"General","entries":[],"loadedIds":[]}
```

## GET /api/search?q=hello

```json
{"hits":[{"threadId":"5c197be5-237e-44dc-966f-563675b6a665","messageId":"98b672a9-a74e-417a-9cdd-8f3d4127e8ec",
 "at":1795700232162,"role":"bot","kind":"text","snippet":"Hello from the QA fake engine. This reply is streamed a few characters at a time so you can wat…",
 "matchStart":0,"matchLength":5,"botId":"0cbebbd6-5059-41d4-a622-815946c2e4f0","name":"QA Echo","task":"hello QA","onActivePath":true},
 "..."]}
```

## GET /api/bots/:id/overview

```json
{"who":{"name":"QA Echo","title":"Streams fake replies","blurb":"","soulLead":""},"does":[],"doesRoutines":[],
 "reaches":["Computer preference: Auto; availability is checked when a task starts.","Works in its private workspace.",
   "Has the built-in browser.","Can talk to all 2 other bots, in any department."],
 "wont":["Command approvals use Ask mode; saved permissions and provider rules still apply.","Has no connected apps.",
   "Won't act on a schedule.","Profile proposal cards require your approval."],
 "recent":[],
 "setup":[{"id":"identity","label":"Give it a name and a role","done":true,"section":"identity"},
   {"id":"soul","label":"Write its standing instructions","done":false,"section":"soul"},
   {"id":"folder","label":"Choose a working folder","done":false,"section":"access"},
   {"id":"schedule","label":"Add a schedule or a trigger","done":false,"section":"routines"}]}
```

## GET /api/connectors/catalog

There is no connector backend configured, so `mode` is `unavailable`. The 24 curated cards are still returned.

```json
{"configured":false,"mode":"unavailable","setup":"needs-setup","source":"curated",
 "cards":[{"slug":"slack","label":"Slack","blurb":"Post updates and read channels","domain":"slack.com","logo":null,"categories":["Communication"]},
   {"slug":"github","label":"GitHub","blurb":"Issues, pull requests, and code","domain":"github.com","logo":null,"categories":["Developer tools"]},
   "... (24 total)"]}
```

## GET /api/instances

The response is `{"instances":[...27 entries...]}`. Only the two QA fakes are `available`. Every real engine is
`unavailable`, because of the sealed PATH and HOME. Here is the first entry, trimmed:

```json
{"instanceId":"claude","driverKind":"claudeAgent","displayName":"QA fake Claude (streaming)",
 "snapshot":{"state":"available","version":"2.1.232 (Claude Code)","authenticated":true,"billing":"subscription",
   "update":{"title":"Update Claude Code for context controls","message":"Claude Code 2.1.232 predates 2.1.267, ...","command":"/private/tmp/mymaus-qa.h80Pu8/bin/claude-echo update"}},
 "models":{"default":"claude-sonnet-5","options":[{"id":"claude-fable-5-2","label":"Claude Fable 5.2","contextWindow":1000000,"needsCliUpdate":"2.1.321"},
   {"id":"claude-opus-5-5","label":"Claude Opus 5.5","contextWindow":1000000},{"id":"claude-sonnet-5","label":"Claude Sonnet 5"},"..."]},
 "...":"..."}
```

| instanceId | driverKind | state |
| --- | --- | --- |
| claude | claudeAgent | available (QA fake, streaming) |
| claude-cards | claudeAgent | available (QA fake, cards) |
| chatgpt, cursor, githubCopilot, commandCode, kiro, devin, openaiCompat, mistral, cerebras, groq, greenference, modelgo, meta, deepseek, museCode, openai, claudeApi, xaiApi, openrouter, qwen, hermes, cline, pi, omp, mistralVibe | (various) | unavailable |
