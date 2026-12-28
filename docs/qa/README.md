# MyMaus QA 서버 (격리된 OpenMausBot)

`tools/qa-server.sh`는 이 Mac에 설치된 OpenMausBot.app(0.1.223에서 확인)의 서버 번들을 **완전히 격리된 상태로** 하나 더 띄웁니다.
Android 에뮬레이터에서 MyMaus를 이 서버에 페어링해 QA하는 용도입니다. 실제 AI 엔진 대신 가짜 엔진(fake Claude)이 답하므로
비용이 들지 않고, 결과가 항상 같습니다.

## 실사용 OpenMausBot과 섞이지 않는 이유

- 실행할 때마다 `mktemp -d /tmp/mymaus-qa.XXXXXX`로 새 데이터 폴더를 만듭니다. `OMB_DATA_DIR`, `HOME`, `TMPDIR`가 모두 이 폴더 안을 가리킵니다.
  실사용 데이터 폴더(`~/.openmausbot`, `~/Library/Application Support/openmausbot`)는 읽지도 쓰지도 않습니다.
- 포트는 비어 있는 임의 포트를 씁니다. 실사용 포트 8799/8800/8810/8811은 거부합니다. 서버는 127.0.0.1에만 바인딩됩니다.
- `env -i`로 환경 변수를 비우고 시작합니다. 거기에 `OMB_TEST_SEALED_PATH=1`과 최소 PATH만 줍니다. 그래서 내 Mac에 설치된
  codex, hermes, claude 같은 실제 엔진을 찾지 못합니다. 서버가 쓸 수 있는 엔진은 아래 두 가짜 엔진뿐입니다.
- 실행 중인 OpenMausBot.app 프로세스는 건드리지 않습니다. `stop`은 이 스크립트가 띄운 PID 하나만 종료합니다.
  그 PID가 정말 우리 서버인지도 먼저 확인합니다(명령줄과 데이터 폴더의 lease 파일).

## 준비물

- `/Applications/OpenMausBot.app`. 다른 위치라면 `OMB_APP=...`로 지정합니다.
- node 23.6 이상. 가짜 엔진이 `.ts` 파일이라 타입 제거를 지원하는 node가 필요합니다. 여기서는 `/opt/homebrew/bin/node` v26을 씁니다.
  PATH의 node가 오래됐다면 `NODE_BIN=/opt/homebrew/bin/node`로 지정합니다.
- `python3`, `curl`. macOS 기본 제공입니다.
- 서버와 같은 버전의 OpenMausBot 체크아웃(`node_modules` 포함). `OMB_SRC=/path/to/OpenMausBot`으로 지정하면 그 버전의 가짜 엔진을 씁니다.
  0.1.223은 `tools/qa-fakes/`에 복사해 둔 옛 가짜 엔진과 맞지 않아 답이 오지 않습니다. `OMB_SRC` 없이 시작하면 옛 가짜 엔진을 씁니다.

## 사용법

```sh
# 시작: 새 데이터 폴더를 만들고, 서버와 QA 봇 2개를 띄우고, 페어링 코드를 하나 발급합니다(admin 권한, 60분 유효)
OMB_SRC=/path/to/OpenMausBot tools/qa-server.sh start
tools/qa-server.sh start --client        # 채팅 전용(client scope) 기기로 페어링하는 코드
tools/qa-server.sh start --ttl-min 240   # 코드 유효 시간(분, 최대 24시간)
QA_PORT=56000 tools/qa-server.sh start   # 포트 고정

# 페어링 코드 새로 받기 (코드는 한 번 쓰면 끝)
tools/qa-server.sh pair /tmp/mymaus-qa.XXXXXX [--client] [--ttl-min N]

# 상태 확인
tools/qa-server.sh status /tmp/mymaus-qa.XXXXXX

# 종료 (데이터 폴더는 남깁니다. 다 쓴 뒤 직접 지우세요: rm -rf /tmp/mymaus-qa.XXXXXX)
tools/qa-server.sh stop /tmp/mymaus-qa.XXXXXX
```

`start`를 실행하면 아래처럼 출력됩니다. 같은 값이 `<데이터폴더>/qa.env`에도 저장됩니다. 셸에서 `. <데이터폴더>/qa.env`로 불러올 수 있습니다.

```
OpenMausBot QA server is up (isolated).
Data dir           : /private/tmp/mymaus-qa.h80Pu8
PID                : 13274
Origin (this Mac)  : http://127.0.0.1:55942
Origin (emulator)  : http://10.0.2.2:55942
Bots               : QA Echo <id> / QA Cards <id> / MausBot <id>
Pairing code       : XXXX-XXXX-XXXX   (single use, expires 23:33:11)
Pairing link       : http://10.0.2.2:55942/pair#code=XXXX-XXXX-XXXX
App link (QR/deep) : openmausbot://pair?address=10.0.2.2:55942&token=omb_pair_...&name=MyMaus%20QA
```

