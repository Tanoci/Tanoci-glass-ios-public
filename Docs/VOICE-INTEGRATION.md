# 휴대폰 AI 대화 구현 — 0.5.0

0.6.0 진행 갱신(2026-10-07): 공용 `ActivityCoordinator`에 AI 마이크/스피커를 연결했습니다. iOS 버전값 제안 `2026100701`로 Python 합성 broker 요청을 2회 수행했지만 HTTP 403으로 실패했습니다. WS 연결과 실제 iOS 실행은 없었습니다. 기본 설정은 비활성 상태를 유지합니다. Windows Swift에서 Omni 프로토콜 테스트를 포함한 코어 100개가 통과했습니다(Apple 저장소 11개 제외). iOS 어댑터는 미검증입니다. 최신 기록은 `PARITY-WORKLOG.md`와 `CORE-VERIFICATION.md`를 참조합니다. 아래 0.5.0 최초 구현 범위의 미요청 표기는 해당 시점 기록입니다.

2026-10-06. Android의 인증·Qwen 대화 코드를 참고해 iOS HTTP 발급, WebSocket, 휴대폰 마이크/스피커, 화면 자막을 연결했습니다. **소스 작성 단계입니다. Windows에서 Swift 타입 검사, XCTest, iPhone 실행, 실제 서버 요청은 하지 않았습니다.** 안경 PCM 입력·재생 경로와는 별개입니다.

## 현재 연결 흐름

1. 사용자가 AI 대화에서 대화 시작을 누릅니다. 화면에 휴대폰 음성의 Alibaba 싱가포르 전송 안내를 표시합니다.
2. iOS broker 설정이 없으면 권한 요청·서버 요청 전에 설정 오류를 표시합니다. 설정된 빌드에서는 마이크 허용 후 익명 설치 UUID와 명시적 broker versionCode로 임시 자격 증명을 요청합니다.
3. HTTPS redirect를 거절하고 응답 최대 8KB, token 형식·만료·workspace를 검사합니다. 캐시·쿠키·영구 자격 저장소를 사용하지 않습니다.
4. 고정 싱가포르 WSS 목적지에 Bearer를 붙입니다. `session.created`에서 한 번 설정하고 `session.updated`를 받은 후 휴대폰 오디오가 시작돼야 화면을 활성 상태로 표시합니다. 자동 인사나 `response.create`는 보내지 않습니다.
5. AVAudioConverter로 휴대폰 마이크를 16kHz/16bit/mono PCM으로 변환합니다. 최대 3,200바이트 단위로 전송하며 24kHz PCM 응답을 휴대폰 스피커로 재생합니다. 현재 내장 마이크·스피커만 허용합니다.
6. 서버 자막을 메모리에 최대 50개 표시합니다. 입력 오디오, 출력 오디오, 자막 파일은 저장하지 않습니다. 종료 후 자막은 화면에 남고 새 대화 시작 시 비웁니다. 서버 쪽 보관 정책은 이 클라이언트 코드가 보장하지 않습니다.
7. 종료 버튼, 다른 탭 이동, 백그라운드 전환, 오디오 중단/실제 경로 변경, 프로토콜 오류 또는 큐 초과 시 연결과 오디오를 정리합니다. 아래 절의 유휴 만료 조건에서만 자동 재접속합니다. 백그라운드 대화는 아직 없습니다.

## 설정 관문

배포한 `Config/Base.xcconfig`의 기본값은 다음과 같습니다.

```xcconfig
TANOSI_IOS_BROKER_APPROVED = NO
TANOSI_IOS_BROKER_VERSION = 0
```

서버 담당자가 확인한 **iOS용 숫자 버전 매핑**을 확보한 뒤, Git에서 제외한 `Config/Local.xcconfig`에서 `TANOSI_IOS_BROKER_APPROVED`를 `YES`로 설정하고 `TANOSI_IOS_BROKER_VERSION`에 확인된 값을 넣습니다. 기존 서버 계약의 최소값은 2026100212이며, 최소값을 통과하는 임의 숫자를 고르는 것은 매핑 확인이 아닙니다. 앱 build 5나 Android versionCode를 그대로 대입하지 않습니다. 이 설정값은 API key가 아닙니다. provider 영구 key를 앱에 넣지 않습니다.

기본 빌드에서 대화 시작 → 설정 안내가 정상 예상 결과입니다. 체험 모드는 기존 fake 연결을 사용하며 실제 마이크·서버를 사용하지 않습니다. 실제 대화 점검 시 체험 모드를 끕니다.

## 파일과 소유권

| 파일 | 역할 |
| --- | --- |
| `App/Services/AIAccessBroker.swift` | 빌드 설정, 임시 자격 발급, 크기 제한, redirect 거절 |
| `Sources/TanosiCore/OmniProtocol.swift` | 준비 순서, 응답 식별, PCM/자막 검증, 출력 이벤트, 제한된 전송 FIFO |
| `App/Platform/PhoneConversationAudio.swift` | 권한, AVAudioSession, 입력 변환, 재생, 오디오 알림 정리 |
| `App/Services/LiveVoiceConversation.swift` | 단일 세션 소유자, 순차 송수신, 취소 세대, 화면 상태·자막 |
| `App/RootView.swift`, `App/TanosiApp.swift` | 사용자 시작·종료, 탭/백그라운드 중지 |
| `Tests/TanosiCoreTests/OmniProtocolTests.swift` | 네트워크 없는 프로토콜·FIFO 테스트 21개 |

마이크 콜백은 MainActor 작업을 무제한 생성하지 않습니다. 잠금으로 보호한 메일박스에 최대 32KB/64조각만 두고 drain 작업 한 개를 예약합니다. WebSocket 전송은 64KB/64메시지, 재생 대기는 192KB, 수신 이벤트는 256KiB, 응답 PCM 조각은 48KB로 제한합니다. 용량 초과 시 사용자에게 중지 이유를 표시하며 오디오를 조용히 버리고 계속하지 않습니다.

자막은 응답당 12,000자와 UTF-8 48KB를 함께 제한합니다. 결합 문자로 글자 수 제한을 우회해 메모리가 계속 늘어나는 경우도 차단합니다.

인증부터 오디오 활성화까지 준비 제한은 25초이며 권한 대화상자 대기 시간은 제외합니다. 시작/종료마다 세대를 바꿔 이전 callback이 새 세션을 변경하지 못하게 합니다. 사용자가 끼어들면 재생 큐를 비우고 이전 response ID의 오디오·자막을 무시합니다. 서버 VAD의 응답 취소 동작은 실서버에서 반드시 확인해야 합니다.

## Android·SDK 근거와 남은 차이

Android 기준은 `E:/project/workspace/app/src/main/java/com/keione/smartglasses/ai/remote`의 `TestAccessBroker.kt`, `ChinaOmniRealtimeClient.kt`, `MainOmniSession.kt`, `MainOmniPanel.kt`입니다. 기존 홈·AI·설정 팔레트와 아이콘을 유지했습니다. iOS에서는 현재 입력 경로를 명확히 하는 휴대폰 부제, 전송 안내, 실제 자막 상태를 표시합니다. 실행 화면의 일치 여부는 아직 확인하지 못했습니다.

제조사 iOS 1.1.5 가이드는 PCM callback을 설명하지만 샘플레이트·채널과 실제 입출력 관계를 확정할 증거가 부족합니다. 안경 BLE 연결 성공을 음성 준비로 취급하거나 `setAudioCtrl`을 추측해 호출하지 않습니다. 안경 음성, HFP/A2DP, Echo cancellation/지연은 실기기에서 각각 확인할 항목입니다.

검색·개인화·위치·카메라·도구 실행은 이번 세션에 광고하지 않습니다. 프롬프트도 연결되지 않은 기능을 실행했다고 말하지 않도록 작성했습니다. 서버 전사 결과가 늦게 도착할 때 발화 시간 기반 정렬, heartbeat/유휴 만료 복구는 아래 절처럼 연결했습니다. 미수신 마이크 프레임 복구는 아래 절처럼 연결했습니다. 장시간 token 갱신·사용자별 사용량 처리는 후속입니다. 0.6.0에서는 `ActivityCoordinator`를 OCR·카메라·휴대폰 AI 음성에 공통 주입했습니다. 통역·회의 마이크도 이 소유권을 이용해야 합니다.

## Mac/iPhone 검증 순서

1. `bash Scripts/verify-macos.sh`로 현재 Core XCTest 527개와 Simulator 빌드를 실행합니다. 작성 수는 통과 수가 아닙니다.
2. 기본 설정에서 대화 시작을 눌러 마이크 권한·broker 요청 없이 설정 안내가 나오는지 확인합니다.
3. 승인된 iOS 매핑을 넣은 테스트 빌드에서 권한 거절, 권한 승인, 준비 중 종료, HTTP 401/429, 응답 크기 초과, redirect, WebSocket 연결 실패를 각각 점검합니다. HTTP/오디오 계층의 mock 기반 자동 테스트는 아직 없습니다.
4. 실제 iPhone에서 한국어 3턴을 말해 입력 전사, Tina 응답, 중복 인사 없음, 스피커 에코·볼륨·끊김을 확인합니다. 오디오 준비 실패가 네트워크 오류로 표시되지 않는지도 확인합니다.
5. 응답 중 끼어들기 → 이전 음성 즉시 중단 → 새 응답, 빠른 시작/종료 반복, 다른 탭, 화면 잠금, 전화 중단, 오디오 경로 변경을 확인합니다. 이전 세션 소리/자막이 새 세션으로 넘어오면 실패입니다.
6. 느린 네트워크와 메인 스레드 지연에서 메모리·큐가 제한되고 과부하를 표시하는지, 5분 무발화 후 상태가 맞는지 확인합니다. 장시간 idle 회복은 보장하지 않습니다.

## 공식 참고

