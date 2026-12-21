# TANOCI MCP 서버

> **배포 상태(2026-11-24)**: Cloud Run 서비스 `tanoci-mcp`(프로젝트 `tanosi-glass`, 리전 `asia-northeast3`, 인스턴스 1개)로 배포했습니다(#320). 주소는 `https://tanoci-mcp-475553299629.asia-northeast3.run.app`이고, 앱 `TanosiMCPBaseURL`과 Claude 커넥터(`…/mcp`)에 이 주소를 씁니다.

Claude, ChatGPT, Gemini의 사용자 지정 커넥터로 TANOCI 앱 기능을 쓰게 해 주는 원격 MCP 서버입니다(ChatGPT는 #334, Gemini는 #438). 서버는 Claude가 보낸 도구 호출을 사용자별 대기열에 넣고, TANOCI iOS 앱이 long-poll로 받아 실행한 결과를 Claude에 돌려줍니다. 참고 구현은 [Tanoci/tanoci-mcp](https://github.com/Tanoci/tanoci-mcp)입니다.

## 구조

| 경로 | 호출하는 쪽 | 인증 |
|---|---|---|
| `POST /mcp` | Claude, ChatGPT, Gemini | OAuth 액세스 토큰 |
| `/.well-known/oauth-*`, `/register`, `/authorize`, `/token`, `/revoke` | Claude, ChatGPT, Gemini | OAuth 2.1 (PKCE S256, 동적 클라이언트 등록) |
| `POST /device/register` | TANOCI 앱 | Firebase ID 토큰 |
| `POST /device/pairing-code`, `/device/catalog`, `/device/poll`, `/device/result`, `/device/unlink` | TANOCI 앱 | 기기 토큰 |

- **도구 목록은 앱이 보냅니다** (`/device/catalog`). 서버에는 도구를 따로 정의하지 않습니다. 서버가 직접 답하는 도구는 `tanoci_status` 하나뿐입니다.
- 모든 도구에 `user_request`(사용자 원문) 인자가 붙습니다. 앱은 이 원문으로 요청을 해석합니다. 휴대폰에서 다시 확인하지 않고 바로 실행합니다(Claude 앱에서 도구 사용을 허용한 것으로 갈음).
- 연결 방법: 앱이 6자리 코드를 보여 주고, Claude, ChatGPT, Gemini의 OAuth 창에 그 코드를 입력하면 해당 사용자에게 연결됩니다.
- **연결은 서비스별입니다**(#334). 콜백 호스트(`chatgpt.com`, `openai.com`이면 ChatGPT, 정확히 `oauth-redirect.googleusercontent.com`·`oauth-redirect-sandbox.googleusercontent.com`·`oauth-redirect-test.googleusercontent.com`이고 경로가 `/r/`나 `/a/`로 시작하면 Gemini(Gemini는 이 6개를 한 번에 등록), 나머지는 Claude)로 클라이언트의 서비스를 정하고, 인가 코드·토큰·명령에 `service`를 저장합니다. 연결 세대는 `mcp_links/{uid}`의 `gen`(Claude), `chatgptGen`(ChatGPT), `geminiGen`(Gemini)으로 따로 셉니다. `service`가 없는 예전 기록은 Claude로 봅니다.
  - `/device/register`, `/device/poll` 답에 `claudeLinked`, `chatgptLinked`, `geminiLinked`가 있습니다. `/device/unlink`는 본문 `service`(없으면 `claude`)만 해제합니다.
  - 도구 호출마다 로그에 한 줄(`{"event":"tool_call","service","tool","ok","status","ms"}`)을 남깁니다. 사용자 원문·인자·결과는 남기지 않습니다.
  - 요청 받기도 서비스별입니다. 앱이 poll 때 `services: ['claude', 'chatgpt', 'gemini']`로 켜 둔 서비스를 보냅니다. `services`를 보내지 않는 예전 앱은 `allowed` 하나가 모든 서비스에 적용됩니다.
- 토큰, 코드, 기기 토큰은 SHA-256 해시로만 Firestore(`mcp_*` 컬렉션)에 저장합니다.
- **대기 명령과 휴대폰 상태는 Firestore에 있습니다**(#322). 그래서 Claude 요청과 앱 poll이 서로 다른 인스턴스에 도착해도 처리됩니다. Cloud Run이 점검이나 트래픽 급증 때 인스턴스를 잠깐 2개 띄워도([Cloud Run 문서](https://docs.cloud.google.com/run/docs/about-instance-autoscaling)) 명령이 사라지지 않습니다.
  - `mcp_presence/{uid}`: 앱이 poll할 때 알려 준 상태(세션, 요청 받기, 안경 연결, 앱 화면 여부, 마지막 poll 시각). 상태가 같으면 7.5초에 한 번만 씁니다.
  - `mcp_commands/{id}`: 도구 호출. `queued` → `dispatched` → `done`/`failed`. Claude 요청을 받은 인스턴스가 결과를 Firestore 실시간 리스너로 기다리고, 받은 뒤 지웁니다.
  - `mcp_commandImages/{id}_{제출}_{n}`: 사진 결과. Firestore 문서는 1 MiB까지라 900 KB 조각으로 나눠 저장합니다. 제출마다 키가 달라서, 같은 결과가 두 번 들어와 하나가 거절돼도 받아들인 쪽 조각은 지워지지 않습니다.
  - `mcp_photoLimits/{uid}`: 사진 5초 제한
  - 기다리는 long-poll은 `queued` 명령에 리스너를 걸고 있다가, 다른 인스턴스가 명령을 넣으면 바로 깨어납니다.
  - 명령 꺼내기(같은 명령 재전달, 세션 변경, 마감 처리)와 휴대폰 상태 기록은 한 트랜잭션에서, 그 휴대폰이 아직 계정의 활성 기기(`mcp_activeDevices`)일 때만 합니다. 그래서 교체된 휴대폰의 poll은 상태를 쓰거나 명령을 가져가지 못합니다. 결과 기록도 트랜잭션입니다.
  - 기기를 다시 등록하면 남은 명령을 끝내고 `mcp_presence`를 지웁니다. 새 휴대폰이 poll하기 전까지는 오프라인으로 보입니다.
  - 저장소 오류처럼 서버 쪽 실패는 로그를 남기고 503으로 답합니다. 앱은 4xx를 받은 결과는 버리고 5xx면 다시 보내므로, 실행한 결과가 사라지지 않습니다. 새 명령은 트랜잭션 없이 넣습니다. 동시 호출이 서로 기다리지 않게 하기 위해서이고, 그래서 대기 5개 제한은 동시에 들어온 요청에 한해 한두 개 넘을 수 있습니다.
- 재배포 순간 Claude 요청의 연결은 그 인스턴스와 함께 끊깁니다. 이 요청의 결과는 Claude에 돌려줄 수 없습니다. 대신 이미 휴대폰에 전달된 명령이 다시 실행되지는 않고, 휴대폰이 보낸 결과도 정상 접수됩니다. 결과는 아무도 받지 않으면 TTL로 지워집니다.
- 인스턴스는 기본 1개로 운영합니다(`--max-instances 1`). 늘려도 동작하지만, 연결 코드 입력 횟수 제한은 아직 인스턴스 메모리에 있습니다.

## 시험

```sh
npm ci
npm test
```

안경, 휴대폰, Claude 로그인이 없어도 됩니다. 시험 항목은 OAuth 흐름, 일회용 코드, 사용자 분리, 오프라인 응답, 토큰 갱신, 연결 해제(교환 전 인가 코드 무효화 포함), 동시 호출 순서와 같은 명령 재전달, 교체된 기기 토큰 거절, 완료될 수 없는 인가 요청 거절, 빈 선택 필드가 없는 도구 목록입니다.

여러 인스턴스 시험은 서버 여러 개가 저장소 하나를 같이 쓰게 해서 Cloud Run 인스턴스 여러 개를 흉내 냅니다. 확인하는 것은 다른 인스턴스로 간 명령·결과 전달, 최대 크기 사진 결과, 공유되는 제한(대기 5개, 사진 5초, 세션 변경), 마감이 지난 명령을 다시 주지 않는 것, 리스너 해제입니다.

## 배포 (Cloud Run, Firebase 프로젝트 `tanosi-glass`)

```sh
gcloud run deploy tanoci-mcp --source . --project tanosi-glass --region asia-northeast3 \
  --min-instances 1 --max-instances 1 --concurrency 200 --timeout 300 \
  --allow-unauthenticated --set-env-vars PUBLIC_ORIGIN=https://<서비스 주소> \
  --service-account tanoci-mcp-runtime@tanosi-glass.iam.gserviceaccount.com
```

1. 서비스 주소는 `https://tanoci-mcp-<프로젝트 번호>.asia-northeast3.run.app` 형식이라 미리 정할 수 있습니다(`gcloud projects describe tanosi-glass --format='value(projectNumber)'`). 이 주소를 `PUBLIC_ORIGIN`에 넣으면 한 번에 배포됩니다(사용자 도메인을 연결했다면 그 도메인을 씁니다). 새 서비스는 배포 직후 몇 분간 503을 돌려줄 수 있습니다.
   - 확인: `/healthz`는 Cloud Run 앞단이 예약한 경로라 앱까지 오지 않고 404가 납니다. 대신 `GET /.well-known/oauth-protected-resource`가 200, 토큰 없는 `POST /mcp`가 401이면 정상입니다.
2. 서비스는 전용 서비스 계정 `tanoci-mcp-runtime`으로 실행합니다. 기본 compute 계정은 편집자(Editor) 권한이라 너무 넓습니다. 필요한 역할은 두 개뿐입니다.
   - `roles/datastore.user`: Firestore 읽기·쓰기
   - `roles/firebaseauth.viewer`: ID 토큰 폐기 확인(`verifyIdToken(token, true)`)
   - 새로 만들 때:
     ```sh
     gcloud iam service-accounts create tanoci-mcp-runtime --project tanosi-glass
     for r in roles/datastore.user roles/firebaseauth.viewer; do
       gcloud projects add-iam-policy-binding tanosi-glass --member serviceAccount:tanoci-mcp-runtime@tanosi-glass.iam.gserviceaccount.com --role $r --condition=None
     done
     ```
   - 권한을 준 직후 몇 분은 반영이 덜 되어 일부 요청이 실패합니다. 서버는 이때 앱의 `/device/poll`에 400을 돌려줍니다. 2~5분 기다린 뒤 서비스를 바꾸거나 배포합니다.
   - 되돌릴 때(`gcloud run services update-traffic`)는 대상 리비전도 `tanoci-mcp-runtime`으로 도는지 먼저 확인합니다. 다른 계정으로 도는 리비전으로 되돌리면 그 계정 권한으로 실행됩니다. 기본 계정(Editor)으로 돌던 첫 리비전은 삭제했습니다.
   - `update-traffic --to-revisions <리비전>=100`로 되돌리면 트래픽이 그 리비전에 고정되어, 이후 배포한 리비전이 트래픽을 받지 못합니다. 문제가 풀리면 `gcloud run services update-traffic tanoci-mcp --to-latest --project tanosi-glass --region asia-northeast3`로 고정을 풉니다.
3. 앱 설정 `TanosiMCPBaseURL`(Info.plist)을 같은 주소로 맞춥니다.
4. Claude에서는 설정 → 커넥터 → 사용자 지정 커넥터 추가에 `https://<서비스 주소>/mcp`를 넣습니다. ChatGPT에서는 웹 `chatgpt.com/plugins` → ＋ → Add custom MCP server에 같은 주소를 넣습니다(Business·Enterprise/Edu 요금제, 2026-11-25 확인). Gemini에서는 웹 Gemini 맞춤설정 → 커넥터 → ＋ 맞춤 → MCP 서버에 연결에 같은 주소를 넣습니다. 클라이언트 ID·비밀번호는 비워 둡니다(동적 클라이언트 등록, 2026-12-21 확인).
5. 처리가 끝나지 못한 명령과 사진 조각은 Firestore TTL 정책으로 지웁니다(마감 10분 뒤). 프로젝트마다 한 번만 설정합니다.
   ```sh
   for c in mcp_commands mcp_commandImages; do
     gcloud firestore fields ttls update expireAt --collection-group=$c --enable-ttl --project tanosi-glass --async
   done
   ```
6. 꺼진 앱 깨우기(#436): 앱이 꺼져 있을 때 요청이 오면 APNs 무음 푸시, 4초 뒤에도 안 받으면 "눌러서 이어서 실행" 알림을 보냅니다. 약 40초 안에 실행되지 않으면 Claude에는 오류 대신 `waiting_for_app`과 `request_id`를 돌려주고, Claude는 `tanoci_result`로 결과를 이어서 받습니다(요청은 10분 유지).
   - Apple Developer → Keys에서 APNs 키(.p8)를 만들고, Secret Manager에 넣어 서비스에 연결합니다. 키는 저장소에 넣지 않습니다.
     ```sh
     gcloud secrets create apns-key --data-file=AuthKey_<KEY_ID>.p8 --project tanosi-glass
     gcloud secrets add-iam-policy-binding apns-key --member serviceAccount:tanoci-mcp-runtime@tanosi-glass.iam.gserviceaccount.com --role roles/secretmanager.secretAccessor --project tanosi-glass
     gcloud run services update tanoci-mcp --project tanosi-glass --region asia-northeast3 \
       --set-secrets APNS_KEY_P8=apns-key:latest --update-env-vars APNS_KEY_ID=<KEY_ID>,APNS_TEAM_ID=<TEAM_ID>
     ```
   - `APNS_TOPIC`은 앱 번들 ID이며 기본값은 `com.tanosi.glassapp`입니다. 키가 없으면 지금처럼 `phone_offline`으로 끝납니다(로그 `APNs push disabled`).
   - 앱은 자기 서명 환경(Xcode 빌드는 sandbox, App Store·TestFlight는 production)을 토큰과 함께 보냅니다. 푸시 토큰은 `mcp_pushTokens`에 계정별로 하나 저장합니다.

환경 변수:
- `PUBLIC_ORIGIN` (필수)
- `ALLOWED_REDIRECT_HOSTS`: OAuth 콜백을 허용할 호스트. 기본값은 `claude.ai,claude.com,anthropic.com,chatgpt.com,openai.com,oauth-redirect.googleusercontent.com,oauth-redirect-sandbox.googleusercontent.com,oauth-redirect-test.googleusercontent.com`(Claude, ChatGPT, Gemini)이고, 로컬 루프백은 항상 허용합니다. Gemini 호스트는 하위 도메인을 허용하지 않고 정확히 같을 때만, 경로가 `/r/`나 `/a/`일 때만 받습니다. `googleusercontent.com` 전체를 넣지 마세요(누구나 콘텐츠를 올리는 호스트가 있어 인가 코드를 빼돌릴 수 있음).
- `PORT`: Cloud Run이 지정합니다.
- `TRUST_PROXY_HOPS`: 연결 코드 입력 횟수 제한에 쓸 주소를 고르는 기준. 기본값 1은 Cloud Run 앞단이 `X-Forwarded-For` 끝에 붙인 실제 주소를 씁니다(요청자가 앞쪽에 넣은 값은 무시). 앞에 부하 분산기를 더 두면 그 수만큼 늘립니다.

동시 요청 처리: 연결 코드 예약, 연결 코드 → 인가 코드 교환, 토큰 갱신, 연결 해제는 Firestore 트랜잭션으로 처리합니다. 계정마다 활성 기기는 하나(`mcp_activeDevices`)이고, 교체된 기기 토큰은 거절됩니다.

## PC에서 시험 (결제 없이)

```sh
ngrok http 38765                      # 표시된 https 주소를 아래에 넣습니다
PUBLIC_ORIGIN=https://<ngrok 주소> node src/local.mjs
```

- 데이터는 `mcp-server/.local/store.json`(Git 제외)에 저장되므로, 서버를 다시 켜도 Claude 연결이 유지됩니다.
- 앱 `Info.plist`의 `TanosiMCPBaseURL`을 ngrok 주소로 바꿔 빌드합니다. 이 주소는 커밋하지 않습니다.
- 무료 ngrok은 브라우저에 경고 페이지를 한 번 보여 줍니다. Claude 연결 창에 경고가 뜨면 "Visit Site"를 누릅니다.