`qa.env`에 들어 있는 키: `QA_DATA_DIR`, `QA_PID`, `QA_PORT`, `QA_WEBHOOK_PORT`, `QA_ORIGIN_HOST`, `QA_ORIGIN_EMULATOR`,
`QA_BOT_ECHO`/`QA_THREAD_ECHO`, `QA_BOT_CARDS`/`QA_THREAD_CARDS`, `QA_BOT_CHIEF`, `QA_PAIR_CODE`, `QA_PAIR_CREDENTIAL`,
`QA_PAIR_EXPIRES_AT`, `QA_PAIR_LINK`, `QA_PAIR_APP_LINK`, `QA_LOG`.

## 에뮬레이터에서 페어링하기

에뮬레이터 안에서 `10.0.2.2`는 Mac의 127.0.0.1입니다. 서버를 LAN에 열 필요가 없습니다.
`adb -s emulator-5554 shell`에서 `nc`로 `/api/health`를 호출해 200이 오는 것을 확인했습니다.

MyMaus 페어링 화면에서 다음 중 하나를 사용합니다.

1. **주소 + 코드**: 주소 `10.0.2.2:<포트>`, 코드 `XXXX-XXXX-XXXX`. http가 허용되는 이유는 10.x가 사설 주소이기 때문입니다.
2. **링크 붙여넣기**: `http://10.0.2.2:<포트>/pair#code=XXXX-XXXX-XXXX`
3. **앱 링크**: `openmausbot://pair?address=10.0.2.2:<포트>&token=omb_pair_...&name=MyMaus%20QA`.
   `adb shell am start -a android.intent.action.VIEW -d '<링크>'`로 열 수 있습니다.
   셸 따옴표에 주의하세요. `&`가 있으므로 작은따옴표로 감싸야 합니다.

주의할 점:

- 페어링 코드는 **한 번만** 쓸 수 있습니다. 앱 데이터를 지우고 다시 페어링하려면 `pair`로 새 코드를 받으세요.
- 기본 코드는 admin 권한 기기가 됩니다. 이 권한이 있어야 `/api/instances`, `/api/connectors/catalog`,
  `/api/bots/:id/overview`, `/api/team-memory` 같은 관리 화면이 열립니다.
  `--client` 코드로 페어링한 기기는 이 엔드포인트에서 403(`this session lacks the admin scope`)을 받습니다.
  권한 없는 상태의 UI를 볼 때 쓰세요.
- `http://10.0.2.2:<포트>/pair`를 에뮬레이터 **브라우저**로 열면 403이 납니다. 서버 웹 화면은 loopback Host에서만 열립니다.
  이 링크는 MyMaus 앱에 붙여넣는 용도입니다.
- 토큰 없이 Host가 `10.0.2.2`인 요청은 403(`loopback host required`)입니다. Mac에서 `127.0.0.1`로 보내는 요청은 owner로 신뢰됩니다.
  그래서 스크립트는 Mac 쪽 curl로 봇을 만들고 코드를 발급합니다.

## QA 봇과 트리거 문구

봇은 세 개가 만들어집니다. 모두 승인 모드는 `ask`입니다(MausBot만 기본값 `full`).

### QA Echo: 스트리밍 응답

평범한 메시지를 보내면 미리 정해둔 답이 4글자씩 40ms 간격으로 흘러나옵니다.
SSE `runtime` 프레임의 `event.type: "content.delta"`로 전달됩니다. 끝나면 `message`(kind `text`)와 `digest`가 옵니다.
속도는 `QA_STREAM_CADENCE=글자수:ms`로 바꿀 수 있습니다. 이 값은 서버 시작 셸이 아니라 `bin/claude-echo`가 읽으므로,
바꾸려면 그 파일의 기본값 `4:40`을 수정하세요.

| 메시지에 포함 | 결과 |
| --- | --- |
| (아무 말) | 스트리밍 기본 답 |
| `qa-think` | thinking(`reasoning_text` delta)이 먼저 나오고 그다음 답 |
| `qa-tool` | 텍스트, Bash `ls -la` 도구 행(activity), 텍스트 |
| `qa-fail` | 텍스트 후 엔진 오류(`runtime.error`, "overloaded", `turn.completed ok:false`). 이어서 서버가 자동으로 한 번 재시도하고(automated retry 메시지), 재시도는 기본 답으로 성공합니다 |
| `qa-long` | 마크다운(제목, 목록, 표, 코드블록, 인용, 한국어)이 들어간 긴 답 |

### QA Approvals: 실제 권한 요청

`OMB_SRC`로 시작했을 때만 있습니다. 아무 메시지나 보내면 Bash 권한을 한 번 요청합니다. 카드에는 `allowSession`과 `commandAllowlist`가 있습니다.
0.1.223 서버에는 `approve` 도구가 없으므로 승인 카드는 QA Cards의 `qa-approve` 대신 이 봇으로 확인하세요.

### QA Cards: 승인 카드와 질문 카드

