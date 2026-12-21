# LiveTranslate 연결 구현 — 2026-10-07

통역은 진행 중입니다. 전용 프로토콜과 실제 WebSocket 어댑터 소스는 추가했으나 고객 화면의 시작 버튼에는 아직 연결하지 않았습니다. 원문 발화 식별·언어/에코·한국어 출력 관문은 Core에 이식했습니다. 두 마이크·출력 경로와 실제 재생 완료 처리에 이 정책을 연결해야 합니다. 현재의 단순 화면 진입이나 프로토콜 테스트 통과를 통역 동작 성공으로 표시하지 않습니다.

## 확인한 계약

Android `translation/china/ChinaLiveTranslateClient.kt`, `LiveTranslateLanguages.kt`, `LiveTranslationInputFrame.kt`와 현재 `NativeLiveTranslation.kt` 연결부를 확인했습니다. [Alibaba 공식 문서](https://www.alibabacloud.com/help/en/model-studio/qwen3-5-livetranslate-flash-realtime)의 3.8 전용 필드도 확인했습니다. 일반 대화용 Omni와 다른 `output_modalities`, 중첩된 `audio.input.turn_detection`, `translation.language`를 사용합니다. 모델이 자동 응답하므로 대화용 response.create를 보내지 않습니다. 정상 종료는 session.finish 뒤 session.finished를 기다립니다.

기존 Android 메뉴의 12개 음성 언어 코드를 유지했습니다. 대만 표준중국어는 공통 `zh`이며 대만 억양/번체 고정을 주장하지 않습니다. 문서의 전체 최신 언어 수를 그대로 고객 메뉴에 추가하지 않았습니다.

## 추가한 코드

- `LiveTranslateProtocol`: 준비 순서, 요청 설정과 협상 응답의 형식/언어/표본율 일치, 원문/번역/발화 음성 자막의 별도 누적, 명시적 source→output 및 response→output 연결, 발화 시간, PCM 검증, 종료 후 늦은 이벤트 차단.
- `TranslationInputPolicy`: 출력을 억제할 때 연속 입력 시계가 필요한 경로에는 같은 길이의 무음 프레임을 보내고, 그렇지 않은 경로는 프레임을 보류합니다. 실제 어떤 출력이 어떤 마이크에 들어가는지는 물리 경로를 확인한 상위 소유자가 결정해야 합니다.
- `AITemporaryAccess.translationWebSocketURL`: 고정된 같은 workspace의 Singapore LiveTranslate 주소만 추가했습니다. 자격 증명은 기존 Omni와 이 두 정확한 주소에서만 꺼낼 수 있으며 다른 호스트·모델·query·scheme은 거부합니다.
- `TranslationSourceAdmission`: 정확한 항목 연결·한국어/외국어 판정, 첫 PCM 순서, 2초 대기 표시/12초 만료, 대기 8개와 PCM 1.44MB 상한, 늦은 최종 판정의 응답별 취소, 상대방 전용 모드의 최종 원문 대기. 활성 동안 단조 시계로 advance를 호출해야 합니다.
- `TranslationLanguageGate`: 이미 확인된 반대 방향 원문만 차단하는 두 번째 필터.
- `TranslationPlaybackEchoGuard`: 같은 기기의 실제 재생 및 1.5초 잔향 참조, 발화 시작 당시 참조를 30초 보존한 늦은 ASR 비교. 음향 AEC나 화자 식별이 아닙니다. 소켓/큐 수신을 실제 재생으로 처리하면 안 됩니다.
- `TranslationKoreanTarget`, `TranslationKoreanSpeechGate`: 상대방 폰 입력 → 착용자 안경 한국어 출력의 문장 검토. 일반 모드는 Android처럼 최종 자막 전 스트리밍하며 모순 판정 때 해당 응답의 남은 소리만 취소합니다. 엄격 모드도 보존했습니다. 큐 수락이 true인 PCM 이후에만 자막 승인; 최종 자막/완료 순서 역전, 엄격 모드 2초/10초 만료, 응답별 취소, 30초 PCM 상한을 처리합니다. 상위 소유자는 물리 큐 오류와 실제 재생 callback을 연결해야 합니다.
- `TranslationOutputQueue`, `TranslationPhysicalSpeaker`: 두 방향의 공용 FIFO와 물리 플레이어 계약. 같은 provider ID도 방향으로 구분하고, 1.44MB/8개 발화 상한과 재생한 바이트 기반 용량 반환을 사용합니다. 첫 PCM부터 스트리밍하지만 다음 방향은 finish와 실제 release가 끝난 뒤 120ms tail을 기다립니다. 방향별 취소, 늦은 프레임 폐기, 15초 대기/180초 발화 제한, close의 해제 대기를 구현했습니다. 준비/큐 삽입으로 재생을 표시하지 않으며 실제 스피커의 render callback을 받아야 합니다. iOS 스피커와 공용 마이크/AVAudioSession 소유자 소스를 추가했습니다. 실제 안경 출력 UID 확인과 두 소켓의 상위 소유자·고객 화면 연결은 남아 있습니다. `TRANSLATION-AUDIO.md`에 범위와 제약을 기록했습니다.
- `LiveTranslationSocket`: 명시적 시작, 임시 인증, 단일 읽기/쓰기 작업, 전송 중 프레임을 포함한 96KB/64메시지 큐, 연결 대기 12초와 종료 대기 15초, 취소/이전 세대 차단, 오류 시 자동 재접속·원음 재전송 금지.

원문과 번역을 도착 순서나 같은 화자 번호로 임의 연결하지 않습니다. 이전 항목 관계가 없는 이벤트는 관계를 만들어 내지 않으며, 내용 이벤트의 식별자가 없으면 오류 처리합니다. 음성·자막·자격 증명을 로그에 쓰지 않습니다. provider 오류 본문을 사용자에게 전달하지 않습니다.

현재 어댑터는 소켓 수명만 소유합니다. 마이크 권한/수음/재생을 직접 시작하지 않습니다. iOS 음성 환경에서 동시에 서로 다른 출력 장치를 다루는 방식과 안경 SDK PCM 경로는 별도 구현·실기기 검증이 남습니다.

## iOS 오디오 경로 확인

[Apple QA1754](https://developer.apple.com/library/archive/qa/qa1754/_index.html)는 speaker override가 입력 경로도 바꿀 수 있고, 경로 변경/중단 뒤 일반 경로로 돌아간다고 설명합니다. [A2DP 옵션 문서](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/allowbluetootha2dp)는 playAndRecord에서 A2DP 출력을 허용하며 HFP도 함께 허용하면 HFP에 우선순위가 있음을 명시합니다. 따라서 입력은 내장 마이크, 안경 출력은 확인된 A2DP UID인지 매번 검사해야 하며, 옵션을 지정한 것만으로 원하는 기기에 연결됐다고 처리하면 안 됩니다. [dataPlayedBack](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/dataplayedback)은 오디오 기기로 렌더링할 때 처리·재생 장치 지연을 포함한 완료 callback입니다. 이를 사용하는 iOS 어댑터 소스와 mixer render 관찰을 추가했으며 현재 실기기에서 검증한 결과는 없습니다.

## 검증과 한계

LiveTranslate Core XCTest 15개를 추가했습니다. 메뉴 언어별 설정, 잘못된 협상 구조/값, 준비 전 입력, 입력·텍스트 크기, 마지막 문장 종료 처리, 독립 자막 누적, 명시적 항목 연결, 발화 시간 숫자/boolean 구분, PCM 형식, 중복 완료와 늦은 콜백, 입력 시계, 정확한 인증 목적지를 검사합니다. 발화 승인 30개, 언어/에코 14개, 한국어 출력 18개를 추가했습니다. 모의 sink의 성공/거절을 분리하여 큐 거절 후 자막 승인 금지와 다음 발화 복구를 실행했습니다. 출력 FIFO 21개는 실제 Swift Task/AsyncStream과 제어 가능한 모의 스피커 callback·release barrier로 실행했습니다. 직접 Swift 컴파일·실행한 전체 Core 수는 `CORE-VERIFICATION.md`와 실행 JSON을 따릅니다.

App 소스의 Swift frontend 파싱은 SwiftUI/URLSession의 타입 검사나 실행 검증이 아닙니다. 실제 token 발급은 이전 HTTP 403 이후 다시 요청하지 않았으며 WSS·음성 전송도 없습니다. 기본 iOS broker 설정을 활성화하지 않았습니다.

공용 출력 큐는 이식했습니다. iOS 물리 스피커 어댑터 소스는 추가했습니다. 실제 안경 출력 신원 확인, wearer enable epoch와 상위 세션 복구 규칙을 이어서 연결해야 합니다. Core 관문의 실행 검증과 실제 물리 경로 통합 검증은 구분합니다. 해당 코드가 존재한다는 사실만으로 이번 iOS 구현에 포함되었다고 판단하지 않습니다. 원문이 불명확한 경우, 늦게 바뀐 언어 판정, 출력 취소/완료, 상대방 전용 모드와 통역 다시 시작을 실제 경로로 검증해야 합니다.

## 기록·착용자 전환·연결 감시 추가

`TranslationTranscript`는 Android NativeTranslationTranscript의 100항목/8000 UTF-16 단위 제한과 정확한 source→output→response 연결을 옮겼습니다. 완료 뒤 늦은 원문/연결/자막으로 같은 항목을 갱신하고 취소 결과는 기존 자막을 철회합니다. 두 마이크는 별도 인스턴스를 사용해야 합니다. `TranslationWearerEpoch`는 실제 ON/OFF 변화마다 토큰을 바꿔 이전 소켓의 응답을 다시 받지 않으며 같은 값은 재연결을 유발하지 않습니다. 상위 소유자의 실제 적용은 아직 남습니다.

`LiveTranslationSocket`에 `WebSocketHeartbeat`를 연결했습니다. 20초마다 실제 [Apple sendPing(pongReceiveHandler:)](https://developer.apple.com/documentation/foundation/urlsessionwebsockettask/sendping(pongreceivehandler:))을 사용하며 다음 기한까지 pong이 없거나 오류가 오면 연결을 종료합니다. 중복·다른 ping ID·이전 연결 callback은 무시합니다. 앱 메시지는 pong으로 인정하지 않으며 application JSON ping을 만들지 않습니다. 실제 WSS 접속 검증은 하지 않았습니다.

SDK 단일 delegate의 PCM 수신 경로는 `SDK-AUDIO-CONTRACT.md` 범위로 연결했습니다. 이 추가 입력/기록/세대/연결 감시 Core 테스트는 34개이며 전체 346개 Windows 실행이 통과했습니다. 실제 SDK 시작·종료와 안경 출력 신원, 양방향 상위 조정 및 고객 버튼 연결은 남습니다.

## 상위 세션 연결 보완

이후 `LiveTranslationSession`과 `TranslationRouter`로 앞의 관문·출력·기록·wearer epoch를 실제 세션 흐름에 연결했습니다. `TRANSLATION-SESSION.md`의 시작/종료·자원 해제·22개 통합 테스트 범위가 최신 상태입니다. 기존 “상위 소유자 미연결” 기록은 이 Core 조합에 대해서는 해소되었습니다. 실제 SDK transport·A2DP 신원·하드웨어 버튼 음성·고객 UI 및 실기기 검증은 여전히 남습니다.


## 통역 고객 화면 연결

`LiveTranslationModel`과 화면이 실제 두 소켓/오디오/SDK 세션을 생성하도록 연결했습니다. Android 화면의 두 언어 영역·마주보기·화자별 색·음소거·내 말 번역·76pt 시작/중지 버튼을 이식했습니다. iOS 출력 선택은 현재 A2DP UID와 연결된 BLE 기기에 대한 사용자 확인을 한 번만 사용하며 경로/기기 변경 시 폐기합니다. 확인 정책 8개 추가, 전체 Core 346개 통과/357개 작성입니다. App 36개는 구문 파싱만 통과했으며 화면/오디오/SDK 실행 증거는 아닙니다. broker 기본 설정은 여전히 비활성입니다. 자세한 흐름·차이·미검증 항목은 `TRANSLATION-CUSTOMER-FLOW.md`에 있습니다.