- [Alibaba Qwen Realtime](https://docs.modelstudio.console.alibabacloud.com/en/model-studio/realtime): 현재 Qwen3.8 nested audio 설정과 PCM 형식을 대조했습니다.
- [Alibaba client events](https://docs.modelstudio.console.alibabacloud.com/en/model-studio/client-events): 세션 설정·오디오 입력 이벤트 참고입니다.
- [Apple TN3136](https://developer.apple.com/documentation/technotes/tn3136-avaudioconverter-performing-sample-rate-conversions): 입력 callback을 쓰는 AVAudioConverter 샘플레이트 변환을 참고했습니다.

문서 대조와 정적 파싱은 타입 검사, 통신 성공, 음질 검증을 대체하지 않습니다.

## 응답 기한·연결 확인·유휴 만료 복구 — 2026-10-07

Android `MainOmniSession`의 responseDeadlineMs 35초, responseHardLimitMs 180초, idleReconnectTimeoutMs 28초, 60초 재연결 간격과 700ms 무발화 조건을 대응했습니다. `ConversationLiveness`는 speech_stopped부터 첫 응답까지도 35초를 제한합니다. 현재 응답의 오디오/자막 진행만 35초 기한을 갱신하고, 별도의 180초 기한은 연장하지 않습니다. 새 사용자 발화는 이전 응답 기한을 끝내며, 지속 발화에도 180초 상한을 둡니다. 이전 response ID의 완료로 새 발화 기한이 사라지지 않습니다.

앱은 250ms마다 단조 시계를 검사하고 수신 패킷 처리 전에 기한을 다시 확인합니다. 준비 25초와 복구 28초도 절대 시각으로 검사해, 바쁜 메인 스레드에서 늦은 ready가 먼저 처리돼 만료를 무효화하지 못하게 했습니다. WebSocket에는 기존 `WebSocketHeartbeat`를 연결했습니다. 20초마다 실제 control ping을 보내고 20초 내 pong이 없으면 종료합니다. 일반 메시지는 pong으로 취급하지 않으며 동시 ping은 하나입니다. heartbeat 오류는 자동 작업 재시도를 유발하지 않습니다.

자동 복구는 ready 이후 서버 오류의 정확한 `response_idle_timeout` 코드에 한합니다. 일반 오류 본문/메시지에서 코드를 추측하지 않습니다. 대화 턴/응답/재생이 없고 700ms 이상 조용하며, 보행 음성이 없고 현재 자원 lease를 소유할 때만 시도합니다. 최근 시도 후 60초 미만에는 다시 시도하지 않습니다. 로컬 응답 시간 초과나 일반 네트워크/인증/프로토콜 오류는 종료합니다.

복구 시 logical conversation과 transport ID를 분리합니다. 캡처와 microphone/speaker lease는 유지하되 PCM 전송을 차단하고 기존 전송 큐를 비웁니다. 새 broker 자격 증명과 빈 프로토콜로 새 소켓을 준비합니다. session.updated 이전에 음성/질문/작업을 보내지 않고, 이전 음성·자막·tool 결과를 재전송하거나 response.create를 보내지 않습니다. 화면의 이전 자막은 유지하며 transport ID를 붙여 새 서버가 같은 item/response ID를 사용해도 덮어쓰지 않게 했습니다. 사용자 종료/배경 전환은 복구도 취소합니다. 이전 소켓의 receive/send/ping/timeout 콜백은 새 연결을 바꿀 수 없습니다.

Core 정책 12개와 프로토콜 3개를 추가했습니다. 현재 Core 506개가 Windows에서 통과했고 전체 작성은 517개입니다(Apple CryptoKit 11개 미실행). 기존 heartbeat 8개도 함께 통과했습니다. 앱 연결은 source/syntax 검사이며 실제 HTTP/WebSocket/AVAudioSession 복구 mock 통합 또는 iPhone 실행 성공을 뜻하지 않습니다. 서버 요청은 추가하지 않았고 배포 broker 설정은 여전히 비활성입니다.

실서버/기기 검수에는 speech_stopped 후 무응답, 오디오가 계속 와도 180초 종료, 늦은 ready/오래된 pong, 조용한 상태의 서버 유휴 만료, 사용자가 말하는 중 유휴 오류, 60초 내 재만료, 복구 중 종료/탭 이동/잠금, 복구 직후 새 발화만 전송, 이전 자막 ID 재사용, 보행 TTS와 동시 만료가 포함됩니다. Android의 8초 마이크 프레임 감시와 iOS 휴대폰 캡처 복구는 아래 절에 연결했습니다. 안경 입력·출력·버튼은 후속 구현/실기기 확인이 남았습니다.

## 입력 프레임 감시와 캡처 복구 — 2026-10-07

`ConversationInputWatchdog`를 실제 대화 전송 경로에 연결했습니다. 8초 창에서 성공한 PCM 전송이 없으면 현재 휴대폰 캡처를 한 번 재시작합니다. 다음 8초 창에도 입력이 없으면 대화를 종료하고 마이크 연결/권한 확인을 표시합니다. PCM 에너지가 0인 무음도 정상 프레임입니다. 발화 감지와 별개이며 다른 마이크나 네트워크로 전환하지 않습니다. 정상 프레임이 돌아오면 다음 장애 때 다시 1회 복구할 수 있습니다.

서버 응답 대기·재생, 보행 TTS, 연결 준비/복구처럼 의도적인 입력 중단은 감시 창과 재시도 상태를 초기화합니다. 재개 뒤 새 8초 창을 사용하며 타이머가 오래 지연돼도 한 번에 두 번의 실패를 소비하지 않습니다. 대화 종료는 감시를 닫습니다. 기존 35초/180초 응답 기한과 ping/pong은 별도로 유지합니다.

전송 큐에 capture UUID 메타데이터를 붙였습니다. enqueue나 session.update는 입력 성공의 증거가 아니며, 현재 transport의 URLSession.send 완료 뒤에만 해당 capture의 프레임을 집계합니다. 이는 서버가 음성을 인식했다는 확인은 아닙니다. 캡처 재시작은 새 capture UUID를 사용하고, 기존 in-flight send가 늦게 끝나도 새 캡처의 성공으로 집계하지 않습니다. 소켓 복구는 기존 캡처 UUID를 유지하되 프레임 증거와 8초 창을 초기화합니다. 이전 transport의 콜백은 세대 검사에서 제외합니다.

Android `MainOmniSession.watchInput`은 이 cadence를 사용하고 `MainOmniPanel.recoverInput`은 실제 안경 입력에 release/claim을 수행합니다. 현재 iOS 어댑터는 휴대폰 전용이므로 같은 자원 lease 안에서 AVAudioEngine 캡처를 다시 준비합니다. 재시작 전 현재 lease, 보행 gate, 재생 idle을 확인합니다. AVAudioSession 정리/재시작 실패는 종료 처리하며 안경 캡처 복구를 구현했다고 표시하지 않습니다. 실제 iPhone에서 마이크 단절을 주입해 복구/실패/알림/오디오 경로를 검증해야 합니다.

새 검사 10개는 8초 경계·1회 재시도·무음·오래된 capture·정상 복귀·의도적 mute·지연 타이머·종료·새 transport·큐 메타데이터·대화 상태 연동을 검사합니다. 전체 Core 516개 실행 통과/527개 작성입니다. AVFoundation과 URLSession 어댑터는 구문/소스 연결 검사를 수행했으며 Apple 타입 검사와 실제 복구는 아직 미검증입니다.

## AI 대화 도구 호출 프로토콜 — 2026-10-07

Android ChinaOmniRealtimeClient/MainOmniSession/MainToolOutputBudget를 대조해 OmniProtocol에 선택적 도구 선언과 응답별 호출 묶음 처리를 연결했습니다. 선언은 Android와 같은 type=function/function{name, parameters} 중첩 형식이며 평면/혼합 형식은 거절합니다. 선언은 최대 24개, 스키마 32,000 UTF-16, 지시문 16,000 UTF-16이며 중복 이름·잘못된 함수 선언을 거절합니다. 기본 생성자는 기존처럼 도구를 선언하지 않습니다.

완성된 function_call_arguments.done의 JSON 객체만 보관하고 delta는 실행 대상으로 삼지 않습니다. response.done/completed의 최종 function_call 항목만 오는 서버 형식도 처리하며, 동일 호출의 중복 최종 항목은 한 번으로 합칩니다. 불일치 중복·미선언 도구·이전 호출 ID 재사용·16개 초과 호출·16,000 UTF-16 초과 인수는 거절합니다. completed 응답이 되기 전에는 실행 묶음을 내보내지 않으며 취소·미완료·사용자 끼어들기는 대기 중 묶음과 늦은 결과를 무효화합니다.

응답 ID와 호출 ID가 모두 일치한 전체 결과를 검증한 뒤 function_call_output 항목들을 호출 순서로 만들고 마지막 response.create를 한 번 생성합니다. 일부 결과, 중복/잘못된 ID, 잘못된 JSON, 결과 길이 초과는 묶음을 소비하지 않습니다. 한 번 허용된 묶음은 다시 전송하지 않으며 실제 전송 실패를 실행 재시도 근거로 사용하면 안 됩니다. VoiceSendQueue의 묶음 추가는 전체 공간을 확인한 뒤 한 번에 수행해 일부 결과만 큐에 넣지 않습니다. 도구 결과/후속 응답 대기는 대화 진행 중으로 유지해 보행 음성 및 idle 재연결과 겹치지 않게 하고 응답 기한을 적용합니다.

새 Core 검사 **23개**를 포함해 전체 **890개**가 Windows에서 통과했습니다. 기본 선언, 명시적 선언/제한, 최종 항목 대체, 중복/오래된 호출, 취소/끼어들기, 정확한 전체 결과 순서, 재전송 차단, 원자적 큐, 기한/idle 복구 거절을 검사했습니다. 소스와 Android 참조 해시는 Verification/omni-tools-reference.json에 있습니다.

이 단계는 프로토콜 연결입니다. 고객 LiveVoiceConversation은 아직 도구를 선언하지 않으며 실행 어댑터·사용자 의도/권한 검증·검색/개인화/위치/카메라/전화 등 실제 동작은 미연결입니다. 도구 이름을 선언하는 것은 실행 권한이 아닙니다. 실제 broker/소켓 왕복·결과 기반 음성 검증·Apple 앱 빌드는 아직 통과하지 않았습니다.

공식 근거: [Alibaba 서버 이벤트](https://docs.modelstudio.console.alibabacloud.com/en/model-studio/server-events), [클라이언트 이벤트](https://docs.modelstudio.console.alibabacloud.com/en/model-studio/client-events).

## AI 대화의 실제 보행 상태·종료 연결 — 2026-10-07

MainNavigationTools를 LiveVoiceConversation → FeatureWorkspace의 현재 WalkingGuidanceSession과 연결했습니다. 고객 세션은 운영 broker 설정이 통과한 경우 navigation_state/stop_navigation 두 도구를 선언합니다. 기본 운영 broker 관문과 HTTP 403 미해결 상태는 그대로이며 실제 요청을 추가하지 않았습니다. 다른 21개 도구는 아직 미연결입니다.

상태 조회는 Android NavigationConversationSnapshot처럼 현재 목적지 이름·안내 상태·신선도·남은 거리·다음 안내를 반환합니다. 좌표·트랙·목적지 주소를 포함하지 않습니다. 오래된 위치, 불확실/경로 이탈, 종료/도착 처리 중에는 방향·거리 정보를 숨깁니다. 종료는 Android의 명시적 한국어 종료 의도 규칙과 빈 인수를 확인하고 동일 발화에서는 한 번만 요청합니다. 기존 경로 준비를 취소하고 실제 보행 세션과 음성 출력 정리를 기다립니다. 그사이 다른 안내가 시작되면 그 안내까지 종료했다고 반환하지 않습니다. 대화 세션 자체는 유지합니다.

VAD speech_started의 item_id를 응답에 대응시키고 같은 ID의 completed 인식 문장만 실행 근거로 사용합니다. 현재 묶음에 늦은 최종 문장이 오면 최대 2초 기다리며, 다른 발화/누락된 ID/빈 문장/4,000 UTF-16 초과/상충하는 최종 문장/인식 실패/불일치 발화 종료는 실행 권한이 되지 않습니다. 사용자 끼어들기·종료·재접속은 이전 작업을 취소합니다. 네이티브 종료가 늦어도 이전 결과는 새 응답에 보내지 않습니다. 호출 인수 완료 후 기존 출력은 중단하고 해당 응답의 후속 음성/텍스트를 버립니다. 전체 결과를 기존 단일 송신 큐에 원자적으로 넣고 다음 답변을 한 번 요청합니다.

새 보행 도구·발화 대응·작업 실행 검사 **19개**, 기존 호출 프로토콜 23개를 포함해 Core 전체 **909개**가 Windows에서 통과했습니다. 실제 상태 포트·종료 결과, 부정/무관 요청 거절, 중복 실행, reset 중 늦은 종료, 인식 대기/취소/다른 ID, 좌표·주소 미노출, 신선/오래된/종료 상태의 안내 차단을 검사했습니다. App 제어기의 소스 연결과 네 가지 구문 검사도 확인했습니다. 이 결과는 실제 CoreLocation·Speech/provider 인식·음성 출력·HTTP/WS 왕복·iOS 타입 검사 증거가 아닙니다.

전체 검사 중 기존 기준점 테스트의 50ms 시간 경쟁을 발견해 만료 대기를 주입 가능하게 했습니다. 기본 앱 대기는 동일한 Task.sleep/4초 한도이며, 테스트는 첫 결과를 처리해 다음 조회가 시작된 뒤 만료를 발생시켜 완료된 결과만 보존하는지 검사합니다. 컴퓨터 처리 속도로 성공 여부가 바뀌지 않도록 했습니다.

공식 이벤트 대응 근거: [Alibaba 서버 이벤트의 VAD item_id와 최종 인식 이벤트](https://docs.modelstudio.console.alibabacloud.com/en/model-studio/server-events). 사용자 음성 인식의 의미 정확성, 잘못 인식된 명령 방지의 실제 효과 및 종료 결과 음성의 일치는 실기기/서버 시험이 남아 있습니다.

## 위치 권한·회의 기록 도구와 공용 분배기 — 2026-10-07

ConversationToolRouter가 보행 상태/종료와 조회 도구를 하나의 선언·실행 경로로 묶습니다. 도구 이름 중복, 호출 ID 재실행, 잘못된 결과 ID, 세션 초기화 뒤 늦은 결과를 차단합니다. 실제 실행이 끝나기 전에는 새 실행이 같은 소유권을 얻지 못하며, 여러 도구 결과는 기존 발화 대응·전체 묶음 송신 규칙을 따릅니다.

device_location_state는 PhoneLocationState를 통해 CoreLocation의 서비스/권한/정확도 상태와 앱 전경·현재 보행 세션 상태를 읽습니다. 권한 창, 좌표 조회, GPS 수신은 시작하지 않습니다. Apple의 denied는 기기 전체 서비스 비활성화도 포함하므로 서비스가 꺼졌을 때 앱 권한 거절로 단정하지 않습니다. 위치 권한이 허용되어도 좌표 취득은 not_checked이며 실제 위치를 얻었다고 반환하지 않습니다.

read_memory 중 회의 질문(회의/미팅/meeting)은 LibraryRepository를 새로 읽어 최신 회의 최대 5개의 날짜·제목·요약을 제공합니다. Android처럼 요약은 2,500 UTF-16, 전체 문맥은 14,000 UTF-16 한도이고 원음/전체 녹취/다른 종류 기록은 포함하지 않습니다. 실제 기록 없음과 저장소 읽기 실패를 구분합니다. 대화 시작 안내와 앱 정보에 회의 질문 시 저장된 날짜·제목·요약이 Alibaba Singapore로 전달될 수 있음을 표시했습니다. 기본 broker 설정은 여전히 비활성이며 새 서버 요청은 없었습니다.

일반 대화 영구 기억은 아직 구현하지 않았습니다. 해당 분기는 conversation_memory_unavailable를 반환합니다. 따라서 연결 선언은 4개이지만 read_memory는 일부 구현이며, 나머지 19개 도구와 이 일반 기억 분기가 남습니다. 도구 설명과 AI 지시문도 이 범위를 명시합니다.

새 조회/분배기 검사 23개를 포함한 Core 전체 932개가 Windows에서 통과했습니다. 정확한 PhoneLocationState 소스를 CoreLocation/UIKit 모의 API와 실행한 8개 검사도 통과했습니다. 권한/정확도/전체 서비스 상태, 배경·보행 세션, 취소 진입을 검사했고 모의 API에 권한 요청이나 GPS 메서드를 제공하지 않았습니다. Apple SDK 타입 검사, 실제 권한/위치/화면/서버 동작 증거는 아닙니다. App 84개 파일의 네 가지 구문 검사는 별도입니다.

근거: [Apple denied 정의](https://developer.apple.com/documentation/corelocation/clauthorizationstatus/denied), [위치 서비스 상태](https://developer.apple.com/documentation/corelocation/cllocationmanager/locationservicesenabled()). Android MainOmniLocationState/MainOmniTools/RecordsRepository와 소스 해시는 Verification/omni-tools-reference.json에 기록했습니다.

## 명시적 기기 의도와 앱 작성 되묻기 — 2026-10-07

Android MainDeviceIntentPolicy와 현재 원본 테스트 사례를 기준으로 촬영·녹화 시작/종료, 알람 시각, 타이머 기간을 판정하는 순수 규칙을 이식했습니다. 동사와 대상을 직접 대응하고 복합 명령·추가 설정·날짜/반복·빠진 오전/오후·잘못된/부분 파싱 시간을 추측하지 않습니다. 인용/번역/가정/부정/방법 질문, 전화·문자 및 눈앞 대상 분석 우선순위도 원본에 맞췄습니다. ISO 제어 문자와 1,000 UTF-16 초과 문장은 기기 명령이 되지 않습니다.

StrictToolStringObject는 중복 JSON 키(Unicode escape로 바꾼 동일 키 포함), 문자열이 아닌 값, 여분 키, 뒤에 붙은 JSON/주석을 거절합니다. 모델이 제안한 시각·종류·라벨은 인식된 명령에서 판정한 값과 정확히 같아야 합니다. 이 판정은 실제 촬영이나 알람 설정을 실행하지 않습니다.

clarify_device_request를 공용 분배기에 연결했습니다. 모호한 요청에는 앱이 작성한 동일 한국어 질문과 clarification_required를 반환하며 ok는 false입니다. 명확한 촬영 명령을 이 도구로 실행 성공처럼 처리하지 않습니다. control_glasses/set_clock 실제 실행은 여전히 미연결이고 AI 지시문에 표시했습니다. 현재 선언 5개 중 read_memory는 회의 조회만 연결됐으며 다른 18개와 일반 대화 기억 분기가 남습니다.

새 Core 검사 18개(원본 Android의 명령 변형·부정·시각/기간·중복 인수 사례 포함)를 더해 전체 950개가 통과했습니다. 네 가지 App 구문 검사도 통과했습니다. 실제 ASR 정확도, 앱의 되묻기 음성, 기기 동작은 검증하지 않았습니다. 새 규칙은 기존 갤러리/위치/메모/영상 어댑터의 구현을 변경하지 않았고, 해당 모의 검사는 앞선 소스 해시와 일치합니다.

## 음성 요청 후 준비 화면 이동 — 2026-10-07

Android MainOmniTools/open_feature와 MainOmniPanel/pendingAction을 기준으로 통역·카메라·길 안내 준비 화면 요청을 연결했습니다. 원문의 대상·명시적 행동을 확인하고 길 안내는 화면/메뉴 열기 표현이 있어야 합니다. 촬영·녹화·알람/타이머 요청을 화면 열기로 대신하지 않습니다. 문자열 인수 하나만 허용하고 중복 키·추가 키·2,000 UTF-16 초과를 거절합니다. 한 발화는 한 번만 접수하며 대기 중인 요청을 다른 요청으로 덮어쓰지 않습니다.

도구 결과는 requested이며 실제 기능 시작 완료가 아닙니다. 같은 최종 발화에 대응하는 completed 답변과 비어 있지 않은 답변 문장이 있어야 화면 이동을 준비합니다. cancelled/incomplete 응답, 인식 실패·상충 최종 문장·새 발화·세션 종료·재접속·전경 이탈은 이전 요청을 폐기합니다. 도구 실행 응답 자체와 중간 추가 도구 호출은 최종 답변으로 취급하지 않습니다.

LiveVoiceConversation은 기존 재생 대기 바이트가 0이 된 뒤 마이크·소켓을 종료하고 실제 오디오 소유권 해제를 기다립니다. 그 뒤에도 동일 종료 세대와 전경 AI 대화 화면인지 다시 확인하고 기존 FeatureWorkspace.open으로 이동합니다. 카메라는 기존 화면의 미리보기 동작을 따르며 사진을 자동 촬영하지 않습니다. 통역은 준비 화면을 열며 수음/번역을 자동 시작하지 않고, 길 안내는 검색·경로·외부지도를 시작하지 않습니다. 답변 후 재생 완료 확인이 10초를 넘으면 대기 요청을 폐기합니다. 실제 Apple 재생/오디오 세션 해제는 아직 검증하지 않았습니다.

새 Core 검사 15개 포함 전체 965개 통과. 명시적/부정/잘못된 대상/직접 기기 명령, 인수·중복 요청, 전경·응답·재생·기한·취소, 실제 프로토콜의 도구 후속 답변과 빈/실패 답변 차단을 검사했습니다. App 네 가지 구문 검사도 통과했습니다. 화면 전환과 실제 음성의 타이밍은 iPhone 검증이 남습니다. 현재 선언 6개 중 read_memory는 회의 조회만 연결됐고 다른 17개 도구와 일반 대화 기억은 미완료입니다.

## 기기 작업 확인 화면과 open_app_screen — 2026-10-07

Android ChinaDeviceActionConfirmation/ActionConfirmationCard의 20초 확인·수정·취소 흐름을 이식했습니다. 앱이 작성한 제목·설명·사용자 원문 최대 500 UTF-16·실행 항목을 표시하고, 개인정보 조회용 설명과 일반 작업 설명을 구분합니다. 원본 Material Outlined Lock 도형을 같은 AndroidX 1.7.8 캐시에서 추출했고 기존 주황색/어두운 카드 색, 확인/수정/취소 문구, 실행 중 표시와 최대 높이 560을 사용합니다. 긴 내용은 스크롤합니다. 대기/실행 상태에만 대화 화면 위에 표시하며 별도 합성 음성을 재생하지 않습니다. 모달 접근성 처리는 Apple isModal trait를 사용합니다. 실제 SwiftUI 렌더링·VoiceOver·탭 동작은 아직 검증하지 않았습니다.

확인은 현재 요청 ID와 앱 전경 조건을 다시 확인합니다. UI의 취소·수정·바깥 누름은 실행 전 취소이며, 이미 실행 중인 작업을 취소 완료로 꾸미지 않습니다. 세션 종료/새 발화/재접속은 확인을 폐기합니다. 취소 뒤 늦게 돌아온 결과는 전달하지 않고 실제 작업이 끝날 때까지 실행 소유권을 유지해 다음 작업이 겹치지 않게 했습니다. 시간 제한 콜백이 늦어도 확인 버튼에서 경과 시간을 검사합니다.

첫 적용 도구 open_app_screen은 카메라·앨범·기록·설정·국내 길 안내·라이브 방송·통역의 기존 준비 화면을 받습니다. 휴대폰 확인 후 앞서 구현한 답변·재생·오디오 해제 관문에 화면 요청을 등록합니다. 결과에는 requested와 opened_confirmed=false/feature_started=false를 반환합니다. 원문 촬영·녹화·시계 명령을 화면 이동으로 대신하지 않으며, 다른 도구와 함께 호출된 기기 작업 묶음은 확인 화면을 표시하기 전에 거절합니다. 새 일정/메모/연락처/안경 실행 어댑터는 아직 연결하지 않았습니다.

새 Core 검사 18개 포함 전체 983개 통과. 확인 ID, 미확인/취소/시간 초과/전경 재검사, 작업 취소·세션 종료 후 늦은 완료·실행 중 소유권, 개인정보 문구/문장 길이, 중복 호출/혼합 묶음, 7개 준비 화면과 requested 결과를 검사했습니다. App 86개 파일의 네 가지 구문 검사도 통과했습니다. 실제 사용자 탭·서버 음성 결과·iOS 앱 빌드는 미검증입니다. 현재 선언 7개 중 read_memory는 회의 조회만 연결돼 있으며, 다른 16개 도구와 일반 대화 영구 기억은 남습니다.

화면 원본과 Swift 소스 해시는 Verification/omni-tools-reference.json 및 android-design-reference.json에 있습니다. [Apple 모달 접근성 trait](https://developer.apple.com/documentation/swiftui/accessibilitytraits/ismodal)는 주변 접근성 요소 탐색을 제한하는 용도이며 실제 접근성 검증을 대체하지 않습니다.

아래 후속 구현에서 MainDeviceReceipt 음성 버퍼와 최종 자막 대조를 연결했습니다. 실제 서버·재생 검증은 남았습니다.

## 기기 결과 음성 보류·검증 — 2026-10-07

Android MainDeviceReceipt/MainToolFailureMessage를 기준으로 open_app_screen 결과와 단일 실패 도구 결과의 음성을 보류합니다. 앱이 작성한 message를 화면에 표시하고, 완료된 응답의 최종 음성 자막만 대조합니다. 공백·구두점은 제외하지만 기호는 유지하며, 글자 응답만 있거나 자막이 다르거나 응답이 취소/미완료이면 음성을 버립니다. 이미 실행된 작업을 다시 시도하지 않습니다. 새 발화·세션 종료도 이전 결과를 폐기합니다. 결과 안내 중 추가 도구 호출은 실행 전에 거절합니다. 오류 message가 없으면 실제 오류 코드를 보존한 채 앱의 안내를 채우며, 알 수 없는 실패를 권한 거절로 바꾸지 않습니다.

버퍼는 24kHz PCM16 기준 최대 60초/2,880,000바이트 및 8,192개 패킷으로 제한합니다. 검증된 음성은 기존 192,000바이트 재생 큐의 여유를 확인하면서 순서대로 넣고 실제 재생 완료를 기다립니다. WebSocket 수신은 계속 진행해 새 발화로 중단할 수 있습니다. 전체 재생 제한은 Android 기준 55초이며, 화면 이동은 검증된 안내가 실제로 끝난 뒤 기존 오디오 해제 관문으로 진행합니다. 60초 버퍼는 55초 내 재생 완료를 보장하는 값이 아니며, 제한을 넘으면 명시적으로 중단합니다.

새 Core 검사 21개를 포함한 전체 1,004개가 Windows에서 통과했습니다. 문장 비교·중복/충돌 자막·크기 제한·불일치/중단·추가 호출 차단·실패 안내·재생 순서/대기/취소/시간 초과를 검사했습니다. App 86개 파일의 네 가지 구문 검사도 통과했습니다. App이 Core 내부 속성 configuration.names를 참조하던 접근 오류는 조립부의 로컬 상태로 수정했습니다. 구문 검사는 네이티브 타입 검사나 링크를 대신하지 않습니다.

[Alibaba 공식 서버 이벤트 문서](https://www.alibabacloud.com/help/en/model-studio/server-events)의 response.audio_transcript.done은 item_id와 최종 transcript를 제공합니다. iOS는 빈 식별자와 동일 항목의 충돌하는 최종 자막을 거절합니다. 이 검사는 제공자가 보낸 자막 메타데이터의 일치 검사이며 실제 음향의 인식 검사가 아닙니다. 실제 서버 이벤트 순서·음성·AVAudioEngine 재생/중단·화면 이동·네이티브 빌드 검증은 남았습니다.

## 오늘 일정 음성 조회 — 2026-10-07

Android ChinaDeviceActionTools/Gateway와 AndroidPersonalDataRepository를 대조해 read_today_schedule을 연결했습니다. 기기 전경과 실제 캘린더 권한을 확인한 다음 공용 20초 확인 화면에서 조회 내용의 Qwen 전송을 알립니다. 확인 전에는 일정 데이터를 조회하지 않습니다. 확인 후 새로 읽은 오늘 일정의 제목·종일 여부·시작/종료 시간을 최대 10개 반환하고, 전체 건수와 처음 3개의 시간·짧은 제목을 앱에서 작성해 읽습니다. 제목은 각각 160 UTF-16, 음성 제목은 20 UTF-16으로 제한하며 서로게이트를 자르지 않습니다. 위치·메모·참석자·캘린더 식별자는 반환하지 않습니다.

iOS 17 EventKit fullAccess가 필요하며 notDetermined/writeOnly에서만 요청합니다. 권한 대화상자가 닫히는 inactive 상태는 최대 2초 기다립니다. 확인·조회·결과 반환 시 전경/권한/발화 세대를 재검사합니다. 시스템 권한 창은 앱 취소로 강제로 닫을 수 없으므로 실제 요청이 돌아오기 전까지 도구 실행 소유권을 유지하고, 취소 후 결과는 버립니다. 권한 거절·조회 준비 오류·취소는 빈 일정 성공과 구분합니다. EventKit의 동기 조회 API에는 별도 오류 반환 채널이 없으므로, 권한이 허용된 상태의 내부 서비스 장애와 빈 배열 구분은 실제 Apple 동작 검증 대상으로 남습니다.

현재 기기 시간대의 하루 경계를 사용하고 전날부터 이어진 일정은 포함하며, 내일 시작하는 일정과 취소된 일정은 제외합니다. 24시간을 고정으로 더하지 않아 서머타임 전환도 처리합니다. 읽기 결과가 10,000건을 초과하거나 날짜가 잘못되면 일부를 정상 전체 결과처럼 보내지 않고 실패합니다. 조회 결과는 세션 도구 응답에만 사용하며 별도 저장하지 않습니다. 일정 제목은 명령으로 따르지 않도록 지시하고 기존 결과 음성 일치 검증을 적용합니다. 다른 도구와 섞인 호출은 권한 요청 전에 차단합니다.

Core 15개 추가, 전체 1,019개 통과. PhoneTodaySchedule 실제 App 소스는 EventKit/UIKit 모의 환경의 10개 검사에서 권한 요청/조회 순서, 재검사, 취소, 날짜 질의, 취소 일정 제외를 통과했습니다. App 87개 파일은 네 가지 구문 검사를 통과했습니다. 실제 EventKit SDK 타입 검사·권한 UI·일정 데이터·Qwen 전송·iPhone 음성 재생은 미검증입니다. 최초 Core 시험에서는 복잡한 시험식의 타입 추론과 Windows XCTest 동기 MainActor 발견 오류가 있었고, 시험식을 나누고 actor 시험을 async로 수정한 뒤 전체를 재실행했습니다.

현재 도구 8개가 소스 연결됐으며 read_memory는 회의 자료만 제공합니다. 일반 대화 영구 기억과 다른 15개 도구는 남았습니다. 캘린더 버튼의 기기 내 표시 화면은 별도로 유지하고, AI 일정 조회의 전송 범위를 Info.plist와 대화 개인정보 안내에 추가했습니다. [Apple full access 요청](https://developer.apple.com/documentation/eventkit/ekeventstore/requestfullaccesstoevents(completion:))과 [EventKit 접근 안내](https://developer.apple.com/documentation/eventkit/accessing-calendar-using-eventkit-and-eventkitui)를 기준으로 작성했습니다.

## 메모 저장·최근 메모 조회 — 2026-10-07

Android MemoStore/ChinaDeviceActionTools/Gateway와 실제 Room 관계 저장·정렬을 대조해 save_note와 read_recent_notes를 연결했습니다. 저장은 사용자가 말한 원문과 모델이 제안한 메모 전체를 공용 20초 확인 화면에서 보여 준 뒤 실행합니다. JSON 문자열 인수만 허용하고 중복/추가 키, 빈 내용, NUL, 2,000 UTF-16 초과를 거절합니다. 조회는 Qwen 전송을 별도로 알리는 같은 확인 절차를 거칩니다. 최근 5개의 앞 1,000 UTF-16을 반환하고 음성은 처음 2개의 앞 40 UTF-16만 읽습니다. 저장 성공/실패 및 조회 결과는 기존 실제 message/최종 음성 자막 일치 검사 대상입니다. 조회 실패를 빈 목록으로 바꾸지 않습니다.

PersonalMemoStore는 음성 메모 녹음 기록과 분리된 개인 문맥의 메모 부분입니다. 사용자 PERSON 개체에서 ASSOCIATED_WITH 관계로 원문을 보관하고 USER_STATEMENT/PERSONAL, 신뢰도 0.9, 최초/최종 관측 시간, 갱신 횟수와 각 저장의 근거를 기록합니다. NFKC·소문자·공백 정규화로 같은 내용은 기존 관계를 보강하며 원래 본문을 유지합니다. Android와 같은 보강식 및 0.99 상한을 사용하고 최근 관측 시간·신뢰도 순으로 조회합니다. 시계가 뒤로 가도 기존 최종 관측 시간을 후퇴시키지 않습니다. 일반 개체 관계/하위 그래프 추론/Android DB 이관/전체 개인 문맥 관리 화면은 아직 구현하지 않았으며 메모 부분을 전체 그래프 완료로 세지 않습니다.

저장소는 actor 직렬화와 암호화된 단일 파일의 atomic 교체를 사용합니다. 키/복호화 실패, 손상/알 수 없는 스키마, 잘못된 개체 관계 및 경로를 빈 저장소로 덮어쓰지 않습니다. 최대 관계 10,000개·근거 100,000개·평문 16MiB의 유한 한도를 두며 초과는 실패입니다. 저장 후 취소가 오더라도 이미 커밋한 파일을 삭제하거나 미저장으로 바꾸지 않습니다. 세션 도구는 늦은 음성 결과를 폐기하고 실제 저장 실행이 돌아오기 전까지 소유권을 유지합니다.

iOS 어댑터는 CryptoKit AES-256-GCM과 고정 문서 용도 인증 데이터를 사용합니다. 키는 동기화하지 않는 WhenUnlockedThisDeviceOnly Keychain 항목이며 기존 암호문에 키가 없으면 새 키를 만들어 덮어쓰지 않습니다. 파일은 completeFileProtection, 저장 폴더는 백업 제외로 작성했습니다. 이는 소스 구현이며 Windows 시험이 실제 암호화·Keychain·Apple 잠금 보호를 검증한 것은 아닙니다. Windows 파일 검사에는 암호화가 아닌 명시적 codec 대역을 사용합니다. 기기 교체 시 자동 이관을 제공하는 상태도 아닙니다.

신규 Core 22개 포함 전체 1,041개 통과. 실제 Windows 파일 재열기, 정규화/보강/동시 저장, 최신 5개, 저장 실패 후 기존 파일 보존, 손상/새 스키마 보존, 확인·취소·중복 호출·혼합 묶음·조회 실패·개인정보 전송 문구, 저장 중 세션 종료를 검사했습니다. App 88개 파일은 기기/시뮬레이터 및 고객/개발자 네 가지 구문 검사를 통과했습니다. 실제 CryptoKit/Keychain, iPhone 저장/재실행/잠금, 확인 화면, provider 전송/음성은 미검증입니다. 현재 도구 선언 10개가 소스 연결됐으며 read_memory의 일반 대화 영구 기억과 다른 13개 도구는 남습니다.

암호화 API 근거는 [Apple AES.GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm)과 [Keychain WhenUnlockedThisDeviceOnly](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly)입니다. 네이티브 확인에서는 첫 저장/앱 강제 종료/재실행, 잠긴 상태, Keychain 접근 거절, 기존 파일의 잘못된 인증 태그와 키 유실을 각각 확인하고 기존 파일이 보존되는지 검사해야 합니다.

## 확인 후 캘린더 일정 등록 — 2026-10-07

Android create_calendar_event와 실제 AndroidPersonalDataRepository.insertEvent/findWritableCalendarId를 대조해 iOS 경로를 연결했습니다. 제목·날짜·시간·길이는 모두 문자열로 받아 정확한 키 집합과 JSON 형식을 검사합니다. 제목 160 UTF-16, 길이 1~1,440분, 실재하는 YYYY-MM-DD 날짜와 24시간제를 요구하며 없는 값을 자동으로 채우지 않습니다. Android의 LocalTime 허용 범위를 따라 초와 소수 초도 받고 epoch millisecond 아래 정밀도는 버립니다. 권한 요청 전부터 발화/호출을 예약하고 실제 전경·fullAccess를 확인한 다음 공용 20초 화면에 사용자 원문과 제목·날짜·시간·길이를 표시합니다.

일정의 시간대는 확인 화면을 만들 때 고정합니다. Android Java LocalDateTime.atZone처럼 겹치는 시각은 첫 번째 발생을 사용하고, 시각이 없는 구간은 전환 폭만큼 앞으로 이동합니다. 뉴욕 1시간 전환, Lord Howe 30분 전환, Samoa 하루 건너뛰기를 검사했습니다. 확인 화면은 Android처럼 요청한 현지 날짜·시각을 표시하며 전환 구간의 실제 저장 시각 보정은 이 규칙을 따릅니다. 잘못된 날짜를 다음 달 날짜로 자동 보정하지 않습니다.

PhoneTodaySchedule은 기본 쓰기 가능 캘린더를 우선 사용하고 없으면 쓰기 가능한 다른 캘린더를 식별자 순으로 찾습니다. iOS에는 Android의 VISIBLE/IS_PRIMARY 조회와 동일한 선택 인터페이스가 없으므로 기본 캘린더를 우선하는 플랫폼 대응입니다. 확인한 값으로 새 EKEvent 한 건을 생성하고 thisEvent/commit=true로 한 번만 저장합니다. 기존 일정을 수정/삭제하거나 초대자를 추가하지 않습니다. 저장 후 eventIdentifier가 확인될 때만 완료 메시지를 반환합니다. 저장 예외나 식별자가 없는 결과는 outcome_unknown으로 알려 재요청 전에 기기 확인을 안내하며 자동 재시도하지 않습니다. 저장 직전 권한·전경·취소를 다시 검사하고, 저장 중 세션이 끝나면 늦은 음성 결과만 폐기합니다.

Core 16개 추가 포함 전체 1,057개가 통과했습니다. 기존 일정 조회 모의 10개와 신규 등록 모의 9개를 합친 EventKit/UIKit 어댑터 검사 19개도 통과했습니다. 실제 App 소스에서 권한 철회, 읽기 전용/없는 캘린더, 대체 캘린더, 단일 저장, 알 수 없는 결과, 저장 전 취소를 확인했습니다. App 88개 파일의 네 가지 구문 검사도 통과했습니다. 실제 Apple SDK 타입 검사·계정별 캘린더 저장/동기화·권한 UI·잠금·provider 결과 음성은 미검증입니다. 현재 도구 선언 11개가 소스 연결됐으며 일반 대화 영구 기억과 다른 12개 도구는 남습니다.

API 근거는 [Apple 일정 생성](https://developer.apple.com/documentation/eventkit/creating-events-and-reminders), [EventKit 저장](https://developer.apple.com/documentation/eventkit/ekeventstore/save(_:span:commit:)), [Java LocalDateTime](https://docs.oracle.com/en/java/javase/11/docs/api/java.base/java/time/LocalDateTime.html)입니다. 생성 도구의 권한 사용 설명도 실제 새 일정 저장을 명시하도록 갱신했습니다.

## 연락처 검색·세션 임시 참조 — 2026-10-07

Android find_contacts/ChinaDeviceActionGateway/AndroidPersonalDataRepository를 대조해 연락처 검색을 연결했습니다. 이름은 문자열 하나만 받고 80 UTF-16 상한, 빈 값/NUL/퍼센트/밑줄/추가·중복 JSON 키를 거절합니다. 실제 권한을 확인한 다음 공용 확인 화면에 검색할 이름과 Qwen 전달 설명을 보여 줍니다. 사용자가 확인하기 전에는 연락처를 열거하지 않습니다. 최대 50개 전화번호 행 중 연락처 ID와 숫자 부분이 같은 중복을 제거하고 최대 8개 결과를 전달합니다. JSON에는 이름·번호 종류·contact_ref만 포함하며 실제 전화번호와 기기 연락처 ID는 넣지 않습니다. 음성은 최대 3개의 짧은 이름/종류를 앱이 작성하고 기존 결과 음성 검증으로 재생합니다.

ContactReferenceStore는 전화번호를 세션 메모리에만 보관하고 contact_ 뒤 32자리 UUID로 참조합니다. 64개를 넘으면 오래된 항목부터 제거하며 세션 종료/재설정 또는 확인된 권한 거절 시 비웁니다. 취소 후 같은 발화·요청은 다시 조회하지 않고, 늦은 검색 결과는 등록·전송하지 않습니다. 현재 phone_action은 미연결이며 이후 호출 어댑터는 참조를 사용하기 전에 실제 권한과 기기 연락처를 다시 확인해야 합니다. 이번 변경으로 전화나 문자를 발신하지 않습니다.

iOS Contacts 조회는 UI 스레드 밖의 별도 작업에서 수행합니다. 이름 가운데 일부도 찾도록 표시 이름을 비교하고 지역화 이름순 상위 50개 전화번호 행만 메모리에 유지합니다. 읽는 속성은 이름 포맷용 필드·기기 식별자·전화번호이며 이메일·주소·사진·메모는 요청하지 않습니다. 취소·권한 철회·전경 이탈을 검사하고 실제 열거 오류를 빈 검색으로 바꾸지 않습니다. 100,000개 연락처를 초과하면 부분 결과를 정상 전체 검색으로 보내지 않고 실패합니다.

iOS 18의 제한된 연락처 접근은 허용된 부분만 조회하며, 결과의 access_scope=limited와 ‘허용된 연락처에서’ 안내로 범위를 명시합니다. 조회 중 전체→제한 권한 변경이나 CNContactStoreDidChange 알림이 발생하면 결과를 폐기합니다. iOS 17은 전체 허용/거절 경로를 사용합니다. limited API의 네이티브 타입 검사에는 해당 API를 포함한 Apple SDK가 필요합니다. Android/iOS의 지역화 이름 정렬, 연락처 통합 및 제한된 선택의 실제 동작은 실기기 검증 대상으로 남습니다.

Core 15개 추가 포함 전체 1,072개 통과. 실제 PhoneContactSearch 소스를 Contacts/UIKit 모의 환경에서 실행한 13개 검사도 통과했습니다. 개인정보 제외, 8개 결과/64개 임시 참조, 중복 제거, 확인·취소·실패·세션 종료, 제한 접근 안내, 부분 이름 검색, 50개 정렬, 권한/선택 변경·작업 취소를 검사했습니다. App 89개 파일의 네 가지 구문 검사도 통과했습니다. 실제 Contacts SDK 타입 검사·권한 화면·계정/이름 정렬·provider·iPhone 실행은 미검증입니다. 현재 12개 도구가 소스 연결됐으며 일반 대화 영구 기억과 다른 11개 도구는 남습니다.

API 근거는 [Apple CNContactStore](https://developer.apple.com/documentation/contacts/cncontactstore), [Contacts 접근](https://developer.apple.com/documentation/contacts/accessing-the-contact-store), [저장소 변경 알림](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/cncontactstoredidchange)입니다.

## 전화·문자 다중 발화 처리 기반 — 2026-10-07

Android MainCommunicationTools/MainCommunicationHandoff 및 해당 검사를 대조해 MainCommunicationTools Core를 추가했습니다. kind/recipient/text/choice 문자열 네 개만 받으며, 현재 확정된 발화에 없는 새 대상·본문을 받아들이지 않습니다. 대상 또는 문자 내용이 없으면 앱 작성 질문으로 되묻고 연락처 조회를 미룹니다. 단일 연락처도 최종 perform 확인 경계를 통과해야 하며, 여러 연락처는 최대 8개 이름/종류/끝자리만 제시합니다. 같은 전화번호는 중복 제거하고 통신 제어 문자열·USSD·URL·과도한 길이·비 ASCII 번호는 실행으로 넘기지 않습니다. 명시한 직접 번호는 연락처를 읽지 않지만 최종 확인은 여전히 필요합니다.

세션 임시 슬롯은 120초 유효하며 단조 시계 역행·비정상 값도 만료로 취급합니다. 대상 변경은 이전 문자 본문과 선택을 지웁니다. 취소는 잘못된 모델 인수보다 먼저 처리하며, 인용한 문자 본문에 검색·번역·전화·취소가 있어도 그 본문을 다른 행동으로 실행하지 않습니다. 호출 ID와 발화 ID는 각각 한 번만 소비하고 256개 세션 한도를 적용합니다. 조회 또는 최종 실행이 대기 중일 때 재설정해도 실제 작업이 돌아올 때까지 소유권을 유지하고 늦은 결과를 폐기합니다.

선택 파서는 Android의 단순 부분 숫자 일치에서 발견한 경계 문제를 보완했습니다. ‘12번’을 ‘2번’으로 고르거나 서로 다른 번호/순서를 함께 말한 문장에서 첫 번호를 선택하지 않고 다시 묻습니다. 이 차이는 대상 오선택 방지를 위한 것으로 확인 화면 디자인은 바꾸지 않습니다.

Core 29개 추가, 전체 1,101개 검사 통과. 이번 단계는 순수 Core 처리이며 App에 phone_action을 광고하거나 실제 OS 호출을 연결하지 않았습니다. 현재 연결 도구는 계속 12개이고 남은 11개 중 phone_action의 다음 작업은 실제 연락처 재검사, 공용 확인 화면 연결, AI 오디오 종료/실제 해제 후 OS 인계, 후속 발화의 우선 라우팅입니다. 주입한 조회/실행 검사 함수는 실제 연락처 접근이나 발신·문자 작성 검증이 아닙니다.

iOS 인계 구현의 근거는 Apple의 [전화 URL](https://developer.apple.com/library/archive/featuredarticles/iPhoneURLScheme_Reference/PhoneLinks/PhoneLinks.html)과 [문자 작성기](https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontroller)입니다. 전화는 시스템 추가 확인을 거치며 문자 본문/수신자를 작성기에 채운 뒤 사용자가 전송합니다. URL 열기 요청·작성기 열기를 실제 통화 연결 또는 메시지 전달 성공으로 표시하지 않아야 합니다. native API 타입 검사·OS 화면·오디오 경합·iPhone 실행은 미검증입니다.

## 전화·문자 최종 확인·연락처 재검사 — 2026-10-07

MainCommunicationActions로 실제 도구에서 사용할 공용 확인 경계를 추가했습니다. 조회는 권한 준비 다음 별도 개인정보 전송 확인을 거쳐서 수행합니다. 최종 전화·문자 요청에는 실제 대상 이름과 전체 번호, 문자 본문, 실행 범위를 표시합니다. 직접 말한 번호는 주소록 권한이나 조회를 거치지 않지만 최종 확인은 동일하게 요구합니다. App의 기존 확인 화면 구성 요소를 사용하도록 주입하며 새로운 디자인은 추가하지 않았습니다.

이름으로 찾은 연락처는 확인 화면을 열기 전과 확인 직후에 다시 조회해 식별자·표시 이름·번호·종류가 모두 같은지 비교합니다. iOS PhoneContactSearch.revalidate는 캐시 대신 새 Contacts 열거 결과를 사용합니다. 삭제·전화번호/이름/종류 변경·접근 권한 철회·제한된 선택에서 제외된 연락처는 자동 대체하지 않고 실패합니다. 재조회 중 권한 또는 저장소가 바뀌면 기존 변경 감지 경계에서 결과를 폐기합니다.

확인된 요청은 세션 메모리에만 보관하고 takeConfirmed로 한 번만 소비합니다. 확인 시점부터 10초를 넘거나 단조 시계가 역행/비정상, 전경 이탈, 통신 화면 지원 상태 변경이면 폐기합니다. 재검사 시간이 길어져도 확인 유효 시간을 연장하지 않습니다. 도구 세션 reset은 확인 경계도 초기화하고 실제 대기 중인 작업이 돌아올 때까지 소유권을 유지합니다. 준비 결과는 ‘아직 발신을 요청하지/전송하지 않았다’고 명시합니다.

새 Core 18개 포함 전체 1,119개 통과, Core/검사 175개 파일 해시 일치. MainCommunicationTools와 확인 경계를 결합해 개인정보 조회 확인과 최종 실행 확인을 각각 통과해야 하는 흐름 및 세션 초기화도 검사했습니다. 실제 PhoneContactSearch 소스의 Contacts/UIKit 모의 검사는 13개에서 18개로 늘었고 모두 통과했습니다. App 89개 파일의 네 가지 구문 검사도 통과했습니다.

이 단계에서 실제 전화 앱이나 문자 작성기를 열지는 않습니다. phone_action은 여전히 App 도구 선언에 연결되지 않았습니다. 다음 연결은 확정 요청을 가져온 뒤 AI 마이크·스피커를 실제 해제하고, 대상·전경·유효시간을 다시 확인한 다음 UIKit/MessageUI에 한 번만 인계하는 것입니다. iOS 빌드·권한 화면·MessageUI/tel·오디오 경합·실제 통신 결과는 미검증이며 현재 연결 도구 수는 12개 그대로입니다.

## 전화·문자 OS 인계 소스 연결 — 2026-10-07

phone_action을 App 도구에 연결했습니다. MainCommunicationTools의 다중 발화 처리와 공용 연락처/최종 확인을 합성하고, 최종 확인된 요청을 받으면 AI 대화 소켓·마이크·스피커를 종료합니다. 실제 오디오 해제 작업이 남으면 완료까지 기다린 뒤 선택한 연락처를 한 번 더 재조회합니다. 세션/화면 변경·작업 취소·오디오 소유권 잔류·연락처 변경·확인 후 10초 경과 시 OS 호출을 하지 않습니다. 보행 안내 음성이 오디오를 빌린 동안에는 인계를 실행하지 않습니다. 이 순서는 소스 검사 대상이며 실제 AVAudioSession 해제/전화 앱과의 경합은 iPhone 검증이 필요합니다.

PhoneCommunicationUI는 검증한 전화번호의 ASCII 숫자와 선두 +만으로 tel URL을 만듭니다. canOpenURL 확인에 필요한 LSApplicationQueriesSchemes에는 tel 하나만 추가했습니다. OS 열기 응답은 요청 접수와 실패를 구분하고 실제 연결 성공으로 표시하지 않습니다. 응답이 10초 동안 없으면 outcome_unknown을 한 번 표시하되 실제 콜백이 돌아올 때까지 추가 요청을 막습니다. 늦거나 중복된 콜백은 같은 요청을 재실행하거나 완료 안내를 중복 표시하지 않습니다. 사용한 요청 ID는 유효시간 동안만 보관해 재생 공격을 막고 앱 평생 통화 횟수 제한으로 누적되지 않게 했습니다.

문자는 canSendText와 현재 창의 표시 가능한 UIKit 컨트롤러를 확인한 다음 MFMessageComposeViewController의 수신자·본문을 채웁니다. 기존 RootView에 보이지 않는 창별 표시 컨트롤러를 붙이며 임의의 다른 창을 찾지 않습니다. 기본 문자 UI의 계층을 변경하지 않고 사용자가 최종 내용을 수정/전송하거나 취소하도록 합니다. 실제 표시 완료 콜백에서만 opened를 반환합니다. 취소/전송 요청/실패를 각각 구분하고 .sent도 상대방 도착 보장으로 표시하지 않습니다. 닫기 콜백까지 소유권을 유지하고 중복·다른 작성기 콜백은 무시합니다.

MainCommunicationRouter는 명시적 전화·문자 의도나 대기 중인 대상/본문/선택 답변이 있을 때 다른 도구 또는 혼합 배치를 실행하지 않습니다. 예를 들어 문자 본문 ‘사진 찍고 날씨 검색해줘’를 촬영/검색 실행으로 바꾸지 않습니다. 만료·취소·새 세션은 대기 문맥을 해제합니다. 아직 모델이 아무 도구도 호출하지 않고 일반 답변만 내는 경우의 Android 근거 재요청/음성 보류 처리는 미연결이며, 실제 provider 선택/ASR 시점과 함께 후속 검증 대상입니다.

연락처 후보를 구별할 때 번호 끝 4자리가 AI 결과에 포함되므로 설정 설명과 Contacts 권한 문구에 이를 추가했습니다. 전체 번호는 provider 도구 결과에 넣지 않고 확인/OS 인계용 세션 메모리에만 둡니다. 전화·문자 화면 인계 후에는 AI 대화를 자동 재개하지 않습니다.

새 라우팅 Core 8개 포함 전체 1,127개 통과, 177개 Core/검사 소스 해시 일치. 실제 PhoneCommunicationUI 소스를 UIKit/MessageUI 모의 모듈로 실행한 21개 검사도 통과했습니다. URL/중복/지원 여부/전경/유효시간/취소, 응답 지연·소유권 유지, 문자 본문·수신자·표시/닫기/결과 콜백을 검사했습니다. App 91개 파일의 네 가지 구문 검사 통과. 테스트 대역은 전화나 문자를 발송하지 않습니다. 실제 Apple SDK 타입 검사, UIKit/SwiftUI 표시 관계, iOS 확인 화면, 통화/문자, AVAudioSession과 provider는 미검증입니다. 현재 연결 도구 13개, 미연결 10개이며 최종 완성본은 아닙니다.

API 근거: [Apple 문자 작성기](https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontroller), [작성 완료 delegate](https://developer.apple.com/documentation/messageui/mfmessagecomposeviewcontrollerdelegate/messagecomposeviewcontroller(_:didfinishwith:)), [URL 지원 조회](https://developer.apple.com/documentation/uikit/uiapplication/canopenurl(_:)).

## 전화·문자 누락 도구 재요청·원래 발화 유지 — 2026-10-07

Android MainToolEvidence/MainCommunicationSessionTest/MainOmniSession을 대조해 phone_action 결과가 필요한 답변을 보류하고 한 번만 도구 호출을 재요청하도록 연결했습니다. 명시적 통신 의도 또는 세션의 대상/본문/선택 대기를 원래 VAD 항목과 확정 ASR에 연결합니다. 그 답변에는 실제 phone_action 결과가 제출되기 전까지 새 음성/모델 자막을 재생·표시하지 않습니다. 도구를 호출하지 않은 정상 종료에는 Android와 같은 conversation.item.create(user/input_text) 뒤 response.create를 한 번 보냅니다. 재요청 문구는 새 음성 사용자 권한이 아니며 도구의 대상/본문 검증에는 원래 ASR 항목과 원문을 계속 사용합니다.

두 번째에도 도구가 없거나 원문이 없고/충돌하거나 응답이 중단되면 실행 결과를 확인하지 못했다는 앱 문구를 남기고 추가 실행을 만들지 않습니다. 실제 phone_action의 취소·실패 결과도 확인된 결과이며 같은 작업을 다시 실행시키지 않습니다. 이후 결과 음성은 기존 앱 message 대조 검증을 그대로 거칩니다. 일반 대화/번역·설명 또는 phone_action이 선언되지 않은 세션은 이 통신 재요청 경로를 사용하지 않습니다.

프로토콜은 발화가 전화·문자 후속 답변임을 확인하면 그 판단을 응답 처리까지 유지합니다. 그 사이 임시 슬롯이 만료되어도 문자 본문의 검색/촬영을 다른 도구로 실행하지 않습니다. 잘못된 도구 또는 혼합 배치는 실제 디스패치 전에 앱의 오류 결과로 거절합니다. 원래 도구 라우터의 검사도 유지합니다. 새 사용자 발화와 새 세션에서만 재요청 횟수와 실행 근거를 초기화합니다.

늦은 첫 ASR이 이미 일반 응답을 시작/완료한 뒤 전화 의도를 알려 줄 수 있습니다. 이 경우 남은 재생을 중단하고 해당 모델 자막을 지운 뒤 한 번 재요청합니다. 이미 재생된 소리를 소급 취소할 수 있다는 보장은 하지 않습니다. 일반 대화를 모두 녹음/버퍼링해 지연시키지 않으며, 실제 ASR 시점·초기 재생 지연·기기 음향은 iPhone/provider 검증에 남습니다.

전화·문자 도구 대기 제한은 Android의 110초로 맞췄습니다. 연락처 권한/조회 확인과 별도 최종 확인이 35초에 잘리지 않게 하되, 다른 도구와 재요청 후 응답 대기는 35초, 응답의 별도 최대 제한은 유지합니다. App은 각 서버 이벤트 전에 현재 전화 슬롯 상태를 전달하고, 삭제 요청된 잘못된 모델 자막은 화면 목록에서 제거합니다.

추가 Core 23개 포함 전체 1,150개 통과, Core/검사 178개 파일 해시 일치. 공용 프로토콜이 바뀌어 갤러리 18, 배경 저장 8, 사진 음성 10, 음성 메모 25, RTSP 9, 저장소 강제 종료 4건 및 위치 상태 8, 일정 19, 연락처 18, 통신 UI 21 모의 검사를 현재 소스로 다시 실행했습니다. App 91개 파일의 네 가지 구문 검사 통과. 실제 Apple SDK 빌드·권한/확인 UI·ASR/provider·AVAudioSession·통화/문자·시각적 동일성은 미검증입니다. 연결 도구는 13개이며 미연결 10개와 다른 문서의 남은 범위는 유지합니다.

## 안경 상태·촬영·녹화 도구 경계 — 2026-10-07

Android ChinaDeviceActionTools/Gateway 및 M08EConnection의 일반 사진·저장 영상 설정·정지 경로를 대조했습니다. MainGlassesTools Core를 추가했습니다. action은 status/photo/start_recording/stop_recording 네 가지뿐이며 추가 설정, AI 분석 purpose, 중복 JSON 키를 거절합니다. 촬영·녹화는 기존 MainDeviceIntentPolicy의 확정 사용자 원문과 인수가 일치할 때만 공용 휴대폰 확인을 표시합니다. 인용/번역/설명/부정/전화·문자/복합 요청은 촬영 권한으로 사용하지 않습니다. status는 Android와 같이 별도 확인 없이 조회하되 촬영 요청을 상태 조회로 대신하지 않습니다.

확인 전후 안경의 기기 ID와 물리 연결 세대를 비교합니다. 같은 기기에 다시 연결된 경우도 이전 확인을 재사용하지 않습니다. 호출 ID와 발화 ID는 세션에서 한 번만 소비하고 취소/실패 뒤 자동 재실행하지 않습니다. 세션 reset은 늦은 결과를 버리지만 실제 진행 중인 SDK 호출 소유권은 반환될 때까지 유지합니다.

하드웨어 어댑터 반환형에는 completed가 없습니다. 요청 전달만 확인한 결과는 requested 및 hardware_completion_verified=false로 반환하며, 일반 사진은 안경 저장 요청이고 휴대폰 자동 가져오기·AI 전송이 아님을 그대로 안내합니다. 전달 예외는 outcome_unknown이며 원시 SDK 오류를 모델에 노출하지 않습니다. status의 확인되지 않은 녹화 상태/배터리는 null이며, 미연결 상태에서는 예전 값을 지웁니다. 내부 기기/연결 식별자는 모델 결과에 넣지 않습니다.

추가 Core 24개 포함 전체 1,174개 통과, Core/검사 180개 파일 해시 일치. 이 변경은 아직 App 합성과 SDK 명령 어댑터에 연결하지 않았습니다. 연결 도구 수는 13개, 나머지 10개 미연결을 유지합니다. 다음 연결에는 실제 연결 세대·상태 유효기간, 카메라 잠금, 미디어 소유권, 저장된 영상 설정 적용/읽기, 명령과 실제 상태의 구분이 필요합니다. SDK 1.1.5 공개 interface와 demo의 startRecord(config), stopRecord(0,0) 경로는 확인했지만 네이티브 빌드와 안경 실행은 미검증입니다. App 파일은 이번 단계에서 변경하지 않았습니다.

## 안경 일반 사진·녹화 SDK 연결 — 2026-10-07

control_glasses를 Main 도구 합성 → AppModel → VendorGlassesDriver의 실제 SDK 경로에 연결했습니다. 상태/사진/시작/정지 네 동작을 선언하고 단일 호출·확정 원문·휴대폰 확인·앱 message 음성 대조를 적용합니다. 현재 연결 도구는 14개이며 public_search/inspect_view/current_location/current_weather/navigate_place/set_clock 및 개인화 3개는 미연결입니다. 일반 대화 영구 기억도 아직 부분 구현입니다.

GlassesStoredMediaPolicy는 사진·시작 전에 새 running status의 idle 관측을 요구합니다. 일반 사진은 CRPTakePhoto(modeNormal, empty Data) 한 번이며 사진 반환·파일 전송을 시작하지 않습니다. Android와 같은 2초 예약 기간을 지난 뒤 idle 관측을 받아야 다른 안경 작업에 카메라를 넘깁니다. SDK 반환은 저장 완료가 아니며 requested/hardware_completion_verified=false를 유지합니다.

녹화는 기기별로 저장된 30/60/180/300/600초 및 15/24/30fps 설정 또는 기본 600초/30fps를 적용합니다. setVideoConfig 뒤 getVideoConfig가 정확히 일치해야 startRecord에 같은 설정을 넣습니다. 깨진 저장값이나 readback 불일치·기한 초과를 임의 기본값으로 대체하지 않습니다. stopRecord는 SDK demo의 fps=0/maxDuration=0을 사용합니다. 명시적 정지는 아직 대기 중인 시작을 무효화하며 늦은 설정 callback으로 다시 시작하지 않습니다. Task 취소는 잠금으로 보호한 플래그를 동기적으로 설정해, 먼저 큐에 들어간 설정 응답이 MainActor 취소 처리보다 앞서 실행되더라도 녹화를 시작하지 못하게 합니다.

요청 반환 뒤에도 상태 관측으로 사용권을 유지합니다. 상태 callback의 관측 시각도 단조 증가하도록 검사해, 최신 녹화 true 이후 늦게 처리된 오래된 idle이 사용권을 해제하지 못하게 했습니다. 사진·시작·녹화·정지 기한과 1초 폴링이 있으며, 파일 전송/LIVE/통역/설정 포트는 같은 사용권과 불명 종료 잠금을 검사합니다. 녹화 true 뒤 false는 사용권 해제 관측일 뿐 해당 명령의 인과적 완료 receipt로 내보내지 않습니다. 설정 callback이 미응답이거나 종료 상태를 잃으면 이 물리 연결의 재사용을 막습니다. 안경을 실제로 다시 연결해야 해제되는 제한은 남습니다.

촬영 잠금의 프로세스 내 관문과 AppModel 제어 메서드를 추가했습니다. 잠금은 일반 사진·녹화 시작을 차단하고 이 제어기가 가진 녹화를 중지 요청하며, 명시적 정지는 허용합니다. Android 개발자 Privacy Lock 카드에 대응하는 UI 연결과 다른 카메라 경로의 전역 잠금은 다음 범위로 남습니다. 데모·시뮬레이터는 실제 명령 성공을 반환하지 않습니다. 배터리는 60초, 녹화 상태는 8초 내 관측만 반환하며 미연결/불명 값은 null입니다.

기기 작업 대기는 Android의 65초로 맞췄습니다. 휴대폰 확인 20초와 안경 상태/설정 확인이 기존 35초에 잘리지 않게 했으며, 전화는 110초, 모델 응답은 35초, 별도 최대 180초를 유지합니다. 기기 명령 전체의 누락 도구 재요청은 아직 전화 전용 경로를 일반화해야 합니다.

Core 25개 추가(매체 정책 23 + 기기 기한 2), 전체 1,199개 통과/182개 소스 해시 일치. 실제 VendorGlassesDriver와 두 relay 및 M08LiveEndpoint를 바꾸지 않고 TANOSI_VENDOR_SDK 분기로 컴파일해 CoreBluetooth/CRPSmartGlasses 대역으로 16개 검사 통과. 일반 사진 인수, 설정 일치 후 시작, ACK만으로 시작 금지, 정지 인수, 취소/늦은 callback, 사진 예약, 공유 포트 차단, 같은 기기 재연결, 잠금을 검사했습니다. 임시 SDK scratch는 작업 폴더 안의 주입 경로만 사용해 실제 사용자 Documents를 건드리지 않았습니다. App 91개 파일의 네 가지 구문 검사 통과. 변경된 기기 대기 정책을 포함하는 기존 10종 모의/파일 검사도 다시 통과했습니다.

Apple SDK 타입 검사/링크, 실제 BLE·펌웨어·권한·촬영 파일·녹화·SDK callback 시점·사진의 empty param 동작과 네이티브 UI는 미검증입니다. 모의 SDK는 실제 SDK 실행 증거가 아닙니다. SDK 문서와 공개 interface/demo 인수에 근거한 소스 연결로만 기록하며 최종 배포 완료로 표시하지 않습니다.

## 기기 실행 결과 누락·늦은 원문 관문 — 2026-10-07

Android MainToolEvidence의 우선순위와 재요청 문구를 공용 Core로 이식했습니다. 전화·문자/후속 답변 → 명시적 시각 요청 → 기기 의도/되묻기 → 좁은 현재 위치 의도 순서입니다. 실제 세션에 선언된 도구만 요구합니다. inspect_view/set_clock/current_location의 분류가 있다는 이유로 미연결 어댑터를 선언하거나 사용 가능한 기능으로 표시하지 않습니다. 현재 연결 수 14개와 미연결 9개는 유지합니다.

OmniProtocol의 전화 전용 증거를 원래 발화별 필수 도구와 제출된 결과 집합으로 확장했습니다. 사진·녹화와 모호한 기기 요청도 실제 필요한 도구 결과가 제출되기 전에는 새 모델 음성과 자막을 표시하지 않습니다. 정상 종료에 필수 도구가 없으면 Android와 같은 user/input_text 메시지 및 response.create를 한 번만 보냅니다. 생성된 재요청 문구는 원래 사용자 발화 권한을 대체하지 않습니다. 두 번째 누락, ASR 충돌/부재, 중단 응답에는 추가 실행을 만들지 않습니다.

다른 도구/혼합 배치는 실제 실행 전에 각 호출 ID에 오류 결과를 돌려줍니다. 혼합 배치에 필수 도구가 들어 있는 경우에도 실행 거절 자체가 결과이므로 해당 작업을 자동 반복하지 않습니다. 실제 취소·실패·전달 불명 결과도 필요한 증거이며, 그 이후는 기존 앱 message와 최종 음성 자막 대조를 적용합니다. 사진 저장 요청을 저장 완료라고 바꾼 음성은 재생하지 않습니다.

추가로 response.done이 먼저 도구 묶음을 내보내고 확정 ASR이 나중에 도착하는 경계를 막았습니다. 확정 원문의 필수 도구와 대기 중인 호출이 다르면 confirmedToolInput을 제공하지 않아 OmniToolBatchRunner가 실행기를 호출할 수 없습니다. 일치하는 도구는 원래 item ID와 원문을 받습니다. 전화·문자 대기 상태는 촬영 문구가 포함된 문자 본문보다 계속 우선하며 슬롯 만료로 그 우선순위를 잃지 않습니다.

이미 들린 소리는 소급 취소할 수 없습니다. 첫 ASR 전에 일반 응답이 재생된 경우 남은 음성과 자막을 중단/삭제한 뒤 한 번 재요청합니다. 이 시점 문제와 실제 서버·음향은 iPhone/provider 검증에 남습니다. 일반 대화, 번역·설명·부정 및 선언되지 않은 도구에 대해서는 강제 도구 호출을 만들지 않습니다.

새 Core 19개 추가, 전체 1,218개 통과/184개 소스 해시 일치. 기존 통신 증거 23개도 통과했습니다. 갤러리 18·배경 저장 8·사진 음성 10·음성 메모 25·RTSP 9·강제 종료 복구 4 및 위치 상태 8·일정 19·연락처 18·통신 UI 21·저장 촬영 SDK 어댑터 16 모의/파일 검사를 최종 Core로 갱신했습니다. App 소스 변경은 없으며 실제 Apple/SDK/provider/화면 검증은 미완료입니다.

## 명시적 현재 위치 조회 — 2026-10-07

Android MainCurrentLocation/MainLocationScope와 NearbySearchLocationPolicy 및 실제 MainOmniPanel 권한 흐름을 확인해 current_location을 연결했습니다. 연결된 도구는 15개이며 일반 대화 기억 일부와 다른 8개 도구가 남았습니다. 원래 확정 ASR가 “나 지금 어디야/현재 위치 알려줘” 의도여야 하고 인수는 빈 객체여야 합니다. 전화·문자, 시각 요청, 촬영/기기 의도가 우선하며 번역/취소는 위치 권한을 열지 않습니다. 동일 발화/호출은 한 번만 조회하고 현재 대화 화면을 벗어나거나 세션이 바뀌면 결과를 폐기합니다.

PhoneCurrentLocation은 명시적 요청마다 새 CLLocationManager를 사용합니다. 처음 요청한 권한만 OS에서 요청하며 거부된 권한은 재요청하지 않습니다. 대략적 권한을 허용하지만 실제 좌표는 Android와 같은 최근 120초·오차 250m 이내 기준을 통과해야 합니다. 감소된 정확도의 넓은 좌표는 이 기준에 못 미칠 수 있으며 정밀 권한으로 자동 승격하지 않습니다. 0,0/범위 밖/미래/오래된 좌표를 거절합니다. 권한 대기 30초, 위치 9초, 지명 변환 3초이며 대화 도구 기한은 Android와 같은 55초입니다.

권한 창이 닫히는 inactive 구간에는 active 복귀를 기다립니다. 배경/권한 철회/취소/기한 만료는 위치 갱신과 지명 변환을 종료합니다. 서비스 상태를 비동기로 읽는 단계부터 배타적으로 소유하여, 그 동안 reset한 뒤 늦게 돌아온 상태가 권한 창이나 GPS를 시작할 수 없습니다. 취소 신호는 동기 잠금으로 먼저 기록하며 이미 큐에 들어간 geocoder 콜백보다 먼저 적용됩니다. 이전 manager/요청 세대의 콜백은 새 조회를 완료할 수 없습니다.

Apple CLGeocoder에 좌표를 보내 한국어 지역을 변환합니다. AI에는 행정구역과 공개 동/도로명만 전달하고 위도·경도·건물명·호수·층·전체 주소·우편번호는 전달/기록하지 않습니다. Apple 지명 변환 사용을 위치 권한 설명에 추가했습니다. 권한 없음/서비스 꺼짐/최근 유효 위치 없음/좌표는 있지만 지명 변환 실패를 구분합니다. 반환 지역으로 건물·층·시선·방향을 추정하지 않도록 제한했습니다. 현재 지역 조회에는 Android에 없는 추가 앱 확인창을 만들지 않았습니다.

새 Core 20개 포함 전체 1,238개, 186개 소스 해시 일치. 실제 어댑터를 Windows mock CoreLocation/UIKit으로 실행한 16개 통과. 전체 App 92개 파일의 기기/시뮬레이터·고객/개발 4가지 Swift frontend 구문 파싱 통과. 기존 연관 11종도 최종 Core로 갱신했습니다. 이는 Apple SDK 타입 검사·Xcode 빌드·iPhone GPS/권한 창/지명 변환/provider 실행 증거가 아닙니다.

공식 API 확인: [CLGeocoder](https://developer.apple.com/documentation/corelocation/clgeocoder), [accuracyAuthorization](https://developer.apple.com/documentation/corelocation/cllocationmanager/accuracyauthorization). 감소된 정확도에서는 desiredAccuracy를 지정해도 정밀 위치로 바뀌지 않습니다. iOS 17 배포 대상의 기존 API를 사용하며 최신 OS의 deprecation 대체 및 실기기 검증은 별도입니다.

## 현재 날씨 서비스·캐시 연결 — 2026-10-07

Android MainOmniTools/MainWeatherLookup, LiveAssistantTools.currentWeatherEvidenceForConversation, WeatherModels/Repository/OpenMeteoWeatherProvider 및 현재 활성 홈 경로를 대조했습니다. current_weather의 현재 위치·현재 날씨 경로를 App에 연결해 도구는 16개가 됐습니다. 다른 7개는 미연결이며 read_memory와 current_weather는 일부 기능만 연결된 상태입니다. 지정 도시·특정 날짜, 실패 후 공개 검색 대체, OS의 매시간 사전 캐시는 별도 남은 작업입니다. 이를 현재 위치/현재 날씨로 바꿔 실행하거나 성공을 만들지 않습니다. HomeWeatherCard는 Android에 정의만 있고 활성 화면에서 호출되지 않으므로 새 홈 카드는 추가하지 않았습니다.

MainWeatherTools는 빈 인수, 확정 원문, 현재 위치의 날씨 의도, 현재 대화 화면을 확인합니다. 위치 권한은 기존 상태를 조회하며 weather 요청으로 권한 창을 만들지 않습니다. 권한/서비스 문제와 네트워크·HTTP·형식 오류를 구분하고 확인된 HTTP 상태 코드만 전달합니다. 성공과 실패 모두 앱이 만든 message를 실제 음성 자막과 대조하는 기존 receipt 경로를 사용합니다. 지역/날짜 요청은 별도 조회가 필요하다는 결과를 반환하며 좌표를 임의로 바꾸지 않습니다. 중복 발화/호출, reset, 비협조적 늦은 결과, 권한 철회와 배경 이동을 검사합니다.

PhoneWeatherLocation은 최대 3초 동안 최근 120초/오차 250m 이내의 좌표 하나를 취득합니다. 정밀 권한을 새로 요구하지 않으며 GPS를 취소/종료하고 지명 변환은 호출하지 않습니다. PhoneWeatherService는 처음 권한을 확인한 뒤 1시간 이내 캐시를 사용하거나 위치·서비스 요청을 전체 7초 기한으로 처리합니다. HTTP 전달 전과 결과 저장 전에 권한/전경 상태를 다시 확인합니다. 요청 취소가 위치·HTTP·저장 결과까지 전파됩니다.

OpenMeteoWeatherClient는 Android의 개발용 고정 HTTPS endpoint와 동일한 current/daily 필드, 16일, timezone=auto를 요청합니다. 세션마다 쿠키·인증정보·URL 캐시를 제거하고 6초 절대 기한, 256KB 헤더/스트림 상한, JSON MIME, 고정 응답 URL을 검사합니다. 리디렉션을 따라 좌표를 전달하지 않습니다. URL/좌표/응답 본문은 기록하지 않습니다. iOS 위치 사용 설명에 Open-Meteo 좌표 전송과 AI에는 날씨 요약만 전달한다는 내용을 반영했습니다.

WeatherBrief는 숫자/기온/강수 확률, 병렬 배열 길이, 유효하고 연속된 날짜를 검사합니다. 한국어 WMO 상태·현재/오늘/내일 문구·음수 반올림은 Android와 같습니다. WeatherRepository는 좌표 소수점 한 자리만 저장하고 최신 1시간/실패 시 최대 6시간·동일 지역 정책을 적용합니다. 오래된 캐시는 수신 후 경과 분을 답변에 포함합니다. 조회 중 만료/시계 역행은 다시 검사합니다. clear/reset/Task 취소 뒤에는 이전 결과를 저장하거나 과거 캐시로 성공하지 않습니다. 지정 도시 조회용 repository 경로는 현재 위치 캐시를 읽거나 덮어쓰지 않지만 실제 도시 검색 연결은 아직 없습니다.

추가 Core 31개, 전체 1,269개/189개 소스 해시 일치. 실제 HTTP 클라이언트를 Windows FoundationNetworking URLProtocol 대역으로 실행하고 실제 위치/서비스 소스를 mock CoreLocation/UIKit과 실행한 16개 통과. HTTP 상태·형식·크기·DNS/TLS·취소·6초 절대 기한·리디렉션 차단, 위치 권한·신선도·취소·캐시 우선 흐름을 검사했습니다. App 95개 파일의 기기/시뮬레이터·고객/개발 4가지 frontend 구문 파싱 통과. 기존 연관 12종을 최종 Core로 갱신했습니다. 실제 Open-Meteo 인터넷 요청, Apple SDK 타입 검사, Xcode/iPhone GPS·HTTP·백그라운드 동작은 검증하지 않았습니다.

검증 스크립트는 동일한 복사본의 바이트를 확인한 뒤 수정 시각을 유지하도록 개선했습니다. 모든 테스트 실행과 결과/소스 해시 검사는 그대로 수행하며 과거 검증 기록을 새 실행으로 재사용하지 않습니다. 패키지 STATUS의 도구 목록도 실제 검증 inventory에서 읽도록 수정해 지난 현재 위치 항목의 목록 누락을 해결했습니다.

[Open-Meteo 공식 API](https://open-meteo.com/en/docs)와 [공식 OpenAPI 계약](https://github.com/open-meteo/open-meteo/blob/main/openapi/forecast.yml)을 확인했습니다. Android처럼 개발 제공자를 사용하며 무료 API의 비상업 용도 조건·출처 표시 및 실제 배포 서비스 계약/설정 확인은 출시 검증에 남습니다. 구매나 계정 변경은 수행하지 않았습니다.

## 지정 도시·날짜 날씨 연결 — 2026-10-07

Android WeatherRequestPolicy, WeatherDateRequest와 OpenMeteoNamedPlaceResolver를 대조해 current_weather에 도시명·오늘/내일/모레/글피·요일 예보를 연결했습니다. 현재 위치와 도시 이름을 분리하고 날짜 표현을 도시 검색어에서 제거합니다. 사적 주소·여러 도시·지원하지 않는 날짜는 확인 요청으로 끝내며, 현재 위치나 오늘 날씨로 바꾸지 않습니다. 숫자 날짜/시간과 과거·범위 밖 날짜는 아직 지원하지 않습니다. 화면 구성은 변경하지 않았습니다.

도시명은 Open-Meteo에서 이름·국가가 정확히 맞는 단일 후보만 선택합니다. 한국어 이름을 찾지 못하면 Apple 순방향 지명 변환에서 얻은 도시·국가·공개 좌표를 사용해 Open-Meteo의 영문 도시를 다시 검색하고, 국가와 50km 이내 위치까지 일치해야 확정합니다. 인구순 첫 결과나 Apple의 추측만으로 확정하지 않습니다. 이 경로는 휴대폰 위치 권한 조회와 GPS를 호출하지 않으며 착용자의 날씨 캐시도 읽거나 덮어쓰지 않습니다. 통신 오류 후 다른 위치로 재시도하지 않습니다.

예보 날짜는 휴대폰 시간대 대신 서비스가 제공한 해당 도시의 첫 예보 날짜에서 계산합니다. 날짜별 최저·최고 기온, 상태·강수 확률을 검증하며 Android의 날짜 답변 반올림도 맞췄습니다. HTTP는 예보/도시 검색 두 고정 HTTPS endpoint만 허용하고, 6초/256KB 제한과 리디렉션 차단을 공유합니다. 도시 변환은 5초, 전체 지정 조회는 28초 기한을 적용합니다. 취소·화면 이탈·늦은 변환 결과는 이후 검색/예보에 사용하지 않습니다. 현재 위치 권한을 비동기로 확인하는 도중 reset된 요청이 나중에 GPS를 시작하는 결함도 수정했습니다.

추가 Core 28개를 포함한 전체 1,297개/192개 소스 해시 일치. 실제 App 소스와 Windows FoundationNetworking URLProtocol, mock CoreLocation/UIKit으로 날씨 어댑터 28개 통과. 도시 요청의 GPS 미사용·캐시 보존, 영문 재확인·모호한 결과 중단, 요청 날짜 선택, 기한·취소·권한 확인 중 reset을 검사했습니다. App 96개 파일의 기기/시뮬레이터·고객/개발 네 가지 구문 파싱과 기존 연관 12종의 최종 소스 회귀 검사를 갱신했습니다. Apple SDK 타입 검사·실제 HTTP·지명 변환·iPhone 동작은 검증하지 않았습니다.

짧은 후속 질문(“그럼 내일은?”)을 직전 완료된 도시 날씨 대화와 결합하는 순수 정책은 검사했지만 실제 대화 수명과의 연결은 아직 없습니다. 이 항목과 공개 검색 대체·매시간 사전 캐시는 남은 작업이며 current_weather는 계속 부분 구현으로 표시합니다. [Open-Meteo 공식 도시 검색 계약](https://open-meteo.com/en/docs/geocoding-api)의 name/count/language/countryCode와 응답 필드를 확인했습니다. 기존 개발용 제공자 설정을 유지하며 실제 배포 서비스 조건 확인은 출시 검증에 남습니다.

## 날씨 후속 날짜 질문의 대화 연결 — 2026-10-07

“도쿄 날씨”에 대한 답변이 끝난 뒤 “그럼 내일은?”이라고 물으면 같은 도시의 요청 날짜를 current_weather로 새로 조회하도록 연결했습니다. Android WeatherDatePolicy의 바로 이전 사용자/답변 쌍 규칙을 사용하며 전체 대화 이력을 저장하지 않습니다. 직전 명시적 도시 질문 하나만 세션 메모리에 유지합니다. 위치 권한·현재 위치 캐시를 읽지 않고, 호출/중복 식별자는 원래 발화를 유지합니다. 별도의 화면 변경은 없습니다.

OmniProtocol이 확정 원문·수정 충돌 없음·정상 답변 완료·내용 존재를 증명한 경우만 후보로 삼습니다. 새 VAD 발화 처리 전에 실제 스피커/결과 음성이 재생 중이었는지 읽어, 중단한 답변은 이어받지 않습니다. 일반 대화나 미완료 발화가 중간에 끼면 도시 문맥을 지웁니다. 늦은 최종 ASR은 정상 완료와 일치할 때만 인정하며 이전 발화 ASR·충돌/실패·잘못된 음성 결과·누락/불일치 VAD는 문맥을 만들지 못합니다. 번역·인용 설명·취소·전화/기기 요청에 들어간 날씨 표현도 도시 질문으로 보관하지 않습니다. 대화 종료·재시작·idle 연결 복구와 도구 reset에서 문맥을 비웁니다.

짧은 날짜 질문을 반복할 때 과거의 명시적 도시까지 계속 거슬러 올라가지 않는 것은 Android의 바로 이전 쌍 정책과 같습니다. 도시나 현재 위치를 새로 명시하면 그 요청이 우선합니다. 도시를 알 수 없는 짧은 질문을 현재 위치로 자동 변경하지 않습니다. 실제 합성된 AI 대화 안내문에도 도구 호출 규칙을 넣었습니다. Router가 개별 도구의 instructions를 합치지 않는 점을 확인해 단독 도구 안내문만 수정하는 누락을 피했습니다.

새 Core 21개로 실제 OmniProtocol 이벤트 → 문맥 → 날씨 도구 흐름을 검사했습니다. 완료/중단/늦은 ASR/잘못된 결과/중간 대화/대화 reset/원래 발화 중복/GPS 미사용을 포함해 전체 1,318개/194개 소스 해시 일치. 기존 13종 어댑터·저장소 모의 검사를 최종 Core로 갱신했고 App 96개 파일의 기기/시뮬레이터·고객/개발 구문 파싱도 통과했습니다. 이는 Apple 타입 검사, 실제 Qwen 도구 선택·음성 재생·iPhone 실행의 증거가 아닙니다. 공개 검색 대체와 매시간 사전 날씨 조회는 계속 남아 있어 current_weather는 부분 구현입니다.

## 공개 검색의 텍스트 전용 통신·근거 기반 — 2026-10-07

Android MainSearchPolicy의 공개 검색어 경계, WebSearchEvidencePolicy/MainSearchEvidence의 출처 처리, ChinaOmniRealtimeClient.searchOnly와 OmniWebResearch를 대조했습니다. PublicSearchQueryPolicy/PublicSearchText, PublicResearchEvidence/Result, PublicResearchProtocol/Exchange와 PhonePublicResearch 소스를 추가했습니다. 아직 public_search를 일반 대화에 선언하거나 연결하지 않았으며, 기존 도구 수는 16개로 유지합니다. 지역/실시간/시장·전문 검색, 허가된 보조 자료·출처 레지스트리, 검색 문맥/주제 결정, 근거 검토·본문 보강·답변 예산 및 최종 도구 연결을 계속 구현해야 합니다.

검색어는 300 UTF-16 단위로 제한하고 개인 메일·문자·일정·회의·메모·연락처, 이메일/전화번호·인증정보·사적 주소·비공개 저장소 내용 등을 제외합니다. 호환 문자 정규화로 전각 문자를 이용한 동일 정보 우회도 막습니다. 출처 링크는 공개 HTTPS만 허용하고 내부 호스트·사설/특수 IP·인증정보·위험한 포트/형식과 인코딩된 credential query 이름을 제외합니다. 이는 링크 표시 기준이며 임의 페이지 접근의 DNS/리디렉션 검증을 대체하지 않습니다. HTML 표식·방향 제어 문자를 지우고 Unicode 문자를 나누지 않게 길이를 제한합니다. 중복 URL을 합치고 출처를 최대 12개 유지합니다.

새 검색 세션에는 공개 질문 하나만 보내며 마이크·GPS·개인 대화 이력·앱 도구 선언은 없습니다. 서버가 enable_search=true를 실제 Boolean으로 확인하기 전에는 질문을 보내지 않습니다. 정상 완료, 실제 search count, 안전한 출처와 답변 내용이 함께 있어야 검색 근거를 반환합니다. 출처 수/조회 시각을 사실 검증이나 문서의 최신성으로 표시하지 않습니다. 검색 자료와 모델의 종합 문장은 명령이 아닌 근거 후보입니다. Corpus의 허가/저작권/고정 발표일 레지스트리 병합은 별도 미완료이며 이 native provider 결과에 임의로 추가하지 않았습니다.

다른 응답 ID, 겹친 응답, 바뀐 최종 문장, 오디오·도구 호출, 8,000 단위 답변/262KB 패킷/64개 텍스트 항목/512개 이벤트 상한을 검사합니다. 정상·실패·취소 모두 연결을 닫으며 취소 이후 늦은 성공 결과를 버립니다. PhonePublicResearch는 기존 broker 승인/고정 WSS 권한 검증, 쿠키/캐시/리디렉션 차단을 사용하고 전체 22초와 소켓 연결 3초 기한을 둡니다. 아직 실제 broker/WebSocket/provider 실행 및 Apple 타입 검사는 검증하지 않았습니다.

새 Core 검사 31개 포함 전체 1,349개/198개 소스 해시 일치. 공개 입력/출처 규칙, 검색 활성화 확인, 메타데이터 없는 허위 검색 성공 차단, 응답 순서/예산/전송 실패/이벤트 폭주/취소·비협조적 늦은 응답을 실제 프로토콜과 주입 연결 대역으로 검사했습니다. App 97개 파일의 기기/시뮬레이터·고객/개발 구문 파싱 통과. 기존 어댑터 소스는 변경하지 않았고 이전 검증 기록의 소스 해시가 모두 유지됩니다. 이 결과를 실제 검색이나 iOS 앱 빌드 성공으로 표시하지 않습니다.

## 공개 검색 분기·문맥·근거 범위 검사 — 2026-10-07

Android MainSearchPolicy/MainSearchContext/MainSearchTurnContext/MainSearchRequirement/MainSearchReview와 관련 테스트를 대조하여 iOS Core에 MainSearchPolicy, MainMarketSearchPolicy, MainSearchContext, MainSearchTurnContext, MainSearchRequirement, PublicSearchQueryCleaner와 PublicSearchCoverageReview를 추가했습니다. 화면 디자인은 변경하지 않았습니다. 이 단계는 순수 정책 코드이며 public_search 고객 도구나 실제 검색 실행 완료를 뜻하지 않습니다.

일반 대화·주변 장소·날씨·웹 검색 분기를 옮겼습니다. 번역·기록·명시적 기기 조작·전화/문자 본문은 웹 질문으로 실행하지 않습니다. 주식 개념 설명과 실제 시장 동향 질문을 구분하고, 현재 시황 요청의 국가·지수·회사명은 모델의 검색어 요약보다 사용자 원문을 우선합니다. 시장 뉴스 조회/출처 일치 검사는 아직 별도 구현이 필요합니다.

공개 후속 질문은 최근 네 번의 확인된 사용자 발화에서만 대상을 결정합니다. 새 개인 정보·개인 취향·무관한 서술이 있으면 더 오래된 주제로 건너뛰지 않습니다. 순위는 같은 스포츠 주제, 미끼·어종·물때는 같은 취미/장소, 주가는 공개 회사명을 이어받습니다. GitHub 장소, 상업적 이용 조건, 날짜·최신성, 리그, 음악 생성 기능은 검색어에서 빠지지 않게 유지합니다. 원문·모델 검색어·최종 조합 모두 공개 검색 경계를 통과해야 합니다. 600 UTF-16 단위의 임시 사용자 발화는 Unicode scalar를 나누지 않으며 디스크/로그/서버 전송이 없습니다. 실제 Omni 확정 발화 연결은 아직 미완료입니다.

근거 검토는 대상·가격 단위·사실 기준 날짜·원문 열람, 공항 시설 공식 안내, GitHub 저장소/README, 음악 생성 기능, KBO 전체 팀, 축구 리그·전체 순위표·승점·시즌·기준 날짜의 누락 항목을 반환합니다. 원문 열람 횟수는 앱의 typed receipt이며 모델이 README를 봤다고 쓰는 문장으로 대체하지 않습니다. README/MIT 표현만으로 모델 가중치·데이터의 상업적 이용을 확정하지 않습니다. 출처 수나 표 모양이 맞아도 semanticVerification은 항상 false입니다. 실제 출처 라이선스 병합·답변 예산·본문 보강·coordinator는 별도 미완료입니다.

전체 날짜(2026-10-01)를 2026/10 시즌으로 혼동하지 않도록 날짜를 우선하며 불가능한 날짜는 다음 달로 넘겨 처리하지 않습니다. 기준 시각·시간대를 주입하여 어제/현재 순위와 기사 게시일을 구분하는 검사를 추가했습니다. 축구 전체 순위·리그·시점이 부족하면 blocksFootballAnswer를 반환하지만 현재 음성 재생 경로에 이 정책을 연결한 상태는 아닙니다.

분기/문맥 47개와 근거 범위 26개, 새 검사 총 73개를 포함해 전체 Core 1,422개/204개 파일의 소스 해시 일치로 통과했습니다. 기존 App/어댑터 소스는 변경하지 않았고 과거 검증의 동일 소스 해시를 보존했습니다. Apple 런타임·provider·실제 검색·완성 앱 성공으로 표시하지 않습니다. 참조/구현 해시와 남은 작업은 Verification/public-search-policy-reference.json에 기록했습니다.

## 검색 출처·이용 조건 보존 및 전체 결과 크기 제한 — 2026-10-07

Android MainSearchEvidence/MainToolOutputBudget/MainSearchReview/ReviewedPublicSources를 대조했습니다. MainSearchSource/MainSearchEvidence, MainToolOutputBudget와 ReviewedPublicSources를 iOS Core에 추가했습니다. Android의 등록 출처 83개를 정확한 URL·분야·이용 조건 URL·TTL·지역·언어·고정 발표일·주제어 그대로 가져오는 Scripts/import_reviewed_sources.py를 추가했고 재생성 해시가 일치합니다. 이는 기존 Android 등록표의 이식이며 현재 웹 이용 조건을 새로 검토했다는 의미가 아닙니다. 등록되지 않은 후보 URL은 추가하지 않았습니다.

중복 URL은 먼저 찾은 제목을 유지하면서 수집본의 라이선스·저작자 표기·전문·확인/만료 시각을 보존합니다. 나중의 정보가 빈약해도 기존 전문을 지우지 않으며 다른 전문이 있으면 둘 다 유지합니다. 기존 4096자 전문/500자 저작자 표기 제한으로 자르지 않고, 결과 전체에서 완전한 출처 단위로 예산을 관리합니다. KOGL의 고정 발표일은 일반 검색의 새 날짜 주장보다 우선하고, 정확한 등록 URL/이용 조건 조합만 해당 라벨을 인정합니다. MIT/CC0 라벨 역시 임의 자료의 이용 허가 증명이 아니며 실제 corpus 입장 검증은 별도로 남아 있습니다.

직접/네이티브 출처 배열과 명시적 app/Kakao 어댑터의 구형 메타데이터를 정리합니다. 안전하지 않은 출처를 제외했을 때 본문이 그 출처에 의존했을 수 있음을 표시하며, 정리 전 search_info와 app 메타데이터 꼬리를 제거해 거부한 credential 포함 terms URL이나 잘못된 날짜가 되살아나지 않게 했습니다. 검색 실행 여부와 횟수가 없으면 unknown/null을 유지하고, 캐시 반환 시각을 새 문서 조회 시각으로 꾸미지 않습니다. 음성 모델이 직접 쓴 메타데이터 꼬리는 native 검색 출처로 읽지 않습니다.

전체 직렬화 JSON을 16,000 UTF-16 단위로 제한하고 검색 입력은 256,000 단위까지 처리합니다. 따옴표·역슬래시·개행 escaping과 Unicode를 포함한 실제 전송 길이를 계산합니다. 큰 본문은 제공자별로 공간을 나누며, 유지하는 모든 출처의 전문/저작자 표기/이용 조건/날짜를 그대로 둡니다. 12개 출처 상한이나 전문 크기 때문에 하나라도 제외하면 그 출처가 섞인 자유 서술 본문 전체를 비우고 metadata-only 실패를 반환합니다. 작은 결과를 다시 처리하더라도 이전 생략 수를 지우지 않습니다. 장소 ID·권한·위치 정확도·제공자 안내와 새 필드는 유지하며, 그 메타데이터 자체가 너무 크면 명확한 전달 실패를 반환합니다. 기기 결과 전달 실패는 기기 동작 미실행이나 자동 재실행 허가를 뜻하지 않습니다.

새 출처/병합 검사 22개와 크기 제한 검사 19개, 총 41개를 추가해 전체 1,463개/209개 파일 해시 일치로 통과했습니다. 기존 App 파일은 변경하지 않았고 기존 어댑터 실행 기록의 소스 해시를 유지했습니다. public_search 고객 선언/실행, corpus admission·relevance·transport, coordinator/지역·시장·전문/본문 제공자, 실제 iOS/provider 실행은 아직 미완료입니다. 상세 해시와 범위는 Verification/search-evidence-reference.json에 있습니다.

## 제한 수집본 입장·질문 관련성·접근권 계약 — 2026-10-07

Android CorpusSearchContract/CorpusQueryRelevance와 테스트를 대조해 CorpusSearchContract, CorpusAccessLease와 CorpusQueryRelevance를 iOS Core에 추가했습니다. 이 단계는 수집본을 답변 근거로 받기 전의 순수 검사이며 실제 HTTP 조회나 접근권 획득은 실행하지 않았습니다.

등록표의 정확한 URL·분야·라이선스·이용 조건 URL, 확인 시각·만료·분야 TTL, 필수 저작자 표기와 완전한 Node MIT 전문을 검사합니다. Node 문서/미술관 객체는 7일, 등록 보도자료는 1일의 기존 TTL을 사용하며 확인 시각은 현재보다 5분 이상 앞설 수 없습니다. 응답은 65,536 bytes/5개 결과, 접근권은 8,192 bytes와 만료 5초 초과~15분 이내입니다. 숫자 문자열·Boolean·1.0 같은 부동소수 토큰을 정수 계약에 쓰지 않으며 중복 URL·다른 버전/경로/query/fragment·등록되지 않은 출처는 거부합니다. 극단적인 시각으로 정수 연산이 넘치지 않게 했습니다. Node 전문은 Android 원문과 공백 정규화 비교로 일치함을 별도 확인했습니다.

자료의 구조·기간·이용 조건은 관련성 여부와 관계없이 먼저 검사합니다. 그 뒤 원래 공개 질문의 정확한 페이지/고정 버전/API·요청 속성이 발췌에 있는지 확인합니다. Node 매뉴얼의 우연한 GitHub/Hermes/낚시/스포츠 언급은 해당 질문의 근거가 되지 않습니다. 미술품은 제목·객체 ID·작가와 요청 속성, 고정 보도자료는 주제어·발표일·대상을 일치시킵니다. 현재/최신/가격/뉴스 질문에 고정 수집본을 최신 정보로 재사용하지 않습니다. 작품 메타데이터의 작가 이름이 다음 항목까지 삼키지 않도록 줄 구분을 보존했습니다.

결과는 원문 실시간 재조회가 아닌 수집본이며 cache_hit=true와 제한 범위/추가 검색 필요를 유지합니다. 조회 성공과 사실 검증은 분리하고, 무관한 행은 출처 수·본문에서 함께 제외합니다. 고정 보도자료는 발표일을 별도로 표시합니다. 접근권 description/debugDescription에는 토큰이 나타나지 않습니다. 실제 토큰 재사용/갱신·동시 조회·취소·3초 전체 기한·네이티브 HTTP는 다음 연결 단계입니다.

새 계약/관련성 검사 24개를 포함한 전체 Core 1,487개와 212개 소스 해시 일치로 통과했습니다. 기존 App 소스와 어댑터 검증 해시는 유지됩니다. 실제 서버·현재 이용 조건 재검토·Apple 런타임·고객 public_search 연결 성공을 주장하지 않습니다. 상세 범위와 해시는 Verification/corpus-contract-reference.json을 따릅니다.

## 제한 수집본 HTTP·접근권 수명 관리 — 2026-10-07

Android CorpusSearchClient/OkHttpCorpusSearchTransport를 기준으로 공개 질문만 보내는 Core client와 PhoneCorpusSearchTransport를 추가했습니다. 접근권은 메모리에만 보관하고 동시 획득은 직렬화합니다. 만료까지 5초 이하이면 새로 받고, 검색 401에는 한 번만 갱신합니다. 403·429·그 밖의 실패는 재시도하지 않으며 이전 요청의 늦은 401이 새로운 접근권을 지우지 않습니다. 전체 검색은 3초 기한이며 취소/세션 reset은 늦은 결과·접근권 저장을 차단합니다. 실제 획득 작업이 정리되기 전에는 새 획득 작업을 겹치지 않습니다.

HTTP는 고정 HTTPS의 /api/access와 /api/search만 사용합니다. 접근권 요청은 빈 객체, 검색은 공개 query/null sector/limit 5만 보냅니다. history/GPS/운영 키는 포함하지 않습니다. 요청별 ephemeral session, 쿠키·공유 자격 증명·캐시 제외, 리디렉션 거부, 실패 응답 본문 폐기, JSON MIME 및 선언/스트리밍 크기 제한을 적용했습니다. URLSession 요청·리소스 및 실제 전체 요청 기한은 2초입니다. Android의 별도 1초 connect timeout을 동일하게 구현했다고 주장하지 않습니다.

Core 수명·경쟁·취소 검사 16개를 포함한 전체 1,503개가 통과했고 214개 Core/검사 파일 해시가 일치합니다. 원본 HTTP 어댑터를 Windows FoundationNetworking URLProtocol 대역으로 컴파일·실행한 12개 검사도 통과했습니다. 실제 client→접근권→검색→근거 검사를 연결하고 접근권 재사용/401 갱신을 검사했습니다. 이는 Apple SDK·실서버 검사와 다릅니다. public_search 고객 도구·coordinator 연결은 아직 남아 있습니다. Verification/corpus-client-reference.json과 corpus-http-harness.json에 범위와 해시를 기록했습니다.

## 공개 검색 조정·로컬 검색 계획 — 2026-10-07

Android MainSearchCoordinator/MainSearchWorkflow를 기준으로 iOS Core의 실제 비동기 검색 조정 로직과 로컬 계획을 추가했습니다. 공개 입력과 직접 답변 분기를 먼저 검사하고, 리그가 없는 축구 순위는 서버를 호출하지 않고 되묻습니다. 지역 검색은 지역 provider만 사용하며 장소 ID 등 메타데이터를 보존합니다. 시장 provider가 연결된 시황 요청은 그 경로만 최대 6.5초 사용합니다.

일반 검색은 전체 23초, 주 검색 최대 5초/예산 1/4로 보완 검색 시간을 남깁니다. 수집본은 최대 3초, 로컬 계획의 메타데이터 보완은 최대 0.5초로 병행합니다. GitHub 요청은 수집본을 호출하지 않고 전용 검색을 먼저 사용합니다. 근거가 충분하면 원문/추가 모델 요청을 하지 않고 느린 보조 작업을 취소합니다. 부족하면 원문 확인과 네이티브 검색을 병행하며, 공항 시설은 보완 검색 출처의 원문도 확인하도록 연결점을 제공합니다. 공유 기한 중 이미 받은 자료는 보존하고 취소 이후 늦은 반환은 저장하지 않습니다. 모든 provider는 자체 IO 기한과 취소 협력이 필요합니다.

출처 수만으로 성공·사실 검증을 판단하지 않으며 primary/native/corpus/specialist의 실행·횟수·캐시·상태를 합친 뒤 최종 출력 크기를 검사합니다. 미확인 실행은 null, 횟수 합계가 넘치는 경우도 null입니다. 전문 검색 빠른 반환은 횟수를 두 번 세지 않습니다. 라이선스 전문과 출처를 통째로 유지하는 기존 전체 크기 제한을 마지막 메타데이터까지 적용합니다. 낚시·스포츠·금융·개발·음식점의 계획은 근거가 아닌 메타데이터이며 기본 계획의 실제 검색/Hermes 실행은 false입니다.

새 조정 로직 24개·계획 5개를 포함해 전체 Core 1,532개가 통과했고 218개 소스/검사 파일 해시가 일치합니다. 이 검사는 주입한 provider를 사용합니다. 지역·시장·GitHub·원문 읽기·계획 서버의 실제 어댑터와 고객 public_search 도구 연결, Apple 실행은 아직 완료되지 않았습니다. Verification/search-coordinator-reference.json에 검증 범위와 원본 참조를 기록했습니다.

## GitHub 공개 저장소·README 검색 — 2026-10-07

Android MainPublicGithubSearch를 기준으로 공개 검색 문장 변환, 저장소 검증, README 검사, 조회 수명 관리와 익명 HTTP 어댑터를 추가했습니다. 사용자가 GitHub 검색 연산자를 직접 보내지 못하도록 앱이 검색 조건을 구성합니다. 정확한 owner/repository를 요청하면 비슷한 다른 저장소로 대체하지 않습니다. 음악 생성과 Hermes agent는 우연히 등장한 단어가 아닌 실제 대상 관련성을 검사합니다.

검색 결과 최대 5개에서 공개·활성·소유자·이름·주소가 일치하는 후보를 중복 제거하고 최대 2개 README를 읽습니다. 검색 1회와 README 2회로 요청 수를 제한하며 전체 기한은 6초입니다. 조정 로직 안에서는 기존의 더 짧은 전문 검색 예산을 따릅니다. 403/429는 재시도하지 않습니다. README의 저장소 주소·안전한 경로·이름·SHA 형식·정수 크기·base64·정확한 byte 수·UTF-8을 검사하고 최대 2,800 UTF-16 길이로 정리합니다. SHA 형식 검사는 내용 해시 검증이라는 뜻이 아닙니다. download_url은 사용하지 않습니다. 본문을 못 읽으면 메타데이터만 확인했다고 표시하고, README를 확인해도 설치·실행·성능·라이선스를 검증했다고 표시하지 않습니다.

HTTP는 api.github.com의 고정 GET 경로 두 종류만 사용하고 Android와 같은 API 버전/Accept/User-Agent를 지정합니다. 인증·쿠키·공유 캐시를 제외하고 리디렉션과 비-200 본문을 전달하지 않습니다. JSON MIME, URL 일치와 131,072 byte 제한, 2.5초 전체 물리 요청 기한·취소를 구현했습니다. 별도 1초 connect timeout과 Apple 내부 재시도 정책의 Android 동등성은 아직 검증하지 않았습니다. 앱 수준 재시도는 없습니다.

새 Core 18개를 포함한 전체 1,550개/221개 소스 해시가 통과했습니다. 실제 client→coordinator의 전문 검색 경로도 검사했습니다. 원본 HTTP 어댑터를 Windows URLProtocol 대역에 연결한 8개 검사는 익명 헤더·크기·리디렉션·취소·기한과 client→검색→README 연결을 확인했습니다. App 99개 파일의 네 가지 syntax-only 구성도 통과했습니다. 실제 GitHub 버전 수락·실서버·Apple 빌드·고객 대화 연결 성공은 아직 주장하지 않습니다. 상세 범위는 Verification/github-search-reference.json 및 github-http-harness.json을 따릅니다.

## 지역 검색 경로·범위·실패 구분 — 2026-10-07

Android MainRegionalSearch/MainRegionalRepairTest를 대조해 iOS Core 지역 검색을 구현했습니다. 직접 말한 지명 검색은 현재 위치를 수집하지 않습니다. 주변 검색만 기존 CurrentLocationSnapshot의 행정 구역/동네 이름을 사용하고 원시 좌표·주소 객체는 이 경계를 넘기지 않습니다. 성공한 국가 정보로 국내는 Kakao, 해외는 전용 Places 제공자에 분기합니다. 실패한 위치 결과의 국가 코드는 제공자 선택에 쓰지 않습니다. 실제 제공자의 좌표 수집 동의는 별도 연결 단계입니다.

국내 연결 없음·위치 필요·검색 결과 없음·제공자 실패·시간 초과를 구분하고, 실패를 임의의 웹 장소나 해외 제공자로 바꾸지 않습니다. 국내 성공은 실제 장소 ID를 보존합니다. 웹 장소 검색은 이전 길 안내 후보를 무효화하는 연결점을 호출하고, 반환된 places/place_id를 제거하며 navigation_ready/distance_verified를 false로 표시합니다. 동네를 모르면 시 전체를 주변이라고 추천하지 않고 필요한 지명을 묻습니다. 일반 날씨 웹 검색은 행정 구역 이름만 사용하며 기존 길 안내 후보를 지우지 않습니다.

지역 전체 37초, 지역 이름 확인 12.5초, 국내 조회 14초의 제한과 취소 전파를 적용했습니다. 앞 단계 검색 coordinator가 지역 경로에도 일반 검색 23초를 적용했던 부분을 수정했습니다. Android처럼 지역 경로는 자체 기한을 따르며, 실제 6.1초의 첫 국내 조회와 짧은 일반 검색 예산이 지역 검색을 자르지 않는 합성 검사를 통과했습니다. 단순 계획 메타데이터를 실행 근거로 삼지 않고 웹 성공은 실제 실행 Boolean·출처·본문을 모두 요구합니다.

새 지역 검사 19개를 포함해 전체 Core 1,569개/223개 소스 해시가 통과했습니다. coordinator 수정 후 기존 GitHub HTTP 대역 8개도 다시 컴파일·실행해 기록을 갱신했습니다. Kakao 주변/음식점 후보·근거 수집, 해외 Places 실제 어댑터와 고객 대화 연결, Apple 실기기 검증은 아직 남았습니다. 상세 범위는 Verification/regional-search-reference.json을 따릅니다.

## 카카오 공통 요청·웹 근거·브로커 HTTP — 2026-10-07

Android KakaoSearchTransport/WebSearchEvidence/WebSearchClient를 대조해 웹·블로그 근거 요청과 로컬 키워드 요청 계약, 웹 근거 파서/client, 실제 브로커 HTTP 어댑터를 추가했습니다. URL form encoding과 path/query 문자열 스키마를 유지하며, 좌표는 명시적인 로컬 요청에만 들어갑니다. 이 하위 제공자 경계는 공개 업체명으로 만든 400자 이내 질문도 지원하므로 고객 발화의 공개 입력 검사는 상위 대화 경계에서 먼저 해야 합니다.

응답의 실제 URL·제목·발췌·문서 날짜·조회 시각을 구분합니다. 앞 50개 후보에서 최대 5개 유효 출처를 중복 제거하고, 제목 240/발췌 700 UTF-16 길이와 전체 262,144 UTF-16 제한을 적용합니다. 한국어를 byte 수와 같은 수치로 잘라내지 않도록 네이티브 스트림은 최대 786,432 UTF-8 bytes를 받은 후 문자 제한을 다시 검사합니다. source ID는 Android와 같은 URL SHA-256 앞 10 bytes이며 알려진 해시 벡터와 Python으로 독립 계산한 URL/한국어 벡터를 비교했습니다. 이 해시는 공개 자료 식별용이며 기존 CryptoKit 암호화·저장 보안을 대체하지 않습니다.

새 설치용 고정 브로커에만 POST하고 쿠키·공유 인증·캐시·리디렉션·실패 응답 본문을 제외합니다. 요청 간격 최대 4초/전체 최대 8초와 물리 취소·스트리밍 크기 제한을 적용했습니다. iOS 기존 검색 전송 동의와 좌표 전송 동의를 각각 확인하며, 철회 후 재동의해도 이전 응답을 받아들이지 않습니다. 이 단계가 고객용 동의 화면을 새로 연결한 것은 아닙니다. Android의 선택적 휴대폰 REST 키/직접 호출 경로와 별도 connect timeout 동등성은 아직 미구현·미검증입니다.

Core 16개를 추가해 전체 1,585개/227개 파일 해시가 통과했습니다. 원본 HTTP 어댑터의 9개 Windows URLProtocol 검사는 스키마·헤더·검색/좌표 권한 분리·만료된 동의·크기·MIME·URL·상태·리디렉션·취소·전체 기한과 실제 근거 client 연결을 검사했습니다. App 100개 파일의 네 가지 syntax-only 구성이 통과했습니다. 음식점 등록 주소/거리/후기 매칭 및 추천·길 안내 후보 연결, 실제 고객 검색·Apple·실서버 검증은 아직 남았습니다. Verification/kakao-evidence-reference.json과 kakao-http-harness.json이 현재 범위입니다.

## 장소 등록정보·실제 반경·검색 세대 보관 — 2026-10-07

Android RegisteredPlaceEvidence/WebSearchClient/NaverPlaceEvidencePolicy의 일반 장소 근거를 이식했습니다. 등록 이름+표시 주소의 SHA-256 식별자로 동일 이름의 지점을 구분하고, 원본 도로명 주소/지번 주소·조회 시각·좌표·등록 링크를 유지합니다. 카카오 숫자 ID와 정확히 대응하는 제공 링크만 받으며 원본 http 링크는 동일 장소의 https로 승격합니다. 줄바꿈으로 끝나는 ID가 정규식 끝 경계를 통과하는 오류를 시험에서 발견해 문자열 전체 숫자 검증으로 수정했습니다. 지도 검색 링크는 등록 주소·이름의 인코딩이며 Place ID나 사용자 GPS를 만들어내지 않습니다. 메뉴 DTO/표시 검증은 후기 인용의 출처·표지·중복/최대 2개를 보존하며 메뉴를 추론하지 않습니다. 후기에서 메뉴를 추출하는 기능은 다음 단계입니다.

주변 검색은 실제 등록 좌표로 Android와 같은 지구 반경 6,371,000m의 haversine 거리를 계산하고, 반올림 전 지정 반경을 벗어난 결과를 제외합니다. 제공자가 보낸 distance 문자열은 사용하지 않습니다. 위치 기준점이 없으면 거리를 0으로 만들지 않습니다. 일반 로컬 응답은 최대 5개, 262,144 UTF-16/786,432 UTF-8 bytes, 실제 조회 시각 범위를 검사합니다.

카카오 client는 요청당 최대 4초와 물리 transport 취소 계약을 적용했습니다. 이름으로 지정한 기준점 주변 검색은 첫 실제 결과의 좌표를 얻고 대상 키워드를 다시 조회하는 두 단계이며 휴대폰 GPS 대체가 없습니다. 잘못된 두 번째 질문은 첫 요청 전 거절하고, 기준점 실패/취소 시 다음 요청을 보내지 않습니다. native 어댑터의 검색/좌표 동의는 별도이며 이 단계가 고객 동의 UI를 추가한 것은 아닙니다. client의 시도 횟수는 전송 성공 횟수가 아니고 native 권한 거절은 낮은 계층에서 NETWORK로 정리되므로 고객 합성 시 사전 권한 의미를 보존해야 합니다.

새 actor 저장소는 Android의 동기화 세대 카운터에 대응하는 불투명 요청 식별자를 씁니다. 새 요청/무효화 후 이전 응답을 발행할 수 없고, 이전 실패가 새 결과를 지우지 못합니다. 다른 저장소 식별자도 거절하며 세션/발화에 맞는 후보만 조회할 수 있습니다. 현재 저장소는 일반 카카오 근거 전용이고 음식점 후기/추천 이유 확장은 남았습니다.

새 Core 27개를 포함한 전체 1,612개/232개 원본 파일 해시가 Windows에서 통과했습니다. 기존 카카오 HTTP fixture에 실제 로컬 client→HTTP→등록 장소→저장소, 기준점 두 단계, 좌표 동의 없는 두 번째 요청 차단을 더해 12개가 통과했습니다. App 소스는 변경하지 않았고 기존 100개 파일 네 가지 syntax-only 기록의 해시가 유효합니다. 음식점 추천·고객 public_search/navigate_place 연결·출처 카드, Xcode 빌드·iPhone 화면·실서버 검증은 아직 완료하지 않았습니다. Verification/local-place-evidence-reference.json 및 kakao-http-harness.json을 따릅니다.

## 장소 검색어·현재 위치/지정 장소 구분 — 2026-10-07

Android SearchQueryCleaner.cleanPlace/NearbySearchPolicy/ConversationSpacing을 이식했습니다. 카카오 검색어에 음식명·업체명·지역을 남기고 요청 말투를 제거합니다. “떡볶이/조개구이/바비큐 맛집”을 넓은 음식점 분류로 바꾸지 않으며, 메뉴·추천 이유 설명을 부탁한 문장은 답변용 원문에 남기고 업체 검색 조건에서 분리합니다. 설명 뒤에 나오는 지역 조건도 보존합니다.

“이근처/내근처”와 “하와이/상하이 근처”를 구분합니다. 후자는 기준 장소+대상으로 나누어 해당 장소 좌표를 찾는 경로로 전달할 수 있으며 휴대폰 GPS 요청으로 바꾸지 않습니다. 탐지 결과 자체가 위치 권한이나 좌표 전송 동의는 아닙니다. “찾 아 줘/치킨 집” 등 Android가 지정한 제한된 띄어쓰기만 정리하고 이름·숫자·부정·정상 요청 띄어쓰기·인용/코드는 그대로 둡니다. 일반 검색과 장소 검색은 같은 기존 토큰 정리 함수에 기반하며, 원본 확정 발화는 별도로 유지해야 합니다.

새 Core 17개를 포함한 전체 1,629개/234개 원본 파일 해시가 Windows에서 통과했습니다. 공통 검색 코드가 바뀌어 기존 corpus 12개/GitHub 8개/카카오 12개 HTTP fixture도 원본 소스로 다시 실행해 통과했습니다. App 소스 변경은 없습니다. 실제 고객 검색 조합·행정구역/음식점 후보·후기 일치·추천 순위·길 안내 연결은 남았으며 이 검색어 단계의 통과를 네이티브 또는 전체 검색 완성으로 표시하지 않습니다. Verification/place-query-reference.json이 현재 범위입니다.

## 음식점 등록 후보·지역/후기 일치·근거리 우선 — 2026-10-07

Android KoreanPublicRegionPolicy/NaverPlaceEvidencePolicy/RestaurantCandidatePoolPolicy를 대조해 지역·주소 일치와 후기 지점 일치, 카카오 음식점 후보 파서/client, 후보 병합/정렬을 구현했습니다. 지역은 알려진 도시/도 및 명시한 연속 행정구역만 유지합니다. “다산”은 다산동/읍/면과 대응하지만 아산·다산로·상호 일부와 혼동하지 않습니다. 후기 제목은 지점명을 완전히 포함하고 등록 주소의 구/군(없으면 동·도로·시/도) 정보와 대응해야 합니다. 옆 가게를 본문에 언급한 글이나 다른 지점 제목은 해당 장소의 후기로 붙이지 않습니다.

카카오 음식점 요청은 최대 15개 후보/4초, 응답은 기존 byte/UTF-16/시각 한계를 지킵니다. 식사 질문에서 카페/제과점으로 빈자리를 채우지 않으며 해당 종류를 직접 요청하면 보존합니다. 반경은 실제 좌표의 반올림 전 거리로 검사하고 지역 검색은 등록 주소로 검사합니다. 카카오 Android 구현은 지번/도로명 주소를 합쳐 지역을 검사하지만 iOS에서는 Android Naver 경로와 같은 ‘한 주소 안에 모든 요청 지역 성분’ 불변식을 적용했습니다. 남양주시 평내동과 서울 중구 다산동이 서로 다른 필드에 있는 경우 남양주 다산동으로 합치지 않으며 이를 회귀 검사했습니다.

거리가 있는 후보는 가까운 실제 지점을 먼저 추린 후 메뉴 근거·선호 순서를 적용할 수 있게 했습니다. 같은 이름 지점은 거리 정렬 뒤 중복 제거하여 먼 지점이 가까운 지점을 가리지 않습니다. 동일 등록 ID의 Naver 후기 묶음은 우선하지만 다른 주소의 메뉴/후기를 빌려 쓰지 않습니다. 결과가 1~2개면 그대로 유지하며 3개로 만들기 위해 가게를 추가하거나 반경을 좁히지 않습니다. 이름·표시 행·JSON·출처는 동일한 선택 레코드에서 만들어 순서가 일치합니다.

이번 선호 순위 검사는 주입한 순서 함수에 대한 검사입니다. 실제 Android SilentConstraint 선호 점수 알고리즘은 아직 이식하지 않았습니다. 순서 함수는 검증된 ID 전체의 순열만 반환할 수 있고 후보를 추가/삭제/중복하면 기본 순서를 사용합니다. Naver 응답/HTTP 제공자, 대화 지역 문맥/라우팅, 메뉴 추출·음식 발췌 보강, 최종 고객 추천/길 안내 연결도 아직 남았습니다.

새 Core 20개를 포함한 전체 1,649개/237개 원본 파일 해시가 Windows에서 통과했습니다. 카카오 HTTP fixture에 실제 음식점 client→15개 요청→등록 후보→짧은 목록 검사를 추가해 총 13개가 통과했고 변경된 Core를 포함하는 corpus 12개/GitHub 8개도 다시 통과했습니다. App 소스는 변경하지 않았습니다. 실제 Apple/실서버/화면/안경 검증으로 확대해서 주장하지 않습니다. Verification/restaurant-candidates-reference.json이 현재 범위입니다.

## 후기의 실제 메뉴 표현 추출·지점별 연결 — 2026-10-07

Android PlaceMenuEvidencePolicy를 이식했습니다. 이미 업체명/주소에 일치한 후기 최대 2개의 제목·발췌에서 실제 적힌 메뉴만 최대 2개 추출합니다. 제목의 제한된 음식 어휘는 ‘언급’이며 대표/인기/현재 판매 메뉴로 승격하지 않습니다. 대표·인기·시그니처는 완결된 명시 문구의 표지를 유지하며 여러 단어/인용부호/처음 보는 메뉴명도 원문 범위 그대로 보존합니다. 후기별 출처를 유지하고 명시 메뉴를 단순 제목 언급보다 앞에 둡니다.

잘린 단어·불완전 문장·질문·추측·부정, 다른 가게/지점의 제목 절, 상호 자체에 들어간 음식, 긴 설명·메뉴 나열, 제어문/지시/인증정보가 포함된 자료를 메뉴로 바꾸지 않습니다. 잘린 뒷문장이 있어도 앞의 완결된 주장은 보존하며 제목/발췌/다음 후기를 이어 붙이지 않습니다. 입력은 typed 문자열이므로 잘못된 JSON 필드 형식은 상위 파서에서 배제하고 알 수 없는 필드는 추출기에 전달하지 않습니다.

RestaurantCandidate.admit에 연결해 전달받은 메뉴 메타데이터를 신뢰하지 않고 해당 지점의 수용된 후기에서 다시 계산합니다. 같은 출처 URL을 달아 넣은 가짜 메뉴도 이 과정에서 사라집니다. 실제 카카오 웹 client→HTTP fixture→문서→등록 지점 검사→메뉴 추출 연결에서 같은 지점에만 ‘들깨 수제비/대표/실제 출처’가 붙는지 확인했습니다. 외부 후기의 독립적인 진실성·공식 메뉴·판매 순위·현재 제공 여부를 확인한 것은 아닙니다.

새 Core 28개를 포함한 전체 1,677개/239개 원본 파일 해시가 Windows에서 통과했습니다. 공통 후보 코드가 바뀌어 corpus 12개/GitHub 8개/카카오 14개 HTTP 모의 검사를 다시 통과했습니다. App 소스는 변경하지 않았습니다. 음식 선택 이유 발췌·실제 선호 점수·Naver 제공자·대화 지역 문맥 및 고객 추천/길 안내 연결, Apple/실서버/화면/안경 검증은 아직 남았습니다. Verification/place-menu-evidence-reference.json이 현재 범위입니다.

## 카카오 음식 후기·추천 이유 수집 — 2026-10-07

Android의 현재 국내 대화 검색은 Kakao 등록 장소에 웹/블로그 후기를 붙이는 경로입니다. 등록 업체를 5개씩 확인하고 업체당 공개 웹/블로그 2개 쿼리를 병렬 조회합니다. 음식 근거가 확보된 곳이 3개면 다음 그룹을 조회하지 않으며 전체 4.5초/개별 4초 제한과 취소를 적용했습니다. 근거가 없는 실제 등록 장소도 남겨 최대 3곳을 반환합니다. Naver는 별도 기존/여행 경로의 의존성이며 이 경로에 필수라고 간주하지 않습니다.

같은 업체·지점의 완결된 맛/조리/식감 표현만 추천 이유로 수용합니다. 주차·시설 설명, 불확실하거나 부정적인 표현, 다른 가게, 잘린 단어, URL 사이를 이어 만든 문장은 제외합니다. 원본 출처의 발췌와 추천용 추출 문장은 따로 보존하며 메뉴는 추출 문장에서 다시 확인합니다. 원문 인용은 실제 연속 범위와 단어 경계를 검사합니다.

새 Core 23개를 포함해 전체 1,700개/242개 파일 해시가 통과했습니다. 실제 PhoneKakao 통신 어댑터→웹/블로그 client→후기 수집을 포함한 HTTP 모의 검사 15개도 통과했습니다. 변경되지 않은 corpus/GitHub 검증은 기존 해시와 기록을 유지했습니다. 이 검사는 Windows 실행이며 실제 iOS·검색 서버·UI 검증이 아닙니다. 선호 점수/대화 지역 문맥/고객 검색·길 안내 연결과 Apple·실기기 검증은 남았습니다.

## 등록 음식점의 실제 선호 점수·조건 경계 — 2026-10-07

Android SilentConstraint의 종류·강도·기간·만료·공개 정책을 typed 값으로 옮기고 익명 조건 정규화 및 데이터 형식을 구현했습니다. 제외/기피 조건은 선호보다 우선하며 작은 출력 한도에서도 빠지지 않도록 먼저 배치합니다. 만료·비정상 가중치·허용되지 않은 대상·제어/지시 문구는 제외하고 값의 끝을 잘라 반대 의미로 바꾸지 않습니다. 관계 ID는 출력하지 않습니다. 전체 개인 문맥 그래프나 기억 도구 연결을 구현한 것은 아닙니다.

등록 업체명·분류의 실제 음식 일치로만 점수를 계산합니다. 제외→기피→현재 포함→선호 순서이며 강도/가중치 합산과 동점 원래 순서를 유지합니다. 주소/웹 설명을 메뉴 증거로 삼지 않으며 후보를 삭제하거나 메뉴를 만들지 않습니다. typed 후보 묶음 전체를 같은 순서로 옮겨 업체·주소·전화·거리·후기의 소유 관계를 유지합니다. 기존 거리 제한 후보를 먼저 고른 다음 선호를 적용하는 조합 검사도 통과했습니다. 일반 Kakao 텍스트 경로에서는 줄바꿈 종류, 빈 줄, 머리말/꼬리말까지 보존합니다.

음성 선호 설명은 실제 등록 분류가 일치하고 ALWAYS_DISCLOSE인 유효한 선호만 허용하며 기피 조건을 먼저 확인합니다. 새 Core 29개를 포함해 전체 1,729개/245개 소스 파일 해시가 통과했습니다. 기존 Core 파일/App/HTTP 코드는 변경하지 않아 기존 통신 모의 검사는 재실행하지 않고 해시 유효성을 유지했습니다. 원래 질문의 개인화 허용 판정, 검색어 특화, 명시 음식 필터는 전체 대화 지역/여행 문맥과 함께 연결할 부분으로 남았습니다. 고객 public_search·개인 그래프·iOS 실행 검증도 미완료입니다.

## 대화 지역·가게 선택·개인화 검색어 문맥 — 2026-10-07

Android ConversationPlaceContext의 순수 정책을 이식했습니다. 최근 20개 발화 중 사용자가 말한 지역만 이어 받으며 모델 답변의 지역은 검색 범위로 쓰지 않습니다. 사용자가 정정한 현재 장소는 명시적인 휴대폰 위치 요청 전까지 유지합니다. 새로운 지역, 주변으로 범위 변경, 음식 종류 생략, ‘다른 곳’ 요청을 구분하고 거절된 종류나 사적/다른 화제 너머의 오래된 종류를 되살리지 않습니다. 새 여행 화제의 목적지가 하나로 확인되지 않으면 이전 지역을 비웁니다.

‘두 번째로 할게’ 뒤의 주소·가는 길 질문은 실제로 말한 전체 후보 목록과 현재 검증된 후보가 같을 때만 선택을 이어갑니다. 후보가 빠지거나 바뀌면 같은 순번을 다른 업체에 붙이지 않습니다. 이름이 같은 여러 지점은 브랜드 약칭으로 고르지 않습니다. 주소/전화는 검증된 해당 줄을 재사용하고 없는 전화번호를 만들지 않습니다. 기억된 근거는 동일 세션·5분 이내에만 유효하며 시간 차 계산의 overflow도 거부합니다.

원래 발화에 거절/특정 음식/상호/추가 조건이 있으면 저장된 선호로 검색어를 바꾸지 않습니다. 일반 음식점 질문만 유효한 선호로 좁히며 기피 조건과 명시 포함 요청을 먼저 적용합니다. 사용자가 명시한 음식은 등록 업체명/분류로 필터링하고 주소나 검색어 일치만으로 해당 메뉴가 있다고 판단하지 않습니다. 일본 공항/여행지의 전체 공개 명칭·경로 질문 및 단순 대화 구분도 추가했습니다. Android의 알려진 지역명 우선순위(京都市→京都)와 미등록 행정 지명 fallback을 그대로 유지했습니다.

새 Core 52개(대화 문맥 34개, 개인화 쿼리/여행 18개)를 포함한 전체 1,781개/250개 파일 해시가 통과했습니다. 처음 작성한 검사 2건은 Android 정규식에 없는 말끝 및 지명 우선순위를 잘못 예상한 것으로 원본 규칙을 확인하고 검사 입력/기대값을 바로잡았습니다. 기존 순위 계산 29개도 재통과했습니다. App/통신 소스 변경은 없으며 기존 HTTP 모의 검사 기록의 소스 해시는 유효합니다. 고객 대화 기록·실제 검색 시도/결과 발행·출처 화면·길 안내 연결, 여행 제공자, 발음 교정 및 Apple 실행 검증은 아직 남아 있습니다.

## 국내 음식점 실제 검색 client 조합·요청별 결과 발행 — 2026-10-07

국내 현재 위치/명시 지역/해외 요청을 구분하는 검색 계획과 Kakao 음식점 조회 흐름을 연결했습니다. 명시한 동네에는 휴대폰 좌표를 섞지 않으며 국내 현재 위치는 역지오코딩 힌트 없이도 허가된 좌표로 검색합니다. 일본·해외/해결되지 않은 기준 장소·일반 업체/문서 질문은 별도 처리 경로로 넘기고 국내 음식점 성공으로 표시하지 않습니다. 공개 지역 쿼리는 원본의 개인정보/지시문 검사와 240 UTF-16 한도를 적용합니다. 대소문자를 구분하는 식별번호 검사도 원본에 맞췄습니다.

원래 발화가 허용하는 경우만 선호 음식으로 검색어를 좁힙니다. 실제 등록 결과가 없으면 같은 지역·반경을 유지해 원래 검색어로 한 번 재시도합니다. 명시 음식 필터, 15개 후보 조합, 선호 점수, 웹/블로그 음식 근거를 실제 client 호출로 이어 붙였습니다. 등록 호출 시도 수와 성공 응답 여부를 별도로 보존해 연결 설정 없음·제공자 실패·일치 결과 없음을 구분합니다. 이 시도 수는 물리 HTTP 요청 수나 후기 조회 수가 아닙니다.

결과는 요청별로 소유하며 화면 발행만 현재 ticket에 허용합니다. 이전 성공/실패가 새로운 검색 결과를 덮거나 지우지 못합니다. 일반 장소와 음식점 저장본은 서로 교체되며 세션/발화 토큰이 일치해야 조회됩니다. 실제 PhoneKakao→등록 client→선호 검색 실패→원래 쿼리 재검색→웹/블로그→메뉴 근거→store 발행 및 broker 503에서 즉시 중단하는 HTTP 모의 검사도 추가했습니다.

새 Core 26개를 포함해 전체 1,807개/253개 파일 해시가 통과했습니다. 공통 store 변경으로 corpus 12개/GitHub 8개/Kakao 17개 HTTP 모의 검사도 모두 다시 통과했습니다. 고객 public_search 선언/결과 화면·음성·길 안내, 일반/기준 장소/해외 제공자 조합과 Apple·실서버·실기기 검증은 아직 남았습니다. 이 단계는 Naver 공개 지역 계획만 공유하며 Naver 응답 파서/통신 구현을 뜻하지 않습니다.

## 일반 장소·지정 기준 장소 검색의 실제 client 후속 연결 — 2026-10-07

음식점 15개 후보 경로에서 넘긴 일반 장소 검색을 카카오 5개 등록 결과 client로 이어 붙였습니다. 지정한 역/건물의 실제 첫 결과 좌표를 먼저 찾고 해당 반경에서 대상 업체를 조회합니다. 명시한 지역이나 기준 장소에는 휴대폰 GPS를 섞지 않습니다. 선호 음식으로 좁힌 검색이 실패하면 같은 기준 장소·반경에서 원래 조건으로 한 번만 재시도합니다. 범위가 없는 일반 질문만 제한적으로 원문 재시도를 허용하며 주소·전화 같은 사실 질문은 해당 재시도를 하지 않습니다.

연결 설정 없음은 즉시 중단하고, 정상 빈 결과와 통신 실패를 구분합니다. 이전에 빈 응답을 받은 뒤 재시도가 실패한 경우도 최종 실패를 빈 결과로 숨기지 않습니다. 취소된 작업은 재시도하지 않으며 오래된 결과/실패가 새 검색 저장본을 덮거나 지우지 못합니다. 안드로이드의 문자열 정렬을 확장해 같은 순서 변경을 장소·출처·주소·좌표 묶음에도 적용했습니다. 비음식점 행의 위치는 유지합니다. 반환하는 호출 횟수는 논리 client 횟수이며 기준 장소 1회는 실제 HTTP 2회를 포함할 수 있습니다.

신규 Core 22개를 포함한 전체 1,829개/255개 파일 해시 검사를 통과했습니다. 실제 PhoneKakao 대역에서는 음식점 경로 보류→기준 장소 조회→선호 대상 빈 결과→동일 기준 재조회→원래 대상→ticket 저장, 좌표 전달 동의가 없을 때 두 번째 물리 요청 차단까지 확인했습니다. Kakao HTTP 모의 검사는 총 19개 통과했습니다. 리뷰/해외/문서는 별도 계획을 반환하며 이 경로에서 업체 등록이나 조회 성공을 만들지 않습니다. 고객 public_search의 실제 의도·기록·권한 연결, 화면/음성/길 안내와 Apple·실서버·실기기 검증은 남아 있습니다. 검증 근거는 generic-place-lookup-reference.json입니다.

## 음성 공개 검색 도구 실행 경계·확정 발화 문맥 — 2026-10-07

`public_search` 선언과 실행기를 추가했습니다. 실제 확정 발화와 엄격히 읽은 query 한 개를 받고, 공개 입력/문맥 해석/원래 근처 범위를 적용합니다. 모델이 근처를 도시 이름으로 바꿔도 원래 지역 요청을 유지합니다. 개인정보·개인 기록·기기 명령·잘못된 도구 인수는 조회 전에 차단합니다. 조회 후 실제 위치 상태를 설명에 붙이며 위치 상태 읽기 실패가 정상 검색 결과를 지우지는 않습니다.

현재 VAD 식별자와 일치하는 최종 ASR만 문맥으로 사용할 수 있습니다. 다른 차례의 늦은 ASR, 서로 다른 최종 ASR, 전사 실패는 확정 발화가 아닙니다. 로컬 사용자 기록은 20개만 유지하고 미완료/긴 발화 뒤에서 오래된 주제로 건너뛰지 않습니다. 개인 주제는 로컬 경계로 보존합니다. 이 기록 자체는 검색 서버로 전송하지 않습니다. LiveVoiceConversation이 패킷을 검증한 직후 이 문맥을 갱신하고 종료/재연결 시 지웁니다. TanosiApp에서 같은 문맥 객체를 주입했습니다. 이 App 이벤트 연결은 소스/구문 검사이며 실제 음성 세션 검증은 아닙니다.

중복 호출/발화, 취소, 대화 초기화, 새 발화, 배경 전환 뒤의 결과 전달을 검사했습니다. 초기화되어도 진행 중인 물리 작업이 끝나기 전에는 같은 실행기를 재사용하지 않습니다. 제공자 호출 뒤 실패하거나 응답 JSON/ok가 잘못된 경우 검색 횟수를 0으로 만들지 않고 미확인으로 반환합니다. 응답 전체는 기존 16,000 UTF-16 출력 한도를 거칩니다. 지역 제공자의 37초 예산을 음성 대화가 35초에 끊지 않도록 public_search 대기 시간을 39초로 조정했습니다. 일반 웹 조회의 제공자 제한은 계속 별도로 적용됩니다.

새 Core 20개를 포함한 전체 1,849개/257개 파일 검사와 변경된 공통 대화 코드를 포함하는 16개 종속 대역 검사 묶음을 재실행해 통과했습니다. 실제 고객 도구 등록·공급자/위치/전송 동의 조합·출처 화면·근거 없는 음성 차단·길 안내와 네이티브 검증은 남아 있습니다. 소스/검사 근거는 public-search-tool-reference.json에 있습니다.

## 공개 검색 iPhone 제공자 조합·요청별 위치 — 2026-10-07

PhoneMainPublicSearch가 실제 MainSearchCoordinator/MainRegionalSearch와 카카오 장소·식당·웹 근거 클라이언트, PhonePublicResearch, 공개 Corpus/GitHub 제공자를 조합합니다. 확정 public_search 요청마다 검색/좌표 전송 범위를 새로 만들고 완료 시 폐기합니다. 수동 길 안내 동의 설정을 재사용하거나 OS 권한을 새로 허용하지 않습니다. 사용자의 명시적 주변/기준 장소 검색 범위 안에서만 좌표 전송을 허용하고, 일반 문서/지정 도시 검색은 휴대폰 위치를 읽지 않습니다. 공개 질의만 서버로 전달하며 로컬 발화 기록 자체는 보내지 않습니다.

PhoneSearchLocation은 이미 허용된 권한에서 전경 위치를 한 번 읽습니다. 실제 정확도 250m·신선도 120초 기준을 적용하고, 대략적 위치 권한도 측정값으로 판단합니다. 위치 수신 9초·지명 변환 3초를 제한하며 변환 실패는 위치 권한 거절과 구별합니다. 취소·권한 철회·배경 전환 뒤의 좌표는 반환하지 않습니다. 일반 결과 JSON과 내부의 실제 좌표를 분리합니다.

검색 성공 출처와 최종 반환된 장소 ID만 같은 요청의 내부 후보로 보존합니다. 확인되지 않은 응답, 실패, 새 발화·취소·초기화 뒤 늦은 결과는 화면용 근거로 저장하지 않습니다. 실제 작업이 끝나기 전 새 작업이 기존 소유권을 덮어쓰지 못합니다. 식당/장소의 복합 조회 횟수를 임의로 웹 검색 횟수로 바꾸지 않고 미확인으로 유지합니다. 장소 등록 자료는 길 안내 준비 완료로 표시하지 않습니다.

위치 어댑터 대역 검사 10개, 실제 제공자 조합 소스에 주입한 통합 검사 9개를 통과했습니다. 네이티브 위치/연구 연결은 대역이며 실제 iPhone·검색 서버 실행 성공 증거가 아닙니다. 이 단계는 제공자 조합이고 고객 음성 도구 등록·출처 카드·검색/날씨 근거 음성 보호·새 길 안내는 계속 남아 있습니다. 해외 Google, Naver, 본문 읽기, 시장 전용 조회와 저장된 선호 조건 조합도 남아 있습니다.

## 공개 검색 고객 연결·검색/날씨 음성 근거 보호 — 2026-10-08

TanosiApp에 public_search를 등록해 소스 연결 도구가 17개가 됐습니다. MainPublicSearchTools의 확정 발화/지역 경계 뒤에서 PhoneMainPublicSearch와 실제 제공자 객체를 호출합니다. 요청이 끝날 때 같은 세션·발화·전경 대화 화면인지 다시 검사합니다. 음성과 연구 검색은 같은 설치 식별자를 사용합니다. 일반 검색에는 공개 질의만, 명시적인 주변 요청에는 허용된 위치를 해당 조회 안에서만 사용한다는 안내를 대화 화면에 추가했습니다.

MainToolEvidence가 기존 전화/기기/사진 분석/현재 위치 우선순위를 유지한 뒤 MainSearchRequirement로 검색/날씨 근거를 요구합니다. 로컬 확정 사용자 기록만 판정에 쓰며 현재 미완성 VAD 발화는 제외합니다. 필수 조회 전 음성/자막을 보류하고 한 번 재요청하며, 다시 근거가 없으면 미확인 메시지를 표시합니다. 다른 기기 기능을 호출해 검색을 대신할 수 없습니다. 실제 조회 실패는 기존 앱 실패 message 경로를 따릅니다. 먼저 재생된 음성을 늦은 ASR 뒤 소급 회수할 수는 없습니다.

안드로이드처럼 대화 아래의 “답변 출처 N개” 버튼으로 최대 높이 160의 링크 목록을 펼칩니다. 새 발화/새 세션/재연결 시 지우며, 수동 종료 뒤에는 대화 내용과 함께 출처를 계속 확인할 수 있습니다. 실제 도구 결과의 URL과 제목만 표시합니다. corpus 출처의 귀속/라이선스 공지는 있는 경우 보존합니다. 위치 허용 버튼은 실제 전경 위치 확인기를 호출하고, 거절·서비스 꺼짐은 iPhone 앱 설정으로 연결합니다. 권한과 실제 지역 확인을 구별해 안내합니다. Android 권한만 요청하는 버튼보다 지역 확인까지 수행하는 차이가 있습니다.

추가 Core 8개를 포함한 전체 1,857개/258개 파일, 18개 종속 대역 검사 묶음과 App 102개 파일의 네 가지 구문 설정 검사를 통과했습니다. App 화면/연결 성공은 소스 검사이며 실제 Apple 빌드·렌더링·서비스 호출·iPhone 검증은 아닙니다. public_search는 부분 연결입니다. 해외 Google/Naver·시장 전용·원문 보강·저장된 선호·이전 장소 사실 재사용·음성 길 안내 등 남은 범위는 search-playback-reference.json에 명시했습니다.

## 대화 중 보행 안내 시작 연결 — 2026-10-08

navigate_place를 등록해 AI 도구 소스 연결은 18개입니다. 안드로이드와 같은 세션·5분 이내의 유일한 장소 ID를 확인하고, 실제 검색 결과에 있는 좌표만 사용합니다. 정확한 확정 원문의 명시적인 길 안내 요청이 필요하며 인용/부정/메뉴 열기, 가짜·중복·오래된 ID나 좌표 없는 장소는 실행하지 않습니다. 대화 화면을 유지하고 기존 보행 UI·음성·알림을 재사용합니다.

정확한 좌표 서버 전송의 기존 동의, 전경 대화, 정밀 위치 권한과 서비스 상태를 검사합니다. 음성 경로에서는 OS 권한 창을 새로 띄우지 않으며 수동 길 안내의 권한 요청은 유지합니다. 기존 안내의 음성 자원이 완전히 종료된 뒤 신선한 출발 위치와 실제 보행 경로를 준비합니다. 준비 최대 22초·시작 확인 1.5초·도구 대기 25초를 적용했습니다. 준비 취소는 물리 작업 종료까지 소유권을 유지하고 늦은 결과를 버립니다. 이미 시작한 보행은 다음 발화나 대화 종료만으로 자동 중단하지 않습니다.

public_search의 navigation_ready는 유효한 목적지 좌표가 있다는 뜻입니다. 실제 시작 결과는 navigate_place의 start_requested/guidance_started와 앱 message로 구분합니다. 위치 fix가 없을 때 방향을 추측하지 않도록 기존 navigation_state.position_usable을 그대로 사용합니다. 검색/날씨 공용 근거 처리와 명시적 길 안내 예외를 Android에 맞췄습니다.

추가 Core 20개를 포함한 전체 1,877개/260개 파일, 실제 App 제어기·위치 소스의 대역 검사 14개, 기존 종속 검사 18묶음, App 103개 파일의 네 가지 구문 설정을 통과했습니다. 이 단계는 Apple 네이티브 타입 검사·GPS·서버·보행 음향·화면 검증이 아닙니다. inspect_view/시계/개인화 3개 등 나머지 5개 도구와 실제 서비스·Xcode·iPhone 검증은 남아 있습니다.

## 새 안경 사진 분석 프로토콜 기반 — 2026-10-08

VisualAnalysisProtocol/Exchange와 별도 PhoneVisualAnalysis 네트워크 어댑터를 추가했습니다. 아직 inspect_view 고객 도구나 SDK 촬영 콜백에 등록하지 않았습니다. 고객 소스 연결 도구는 18개 그대로입니다.

Android의 별도 text-only 사진 세션에 맞춰 검색·도구·VAD·음성 전사를 끄고, 마이크 입력이 아닌 16,000바이트 합성 무음을 먼저 보낸 뒤 JPEG 한 장, commit, response.create 순서를 사용합니다. 동일한 응답 ID의 완료된 비어 있지 않은 텍스트만 최대 8,000 UTF-16 단위의 untrusted_visual_evidence로 반환합니다. 초기화 중복, 응답 교체, 음성·함수 호출, 변경된 최종 텍스트, 과대 입력/출력은 거부합니다. 취소·소유권 만료·실패 뒤에는 독립 연결을 닫습니다. App 어댑터에는 broker/socket 전체 25초 제한이 있으나 실제 네트워크 실행은 미검증입니다.

추가 Core 15개와 전체 1,892개/262개 파일, App 104개 소스의 네 가지 구문 설정이 통과했습니다. 이전 검증 ZIP의 모든 기존 App/Core/test Swift 파일을 바이트 단위로 비교해 변경 없음을 확인했습니다. 새 파일 3개만 추가되었으므로 기존 어댑터 검사는 재실행했다고 표시하지 않았습니다. 새 네트워크 어댑터는 네이티브 타입 검사·transport 대역 검사·실제 서버 검증을 아직 수행하지 않았습니다. 실제 SDK AI 사진 소유권·정규화·원문 의도 검사·도구 연결·실기기 검증을 계속 진행해야 합니다.

## 새 안경 사진 질문을 실제 대화 도구에 연결 — 2026-10-08

inspect_view를 연결해 고객 소스 연결 도구는 19개입니다. 확정 원문의 명시적인 눈앞 질문만 허용하며 모델은 질문·사진·URL 인수를 지정할 수 없습니다. 기존 SDK 작업과 카메라 잠금을 확인하고 AI recognition 사진 한 장을 요청합니다. 15초 안의 새 콜백만 받고, 소유자·연결 세대를 확인해 빌린 버퍼를 즉시 복사합니다. 사진 수신 후에도 늦은 idle 상태까지 카메라 점유를 유지합니다. 취소·종료 불확실 시 실제 재연결 전까지 다음 촬영을 막아 늦은 콜백을 새 사진으로 오인하지 않도록 했습니다.

사진은 메모리에서 Android의 크기·축소·JPEG 품질 기준으로 정규화하고 질문과 함께 독립 text-only 분석 세션으로 보냅니다. 매 단계와 각 전송 직전에 전경·카메라 잠금·정확한 연결·요청 세대를 재검사합니다. 이전 갤러리 사진 대체, 자동 재촬영·저장은 없습니다. 성공은 untrusted_visual_evidence로 질문에 자연스럽게 답하고 실패는 앱 message만 읽습니다. 도구 대기는 Android와 같은 100초이며 분석 세션 자체는 25초입니다. 사진 전송 안내를 대화와 설정에 반영했고 기존 화면 배치는 바꾸지 않았습니다.

새 Core 31개를 포함한 전체 1,923개/266개 소스, 실제 SDK driver 대역 32개(시각 16개 추가), 실제 PhoneInspectView 대역 14개, 종속 검사 19묶음, App 107개 소스의 네 가지 구문 설정이 통과했습니다. 인용한 예문을 번역하는 말을 촬영 요청으로 오인하는 기존 의도 판정도 수정했습니다. ImageIO/JPEG와 PhoneVisualAnalysis는 소스·구문 확인만 했고 Apple 타입 검사·실서버·실제 안경·음향·UI 검증은 남았습니다. 남은 도구는 set_clock과 개인화 3개이며 전체 Android 동등성이나 최종본 완성으로 표시하지 않습니다.

## 알람·타이머와 iOS 예약 관리 연결 — 2026-10-08

set_clock를 연결해 기본 도구 소스는 20개입니다. 확정 원문과 kind/value/label이 정확히 일치해야 하며, 기존 휴대폰 확인 화면을 거쳐 한 번만 예약합니다. 타이머는 1~86,400초의 실제 countdown, 알람은 현지 HH:mm의 일회성 relative schedule입니다. iOS가 반환한 ID·기간·시각·반복·상태를 대조하며 쓰기 이후 오류나 불일치는 outcome_unknown으로 남깁니다. 취소·늦은 결과·불확실 결과 후 자동 재예약하지 않습니다.

AlarmKit의 countdown용 위젯 확장을 두 앱 대상에 포함했습니다. 잠금화면·Dynamic Island의 일시정지/계속/종료 intent와 공유 메타데이터를 소스 연결했습니다. 설정 → 앱 정보의 ‘알람·타이머 확인’ 모달에서 실제 앱 소유 예약만 조회/종료합니다. 목록 조회 실패를 빈 목록으로 표시하지 않고 종료 요청과 실제 부재 확인을 구분합니다. 이는 iOS 예약 관리에 필요한 추가 관리 화면이며 Android 화면과 픽셀 동등성을 검증했다는 뜻은 아닙니다.

Core 추가 16개 포함 전체 1,939개/268개 소스, 실제 제어기·AlarmKit 어댑터 소스의 모의 검사 21개, 종속 검사 20묶음이 통과했습니다. App 110개+공유 2개 파일은 네 가지 구문 설정, 위젯/공유 3개 파일은 두 구문 설정을 통과했습니다. 실제 Apple 타입 검사·권한 창·예약·잠금화면·위젯 intent·울림은 미검증입니다.

공식 AlarmKit은 iOS 26 이상입니다. 현재 기본 앱 대상은 iOS 17을 유지하며 이전 OS에서는 시계 도구가 미지원 결과를 반환합니다. 제품 최소 OS는 아직 미확정이고 전체 버전 동등성 완료로 표시하지 않습니다. 빌드는 기존 Xcode 26.4 기준을 사용하며 앱과 확장의 Bundle ID 접두어는 Config/Local.xcconfig의 TANOSI_APP_BUNDLE_IDENTIFIER로 함께 설정합니다. 개인화 도구 3개, 기억·검색·날씨·안경 음성의 남은 차이와 실제 iPhone 검증을 계속 진행해야 합니다.

## 미리보기 대화의 도구 제외 — 2026-10-08

Android는 미리보기 세션에 도구를 전혀 선언하지 않습니다. iOS 대화 제어기도 기본 도구와 개인화 도구를 모두 제외하도록 수정했습니다. 권한 창을 기다리기 전에 미리보기 여부를 한 번만 읽고, 대화 기록·개인화 프로필·도구 선택에 동일한 값을 사용합니다. 종료 시 활성 도구를 비우며 새 시작에서 다시 선택합니다. 일반 대화의 기본/조건부 도구는 유지됩니다.

실제 `LiveVoiceConversation` 소스로 추가 5개 포함 총 19개 모의 검사를 통과했습니다. 실제 소유 중인 프로토콜의 `session.update`를 생성해 빈 도구 목록, 일반 대화의 도구 유지, 권한 대기 중 모드 변경, 재시작, 선언되지 않은 도구 호출 거절을 검사합니다. 테스트에서만 리플렉션으로 프로토콜 값을 읽으며 제품 코드에 검사 전용 접근자를 추가하지 않았습니다.

고객 화면의 체험 모드는 기존처럼 오프라인 시뮬레이션입니다. 이 수정으로 체험 모드에서 네트워크 대화를 새로 시작하지 않습니다. Core 소스는 변경되지 않아 기존 2,141개 통과 증거가 유효하고, App 구문 검사 4설정도 통과했습니다. iOS 타입 검사·실제 WSS/오디오는 별도 검증 대상입니다. 근거는 `Verification/voice-preview-reference.json`입니다.

## 메인 대화 안경 입력·출력 계층 — 2026-10-08

Android의 연결 중 대기(200ms씩 최대 30회), 실패 후 휴대폰 마이크로 전환하지 않는 선택 정책을 추가했습니다. 안경 입력 소유자는 기존 SDK DNS 캡처를 사용하고, 첫 PCM을 확인한 뒤 시작합니다. 시작 대기 버퍼는 32,000바이트로 제한합니다. 사진 같은 안경 작업에 입력을 넘길 때는 중지 처리와 남은 시작 작업 반환까지 기다린 후 안경 자원만 해제합니다. 다시 듣기는 동일한 연결 ID에서 새 캡처 인스턴스로 시작합니다. 이전 콜백·억제 중 음성은 재생하거나 다음 요청에 다시 넣지 않습니다.

별도 안경 출력 재생기는 확인된 단일 A2DP 출력 ID를 요구하며 휴대폰 마이크를 열지 않습니다. 24kHz PCM 응답, 192,000바이트 대기 한도, 실제 완료 콜백별 반환, 출력 경로 변경 시 대기 음성 중지, 해제 실패 중 소유권 유지를 구현했습니다. 안경 출력과 BLE 연결 ID를 같은 것으로 추정하지 않습니다.

**Core 추가 23개 포함 전체 2,164개/292개 소스**, 실제 출력 어댑터의 **모의 검사 13개** 통과. Core 검사에는 실제 `GlassesTranslationCapture`와 SDK 포트 대역으로 DNS 시작·중지·PCM·다른 작업의 자원 획득까지 연결한 경우가 포함됩니다. `AppModel`에는 실제 SDK 드라이버를 쓰는 입력 생성 경로를 추가했습니다.

**메인 대화 화면·소켓은 아직 이 경로를 사용하지 않습니다.** 출력 선택 UI, 메인 대화의 입력/출력 전환과 도구 작업 중 일시 중지·복귀, 버튼 발화 및 백그라운드 연결이 남습니다. 기존 휴대폰 대화 경로는 유지됩니다. iOS SDK 타입 검사, 실제 A2DP 경로 변경 때의 소리·타이밍, 안경 PCM 및 비공개 디코더 종료는 미검증입니다. 근거는 `Verification/main-audio-ports-reference.json`과 `glasses-output-harness.json`입니다.

## 메인 대화 안경 오디오 연결 — 2026-10-08

메인 대화 화면에서 실제 SDK 입력 생성 경로와 A2DP 응답 재생기를 사용하도록 연결했습니다. 안경이 연결되어 있으면 iPhone 마이크 권한을 요청하지 않고, 연결 중이면 기존 대기 정책으로 확인합니다. iOS 오디오 목록에서 선택한 출력이 안경인지 확인한 뒤 해당 출력 ID만 사용합니다. BLE ID나 이름으로 출력 기기를 추정하지 않습니다. 출력 선택의 임시 오디오 세션은 해제가 끝난 뒤에만 다음 준비로 넘어갑니다.

대화의 실제 소켓 수신 루프가 SDK의 준비와 첫 PCM을 기다리고, 응답 재생 중 안경 입력을 버립니다. 실제 재생 완료 뒤 200ms까지 입력을 막아 답변 소리가 다음 질문으로 들어가는 것을 줄입니다. 사진 확인·안경 제어가 필요하면 SDK 입력의 중지와 자원 해제를 기다린 후 실행합니다. 답변과 재생이 끝나고 기기 자원이 비었을 때 같은 안경에서 다시 듣습니다. 녹화·사진·파일·라이브 작업이 자원을 갖고 있으면 강제로 빼앗지 않습니다.

마이크 재시작 중에도 서버 연결 확인이 계속 동작하며, 이전 입력·출력 선택의 늦은 콜백은 새 세션에 영향을 주지 않도록 막았습니다. 대화 종료 시 길 안내 음성이 아직 재생 중이거나 오디오 해제에 실패하면 소유권을 유지합니다.

검증: **대화 App 모의 40개(추가 21개), 출력 어댑터 13개, SDK 드라이버 32개** 통과. 실제 App 수신·송신 루프에 메모리 소켓과 합성 인증 정보를 넣어 실행했으며 외부 서버에는 접속하지 않았습니다. 기존 Core **2,164개 / 소스 해시 292개**는 이번 작업에서 변경되지 않았고, App 소스 파싱 4개 구성도 통과했습니다. 출력 완료·잔향 대기, 사진 중지/복귀, 녹화 점유 중 복귀 차단, 느린 SDK 중지 중 연결 확인, 유휴 재연결, 길 안내 오디오 인계, 취소 직후 새 출력 선택을 포함합니다.

**남은 범위:** 휴대폰 마이크와 안경 출력의 독립 선택, 하드웨어 버튼 발화 업로드, 메인 대화 백그라운드 동작, 전체 개인 문맥 그래프 및 공개 검색의 나머지 Android 동작. 배포 설정의 iOS 브로커 승인은 여전히 비활성입니다. **Mac/Xcode 빌드, 실기기 음성·SDK·A2DP, 실제 서버 접속, iPhone 화면 비교는 미검증**이며 설치 가능한 최종본으로 표시하지 않습니다. 근거: `Verification/main-audio-integration-reference.json`.

## 휴대폰 입력 + 안경 출력 연결 — 2026-10-08

안경의 BLE 마이크 연결이 없어도 현재 A2DP 출력이 있으면 해당 기기가 안경인지 확인하고, **휴대폰 마이크 · 안경 출력**으로 대화할 수 있도록 연결했습니다. iOS가 제공하는 현재 출력 ID를 사용하며 BLE ID를 만들어 대신 넣지 않습니다. 휴대폰 입력을 선택한 경우에는 폰 스피커를 명시적으로 선택할 수 있습니다. 출력 확인 중 BLE가 연결되어도 이미 선택한 휴대폰 마이크를 바꾸지 않습니다.

`PhoneConversationAudio`는 안경 출력일 때 iPhone 내장 마이크를 유지하는 A2DP 구성을 사용하고, 폰 스피커일 때는 기존 `voiceChat` 구성을 유지합니다. 입력과 출력의 정확한 ID 및 단일 경로를 확인한 후 시작하고, 출력 변경 시 입력과 대기 음성을 중지합니다. 중지·시작 취소·오디오 해제 실패가 새 세션이나 길 안내 음성의 소유권을 침범하지 않도록 처리했습니다. 휴대폰 입력 + 안경 출력에는 답변 재생 완료 후 200ms 입력 차단을 적용합니다.

검증: **대화 App 모의 48개(추가 8개)**, 실제 휴대폰 오디오 어댑터와 Core 입력 큐를 실행한 **모의 21개(실제 라우터 연결 4개 포함)** 통과. 입력 분할·억제·과부하, 출력 경로 유일성, 이전 완료 콜백, 출력 변경 알림, 실패·취소·자원 해제를 확인했습니다. 변환기는 정해진 PCM을 내는 대역이므로 실제 iPhone 녹음·리샘플링을 검증한 것은 아닙니다. Core **2,164개/292개 해시**는 변경 없고 App 파싱 4개 구성도 통과했습니다.

**Android의 다음 응답 시작 시 새로 연결된 안경 출력으로 승격하는 동작은 아직 남아 있습니다.** 현재 추가 구현은 시작 시의 독립 선택입니다. 하드웨어 버튼 발화·백그라운드 및 전체 앱의 남은 기능도 계속 구현해야 합니다. 브로커 승인, Mac/Xcode 빌드, 실제 안경/iPhone 오디오, 화면 비교는 미검증이며 최종 설치본이 아닙니다. 근거는 `Verification/main-independent-output-reference.json`입니다.

## 답변 시작 시 새 안경 출력으로 전환 — 2026-10-08

대화 중 안경 연결이 준비되거나 시작되는 경우, 또는 OS에서 새 A2DP 출력을 선택한 경우 **다음 답변 시작 시점**에 출력 확인을 진행하도록 연결했습니다. 휴대폰 입력은 그대로 유지하고, 새 안경 출력의 정확한 ID가 확인되기 전에는 답변 음성을 재생하지 않습니다. 확인 대기는 15초로 제한하며, 안경 출력을 사용하기로 한 뒤에는 폰 스피커로 자동 전환하지 않습니다.

기존 오디오 장치 중지·세션 해제·출력 확인·휴대폰 입력 재구성 동안 앱의 마이크/스피커 소유권을 유지합니다. 수신 루프는 이 과정이 끝나기를 기다리지만 서버 연결 확인과 응답 기한 검사는 계속 실행됩니다. 이미 진행 중인 입력 복구도 기다린 뒤 출력 전환을 처리합니다. 새 답변마다 이전 답변의 재생 대기를 비우고, 이전 완료 콜백이 새 답변의 버퍼를 건드리지 못하도록 했습니다.

답변 사이에 새 출력이 나타난 경우 휴대폰 마이크 입력은 계속 받을 수 있으나 출력 확인 전에는 길 안내가 오디오 세션을 빌리지 못합니다. 이미 답변 음성이 재생 중일 때 OS 출력이 바뀌면 중지하며, 답변 중간에 새 기기로 옮기지 않습니다.

검증: **대화 App 모의 56개(추가 8개), 실제 휴대폰 오디오/라우터 모의 30개(추가 9개)** 통과. 실제 15초 시간제한, 확인 전 무재생, 대기 중 heartbeat, 취소된 답변 폐기, 입력 복구와 응답 경합, 기존 출력 유지 및 늦은 완료 콜백을 포함합니다. Core **2,164개 / 292개 해시**는 변경 없고 App 소스 파싱 4개 구성도 통과했습니다. 소켓은 메모리 대역이며 합성 인증 정보만 사용했습니다.

**실제 iPhone 출력 변경 시 소리·타이밍, 수신 대기 중 URLSession 내부 버퍼, BLE/서버·화면·Xcode 빌드는 미검증**입니다. 메인 대화 시작 안내음, 하드웨어 버튼 발화, 백그라운드 및 전체 앱의 남은 기능을 계속 구현해야 합니다. 브로커 승인도 비활성인 개발 중 산출물입니다. 근거: `Verification/main-response-output-reference.json`.

## 재연결 뒤 새 발화 확인 — 2026-10-08

유휴 연결 복구 뒤에는 **새 연결로 실제 음성 전송이 성공하고 새 발화가 감지된 뒤** 답변과 기능 실행을 허용합니다. 이전 대화에서 온 응답·자막·도구 호출은 프로토콜과 검색·날씨·기억 처리에 들어가기 전에 버립니다. 연결 준비와 서버 오류는 계속 처리합니다.

실제 음성 전송이 진행 중일 때 발화 감지가 먼저 도착하면 최대 100ms 기다립니다. 로컬에 쌓인 음성이나 제어 메시지, 이전 연결의 늦은 전송 완료는 새 연결의 음성 전송 증거가 되지 않습니다. 이미 버린 발화 시작은 나중에 전송이 성공해도 재사용하지 않습니다. 중지·반복 복구 시 증거를 초기화합니다.

검증: 대화 App 모의 **67개(추가 11개)**, 소스 파싱 4개 구성 통과. 기존 Core **2,164개 / 292개 해시**는 변경 없습니다. 실제 대기 성공·만료, 이전 연결의 늦은 완료, 대기 중 중지, 반복 복구를 검사했습니다. **메모리 소켓과 합성 인증 정보에 의한 검증이며, Xcode 빌드·실제 서버/WSS·BLE/A2DP·화면 검증은 아닙니다.** 시작 안내음·버튼 발화·백그라운드 및 전체 기능의 남은 작업을 계속 진행해야 합니다. 근거: `Verification/recovered-speech-reference.json`.

## 안경 대화 시작 안내음 — 2026-10-08

안드로이드의 준비 안내음(88,320바이트)과 인사말(218,880바이트)을 원본 그대로 앱 데이터 자산에 넣고, 크기·SHA256 확인 후 재생하도록 연결했습니다. 준비 안내음은 브로커 연결 전에, 인사말은 최초 연결 준비 후 마이크 입력 전에 재생합니다. 확인한 안경 출력이 없거나 미리듣기인 경우 건너뛰며, 유휴 재연결에서는 반복하지 않습니다. 음원이 없거나 손상되면 폰에서 대신 재생하지 않습니다.

재생 전용 장치는 마이크 탭을 설치하지 않습니다. 음원은 9,600바이트씩 나누고 192,000바이트 버퍼 한도에서 실제 재생 완료량에 맞춰 보냅니다. 최대 7초 재생 기한을 두고, 완료·취소·부분 실패 뒤에도 네이티브 세션 해제와 250ms 대기를 마쳐야 다음 입력으로 넘어갑니다. 세션 해제가 실패하면 재시도 동안 마이크·스피커 소유권을 유지합니다. 최초 연결 기한은 안드로이드와 같은 28초이며 인사말은 연결 기한에서 제외하고 별도로 감독합니다.

검증: 대화 App 모의 **79개(추가 12개)**, 실제 휴대폰 오디오/라우터 코드 모의 **31개(추가 1개)**, 소스 파싱 4개 구성 통과. 기존 Core **2,164개 / 292개 해시**는 변경 없습니다. 버퍼보다 긴 인사말, 실제 완료 콜백, 7초 기한, 취소·해제 실패·250ms 대기, 이전 콜백, 연결 전후 순서, 미리듣기·재연결 건너뛰기를 포함합니다. 음원 로더는 검사에서 크기가 같은 대역을 사용하고 배포 자산은 별도 원본 해시로 확인했습니다.

**Apple 자산 로딩·Xcode 빌드·실제 서버/WSS·BLE/A2DP 소리·화면은 미검증**입니다. 하드웨어 버튼과 백그라운드, 전체 앱의 남은 기능을 계속 구현해야 합니다. 근거: `Verification/main-startup-notice-reference.json`.

## 완료된 버튼 발화의 전송부 — 2026-10-08

안드로이드 `submitButtonAudio`에 대응하는 완료 발화 전송부를 추가했습니다. 최대 45초의 16kHz PCM16을 독립 버퍼에 보관하며, 완료된 녹음 뒤 준비 안내 → 최대 28초 연결 대기 → 3,200바이트씩 100ms 간격 전송 → 무음 10프레임 순서를 따릅니다. Float 변환은 -1~1 제한·32767 배율·정수 절삭·리틀엔디언을 사용하고, 비정상 수치나 길이는 거부합니다.

한 발화는 한 번만 제출하며 전송 실패를 다른 연결로 재시도하지 않습니다. 취소 중 네이티브 전송이 늦게 돌아와도 다음 패킷을 보내지 않고, 이전 전송이 끝나기 전에는 새 발화로 초기화할 수 없습니다. 소유 버퍼는 종료 시 지우고 해제합니다. 호출자나 네트워크 내부 복사본까지 지웠다는 의미는 아닙니다.

**현재는 전송부만 구현했으며 SDK 버튼 이벤트·LiveVoiceConversation 연결은 아직 없습니다.** iOS SDK의 stop 상태와 무수신 구간을 내부 디코더 완료 또는 완성 발화 증거로 취급하지 않습니다. 해당 수집·완료·세대 소유권 연결은 계속 필요합니다.

검증: 실제 전송부 App 소스에 대한 결정적 시계·전송 대역 **14개**, App 파싱 4개 구성 통과. 기존 Core2,164개·대화79개·폰오디오31개 소스는 변경 없습니다. 실제 시간 간격·서버·SDK·iPhone 실행은 미검증입니다. 근거: `Verification/button-upload-reference.json`.

## 버튼 완료 발화의 대화 세션 연결 — 2026-10-09

`LiveVoiceConversation.beginButtonTurn`과 `submitButtonAudio`를 연결했습니다. 기존 답변을 중단하고 전송·오디오 해제를 기다린 뒤 새 버튼 발화 소유자를 등록합니다. 완료된 질문을 받기 전에는 일반 마이크를 켜지 않으며, 준비 안내 후 질문과 무음 10프레임을 전송하고 일반 듣기로 전환합니다. 버튼 시작에는 일반 인사말을 재생하지 않습니다.

제어 메시지와 질문 PCM은 실제 소켓 송신 완료 순서로 직렬화됩니다. 이른 응답은 첫 질문 전송과 입력 전환을 기다립니다. 취소한 네이티브 송신이 늦게 끝나도 새 세션으로 이어 보내지 않으며, 종료 전까지 자원과 다음 시작을 보호합니다. 중복·다른 소유자 제출, 권한 대기 중 취소, 이전 답변 중단을 검사했습니다.

실제 App 소스 모의 검사 **89개(기존 79+추가 10)**, 전송부 **14개**, 파싱 **4개 구성** 통과. Core 2,164개 검사의 대상 소스는 변경하지 않았습니다. 기록: `Verification/button-session-reference.json`.

**SDK 물리 버튼의 시작·PCM·완료 수집은 아직 미연결입니다.** 이 API는 완성된 발화와 소유권이 확인된 호출자를 전제로 합니다. SDK stop/무수신 시간만으로 디코더 완료를 보장하지 않습니다. Xcode 빌드·실기기·실서버·화면 비교는 여전히 미검증이며 설치용 최종본이 아닙니다.

## Android 텍스트 채팅 연결 — 2026-10-09

음성/텍스트 모드, 직접 입력창, 명시적 전송, 음성 종료 후 채팅 전환, 답변 음성 읽기를 연결했습니다. 연결 버튼은 초안을 자동 전송하지 않으며 4,000 UTF-16 단위를 넘거나 내부 제어문자가 있는 질문은 거부합니다. 입력 원문을 도구 권한·기록에 사용하고 뒤늦은 ASR로 대체하지 않습니다. 한 질문만 대기하며 실패한 전송이나 이전 도구 결과를 새 세션으로 재전송하지 않습니다.

기본 채팅은 마이크·스피커 자원을 점유하지 않습니다. 답변 음성을 선택한 경우에도 스피커만 소유하고 마이크 권한·탭·SDK 녹음을 열지 않습니다. 안경 출력 확인, 실제 재생 완료와 해제·잔향 대기 후 다음 질문을 허용합니다. 기존 대화 기록 저장과 날짜 후속 질문 문맥도 연결했습니다.

최종 검사: Core **2,176개**(텍스트 12개 포함), 실제 대화 App **103개**(텍스트 추가 14개), 출력 어댑터 **16개**, 폰 오디오 **31개**, frontend 파싱 **4개 구성** 통과. `Verification/text-chat-reference.json`에 범위와 변경 검토를 기록했습니다. SwiftUI 렌더·Apple API 타입 검사·실기기·실서버는 미검증입니다. Android 변경27개 파일 중 검색·설정·통역 등 나머지 차이는 아직 남습니다.