가짜 엔진이 OpenMausBot의 권한 MCP 서버(`ogb`)의 `approve`/`ask_user` 도구를 직접 호출합니다. 실제 Claude가 승인을 요청할 때와 같은 경로입니다.
키워드는 **가장 최근 메시지**에서만 찾습니다.

| 메시지 | 카드 (`message.kind: "options"`, `card`) |
| --- | --- |
| `qa-approve` | `requestType: "permission"`, 제목 "Approval needed", 부제 `rm -rf ./build-cache`, 옵션 Allow/Deny, `tool: "Bash"`, `allowSession: true` |
| `qa-ask` | `requestType: "question"`, "Which theme color should the QA build use?", 옵션 Coral/Mint/Midnight |
| `qa-ask-multi` | 질문 카드. `options: []`이고 `questionRequest.questions[0].multiSelect: true`, 선택지는 Android/iOS/Web |
| `qa-ask-text` | 선택지 없는 자유 입력 질문 |
| `qa-both` | Write 승인 카드에 답하면 이어서 질문 카드 |

카드가 뜨면 `notify` 프레임(`kind: "approval"`)도 옵니다. 답하는 방법(앱이 하는 것과 같음):

```
POST /api/threads/<threadId>/respond
{"requestId":"<card.requestId>","behavior":"allow"}                 -> {"ok":true,"outcome":"allowed-once"}
{"requestId":"...","behavior":"deny","message":"not now"}           -> {"ok":true,"outcome":"rejected"}
{"requestId":"...","behavior":"answer","message":"Mint"}            -> {"ok":true,"outcome":"answered"}
```

답하면 카드는 `message.patch`로 `answered`, `answeredBy`가 채워집니다. 그다음 도구 activity에 결과가 붙고, 마무리 답장이 스트리밍됩니다.

주의할 점:

- 가짜 엔진은 카드 응답을 **120초**까지만 기다립니다. 그보다 늦게 답하면 도구 호출이 실패로 끝납니다. 같은 키워드를 다시 보내면 새 카드가 뜹니다.
- "이번 세션 동안 허용"(allowSession)을 고르면 같은 명령의 다음 `qa-approve`는 카드 없이 자동 허용될 수 있습니다.
  카드를 다시 보려면 서버를 새로 시작하거나 `qa-both`(Write)를 쓰세요.

## 직접 curl로 확인하기

```sh
. /tmp/mymaus-qa.XXXXXX/qa.env
P=$QA_PORT
# 에뮬레이터처럼 Host: 10.0.2.2로 페어링
curl -s -H "Host: 10.0.2.2:$P" -H 'content-type: application/json' -X POST http://127.0.0.1:$P/api/pair \
  -d "{\"code\":\"$QA_PAIR_CODE\",\"deviceName\":\"QA curl\",\"pairRequestId\":\"qa-curl-1\"}"
T=omb_sess_...   # 위 응답의 token
H=(-H "Host: 10.0.2.2:$P" -H "Authorization: Bearer $T")
curl -s "${H[@]}" "http://127.0.0.1:$P/api/bots?messages=0"
curl -sN "${H[@]}" "http://127.0.0.1:$P/api/events?screens=off" &     # SSE
# sendId는 [A-Za-z0-9_-] 16~80자여야 합니다. 짧으면 400 "sendId must be a client-generated id"
curl -s "${H[@]}" -H 'content-type: application/json' -X POST "http://127.0.0.1:$P/api/bots/$QA_BOT_CARDS/messages" \
  -d "{\"threadId\":\"$QA_THREAD_CARDS\",\"text\":\"qa-approve\",\"sendId\":\"qa-send-0000000001\"}"
```

응답 예시는 [api-samples.md](api-samples.md)에 있습니다.

## 데이터 폴더 안의 파일

- `server.log`: 서버 로그
- `config.json`: 엔진 두 개(`claude` = QA Echo용, `claude-cards` = QA Cards용) 설정
- `bin/claude-echo`, `bin/claude-cards`: 가짜 엔진 래퍼. FAKE_* 설정이 들어 있습니다. 설명은 `fakes/fake-claude.ts` 맨 위에 있습니다
- `qa/stream-script.json`, `qa/tool-calls.json`, `qa/cards-replies.json`, `qa/*-reply.txt`: 키워드별 스크립트.
  이 파일들은 수정하면 다음 턴부터 바로 반영됩니다
- `qa/last-turn-*.json`: 가짜 엔진이 마지막 턴에 받은 인자, 환경, 프롬프트 덤프
- `pairing-latest.json`: 가장 최근 발급한 페어링 코드

## 문제 해결

- `server did not answer /api/health`: `server.log`를 확인하세요.
- 봇이 "could not report its version"으로 안 뜰 때: node 버전을 확인하세요(`NODE_BIN`).
- 실사용 앱과 같은 포트라며 거부될 때: `QA_PORT`를 비우고 다시 실행하세요.
- `stop`이 "not our server any more"라며 거부할 때: PID가 재사용된 것입니다. 아무것도 죽이지 않았으니 그대로 두면 됩니다.
