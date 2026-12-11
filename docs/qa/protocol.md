# OpenMausBot 프로토콜 QA

규격 확인 기준은 OpenMausBot 공개 저장소의 `e1cc6a290d024203be40f41928f5cf1ee3ba83b6` 커밋이에요. HTTP 응답의 도구·권한 동작은 별도로 격리된 OpenMausBot 데스크톱 서버 `0.1.186`에서 검증했어요. [HTTP 응답 타입](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/packages/phone-protocol/src/responses.ts) · [SSE 프레임](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/packages/phone-protocol/src/wire.ts) · [암호화 v1 명세](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/companion/src/e2e/README.md)

## 기본 테스트

```sh
flutter pub get
flutter analyze --no-pub
flutter test --no-pub --reporter expanded
```

기본 실행에서는 Flutter 프로세스의 임시 HTTP 서버와 저장소에 포함된 공개 테스트 벡터를 사용해요.

| 테스트 | 확인하는 계약 |
| --- | --- |
| [`protocol_test.dart`](../../test/protocol_test.dart) | 페어링 링크와 인증 헤더, HTTP 오류·리디렉션, 원본 이미지 바이트, SSE의 UTF-8·분할 전송·이벤트 ID |
| [`workspace_replay_test.dart`](../../test/workspace_replay_test.dart) | `hello` 직후와 일부 재생 뒤 연결 종료, ID 없는 이벤트, `Last-Event-ID` 재접속, 같은 메시지에 패치 병합, 만료된 커서의 재조회, `401`에서 재시도 중단 |
| [`noise_vectors_test.dart`](../../test/noise_vectors_test.dart) | OpenMausBot 서버의 v1 중계 입장값 V1, 양방향 암호화 레코드 V4, nonce 순서와 변조 검출 |
| [`profile_test.dart`](../../test/profile_test.dart) | 비서실장·메인 스레드 지정 버튼은 요청 없이 컴퓨터에서 바꾸라는 안내를 띄움, 메인 스레드 정렬 |

`hello.cursor`는 서버가 가진 최신 위치예요. `resumed: true`에서는 그 위치까지 보낼 이벤트가 남아 있으므로, 앱은 실제 적용한 이벤트의 ID를 다음 연결의 `Last-Event-ID`로 사용해요. `resumed: false`에서는 봇 목록과 열린 스레드를 다시 읽고, 끊기기 전의 미완성 응답·추론을 정리해요. [서버의 이벤트 처리](https://github.com/milind-soni/OpenMausBot/blob/e1cc6a290d024203be40f41928f5cf1ee3ba83b6/server/index.ts#L14429-L14487)

## 실제 서버와 상호운용 테스트

1. OpenMausBot 공개 저장소를 위 커밋으로 준비해요. Node.js 24 이상을 사용하고, 해당 체크아웃의 `companion/src/e2e/vectors`에서 `shasum -a 256 -c v1.sha256`으로 공개 벡터의 무결성을 확인해요.
2. [격리 QA 서버](README.md)를 새로 시작해요. `tools/qa-server.sh start`가 출력하는 `Origin (this Mac)` 값을 사용해요. 라이브 테스트는 `QA Echo`와 `QA Cards`에 테스트 메시지와 첨부를 남겨요.
3. QA 서버 주소와 응답기 경로를 환경 변수로 제공해 전체 테스트를 실행해요. 아래 예시의 포트와 파일 경로를 실제 값으로 바꿔요.

```sh
MYMAUS_QA_ORIGIN=http://127.0.0.1:55942 \
MYMAUS_E2E_FIXTURE=/absolute/path/to/OpenMausBot/companion/src/e2e/interop-server.ts \
flutter test --no-pub --reporter expanded
```

| 테스트 | 통과 기준 |
| --- | --- |
| [`openmausbot_live_test.dart`](../../test/openmausbot_live_test.dart) | 같은 페어링 요청을 재시도하면 같은 기기가 반환되고, 소비된 코드로 새 요청은 거절돼요. 채팅 범위 토큰은 관리 API에서 `403`을 받아요. 같은 `sendId`의 재전송은 한 번만 저장되고, 같은 ID로 내용을 바꾸면 `409`를 받아요. 실제 SSE 재생과 추론·응답 스트림, `before`·`around` 기록 조회, 질문 답변·승인 거부 패치, 파일 업로드 재시도와 다운로드 바이트를 검증해요. |
| [`encrypted_connection_test.dart`](../../test/encrypted_connection_test.dart) | OpenMausBot 서버의 Node 응답기에서 직접 암호화 연결을 열고 병렬 HTTP 요청을 처리해요. 로컬 테스트 중계를 통해 초기 수신 창보다 큰 3 MiB의 페이로드를 받은 뒤 SHA-256을 비교하고, 다른 키를 제시하는 응답기를 거부해요. |

휴대폰 연결은 컴퓨터의 companion 프록시를 거치며 `x-openmausbot-companion: 1`이 붙어요. 서버는 이 요청의 `PATCH /api/bots/:id`에서 겉모습 필드(`CLIENT_BOT_PATCH_FIELDS`)만 받고 `chiefOfStaff`, `mainThreadChoice`는 403으로 거절해요("change it on the host computer"). 그래서 앱은 두 설정을 표시하고, 지정 버튼을 누르면 요청을 보내지 않고 컴퓨터에서 바꾸라고 안내해요. 라이브 테스트는 채팅 전용 토큰으로 두 설정을 바꿀 수 없는지 확인해요.

모바일에서 기본 모델을 바꾸는 경로는 OpenMausBot `7a003176a66b2937b02fee7bd9c550b31b99d714`의 스레드 변경 규격을 따르고, 격리 서버 `0.1.201`에서 확인했어요. 두 스레드가 있는 QA 봇에서 `PATCH /api/bots/:id/model`은 `409`를 반환해요. 에이전트 프로필의 **모델 적용**은 화면의 스레드 ID를 담은 `PATCH /api/bots/:id/tasks/:threadId`에 `updateBotDefault: true`를 보내요. 다시 프로필을 열고 기본 모델과 생각 깊이가 저장됐는지, 다른 스레드에 직접 지정한 모델이 유지됐는지 확인해요.

환경 변수를 생략하면 해당 서버가 필요한 라이브 테스트 5개와 상호운용 테스트 3개를 각각 건너뛰어요. 공개 벡터와 로컬 재연결 테스트는 기본 실행에도 포함돼요.

## 이번 QA 범위

Android 릴리스 빌드는 Medium_Phone에서 기존 QA 연결로 홈에 진입해 Main Thread에서 메시지를 보내고 저장된 답을 확인했어요. 새 페어링과 연결 중단은 위 자동 테스트에서 검증했어요. iOS는 시뮬레이터용 빌드까지 검증했어요. 실제 MausBot Relay 운영 경로와 물리 기기의 백그라운드 알림은 별도 검증이 필요해요.
