# Android 동등 구현 작업 기록

목표: Android 고객용 앱과 같은 기능·디자인의 iOS 사용자 테스트용 최종본. 2026-10-07 사용자는 중간 승인 없이 개발·검사·수정을 계속하도록 요청했습니다. 현재 프로젝트는 **진행 중이며 최종본이 아닙니다.**

## 현재 확인한 차이와 진행 순서

| 순서 | 영역 | 완료된 소스 | 남은 구현·검증 |
| --- | --- | --- | --- |
| 1 | 앱 기반·기기 | 3개 탭·6개 메뉴, Android 색상/이미지/32개 아이콘, 4단계 첫 안내/재보기, SDK 연결/배터리/펌웨어 | 설정 상세, 실제 Xcode 빌드/안경, 전 화면 비교 |
| 2 | 카메라 | iPhone 미리보기·촬영·회전, 취소 세대, 사진 사본/OCR/갤러리·Photos 내보내기 | 실제 촬영·Photos 저장·가로 세로·권한·오류 시험, AI 답변 |
| 3 | AI 대화 | HTTP/WS/휴대폰 PCM·재생·자막, 공용 음성 lease | broker HTTP 403 원인·접속 가능 환경 확인, 안경 음성, 검색/도구/영수증, idle 회복·배경 동작 |
| 4 | 통역 | 언어 준비·두 언어 화면·마주보기·착용자 전환, 양방향 LiveTranslate 세션·소켓·관문·FIFO, iOS 수음/재생, SDK 수음 port, 사용자 확인에 따른 출력 선택·시작/중지·원본 Tina 준비/시작 안내 | 실제 SDK/출력·화면 검증, 안내 재생·자동 재연결·하드웨어 버튼 발화·background 지속·SDK 버퍼/파일 종료 정리 |
| 5 | 길 안내 | 입력·이동 수단·외부 지도, 검색 전송 동의/철회, Kakao gateway 장소 검색·결과/좌표 링크 | 검색 실행 검증, 위치·경로 동의, 경로 해석·지도·안내 상태/음성 |
| 6 | 촬영 갤러리 | 앱 내부 사진 무결성/중복/목록/삭제 | 제조사 Wi-Fi 전송, 안경 사진/동영상, 재개·Photos 저장 receipt |
| 7 | 회의 기록 | 폰 수음·30초 구간/조용한 분석·보관/복구·키워드 제목·날짜별 목록/상세 | 실기기/서버 검증, 배경 녹음 지속·지연, 안경 메모, 다른 기록 필터, 동의창·전체 화면 실기기 비교 |
| 8 | 라이브 | 고객 화면·보호 방식 | 입력 영상·인코더·송출, 실제 출력 프레임 얼굴 보호, 키 보관 |
| 9 | 개인화·시스템 기능 | 동의/철회/실행 중복 Core | Keychain/서버 어댑터·최신 동의 재검증, iOS 시스템 동작별 receipt |
| 10 | 최종 검증 | Windows 코어 346개 통과, 앱 Swift 구문 파싱·정적 검사·자료 해시 | Apple 저장소 11개 XCTest, iOS 앱 타입 검사/링크, Simulator 비교, iPhone SDK·오디오·카메라, 사용자 테스트용 서명 |

실제 기능이 미연결인 화면을 완료로 세지 않습니다. 서버 요청 성공은 사진 저장·안경 실행 성공을 뜻하지 않으며, 플랫폼별 지원 한계는 해당 상태로 표시해야 합니다.

## 2026-10-07 작업

- Android 카메라가 휴대폰 CameraX를 쓰는 경로임을 확인한 뒤 `AVCaptureSession`/`AVCapturePhotoOutput`으로 이식했습니다. 화면 미리보기 330pt·28pt 모서리, 촬영/갤러리와 사진 삭제/다시 촬영 상태를 대응했습니다. 실제 렌더 비교는 미실행입니다.
- 캡처마다 새 설정 ID를 사용하고 일치하는 완료 callback만 받습니다. JPEG 검증·방향 보정·메타데이터 제외·2048px 정규화 후 기존 로컬 자료실에 저장합니다.
- 카메라 구성/시작/촬영/중지는 전용 직렬 큐에서 수행합니다. 화면 이탈 후 권한/사진 callback 차단, 단일 촬영, 중단/실패/촬영 20초 timeout, 물리 중지 완료 후 자원 반환을 구현했습니다.
- 앱 공용 `ActivityCoordinator`를 OCR·카메라·AI 마이크/스피커에 주입했습니다. 통역·회의·송출을 붙일 때도 같은 소유자를 사용합니다.
- 카메라 lifecycle XCTest 10개를 추가해 총 90개를 작성했습니다. 당시에는 실행하지 못했으며 이후 Windows 실행 범위를 아래에 기록했습니다.
- 이어 Kakao 장소 검색을 기본 서비스로 연결했습니다. 검색어 전송 전 동의, 철회 시 취소/이전 응답 차단, 무키 고정 gateway POST, 응답 2MiB/15개 상한, 좌표/텍스트/중복 검증, 검색 결과에서 정확한 좌표를 지정한 외부 지도 연결을 구현했습니다. 현재 GPS는 전송하지 않습니다. Android와 같은 UTF-16 240자 입력 제한으로 맞췄습니다. 관련 테스트 10개 추가로 총 100개이며 실제 실행 결과는 별도입니다.
- 제공된 broker 소스는 Android/iOS 구분 없이 canonical 설치 UUID·숫자 버전 하한을 검사했습니다. 제안 iOS 값 `2026100701`과 합성 UUID로 2회 요청했으나 모두 HTTP 403이었습니다. 오류 응답에 web access challenge 징후가 있지만 정확한 원인은 확정하지 못했습니다. 임시 token/WS/음성/이미지 전송은 없었습니다. 서버 설정·키·Android 코드는 변경하지 않았습니다.
- Android `MainOmniPanel.kt`의 해시가 전날과 달라 정적 검사에서 감지했습니다. 현재 소유권/고객 화면 부분을 다시 읽고 참조 해시를 갱신했습니다. 이전 전체 파일이 없어 정확한 텍스트 변경분을 확정하지 않았습니다. 전날 참조 명세와 변경 검토 기록을 모두 보존했습니다.

## 진행을 막는 환경과 분리할 작업

작업 폴더에 Windows Swift 6.0.2를 준비해 코어 테스트를 실행했습니다. Xcode/iOS 실행 환경은 없습니다. iOS framework 링크·SwiftUI 타입 검사·시뮬레이터 렌더링·iPhone 실행을 정적 검사로 대신할 수 없습니다. 이 제약과 broker 403을 기록하되, 독립적으로 작성 가능한 미연결 기능·수명 처리·테스트 구현은 계속합니다. 최종 완료를 선언하려면 위 표의 필요한 구현과 실행 검증이 남지 않아야 합니다.

## 카메라 확인 항목

카메라 화면 진입, 권한 거절/승인/설정 변경, 연속 탭 한 번만 촬영, 준비/촬영 중 뒤로가기·홈·잠금, 촬영 중 interruption, 세로/가로 방향, 20MB/4천만 픽셀 제한, 재촬영 시 이전 사본 보존, 앱 재시작 후 재열기, 저장 공간 부족을 확인합니다. 시뮬레이터의 카메라 없음은 정상 실패 상태로 처리해야 합니다.

참고: [Apple capturePhoto](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput/capturephoto(with:delegate:))는 매 촬영의 새 settings 사용과 delegate 완료 처리를 설명합니다. [Apple uniqueID](https://developer.apple.com/documentation/avfoundation/avcapturephotosettings/uniqueid)는 요청과 완료 결과의 대응 기준입니다.

## 실행 검증과 추가 구현

- 공식 Swift 배포판을 설치 없이 추출하고 기존 C++ 도구/Windows SDK를 연결했습니다. 코어 346개 XCTest 실패 0개, Apple CryptoKit 저장소 11개 제외. 앱 Swift frontend 구문 파싱도 두 타깃 조건에서 통과했으나 iOS 타입 검사/실행을 뜻하지 않습니다.
- 테스트 발견 단계에서 MainActor 동기 테스트 6개를 비동기로 바꿔 격리 오류를 수정했습니다. 실행 소스는 원본과 SHA-256으로 대조했습니다.
- Android 첫 안내 4페이지·민트색·원본 Material 아이콘 13개를 추가했습니다. 안내 종료 전 앱 host를 생성하지 않고, 기기 내 완료 표시·백업 제외·저장 실패 시 이번 실행 진입·설정 재보기를 구현했습니다. 미연결 기능 안내 문구는 현재 iOS 상태를 명시합니다. 실제 화면 비교는 남았습니다.
- Photos 추가 전용 저장, 실제 성공 callback/생성 ID 확인, 중복·동시 작업 차단, 취소 뒤 물리 완료 receipt 보존, 불확실한 결과의 재시도 차단을 구현했습니다. 추가 전용 권한으로 타 앱의 삭제 여부를 읽지 않으며 receipt는 이번 앱 실행 동안만 보존합니다. 전체 사진 읽기 권한은 요청하지 않습니다.
- 회의용 수음/저널/조용한 WS 분석/보관 설정/최종 요약/명시적 복구를 연결했습니다. 원본 Android의 날짜 묶음·32스칼라 제목·실패 문구 제외·시간대 정렬을 이식하고 관련 35개 테스트를 추가했습니다. 실제 iPhone 수음·서버 분석은 미검증이며 배경 녹음/화면 차이를 `MEETING-INTEGRATION.md`에 남겼습니다.
- 녹음 시간·한국어 시간 표시·할 일 후보 필드를 이전 기록과 호환되게 추가했습니다. Android Omni 회의 저장은 후보를 생성하지 않으므로 iOS도 요약 문구만으로 후보를 만들지 않습니다. 원본 보관 체크박스를 회의 동의창으로 옮겼습니다.
- 전용 LiveTranslate 프로토콜/소켓을 추가했습니다. source→output/response→output 연결, 별도 원문·텍스트·음성 자막, 3.8 중첩 설정 협상, 정상 종료 tail·늦은 이벤트·96KB 출력 큐를 대응합니다. 아직 통역 고객 버튼과 물리 오디오 경로에는 연결하지 않았습니다.
- 원문 발화 승인, 정확한 항목 관계, 실제 재생 참조 기반 에코 비교, 원문 언어 필터와 한국어 출력 검토를 Android에서 이식했습니다. 늦은 최종 판정/취소/시간 만료/오디오 순서/큐 거절을 포함한 회귀 62개를 추가했습니다. 물리 출력과 고객 시작 버튼 연결은 남습니다.
- 공용 출력 FIFO와 물리 스피커 계약을 추가했습니다. 두 방향의 같은 응답 ID 격리, 첫 음성 순서, 방향별 취소, 실제 release barrier, 재생 callback, 15초/180초 timeout을 모의 스피커로 검증했습니다. 취소한 현재 발화의 재생량이 다른 발화의 용량을 차감하지 않도록 했습니다. 실제 AVAudioSession 경로와 스피커 어댑터 소스는 추가했습니다. 실기기 확인과 상위 고객 흐름 연결은 남았습니다.
- `TranslationAudioSession`과 `TranslationPCMPlayer`가 하나의 오디오 엔진으로 내장 마이크 16k 입력 및 24k 출력, A2DP UID/폰 경로 확인, 포맷 전환 때 수음 재구성, 실제 mixer render 관찰과 dataPlayedBack 완료, callback 세대·취소·해제를 처리합니다. 36개 App 파일의 두 조건 구문 파싱은 통과했지만 Apple 타입 검사·실행은 아직 없습니다.
- 검증 범위와 증거는 `CORE-VERIFICATION.md`에 정리했습니다.

## SDK 입력과 통역 상태 후속

- 1.1.5 바이너리의 성공적인 decode 경로에서 16kHz·모노·PCM16LE의 근거를 확보하고 해시·주소·선택한 disassembly를 보존했습니다. 실기기 입력 형식 확인으로 확대하지 않습니다.
- SDK의 두 PCM callback을 기본 닫힘/명시적 채널 등록/세대별 relay/32KB·64프레임 큐에 연결했습니다. 입력 누락·중복은 오류로 처리하고 연결 해제·중단은 대기 PCM을 폐기합니다. 음성 시작 명령은 아직 연결하지 않았습니다.
- Android 기록과 wearer ON/OFF 세대 정책을 이식하고 LiveTranslationSocket에 실제 ping/pong 감시를 연결했습니다. 상위 통역 소유자·실제 입력/출력 신원·고객 시작 버튼 연결은 다음 작업입니다.
- 새 Core 34개 포함 전체 346개 통과, 36개 App 파일 양쪽 조건 구문 파싱 통과. Apple 타입 검사/실행은 여전히 미검증입니다.

## 양방향 세션 통합

`LiveTranslationSession`과 `TranslationRouter`에서 두 소켓·입력 준비 차단·착용자 전환·관문/자막/출력·정상 종료 tail 및 즉시 중단을 연결했습니다. SDK stop과 출력/AVAudioSession 해제가 끝나기 전 lease를 반환하지 않습니다. 원문 ID를 소켓 세대로 구분해 OFF→ON 뒤 같은 ID가 재사용돼도 이전 발화와 연결되지 않습니다. 실제 URLSession 및 AVFoundation 어댑터가 새 계약을 구현하며 SDK 입력 transport/안경 출력 신원/고객 화면은 후속입니다. 통합 22개 포함 전체 346개 통과; 범위는 `TRANSLATION-SESSION.md`에 있습니다.

SDK 추가 대조에서 Android startTranslation→AudioDnsStreamStart, stopTranslation→AudioDnsStreamStop를 확인했습니다. iOS setAudioCtrl의 DNS stop 분기에 Documents/Audio 원음 파일 생성/디코딩 경로가 있어 저장·버퍼 수명까지 확인한 후 실제 입력을 연결해야 합니다. 이 발견은 `SDK-AUDIO-CONTRACT.md`의 보완 항목이며 실행한 SDK 동작은 아닙니다.


## SDK 임시 파일과 준비 실패 처리

SDK 전용 파일 관리 10개와 준비 실패 후 재시도 1개를 추가했습니다. 현재 전체 357개 작성, Windows 346개 통과, Apple CryptoKit 11개 미실행입니다. 실제 임시 파일 I/O, 두 파일만 삭제, 다른 파일/폴더 보존, hard link 거부, 실패 후 이전 callback 차단을 확인했습니다. SDK 활성화 전 복구와 활성 중 보호 재적용은 소스에 연결했지만 iOS 보호 속성/백업과 SDK 종료 후 정리는 실기기 검증 전입니다. `SDK-AUDIO-SCRATCH.md`에 연결 범위와 남은 동작을 기록했습니다.


## SDK 통역 수음 제어 연결

`GlassesTranslationCapture`를 단일 SDK delegate의 DNS 3/5 명령, 제어 응답 및 translation PCM에 연결했습니다. 초기 stop 응답/관찰 구간 → start 응답/PCM → active 순서, 즉시 입력 차단, 종료 관찰과 기한, 실패 후 같은 물리 연결 재사용 차단을 구현했습니다. 정렬된 bounded callback 큐는 PCM과 제어 응답을 함께 처리합니다. 새로운 상태/큐 16개와 모의 port 통합 4개를 포함해 Core 346개가 통과했습니다. 총 357개 작성 중 Apple 저장소 11개는 미실행입니다. 36개 App 파일은 구문 파싱만 했습니다. 실제 SDK 응답·내부 decoder 완료·출력 신원·고객 화면 연결은 남아 있으며 `SDK-TRANSLATION-CAPTURE.md`에 명시했습니다.


## 통역 고객 화면 연결

`LiveTranslationModel`과 화면이 실제 두 소켓/오디오/SDK 세션을 생성하도록 연결했습니다. Android 화면의 두 언어 영역·마주보기·화자별 색·음소거·내 말 번역·76pt 시작/중지 버튼을 이식했습니다. iOS 출력 선택은 현재 A2DP UID와 연결된 BLE 기기에 대한 사용자 확인을 한 번만 사용하며 경로/기기 변경 시 폐기합니다. 확인 정책 8개 추가, 전체 Core 346개 통과/357개 작성입니다. App 36개는 구문 파싱만 통과했으며 화면/오디오/SDK 실행 증거는 아닙니다. broker 기본 설정은 여전히 비활성입니다. 자세한 흐름·차이·미검증 항목은 `TRANSLATION-CUSTOMER-FLOW.md`에 있습니다.


## 원본 통역 안내 음성

Android의 translation_preparing/translation_ready PCM을 그대로 가져와 번들 asset catalog에 넣고 SHA-256·길이를 검증합니다. 준비 안내→두 소켓 준비→시작 안내/물리 해제·250ms tail→SDK 입력 순서입니다. 음소거/취소/7초 재생 기한과 해제 barrier를 구현했고 안내 10개·상위 세션 2개를 추가해 전체 Core 346개가 통과했습니다. 취소 중 안내 반환이 실패 화면으로 바뀌는 경합도 고쳤습니다. `TRANSLATION-STARTUP-NOTICES.md`에 실행 범위와 Android 자동 복구/버튼 미이식 차이를 기록했습니다.

## 통역 자동 복구 연결

Android의 지수 지연·사용량/인증/입력 오류 제한을 이식하고 전체 정리 후 새 시도를 만드는 `LiveTranslationRun`을 고객 화면에 연결했습니다. 자막·설정을 유지하고 안내/음성을 재전송하지 않으며 복구 대기·협상·정리 중 취소를 처리합니다. 정책 6개·Core 통합 10개 추가, 전체 362개 실행/373개 작성입니다. 오디오/SDK 오류는 네트워크 재시도와 구분합니다. Apple 실행은 미검증이며 SDK 스트림 유지와 background/버튼 차이는 `TRANSLATION-RECOVERY.md`에 남겼습니다.

## 목적지에서 경로 미리 보기 연결

CoreLocation 사용 중/정확한 위치 확인과 별도 좌표 전송 동의를 연결하고 Android Kakao 도보/대중교통 계약·엄격한 codec·구간 카드를 이식했습니다. Core 정책/계약 13개·planner 모의 포트 6개 추가로 총 392개 작성/381개 Windows 통과입니다. 37개 App 파일은 양쪽 조건 구문 검사만 했습니다. 실제 위치·경로 API·이동 추적·지도·음성·화면 비교는 남아 있으며 `NAVIGATION-INTEGRATION.md`에 차이를 기록했습니다.

## 보행 엔진과 경로 개요

Android의 실제 geometry 검증, 순차 창 진행·GPS 불확실성·이탈/복귀·도착/경로 끝 구분·기준점/발화 정책과 북쪽 기준 경로 개요를 이식했습니다. 도보 미리 보기에는 260pt 경로 개요를 연결했습니다. 23개 새 합성 테스트 포함 404개 실행/415개 작성입니다. 기존 BLE timeout 테스트의 고정 30ms 경합은 실제 상태의 bounded 대기로 고쳤습니다. Apple 구문 파싱은 38개 App 파일이며 타입/렌더/GPS/TTS/실외 검증은 미완료입니다. 지속 안내 연결은 `WALKING-GUIDANCE.md`의 다음 작업입니다.

## 보행 전경 안내 연결

안내 시작 시 이전 출력 정리 후 새 현재 위치와 경로를 요청하고, Core session에 CoreLocation·한국어 시스템 TTS·시작/중지/다시 듣기/음소거를 연결했습니다. 18개 세션 모의 테스트와 2개 경로 handoff 테스트를 더해 Core 424개가 통과했습니다. Apple 앱 소스는 41개이며 타입/실기기 검증은 아직입니다. background·도로 배경 지도·대화 pause/resume 동등성은 남았습니다.

## 보행 background와 알림 제어

WhenInUse로 전경 시작한 보행만 location/audio background mode에서 유지하도록 연결했습니다. 시작/중지 때 background 위치 표시를 켜고 끄며 자동 재실행이나 위치 저장은 없습니다. 알림에는 좌표 없이 세션 식별자를 넣고 오래된/종료된/다른 안내의 명령을 거부합니다. 새 제어 테스트 6개 포함 430개 Core 테스트가 통과했습니다. SwiftUI/UIKit/UserNotifications/잠금 GPS/TTS는 기기 검증 전입니다. 실제 지도 클라이언트/정책 Android 소스를 추가로 읽어 후속 범위를 확인했습니다.

## 카카오 도로·건물 지도 연결

Android의 WGS84 범위/마커/줌 정책·800×560 PNG·전체 로고 표시·수동 중심 변경·250ms 요청 합침을 이식했습니다. CoreLocation 경로 요청의 실제 출발지를 보존하고 preview/session 지도에 전달합니다. 별도 로컬 지도 키는 iPhone Keychain으로 보관하며 운영/Android 키를 복사하지 않았습니다. 18개 새 합성 검사 포함 Core 448개가 통과했습니다. App 소스 45개 구문 파싱과 실제 Apple 타입/렌더/Keychain/HTTP 검증은 구분합니다.

## 선택적 회전 지점 기준점 연결

Android의 turn-start anchor, 거리/경로 corridor/이름/ID/address 선별과 CS2→BK9 fallback을 이식했습니다. 독립 4초 기한·동시 2개·최대 6개 지점이며 늦은 결과는 새 안내/중지/도착을 덮어쓰지 못합니다. 보행 GPS 시작과 음성을 조회와 분리했습니다. 정책 10개·조회 9개·세션 통합 3개 추가로 Core 470개가 통과했습니다. iOS 실제 카카오 조회·Keychain·렌더/음향 검증은 남았습니다.

## 대화 사이 보행 음성 조정

보행 안내/AI 대화 음성 조정과 실제 공용 mailbox 검사를 추가했습니다. 새 21개 포함 Core 491개 통과/전체 502개 작성이며 Apple 앱·음향 실행 검증은 남았습니다. 상세 동작과 경합 시 중단 정책은 WALKING-GUIDANCE의 음성 조정 절을 참조합니다.

## AI 대화 응답 제한과 유휴 연결 복구

AI 대화의 응답 35초/180초 제한, WebSocket ping/pong, 유휴 만료 조건의 28초 빈 연결 복구를 소스에 연결했습니다. 새 15개 포함 Core 506개 실행 통과/517개 작성이며 Apple 실제 연결·음향 복구는 미검증입니다. 상세는 VOICE-INTEGRATION의 응답 기한 절을 참조합니다.

## AI 마이크 입력 감시와 캡처 복구

AI 대화에 8초 입력 프레임 감시·휴대폰 캡처 1회 재시작·재실패 종료를 연결했습니다. 이전 capture/transport 프레임을 새 입력 증거로 쓰지 않습니다. 새 10개 포함 Core 516개 통과/527개 작성이며 Apple 실제 복구는 미검증입니다. VOICE-INTEGRATION의 입력 프레임 절에 범위를 기록했습니다.

## 안경 영상·이미지 설정

Android의 영상·이미지 설정 화면과 iOS SDK running status→write/readback 경로를 연결했습니다. Core/모의 포트/연결 상태 13개 추가로 전체 529개 실행 통과/540개 작성입니다. 실제 SDK 쓰기 ACK·기기 동작·SwiftUI 렌더는 미검증이며 SDK-REVIEW의 영상·이미지 절에 제한을 기록했습니다.

## 2026-10-07 안경 파일 수신 기반

제공 iOS SDK 예제와 Android OriginalPhotoTransferPolicy/OriginalPhotoWifiReader의 `media.config` 프로토콜을 확인했습니다. `GlassesMediaEndpoint`는 canonical RFC1918 IPv4 HTTP 주소만 받고 인증 정보/쿼리/fragment/escape/경로 이탈을 거절합니다. index는 엄격한 UTF-8, 512 KiB/4096행 제한이며 상대 경로 각 부분을 검증합니다. 사진 구분은 완전한 이전 목록에 유일하게 추가된 JPEG만 인정하고 파일명 시각으로 ‘최신’을 추측하지 않습니다.

`GlassesMediaHTTP`는 전송별 ephemeral URLSession, redirect 거부, cellular 차단, HTTP 200/정확한 URL/길이 검사를 사용합니다. 파일 본문은 64 KiB 단위로 생성된 보호 임시 파일에 쓰고 JPEG 48 MiB/기타 2 GiB 상한을 적용합니다. 끝까지 받은 바이트 수와 디스크 크기를 확인해야 반환합니다. 반환은 파일 수신만 증명하며 디코더·로컬 보관함·Photos 저장 성공을 뜻하지 않습니다. 원격 삭제 API는 호출하지 않습니다. **현재 이 기반은 고객 갤러리 버튼에 연결하지 않았습니다.** Wi-Fi 연결 소유권, peer 확인, 종료, 파일 유형별 수락/중복/지속 저장이 뒤따라야 합니다.

iOS 17의 ATS IP 제한에 맞춰 RFC1918 세 CIDR에만 HTTP 예외를 두고 로컬 네트워크 사용 설명을 추가했습니다. 전역 임의 HTTP 예외는 없습니다. private URL 검증만으로 연결된 상대가 안경임을 보장하지 않으므로 별도 Wi-Fi 연결 검증이 필요합니다. 근거: [Apple NSExceptionDomains](https://developer.apple.com/documentation/BundleResources/Information-Property-List/NSAppTransportSecurity/NSExceptionDomains), [Apple 로컬 네트워크 접근](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).

추가 12개 테스트는 주소·경로 경계, 한 번의 URL 인코딩, 목록 인코딩/행/바이트 제한, 모호한 신규 사진, 넘침/과대/미완료 바이트 수신을 검사합니다. 전체 Core 541개 실행 통과/552개 작성, CryptoKit 11개 미실행입니다. HTTP/iPhone Wi-Fi/Photos/SDK 실기기 실행 및 Apple 플랫폼 빌드는 미검증입니다. 참조 해시는 `Verification/media-index-reference.json`입니다.

## 2026-10-07 FILE 모드·임시 Wi-Fi 전송 소유권

`GlassesFileLinkPolicy`와 단일 VendorGlassesDriver delegate를 연결했습니다. 현재 BLE 기기/물리 연결 세대/작업 UUID를 묶고 8초 fresh running status 검사 후에만 FILE AP enter를 보냅니다. 기존 FILE/LIVE/녹음/녹화/촬영/통역/AI/OTA 중이면 enter/exit 모두 보내지 않습니다. enter 후 URL과 fileSync=true가 모두 있어야 SDK 준비를 알리며 actionResult 0은 성공 근거로 사용하지 않습니다. 잘못된 주소, 거절, 30초 초기화 기한, 연결 소실, ready 상태의 8초 상태 응답 소실은 전송을 정리합니다. 종료는 자신의 enter에만 exit를 보내며 새 fileSync=false를 받아야 확인합니다. 8초 뒤 종료를 확인하지 못하면 false receipt를 남기고 해당 물리 연결 세대의 새 미디어/수음 작업을 차단합니다. foreground 재진입으로 제한이 풀리지 않습니다. SDK callback 자체에 요청 ID는 없어 지연·중복·제조사 상태 보고를 실제 안경에서 검증해야 합니다.

`GlassesHotspot`은 앱 전체에서 한 NEHotspotConfiguration 적용만 소유합니다. 전송마다 생성한 TANOCI- 접두 임시 SSID/32자 임시 passphrase, joinOnce=true를 사용하고 값을 앱 설정/로그에 기록하지 않습니다. apply callback만으로 연결 성공이라고 하지 않고 fetchCurrent의 SSID 일치를 확인한 뒤 알립니다. 이후에도 연결 상실과 확인 응답 소실을 감시합니다. 취소·실패 시 이 작업의 SSID만 제거합니다. apply가 아직 진행 중이면 새 작업을 받지 않고, 늦은 callback 후 다시 제거한 뒤 configured SSID 목록에서 사라졌음을 확인합니다. 종료 폴링은 60초 뒤 멈추되 미확인 소유권은 유지하고 늦은 callback/명시적 재시도에 재확인합니다. 이는 임시 설정 제거 확인이며 이전 Wi-Fi/인터넷의 복원을 증명하지 않습니다. nil SSID를 연결 성공이나 복원 증거로 사용하지 않습니다.

Apple 공식 문서에서 [apply 성공이 실제 접속을 뜻하지 않음](https://developer.apple.com/documentation/networkextension/nehotspotconfigurationmanager/apply(_:completionhandler:)), [joinOnce의 포그라운드 수명](https://developer.apple.com/documentation/networkextension/nehotspotconfiguration/joinonce), [fetchCurrent의 앱 설정 네트워크 조건 및 Wi-Fi 정보 entitlement 필요](https://developer.apple.com/documentation/networkextension/nehotspotnetwork/fetchcurrent(completionhandler:))를 확인했습니다. 실기기 target에만 Hotspot Configuration/Access Wi-Fi Information entitlement를 지정했습니다. 실제 Apple App ID/provisioning에는 아직 적용하지 않았습니다. 고객의 iPhone에서는 OS Wi-Fi 접속/로컬 네트워크 동의가 필요하며, 개발 중 자동으로 승인했다는 의미는 아닙니다.

`GlassesMediaConnection`은 glassesMedia lease를 획득하고 SDK FILE 준비→실제 임시 SSID 확인→읽기 전용 HTTP 클라이언트 생성 순서를 관리합니다. open 전체 70초, 준비 후 20분 기한입니다. 실패/취소/연결 상실은 HTTP 세션을 먼저 중단한 뒤 SDK와 Wi-Fi를 정리합니다. close는 최대 10초 동안 두 종료 receipt를 기다리고 미확인을 성공으로 바꾸지 않습니다. 원격 삭제나 기존 사용자 Wi-Fi 설정 제거는 하지 않습니다. **아직 고객 갤러리 버튼에서 이 연결을 생성하지 않습니다.** 파일의 사진·영상·녹음 구분/검증/중복 방지/지속 저장 및 Photos 수락과 함께 연결해야 합니다.

이번 단계에서 FILE 정책 14개와 hotspot 정책 10개를 추가하여 Core 565개 실행 통과/576개 작성입니다. 별도로 실제 App `GlassesMediaConnection.swift`를 그대로 복사해 Windows에서 모의 SDK/hotspot/HTTP와 타입 검사·실행한 8개 검사가 통과했습니다. 이 8개는 Core 565개에 포함하지 않습니다. 준비 순서/공유 자원 충돌/취소 후 늦은 callback/연결 중 기기 상실/권한 거절/실행 중 상실/중복 실패/미확인 종료/동기 거부를 검사합니다. 근거는 `Verification/media-connection-harness.json`과 동봉 Stubs/Tests입니다. 이는 Apple framework typecheck, NetworkExtension 실행, BLE/HTTP 실기기, 실제 화면 검증을 대체하지 않습니다. App 전체는 두 구성의 Swift frontend 구문 검사만 통과했습니다.

실기기 필수 확인: 임시 AP SSID/passphrase를 펌웨어가 실제 반영하는지, action/URL/status 순서, fileSync의 전송 수명, 1초 상태 조회의 SDK 처리, OS 접속 거절/늦은 승인/이미 접속/로컬 네트워크 거절, hotspot 정보 entitlement 서명, 인위적 Wi-Fi 전환과 BLE 끊김, background/잠금/취소, 지연된 apply 뒤 설정 제거, HTTP 도중 취소, 전송 종료 후 원래 네트워크 복귀 상태입니다.

## 2026-10-07 안경 갤러리 원본 수입·Photos 저장 연결

Android GalleryScreen, ImportedMediaFiles/ImportedVideoFiles, ImportedVideoExportWorker와 VideoExportPanel을 다시 대조했습니다. 고객의 ‘안경 → 폰 갤러리 저장’ 버튼을 실제 SDK FILE mode→임시 Wi-Fi→media.config→순차 HTTP 수신→원본 검사/보관→연결 정리→Photos 추가 저장 경로에 연결했습니다. 체험 연결은 실제 수입에 쓰지 않습니다. 백그라운드 진입/사용자 중지/연결 상실 때 HTTP를 취소하고 해당 Wi-Fi/SDK 전송을 정리합니다. Photos 작업을 위해 Wi-Fi를 유지하지 않습니다. 알려지지 않은 확장자는 안경에 남기고 개수를 안내하며 원격 삭제 API는 사용하지 않습니다.

새 ImportedCaptureStore는 기존 카메라 정규화 JPEG 보관함과 별도입니다. 원본을 축소·재인코딩하지 않고 생성한 UUID 파일명으로 복사하며, 스트리밍 SHA-256과 정확한 파일 크기를 복사 전후로 검사하고 원자적으로 색인을 씁니다. 원본 이름은 메타데이터로만 보관하며 경로에 사용하지 않습니다. 같은 내용은 파일명이 바뀌어도 한 항목/한 Photos 저장으로 합칩니다. 손상·미래 schema·불일치 파일을 빈 보관함으로 덮지 않습니다. iOS 파일 보호를 지정했습니다. 영구 보관함에 색인되지 않은 crash orphan은 삭제하지 않고 보존합니다.

사진 JPG/JPEG/PNG/WebP는 ImageIO 형식/완결/단일 이미지/크기/썸네일 디코딩을 확인하고 원본을 보관합니다. MP4/M4V/MOV/3GP는 Android와 같은 최상위 ISO box EOF 검사와 AVFoundation video track/재생 가능/양수 duration을 확인합니다. Opus는 OS가 재생 가능한 경우 재생 정보를 보관하고, 확인할 수 없으면 원본만 보관하여 그 사실을 표시하고 공유를 제공합니다. **임의의 Opus 원본을 iPhone에서 재생할 수 있다고 주장하지 않습니다.** 사진 48 MiB/영상 2 GiB/Opus 512 MiB 상한과 순차 수신을 적용했습니다. 원본 SHA 계산은 CryptoKit 어댑터이며 Windows 저장소 검사는 모의 해시로 파일 복사·비교·거부 동작을 검증합니다.

Photos는 추가 전용 권한으로 원본 파일 사본을 요청합니다. 실제 performChanges completion과 placeholder 식별자를 받아야 성공 처리합니다. 제출 전에 저장 pending/작업 UUID를 영구 기록하고, 성공 receipt를 취소 이후에도 저장합니다. 확실한 미저장은 재시도 가능으로, 불명/앱 종료 중 pending은 확인 필요로 유지합니다. 따라서 재실행/재수입/중복 버튼이 Photos에 같은 항목을 자동 재제출하지 않습니다. receipt 기록 실패 후에도 성공으로 표시하거나 자동 재제출하지 않습니다. 기존 카메라의 수동 JPEG 내보내기 이력은 별도의 기존 수명 범위이며 이 새 저널과 같다고 주장하지 않습니다.

갤러리의 문구·3열 정사각 타일·시간/크기·진행 패널·중앙 상세 화면·사용자가 연 항목의 반복 재생을 Android 기준으로 바꿨습니다. 썸네일은 256px/상세 사진 1280px, 메모리 캐시는 16 MiB/128개 상한입니다. 영상/녹음 재생은 AVAudioSession 전체 오디오 lease를 먼저 확보하고 닫기·백그라운드·인터럽트·출력 제거 때 중지합니다. 음성 대화/회의와 오디오 세션을 덮어쓰지 않으며 세션 비활성화 실패 시 lease를 유지하고 정리를 재시도합니다. 기존 카메라에서 선택/촬영한 정규화 JPEG와 기록은 삭제하지 않습니다. 일반 안경 갤러리는 새 원본 보관함을 표시합니다.

파일 저장소/Photos 저널 16개와 컨테이너 6개 검사 추가로 Core 587개 실행 통과/598개 작성입니다. 테스트에서 디렉터리 URL의 trailing-slash 표기 차이로 정상 임시 파일을 거절하는 오류를 발견해 표준화된 실제 path로 비교하도록 수정했습니다. 복사 후 해시 불일치/원본 변화/파일 누락/색인 손상/재실행 pending/재시도 stale receipt/취소 뒤 실제 성공 receipt도 검사합니다. 별도로 정확한 갤러리 관리자 소스를 Windows에서 모의 Combine/플랫폼과 타입 검사했고 실행 시험은 아닙니다. 연결 소유자 모의 실행 8개는 별도 근거를 유지합니다. **Apple SDK 전체 타입 검사, iOS 앱 빌드, 렌더, 실제 BLE/Wi-Fi/Photos/AVFoundation은 미검증입니다.**

남은 동등성: Android TimeMachine 영역, 수신 byte 속도/정밀 진행률, 기존 전송 중 캐시 정리·프로세스 종료 후 임시 파일 회수, 원래 갤러리 자동 백그라운드 export에 대응하는 iOS 재개, Photos의 TANOCI 이름 앨범/시스템 갤러리 열기, pending 저장의 사용자 확인·해소 흐름, 실제 Opus 포맷 디코딩입니다. iOS 화면에는 확인하지 않은 TANOCI 앨범이나 백그라운드 자동 저장을 표시하지 않았습니다. Core 검사 통과는 이 항목들의 완료를 뜻하지 않습니다.

공식 API 근거: [Photos 파일 추가와 실제 완료 처리](https://developer.apple.com/documentation/photos/phassetcreationrequest/addresource(with:fileurl:options:)), [AVFoundation 비동기 트랙 조회](https://developer.apple.com/documentation/avfoundation/avasset/loadtracks(withmediatype:completionhandler:)), [비동기 영상 프레임](https://developer.apple.com/documentation/avfoundation/avassetimagegenerator/image(at:)), [로컬 hard link](https://developer.apple.com/documentation/foundation/filemanager/linkitem(at:to:)). typed 임시 영상 링크는 이 앱의 수신 파일에만 만들고 검사 뒤 제거합니다.

## 2026-10-07 갤러리 저장 재개·백그라운드 작업 연결

Android ImportedVideoExportWorker의 영구 대기열/재시도 역할에 대응하는 iOS 저장 처리기를 추가했습니다. CaptureLibrary가 원본 저장소와 CaptureExportCoordinator를 앱 프로세스 전체에서 한 개씩 소유합니다. 화면과 BGProcessingTask가 같은 처리기를 사용하며 동시 batch를 거절합니다. Photos 요청 전의 pending 저널과 실제 완료 receipt 원칙은 유지합니다. pending/결과 불명은 자동 재제출하지 않습니다. 실패를 확실히 확인한 파일만 자동 재시도하며 파일별 총 3회 한도입니다. ‘저장 다시 확인’의 명시적 동작은 그 파일의 새 재시도 예산을 시작합니다. 원본 누락/손상도 재시도 한도를 소모해 끝없는 background 재예약을 막습니다. 구형 v1 저널의 저장 성공/불명 이력은 보존하면서 시도 횟수를 읽습니다.

전경에서 작업을 시작하기 전에 UIKit background assertion을 요청합니다. 안경 HTTP/FILE 연결은 background 진입 즉시 취소·정리하고, 이미 제출한 Photos 저장은 assertion 동안 실제 완료를 기다립니다. assertion을 받지 못했거나 시간이 만료되면 후속 작업을 취소합니다. 만료 handler는 assertion을 먼저 종료하고, 늦게 도착한 Photos 성공은 여전히 저널에 기록합니다. SDK 종료는 Photos callback을 기다리지 않습니다. 전경 복귀는 기존 추가 전용 Photos 권한이 있을 때에만 자동 대기열을 재개하며 시스템 권한 창을 띄우지 않습니다. 백그라운드 작업은 안경 검색·연결·촬영·네트워크 요청을 시작하지 않습니다.

AppDelegate 시작 시 BGProcessingTask를 등록하고 Info.plist에 processing/해당 bundle identifier만 추가했습니다. 기존 권한과 저장 대기 파일이 있을 때만 예약하고 이 기능의 예약만 취소·대체합니다. 외부 전원이나 네트워크는 요구하지 않습니다. 앱에 보관된 원본만 사용합니다. scheduling 거부/OS 시간 만료/중복 launch/Photos 미확정은 성공으로 기록하지 않습니다. OS가 background 실행을 허용하거나 정해진 시각에 실행한다고 보장하지 않습니다. 사용자 화면에도 이를 보장하는 문구를 넣지 않았습니다.

Core 저장 처리기·재시도·구형 저널 검증 11개를 추가해 **609개 작성 / Windows Core 598개 실행 통과**입니다. Apple CryptoKit 11개는 여전히 미실행입니다. 정확한 App 갤러리 모델을 모의 Combine/HTTP/SDK/Photos와 실행한 **15개**, 정확한 background 소유자를 모의 UIKit/BGTaskScheduler/Photos와 실행한 **8개**도 통과했습니다. 정상 완료/즉시 만료/허가 없음에서 assertion 종료가 중복되거나 누락되지 않는지, 실제 Photos callback 전 성공 처리하지 않는지, 만료 후 늦은 receipt를 보존하는지, 권한 없는 자동 재개가 요청·시도 횟수를 소비하지 않는지 확인했습니다. 모의 API의 격리 선언은 Apple SDK의 실제 타입 검사를 대신하지 않습니다. 이 별도 23개를 Core 598개에 합산하지 않았습니다.

검증 자료는 Verification/gallery-integration-harness.json, capture-background-harness.json, windows-core-tests.json과 동봉한 mock/test 소스입니다. 사용한 Core 및 정확한 App 소스 해시를 기록했습니다. 정적 검사 53개, iPhone/Simulator Swift frontend 문법 검사도 갱신합니다. **Mac/Xcode 전체 타입 검사·링크·실제 iOS Photos/백그라운드 실행·화면 비교는 아직 미검증이며 최종본이 아닙니다.** 남은 갤러리 동등성은 temp crash 회수, 실제 Opus 재생, TANOCI 앨범/시스템 갤러리 열기, TimeMachine, byte 진행률, 결과 불명 저장의 사용자 확인 흐름입니다.

API 근거: [BGProcessingTaskRequest](https://developer.apple.com/documentation/backgroundtasks/bgprocessingtaskrequest), [beginBackgroundTask](https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(expirationhandler:)), [backgroundTimeRemaining](https://developer.apple.com/documentation/uikit/uiapplication/backgroundtimeremaining). 실제 실행 시점과 남은 시간은 iOS가 결정합니다.

추가 수정: 갤러리 영구 원본/색인을 `completeUntilFirstUserAuthentication`으로 보호하여 첫 잠금 해제 후 잠금 중 저장 처리가 접근할 수 있도록 했습니다. 기존 v1 파일 속성은 검증한 앱 경로에만 batch 전에 이관합니다. 속성 이관 실패는 파일별 자동 재시도 예산을 소비하지 않습니다. 원본 바이트를 바꾸지 않으며 iOS 잠금/재부팅 실행은 미검증입니다. [Apple 파일 보호 근거](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication).

## 2026-10-07 안경 수신 임시 파일 복구·현재 파일 진행률

Android GalleryScreen의 MediaTransferPanel/formatSpeed 및 M08EConnection의 전송 callback을 대조했습니다. 갤러리에는 완료 파일 수와 별도로 **현재 파일** 수신 퍼센트/KB/s 또는 MB/s를 표시합니다. Content-Length를 모르면 퍼센트를 만들지 않고 미정 진행으로 표시합니다. 실제 URLSession 수신 바이트를 64 KiB 처리 경계에서 측정하고 일반 UI 갱신은 최대 초당 4회입니다. 시작/마지막 수신은 강제 갱신하며, 파일 복사·검사·Photos 저장 완료는 수신 퍼센트와 구분합니다. 단조 증가 시간/바이트 검증, 0시간·역행·범위 초과 입력 거부를 적용했습니다. 전체 가져오기 UUID와 현재 파일 UUID를 모두 확인하여 이전 파일/이전 가져오기/취소된 작업의 늦은 진행률이 현재 화면을 덮지 않습니다. 종료/취소 뒤에는 속도 표시를 지웁니다.

새 CaptureScratchSpace는 앱 프로세스 전체에서 한 개이며 첫 임시 경로 발급 전 복구를 완료합니다. 앱 시작도 같은 actor의 복구를 호출하므로 시작 작업과 수신이 경합해도 살아 있는 수신 파일을 청소하지 않습니다. 신뢰하는 앱 temp 디렉터리의 직접 자식 중 정확한 `tanoci-glasses-UUID.part` 및 `tanoci-media-inspection-UUID.<지원 확장자>` 정규 파일만 삭제합니다. 다른 이름·영구 원본·중첩 폴더·심볼릭 링크·일치 이름의 디렉터리는 유지하며 재귀 삭제하지 않습니다. 새 작업이 시작된 프로세스에서는 복구를 반복하지 않습니다. 수신과 검사 중의 정상/취소 정리는 기존 defer로 계속 수행합니다. 삭제 바이트 합계는 하드링크가 중복 계산될 수 있는 논리 길이이며 실제 확보된 디스크 공간이라고 주장하지 않습니다.

영상 검사 링크도 공용 임시 공간이 생성합니다. 실제 정규 파일, 동일 파일 식별자, 2개 이상 링크 수를 확인해야 반환합니다. 심볼릭 링크나 단순 사본을 하드링크로 간주하지 않으며 실패하면 그 작업에서 만든 링크만 제거하고 원본은 보존합니다. Windows 시험 중 Swift 6.0.2 Foundation의 `linkItem`이 심볼릭 링크를 만드는 것을 파일 속성과 링크 목적지로 확인했습니다. 따라서 Windows 테스트의 링크 어댑터는 실제 NTFS `CreateHardLinkW`를 사용합니다. 제품의 iOS 기본 어댑터는 FileManager.linkItem이고 실제 iOS 실행은 미검증입니다. 심볼릭 링크 차단 검사를 약하게 만들어 통과시키지 않았습니다.

새 임시 파일 I/O 11개와 진행률 5개로 **625개 작성 / Windows Core 614개 실행 통과**입니다. 정확한 갤러리 App 소스의 모의 통합은 늦은 진행 callback 검사 3개를 추가해 **18개** 통과했습니다. background 소유자 모의 8개와 연결 소유자 모의 8개는 별도 근거입니다. Apple CryptoKit 11개, 실제 URLSession/Wi-Fi 속도·iPhone 렌더·APFS 링크·잠금 상태는 여전히 미검증입니다. 정적 검사 55개와 Swift frontend 구문 검사 증거를 갱신했습니다. 아직 최종본이 아닙니다.

남은 갤러리 동등성은 실제 Opus 컨테이너 재생, TANOCI Photos 앨범/시스템 갤러리 열기, TimeMachine, 불명 Photos receipt의 사용자 확인 흐름 및 실제 기기 검증입니다. 영구 보관함의 색인되지 않은 원본은 계속 보존합니다. 이 임시 파일 정리가 그 파일을 삭제하지 않습니다.

## 2026-10-07 타임머신 RTSP 기반

Core GlassesRTSPEndpoint와 RTSPWireDecoder/RTSPRequest를 추가했습니다. SDK/Wi-Fi 소유자가 제공하는 private IPv4 RTSP endpoint만 허용하고, 상대 SDP control URI를 풀 때 host/port를 유지합니다. 인증정보·공개 host·fragment·요청 줄 주입을 거절합니다. 실제 네트워크 접속을 수행하는 단계는 아닙니다.

TCP의 임의 분할/여러 메시지 결합과 `$` interleaved RTP/RTCP framing을 해석합니다. header 8 KiB, body 64 KiB, 미처리 입력 256 KiB, batch 이벤트 1024개 한도를 두었습니다. CSeq와 body 길이를 검사하고 중요 header 중복/접힌 header/HTTP chunked 표기를 거절합니다. malformed 입력 이후 같은 decoder를 재사용하지 않습니다. SDP body 속 `$`를 영상으로 오인하지 않고 EOF의 불완전 packet을 완료 처리하지 않습니다. 읽기용 OPTIONS/DESCRIBE/SETUP/PLAY/GET_PARAMETER/TEARDOWN 요청만 생성하며 외부 문자열이 CSeq/User-Agent/길이를 덮거나 새 header를 삽입할 수 없게 했습니다. 서버 발신 control도 데이터로 구분하며 그 target을 자동 실행하지 않습니다.

16개 XCTest를 추가해 전체 641개 작성 / Windows Core 630개 실행 통과입니다. 각 TCP 분할 위치, binary/body 경계, URL peer 변경, header 위조·중복·길이 초과·미완료 EOF·오류 후 재사용을 검사했습니다. 이는 **RTSP 규격의 제한된 framing/주소/요청 기반**이며 전체 RTSP 플레이어·실제 안경·iOS 빌드 시험이 아닙니다.

## 남은 연결

1. SDP의 H.264/90kHz video track과 parameter sets, RTP sequence/timestamp/fragment 복원.
2. 15초 keyframe 순환 버퍼, 시간/크기/프레임 손실 한도, 클립의 0초 timestamp 재설정.
3. Network.framework 수신/RTSP 세션·keepalive/종료, SDK LIVE·임시 Wi-Fi의 공유 자원 소유권.
4. iOS 영상 처리/MP4 완료 확인/원본 저널/Photos 결과, 시작·버퍼·녹화·저장·복구 상태의 실제 customer UI.
5. 타임머신 갤러리/최근 6개/전체 보기/재생, 실제 iPhone 영상·lock/background·열/배터리·오디오 충돌 검증.

규격 근거: [RTSP 1.0](https://www.rfc-editor.org/rfc/rfc2326.html), [H.264 over RTP](https://www.rfc-editor.org/rfc/rfc6184.html), [RTP](https://www.rfc-editor.org/rfc/rfc3550.html). 자세한 읽기 범위와 원본 해시는 Verification/timemachine-reference.json에 있습니다. 네트워크/안경/마이크를 실제로 켜지 않았습니다.

## 2026-10-07 영상 복원·버퍼와 고객 노출 재확인

## H.264 패킷과 순환 버퍼

H264RTPAssembler는 RTP v2의 CSRC/extension/padding을 해석하고 single NAL·STAP-A·FU-A를 복원합니다. sequence wrap·중복·늦은 패킷을 구분하고 누락 시 현재 프레임을 폐기합니다. 처음 접속한 프레임의 중간 조각을 IDR로 오인하지 않도록 경계를 확인한 뒤 키프레임부터 내보냅니다. parameter sets는 별도 이벤트이며 프레임은 AVCC 길이 prefix로 변환할 수 있습니다. SSRC가 바뀌면 명시적 세션 reset이 필요합니다. 프레임 4 MiB·NAL 256개·packet 8192개 한도를 적용했습니다. RTP timestamp는 원값으로 보존하며 실제 디코더 검증을 대신하지 않습니다.

RollingVideoBuffer는 Android처럼 최근 15초 이전의 가장 가까운 키프레임부터 보관합니다. 따라서 정확히 15초보다 조금 길 수 있습니다. 실제 인코더의 시간/키프레임 결과를 입력으로 받으며 RTP를 곧바로 저장하지 않습니다. 메모리 48 MiB·단일 프레임 4 MiB·1200프레임 한도를 두고, 다음 키프레임까지 버릴 수 없으면 비운 뒤 새 키프레임을 기다립니다. 시간 역행·중복·2초 초과 공백은 discontinuity로 알립니다. 클립 스냅샷은 원래 시작 시간을 함께 보존하고 프레임 시간을 0부터 다시 맞춥니다. Android 출력은 1280×720·15fps·1초 keyframe·1,728,000bps입니다. iOS 실제 인코더가 이 값을 적용한 상태는 아닙니다.

새 XCTest 30개(H.264/RTP 18개, 순환 버퍼 12개)가 통과했습니다. 전체 Core 671개 작성 중 Windows에서 660개 실행 통과, Apple CryptoKit 11개는 미실행입니다. SDP·Network.framework·실제 디코더/인코더·MP4 연결과 안경/iPhone 검증은 아직 없습니다.

## 현재 Android 노출 범위 정정

현재 CustomerExperiencePolicy.timeMachine은 false입니다. CameraScreen의 타임머신 시작/녹화 조작부와 그 아래 갤러리는 이 값에 의해 숨겨집니다. iOS에서 이 조작부를 새로 노출하지 않습니다. 반면 독립 GalleryScreen에는 기존 타임머신 컷을 보는 TimeMachineGallerySection이 조건 없이 남아 있습니다. 이 갤러리 표시/기존 클립 대응은 별도 디자인 차이이며, 숨겨진 새 촬영 기능을 완성해야만 현재 고객 화면과 같아지는 것은 아닙니다. 이후 개발 우선순위는 현재 노출된 기능의 미연결 동작입니다. 앞선 문서에서 전체 타임머신 촬영 흐름을 필수 고객 UI로 분류한 부분은 이 확인으로 정정합니다.

## 2026-10-07 카메라 로컬 답변·저장 연결

# 카메라 사진 분석 — 로컬 경로 연결

현재 Android CameraScreen은 OCR을 먼저 수행하고, 준비된 Gemma E4B/E2B 이미지 모델이 있으면 사진과 질문을 그 모델에 전달합니다. 모델이 없는 경로는 local-only AIProviderManager → SilentContextAIProvider → 결정적 OnDevicePhotoQuestionPolicy로 내려갈 수 있습니다. 별도의 RemoteVisionClient가 존재한다고 이 버튼이 항상 서버 사진 분석을 하는 것으로 해석하지 않았습니다. 참조 파일과 읽은 범위는 Verification/photo-analysis-reference.json에 기록했습니다.

## 연결한 범위

- 카메라의 ‘사진 분석하기’가 PhotoAnalysisSession으로 연결됩니다. 사진 원본 읽기 → Vision OCR → 로컬 답변 → 사진 index의 atomic 저장 → 결과 표시/재열기입니다. 시작 전 질문 길이를 확인하고 OCR 자원을 다른 작업과 공유합니다.
- 현재 배포 소스의 답변 구현은 Android의 결정적 OCR 분기입니다. 빈 질문 기본값, 최대 24개 비어 있지 않은 줄/600 UTF-16 단위, 오늘 일정 질문, 중복 없는 최대 4개 시간 문구를 대응했습니다. surrogate를 반으로 자르지 않습니다. 사진 속 물체를 이해했다고 표시하지 않고 읽은 글자에 기반한 답변임을 표시합니다.
- 온디바이스 이미지 모델 포트를 분리했지만 실제 iOS Gemma 런타임/모델은 없습니다. 구성된 이미지 모델의 실패를 OCR 성공으로 위장하지 않습니다. 앱이 사진을 서버로 전송하지 않습니다.
- 읽은 글자와 답변/질문/분석 시각/소요 시간을 같이 저장합니다. 기존 사진 index는 analysis 필드 없이도 읽힙니다. 저장 실패는 답변을 화면에 남기되 별도 실패 문구를 표시합니다. ‘다른 기록’에서 저장된 사진 결과를 다시 열 수 있습니다.
- 화면 이탈·사진 변경·background에서 세션을 취소합니다. 취소 뒤 늦은 OCR 결과는 저장/표시하지 않습니다. 취소를 무시하는 OCR 작업이 실제 끝나기 전에는 공유 OCR 자원을 반환하거나 새 분석을 겹쳐 시작하지 않습니다.
- 오늘 일정은 답변 아래 버튼을 누른 뒤 EventKit 접근을 요청하고 현재 기기의 하루 구간만 표시합니다. 캘린더 내용은 저장/전송/수정하지 않습니다. 거절과 읽기 실패를 구분하고 background에서는 화면을 닫습니다. iOS 17 full-access 용도 문자열을 추가했습니다.

## 검증과 남은 차이

Core 정책 7개/세션 7개가 Windows Swift에서 통과했습니다. 전체 685개 작성 중 674개 실행, Apple CryptoKit LocalLibrary 11개 미실행입니다. 기존 LocalLibrary 재열기 테스트에는 사진 분석의 atomic 저장/재열기 확인도 추가했으나 Apple에서 실행하지 않았습니다. 새 캘린더 화면과 실제 Vision/CryptoKit/SwiftUI의 타입 검사·실행은 아직 없습니다. App 두 구성의 frontend syntax parse는 타입 검사나 화면 검증을 대신하지 않습니다.

현재 사진별 최신 분석 결과를 보관합니다. Android의 매 분석별 독립 사진 기록/사본·해당 기록 삭제 수명은 아직 동일하지 않습니다. 실제 Gemma 이미지 모델, 답변 자동 TTS와 녹음/안경 오디오 조정, 자동 촬영 명령/명함 처리, 사진 기록 전용 상세·필터, 실제 화면의 간격·글꼴 비교도 남아 있습니다. 이 연결만으로 카메라 기능 전체 동등 완료를 주장하지 않습니다.

EventKit 근거: [접근 권한](https://developer.apple.com/documentation/EventKit/accessing-the-event-store), [iOS 17 캘린더 접근](https://developer.apple.com/documentation/EventKit/accessing-calendar-using-eventkit-and-eventkitui).

## 2026-10-07 독립 사진 기록·필터

## 사진 분석별 독립 기록과 파일 수명

사진 분석을 완료할 때마다 별도 UUID의 LibraryRecord(kind=photo)와 record-UUID.jpg 사본을 저장합니다. 질문·답변·추출 텍스트·분석 시각이 각 기록에 고정되며, 같은 사진을 다시 분석해도 이전 기록을 덮어쓰지 않습니다. 카메라 원본을 삭제해도 기록의 사본은 유지됩니다. 특정 기록을 삭제하면 그 사본만 삭제하고, 카메라의 최근 결과 참조는 남아 있는 마지막 기록으로 되돌립니다. 마지막 기록까지 삭제하면 최근 결과 참조도 비우므로 재실행 때 삭제한 결과가 다시 생기지 않습니다.

이전 형식의 사진별 최신 결과는 읽을 때 독립 기록으로 한 번 옮깁니다. 원본과 해시/크기를 검사한 뒤 별도 사본을 만들고 index 교체로 연결을 저장합니다. 이전 중 일반 I/O 실패나 index 8 MiB 초과가 발생하면 새 사본을 정리하고 이전 index를 보존합니다. 임의의 미참조 파일을 자동 삭제하지 않습니다. **프로세스 강제 종료가 사본 쓰기와 index 교체 사이에 발생하면 미참조 사본이 남을 수 있으며, 이 강제 종료 복구는 아직 검증하지 않았습니다.** 삭제 도중 index 기록 실패는 재시도 가능한 기존 삭제 정책을 따릅니다.

기록 종류를 녹음 선택(MeetingKind)과 분리했습니다. 다른 기록의 음성 메모/사진 개수·필터·선택 해제, 사진 목록의 원본 도형/색상, 추출 텍스트 → AI 요약 → 할 일 후보 순서와 삭제 문구를 Android에서 확인해 반영했습니다. Android의 해당 사진 기록 상세에는 이미지 미리보기가 없으므로 새 이미지 패널을 넣지 않았습니다. 사진 기록 삭제가 회의 원음 저장소를 호출하지 않게 했습니다.

LocalLibrary의 해시를 주입하는 방식으로 바꾸고 App의 CryptoKit SHA-256에 연결했습니다. Core 저장소 코드는 Windows에서도 그대로 실행합니다. 테스트의 Windows 해시는 명시적인 비암호학적 대역이므로 **실제 SHA-256/Apple 파일 보호 검증을 의미하지 않습니다.** Apple에서 같은 테스트를 실행하면 CryptoKit을 사용합니다.

새 사진 기록 테스트 10개와 기존 LocalLibrary 테스트 11개를 포함한 **695개 XCTest가 Windows에서 통과**했습니다. 반복 분석의 사본 분리, 원본 삭제 후 재열기, 선택 삭제/최근 참조 복구, 옛 결과의 1회 이전, 부분 이전 실패 rollback, 변조된 사본 거절, 일반 기록 upsert의 사진 사본 덮어쓰기 차단, 8 MiB index 실패 시 새 파일 정리, 잘못된 참조와 metadata를 검사했습니다. 앱의 실제 iOS 빌드·렌더·저장소 보호·강제 종료 실행은 아직 미검증입니다.

## 사진 답변 자동 읽기 — 2026-10-07

Android PhotoResultSpeaker의 한국어 시스템 TTS·QUEUE_FLUSH·화면/사진 변경 시 중지 동작에 맞춰 PhotoSpeechSession → PhotoResultSpeech를 연결했습니다. 분석 성공 시 저장 성공/실패 모두 한 번 읽기를 요청합니다. 저장된 기록을 다시 여는 것만으로 재생하지 않습니다. 저장 오류와 음성 오류는 답변을 지우지 않고 별도로 표시합니다.

최대 32,768 UTF-16 답변을 최대 500 단위의 문장/공백 경계 조각으로 나누고 모든 scalar를 보존합니다. 기본 읽기 속도를 사용하고 한 조각씩 출력합니다. 요청은 실행 중 1개와 최신 대기 1개만 보관합니다. 이전 출력·AVAudioSession 정리가 끝나기 전 다음 답변을 재생하거나 speaker 사용권을 반환하지 않습니다. 끝났다는 표시는 didFinish와 세션 정리 뒤에만 나오며, didCancel은 성공이 아닙니다. 조각당 120초/전체 1,200초 제한은 취소 요청을 발생시키고, 실제 정리가 지연되면 사용권을 계속 보유합니다.

사진 교체·새 분석·다시 촬영·삭제·카메라 이탈·background에서 중지합니다. 오디오 인터럽트/기기 연결 변경/미디어 서비스 reset 시 자동 재시작하지 않습니다. reset 뒤에는 옛 오디오 객체를 폐기하고 다음 명시적 분석에만 새로 만듭니다. 현재 미디어 경로를 사용하며 마이크/스피커 강제 전환을 요청하지 않습니다. 통역·회의·AI 대화의 사용권을 빌리거나 해제하지 않고 최대 5초 기다린 뒤 음성만 실패 처리합니다.

**플랫폼 조정 차이:** 보행 안내 실행/도착/정리 중에는 긴 사진 답변의 자동 읽기를 시작하지 않고 오디오 사용 중 메시지를 표시합니다. 안내 문장 사이에도 다음 길 안내를 막지 않기 위한 iOS 정책입니다. Android와 음향 동작까지 동일하다고 주장하지 않습니다.

새 Core 16개(읽기 계획/세션 13개, 분석 완료 콜백 3개)를 포함해 전체 711개가 Windows에서 통과했습니다. 별도 `Verification/photo-speech-harness.json`의 10개 검사는 **실제 App 어댑터 소스 + Core 세션 + 모의 AVFoundation**을 실행합니다. 한국어/default rate/조각 순서, 늦은 중지/paused 출력, 이전 delegate 무시, voice 부재/activation 실패, 연결 변경/인터럽트/reset, deactivation 재시도를 검사합니다. 첫 실행에서 발견한 알림 내부 Task의 명시적 self 캡처 오류를 수정했고 같은 형태의 WalkingSpeech 알림도 보정했습니다. 모의 API 타입 검사는 Apple SDK 타입 검사·발음·안경 Bluetooth 경로·iPhone 실행을 증명하지 않습니다.

Apple 근거: [AVSpeechSynthesizerDelegate](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizerdelegate), [spokenAudio](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/spokenaudio), [media services reset](https://developer.apple.com/documentation/avfaudio/avaudiosession/mediaserviceswereresetnotification).

## 사진 저장·삭제 중단 복구 — 2026-10-07

LocalLibrary의 가져오기·분석별 사본·옛 분석의 일괄 이전·사진/기록 삭제가 파일 변경 전에 library-mutation-v1.json 작업 기록을 남깁니다. 작업 기록은 이전/다음 index의 바이트 해시와 생성/삭제할 파일의 종류·UUID·크기·해시만 보관하며 경로 문자열을 받지 않습니다. index의 atomic 교체가 저장 확정 지점입니다.

다음 읽기/변경 전에 index를 검증하고 작업 기록과 대조합니다. 이전 index이면 아직 목록에 반영되지 않은 새 사본만 제거합니다. 다음 index이면 확정된 새 사본을 보존하고 삭제 대상을 마저 정리합니다. index가 어느 쪽과도 일치하지 않거나 파일이 바뀌었거나 폴더/링크로 대체됐으면 작업 기록과 파일을 보존하고 오류를 표시합니다. 현재 목록에서 참조하는 파일을 rollback 대상으로 지울 수 없습니다. 모든 삭제 후보를 검사한 뒤 정리하며, 이미 사라진 삭제 대상은 다시 삭제하지 않습니다. 작업 기록 없는 파일은 건드리지 않습니다.

원본 삭제를 먼저 하고 index를 바꾸던 순서를 index 확정 후 삭제로 바꿨습니다. 마지막 사진 기록의 삭제 후 옛 analysis가 재이전되어 살아나지 않도록 cache 참조 해제도 같은 index 변경에 포함합니다. 확정 후 파일 정리가 실패한 경우 cleanupPending을 구분해 ‘저장하지 못했다’고 표시하지 않고 저장 완료/정리 재시도를 알립니다. 디렉터리 URL에 directory 표기가 없어도 같은 안전 경로 비교를 하도록 정규화 오류를 수정했습니다.

실제 파일에 중단 경계를 재구성한 Core 복구 테스트 16개와 확정 후 정리 실패 표시 1개를 추가했습니다. 전체 Core **728개 실행/실패 0개**입니다. 추가로 정확한 Core 소스를 사용하는 Windows 실행 파일을 만들고 digest 테스트 어댑터에서 저장 경계에 멈춘 살아 있는 프로세스를 강제 종료했습니다. 별도 프로세스로 재시작한 **4개 경우(첫 수입 index 전/후, 삭제 index 후, 옛 기록 일괄 이전 도중)** 모두 복구됐습니다. 강제 종료된 프로세스의 catch/defer 정리는 실행되지 않았습니다. 실행 범위와 소스 해시는 `Verification/library-crash-harness.json`에 있습니다.

이 증거는 Windows 프로세스 종료 복구입니다. **iOS의 강제 종료/잠금 중 파일 보호, 실제 CryptoKit, 전원 차단과 디스크 쓰기 보장, 여러 프로세스/여러 저장소 인스턴스의 동시 쓰기는 검증하지 않았습니다.** 앱은 해당 디렉터리를 단일 LocalLibrary actor로 소유합니다. 변경을 다른 프로세스와 공유하는 앱 확장 기능을 추가할 때는 별도의 파일 조정이 필요합니다.

## 휴대폰 음성 메모 연결 — 2026-10-07

현재 Android의 RecordsController에 들어가는 SmartGlassesDevice는 KeiOneApp의 PhoneSimulatorDevice입니다. 이 음성 메모 경로는 PhoneAudioRecorder의 44,100 Hz/128,000 bps AAC m4a 파일 녹음이며, 안경 SDK 녹음이 아닙니다. 음성인식은 한국어 시스템 인식기를 별도로 사용하고 사용할 수 없거나 실패해도 파일을 저장합니다. 종료 뒤 1,500 ms 최종 결과를 기다리며, 일반 음성 메모는 회의처럼 인식기를 반복 재시작하지 않습니다.

iOS의 준비 안내 버튼을 VoiceMemoRecorderModel → PhoneVoiceMemoAudio → VoiceMemoDraftStore/LocalLibrary에 연결했습니다. 한 AVAudioEngine 입력을 mono 44.1 kHz float로 변환한 뒤 128 kbps AAC 작성기와 SFSpeechAudioBufferRecognitionRequest에 나눠 줍니다. 오디오 tap에서 디스크/인식 호출을 직접 기다리지 않고 최대 32개의 새 변환 버퍼를 직렬 처리합니다. backlog 또는 2시간 한도에 도달하면 중지하고 완료된 부분을 저장합니다. 파일은 최대 128 MiB입니다. 종료는 tap 제거·engine 중지·이미 허용된 쓰기 drain·AAC writer 해제·인식 종료/최대 1.5초 대기·세션 비활성화 순서이며, 물리 정리가 끝나기 전 microphone/speaker 사용권을 반환하지 않습니다.

한국어 온디바이스 인식이 가능하면 requiresOnDeviceRecognition을 사용하고, 불가능하면 시스템 권한에 따라 Apple 인식 서비스를 사용할 수 있습니다. NSSpeechRecognitionUsageDescription에 이 경로를 명시했습니다. 거절/미지원 시 녹음은 진행합니다. 인식 결과는 회차 ID로 구분하고 저장 후나 다음 녹음에 이전 결과가 섞이지 않게 했습니다. 실제 권한창·Apple 연결·인식 가용성·음향은 미검증입니다.

목록 저장 전에 draft 폴더의 AAC와 완성된 기록을 보존합니다. 같은 UUID로 영구 사본을 복사/검증한 뒤에만 published 표시와 draft 정리를 합니다. 영구 저장 실패는 파일·인식 텍스트·제목을 보존하고 ‘보존된 음성 메모 복구’에서 같은 ID로 재시도합니다. 영구 사본의 삭제는 기존 작업 저널을 통해 수행하며 외부 원본을 삭제하지 않습니다. AAC container 완결·크기·해시를 Core에서 검사하고, 실제 오디오 track과 duration은 플랫폼 어댑터가 검사합니다. Core 테스트의 작은 ISO fixture는 실제 AAC 음원이 아닙니다.

제목은 공백 제거 후 사용하고 빈 제목은 Android처럼 ‘음성 메모 M월 d일 HH:mm’입니다. 요약의 현재 구현은 Android MockAIProvider의 120 UTF-16 원문 발췌 분기이며 실제 언어 모델 추론이 아닙니다. 읽은 내용이 없으면 원본의 ‘임시 AI 요약을 만들지 못했습니다.’ 문구를 사용합니다. 새 할 일을 임의로 만들지 않습니다. 저장 후 표시를 비우고 기존 다른 기록/음성 메모 필터·텍스트 상세에서 다시 엽니다. 버튼 문구·58 높이·중지 색상을 원본에 맞춰 소스 반영했습니다. 실제 렌더 비교는 미검증입니다.

**검증:** Core 저장/정책 17개 추가를 포함한 전체 **745개 통과**. 실제 App VoiceMemoRecorderModel + 실제 Core 저장소 + 모의 Combine/오디오 포트 실행 **10개 통과**. 중복 시작, 오디오 경합, 권한 거절, 물리 종료 지연, 준비 취소, 늦은 인식 결과, 저장 실패 후 복구, 시작 도중 캡처 중단을 검사했습니다. App/모의 API의 검사 범위와 소스 해시는 Verification/voice-memo-model-harness.json, Android 참조는 voice-memo-reference.json에 있습니다.

**남은 차이:** 실제 AAC 인코딩/AVAudioEngine/Speech API 타입 검사와 iPhone 실행, 녹음 품질·세션 인터럽트·잠금 상태, 실제 AIProviderManager 언어 모델 요약은 미검증/미구현입니다. 현재 iOS background 진입은 녹음을 종료하고 저장하며, Android의 background 지속과 동등하다고 주장하지 않습니다. 미완료/디코딩 불가 draft는 보존하고 개수를 표시하지만 완료 기록으로 자동 등록하지 않습니다. 그 파일의 재전사/내보내기 UI는 남아 있습니다. 따라서 음성 메모 전체 실행 동등 완료를 주장하지 않습니다.

Apple 근거: [AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile), [live audio recognition](https://developer.apple.com/documentation/speech/sfspeechaudiobufferrecognitionrequest), [on-device availability](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition), [on-device request](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition).

## 라이브 영상 입력 계층 — 2026-10-07

Android 라이브 원본을 확인하고 SDP H.264 트랙 선택과 RTSP 세션 협상/유지/종료를 구현했습니다. 기존 RTP 조립기로 연결한 실제 App Network.framework 수신 어댑터도 추가했습니다. 전체 Core 765개 통과, 수신 어댑터 원본 + 모의 Network 9개 통과입니다. SDK LIVE/핫스팟 소유자, 디코더·얼굴 보호·안경 마이크·RTMPS·고객 화면은 연결 전이며 Apple 실제 네트워크/영상 실행은 미검증입니다. 자세한 범위는 `LIVE-INTEGRATION.md`와 `Verification/rtsp-receiver-harness.json`에 있습니다.

## SDK LIVE와 연결 종료 소유권 — 2026-10-07

GlassesLiveLinkPolicy/Port를 SDK setLiveStreamEnter/Exit, livingMode, 공용 URL·action callback에 연결했습니다. FILE·영상 설정·SDK 수음과 배타적으로 동작하며 종료 미확인 연결은 재연결 전까지 차단합니다. GlassesLiveConnection은 임시 AP → RTSP 협상을 연결하고 소켓 cancelled 수신 후 SDK와 Wi-Fi를 종료합니다. 전체 Core 779개 통과, LIVE 정책 14개 및 실제 App 연결 관리 코드의 모의 SDK/Wi-Fi/RTSP 9개와 Android /ch0/ 주소 처리 3개가 포함됩니다. iOS SDK 타입 검사/실제 RTSP 주소 콜백·Wi-Fi·영상 실행은 미검증입니다. 고객 UI와 디코더/얼굴 보호/송출은 아직 연결 전입니다. 근거: Verification/live-link-reference.json, live-connection-harness.json.

## 라이브 H.264 디코더와 첫 영상 출력 — 2026-10-07

GlassesH264Decoder에 VideoToolbox 동기 콜백 방식 디코딩을 직렬 작업 큐로 구현했습니다. 큐/입력 크기 제한, SPS/PPS 교체, IDR 대기, RTP 32-bit timestamp 순환, discontinuity, 출력 누락/오류 처리, 실제 작업 종료 후 close를 적용했습니다. GlassesLiveVideoSource가 LIVE 연결에서 RTP 이벤트를 받아 디코더에 넘기며 실제 첫 decoded frame 뒤에만 start를 완료합니다. raw pixel은 얼굴 보호 단계용이며 공개 UI나 송출로 연결하지 않았습니다. 실제 App 소스 + 모의 Apple codec 10개 및 모의 연결/디코더 6개가 통과했습니다. 이 fixture는 실제 H.264를 디코딩하지 않습니다. Apple SDK 타입 검사·실제 픽셀·화면·얼굴 보호·RTMPS는 미검증/미구현입니다. 전체 Core는 변경 없이 779개 통과 증거를 유지합니다.

## 라이브 얼굴 보호 정책·렌더 소스 — 2026-10-07

Android 중앙 후보 3회 안정화, 초기 전체 얼굴 블러, 잠금 소실/중복 ID/불연속 위치·크기/명시적 재지정, 25%+움직임 여백, 8개 블러 영역, 1.5초 검출 만료를 Core로 이식했습니다. 신규 22개 포함 전체 801개 통과입니다. Native LivePrivacyProcessor는 Vision 검출/객체 추적과 새 얼굴 IoU 연결, 250ms 검출/400ms 빈 결과 유지, 최신 프레임 한 개 대기, Core Image 블러/검정 게이트를 구현했습니다. GlassesProtectedLiveSource는 가공된 CGImage만 공개 소비자에게 전달하도록 소스를 묶었습니다. 실제 Vision/블러 픽셀/Apple 타입 검사와 공개 UI/송출 연결은 남아 있으며 모의·정적 검사를 실기기 동등성으로 표시하지 않습니다. 참조/차이는 Verification/live-privacy-reference.json 및 LIVE-INTEGRATION.md에 있습니다.


## 라이브 송출 설정 저장 — 2026-10-07

LiveStreamTargetPolicy/Store와 LiveStreamSettings를 고객 화면에 연결했습니다. RTMPS 앱 경로와 별도 스트림 키만 허용하고 주소 속 인증정보/query/fragment/추가 경로를 거절합니다. 빈 주소는 공식 YouTube 서버, 빈 키 입력은 기존 키 유지, 키 삭제는 별도 동작입니다. 잘못된 주소 저장 후 이전 주소로 송출되지 않도록 invalid 상태를 저장하며, 재실행 때도 해제하지 않습니다. Keychain 접근 실패는 키 없음과 구분해 안내하며 전체 오류/URL/키 값을 로그에 남기지 않습니다.

Core 신규 14개 포함 전체 815개 통과입니다. 테스트 중 Foundation이 잘못된 IPv6 [:::] 주소를 받아들인 문제를 발견해 IPv6 그룹/압축과 포트 범위를 독립 검증했습니다. 저장소 재열기, 잘못된 주소·키, 잠긴 저장소, 삭제 실패, 키 별도 보관과 로그용 설명의 가림도 검증했습니다. App Keychain/UserDefaults/SwiftUI는 소스 및 구문 검사만 완료했고 실제 Apple 저장·잠금·화면 검증은 남아 있습니다. 라이브 시작/미리보기는 아직 송출 모델과 연결 전이며 설정 저장을 라이브 완성으로 표시하지 않습니다.


## 안경 HFP 라이브 마이크 — 2026-10-07

GlassesLiveAudio는 iOS AVAudioSession의 유일한 M08E HFP 입력을 선택하고 실제 입력 UID·HFP 출력 이름을 확인합니다. Android의 M08E 단어 경계 이름 규칙을 따르며 여러 M08E/휴대폰/다른 헤드셋을 임의로 선택하지 않습니다. HFP 입력/출력이 함께 전환되므로 microphone+speaker 활동 lease를 잡습니다. preferred input 설정 성공이 아니라 첫 실제 16kHz mono PCM16LE 20ms packet 후에 start를 완료합니다.

8kHz 입력을 요청하되 iOS가 실제 선택한 8…48kHz mono 형식을 검사하고 AVAudioConverter로 16kHz PCM을 만듭니다. callback host time을 보존하고 단조 sample index로 packet 시간을 계산합니다. 오래되거나 미래/잘못된 timestamp, 중복/큰 시간 단절, 경로 변경, 변환 실패, 버퍼 초과는 PCM 전달을 닫습니다. UI queue 앞에서 32KB/64 callback으로 제한하며 실패 시 대기 오디오를 폐기합니다. 처음 4초 동안 PCM이 없거나 실제 packet이 4초 이상 끊기면 실패합니다.

종료 시 새 callback을 차단하고 tap/engine을 중지한 뒤 진행 중 변환 callback의 반환을 기다립니다. AVAudioSession 비활성화가 성공할 때까지 lease를 유지하여 다른 기능과 겹치지 않도록 했습니다. 대기 중 취소/늦은 권한 응답은 종료한 세션을 다시 활성화하지 않습니다. 전화·오디오 서비스 재설정은 종료하며, 폰 마이크 fallback은 없습니다.

새 Core 정책/packet/inbox 17개를 포함해 전체 832개가 Windows에서 통과했습니다. 실제 App 소스를 모의 AVFoundation에 연결한 10개(first PCM, 경로 손실, 권한 거부/늦은 응답, 취소, 변환/시각 오류, 종료 실패 lease 유지)도 통과했습니다. fixture는 실제 음성을 변환하거나 Apple API를 타입 검사하지 않습니다. Apple HFP/실제 PCM·변환·타이밍·중지·백그라운드/소리 품질은 미검증입니다. 아직 라이브 고객 모델과 RTMPS에는 연결 전입니다.


## RTMPS 어댑터와 공존 사전검사 정책 — 2026-10-07

Android의 8초 HFP·영상 공존 정책을 LiveBroadcastPreflight에 추가했습니다. 실제 PCM부터 시간을 재고 오디오 4초/영상 1초 신선도, 얼굴 보호 준비를 확인합니다. 검정 보호 프레임도 영상 입력 생존을 나타낼 수 있지만 개인정보 보호 준비를 대신하지 않습니다. 실패는 해당 시도에서 고정하며 새로운 시도로만 초기화합니다. 신규 8개 포함 Core 840개가 통과했습니다.

LiveRTMPSPublisher는 HaishinKit 2.2.5/Logboard 2.6.0 고정 버전에 연결합니다. 입력은 ProtectedLiveFrame과 검증된 HFP packet만 받으며, 1280×720·30fps·H.264 baseline 4Mbps/키프레임 2초·AAC mono16kHz128kbps로 설정했습니다. 입력 영상이 없거나 보호 차단/1.5초 만료이면 검정 출력, 유효한 보호 이미지는 비율을 유지해 검정 여백에 합성합니다. 첫 오디오/영상에 같은 host-time 원점을 주며 초기 RTMP track timestamp가 각각 0에서 시작하는 라이브러리 동작에 대응합니다.

오디오 큐는 25개(500ms), 비디오는 최신 하나이며 라이브러리 video input bufferingNewest(1)을 설정합니다. 네트워크 monitor의 송신 queue가 2MiB를 넘으면 실패 처리합니다. 이 값은 주기적 감시 임계값이며 라이브러리 내부 모든 버퍼의 hard cap을 보장하지 않습니다. 실제 송신 바이트 기반 kbps와 서버 publish ACK를 구분하고, ACK를 실제 화면 수신 증거로 쓰지 않습니다. 10초 동안 인코딩 FPS가 관측되지 않으면 실패합니다. 닫기에서는 진행 중 라이브러리 연결 작업이 끝난 뒤 최종 close하여 늦은 연결 성공이 다시 살아나지 않게 합니다.

키는 서버 URL에 합치지 않고 별도 publish name으로 전달합니다. 라이브러리 오류 응답을 고객 화면/로그에 출력하지 않으며 초기화 전에 두 라이브러리 logger에 NullAppender를 설정합니다. 양쪽 Xcode target에 같은 exact-version 의존성을 추가했고 저작권/라이선스 고지를 동봉했습니다. Core SwiftPM 패키지에는 Apple 전용 의존성을 추가하지 않았습니다.

현재 RTMPS 어댑터는 source/API 대조와 Swift 구문 검사만 완료했습니다. Apple SDK 타입 검사, SwiftPM 전체 해결·링크, 인코딩 픽셀/오디오, TLS 서버·실제 유튜브 송출·지연/A-V sync·종료는 검증하지 않았습니다. RTMPS 전송 요청을 보내지 않았습니다. 공존 정책을 호출하는 상위 라이브 모델과 고객 시작·중지/미리보기 연결, Android 복구 동작은 남아 있습니다. 완료된 라이브 기능으로 표시하지 않습니다.


## 라이브 고객 화면·세션 모델 연결 — 2026-10-07

LiveBroadcastModel을 앱 수명으로 보관하고 실제 AppModel의 SDK port factory에 연결했습니다. 시작은 저장된 키 검증 → SDK LIVE/Wi-Fi/RTSP/첫 decoded frame → HFP 실제 첫 PCM → 영상·마이크 8초 공존/얼굴 보호 준비 → RTMPS publish ACK 순서입니다. 메서드 반환만으로 성공 상태를 만들지 않으며, 키가 없거나 실제 안경이 아니면 하드웨어를 열지 않습니다. 세대별 callback과 종료 대기로 이전 연결의 늦은 프레임·오류·서버 ACK가 새 방송을 변경하지 못하게 했습니다.

라이브 화면은 저장/키 삭제, 시작/중지, 상태/kbps, 얼굴 보호 선택/중앙 모델 재지정, opt-in 200pt 미리보기를 실제 모델에 연결합니다. 미리보기 버튼은 카메라를 독립적으로 시작하지 않습니다. 얼굴 보호 변경·차단·오래된 출력은 미리보기와 송출기의 최신 프레임을 즉시 비웁니다. 화면 이탈은 미리보기만 해제하고 방송은 유지합니다. 키를 삭제한 뒤에도 활성 방송의 중지는 가능합니다. Android와 같은 댓글 계정 연결 준비 안내도 추가했습니다.

종료는 외부 callback을 먼저 무효화하고 공개 전송을 닫는 동시에 HFP를 정리한 뒤 SDK LIVE/Wi-Fi를 종료합니다. 실제 자원 종료가 끝날 때까지 재시작을 막고 안경 종료 미확인은 다시 연결 안내로 표시합니다. 백그라운드에서 이미 송출 중이면 기존 루트의 SDK 일괄 중지를 건너뛰고 오디오 소유자를 유지하도록 소스를 연결했습니다. 준비 중 백그라운드 전환은 종료합니다.

실제 App 모델 + 모의 영상/HFP/송출/Combine 16개 테스트가 통과했습니다. 사전검사 이전 네트워크 금지, 첫 준비 상태, 키 삭제 후 중지, 화면 이탈, 얼굴 보호/오래된 프레임, 취소·교체 callback, 물리 종료 대기·미확인 종료, publish ACK 누락, 안경 끊김을 포함합니다. 테스트의 고정 시간 대기를 실제 비동기 상태 조건 대기로 바꿔 fixture의 준비 전 nil 참조와 종료 타이밍 가정을 제거했습니다. 기존 Core 840개 통과 증거는 소스 해시 그대로 유지됩니다.

Apple 빌드/SwiftUI 렌더·권한, 전체 실제 네이티브 연결, 유튜브 수신·A/V sync, 화면 잠금/백그라운드 실행은 미검증입니다. 루트에서 소유권을 유지하는 것만으로 iOS 배경 GPU/Vision/VideoToolbox 실행이 보장되지는 않습니다. 현재 GPU 기반 Core Image 처리의 배경 전환 대응, Android의 무음·검정 유지 복구/UDP/Privacy Lock은 후속 작업입니다. 실제 배경 동등성이나 완성된 송출로 표시하지 않습니다.


## 라이브 CPU 픽셀 처리 — 2026-10-07

LivePrivacyRaster는 최대 1280×1280 BGRA 입력을 처리하고, 세 번의 분리형 box blur로 Gaussian을 근사합니다. 이미 패딩된 얼굴 영역만 밖으로 반올림해 덮으며 중첩 영역에도 동일한 흐림 결과를 사용합니다. 비정상 크기/잘린 데이터/잘못된 좌표/8개 초과 영역은 실패하고, 보호 정책이 차단이면 불투명 검정 픽셀을 만듭니다. 원본으로 되돌리는 오류 경로는 없습니다.

LivePrivacyProcessor의 Core Image 경로를 명시적 메모리의 Core Graphics bitmap과 Core 픽셀 처리로 교체했습니다. 디코더 BGRA를 읽기 잠금 안에서 복사하고, 얼굴 검사는 긴 변 640, 보호 영상은 긴 변 1280으로 제한합니다. Vision 검출·추적 요청에 usesCPUOnly를 설정했습니다. 송출기도 보호된 CGImage만 받아 CPU bitmap으로 검정 여백이 있는 1280×720 CVPixelBuffer를 만듭니다. 세대 번호/한 작업+최신 한 프레임/1.5초 신선도/완료 후 재검증은 유지됩니다.

독립적인 단순 convolution과 결과 비교, 영역 밖 유지, 상단 좌표/경계 반올림, 중첩, 가장자리/한 행/한 열, 불투명 검정, 잘못된 크기/입력/마스크 및 송출 폭의 14픽셀 반경을 포함한 새 Core 픽셀 테스트 13개가 통과했습니다. 전체 Core 853개가 Windows에서 통과했습니다. 첫 테스트 컴파일의 혼합 정수 배열 타입 추론 오류는 fixture에 UInt8 배열 타입을 명시하여 수정했습니다. App 두 구성은 구문 파싱만 수행했습니다.

CPU 코드 연결만으로 iOS 배경 동작이나 30fps를 보장하지 않습니다. Apple SDK 타입 검사/링크, CGImage 상하 방향·색 공간·안경 실제 픽셀, Vision CPU 지원 및 발열/지연, 화면 잠금·복귀, 실제 RTMPS 수신은 미검증입니다. Android 두 패스 셰이더와 블러 강도·시각 비교도 남아 있습니다. 세부 범위와 소스 해시는 Verification/live-raster-reference.json에 기록했습니다.

API 근거: [Vision CPU 요청](https://developer.apple.com/documentation/vision/vnrequest/usescpuonly), [Core Graphics bitmap context](https://developer.apple.com/documentation/coregraphics/cgcontext/init(data:width:height:bitspercomponent:bytesperrow:space:bitmapinfo:)-10b3i), [Core Video CPU 주소 잠금](https://developer.apple.com/documentation/corevideo/cvpixelbufferlockbaseaddress(_:_:)).

720p 전체 화면 블러의 Windows 최적화 빌드를 warmup 1회 뒤 10회 실행했습니다. 채널별 반복을 합치고 세로 window sum을 행 단위로 유지하여 초기 약 89ms에서 최종 약 28.1ms/프레임으로 줄었습니다. 최종 실행의 정확한 소스/fixture 해시와 값은 Verification/live-raster-benchmark.json에 있습니다. Vision, Core Graphics, 인코더 시간을 포함하지 않으며 iPhone/30fps 성능 확인은 아닙니다.


## RTMPS 연결 정지·종료 대기 보완 — 2026-10-07

고정 버전 HaishinKit 2.2.5의 RTMPSocket.connect/RTMPConnection.connect/close 소스를 재검토했습니다. 소켓의 15초 기한은 TCP/TLS 연결 준비에 적용되고, 그 뒤 RTMP handshake/connect 응답을 기다리는 전체 기한은 연결 코드에 없습니다. 이전 iOS 어댑터는 connect 작업 완료를 기다린 뒤 close를 호출했으므로, 응답 없는 서버에서 시작과 종료가 계속 대기할 수 있었습니다.

LiveRTMPSPublisher에 전체 준비 30초 감시를 추가했습니다. 사용자가 중지하거나 준비 기한이 지나면 수신 콜백을 차단하고 시작 Task를 취소하면서 connection.close를 요청합니다. 라이브러리의 TCP 준비 이전 상태는 close를 거절하므로, 준비 작업이 끝날 때까지 100ms 간격으로 재시도합니다. 준비 작업과 종료 감시 작업의 반환을 모두 확인한 뒤 영상·오디오 작업을 정리하고 마지막 close를 호출합니다. 늦게 도착한 handshake/publish 응답은 성공 상태로 되돌리지 않습니다. 이 확인은 라이브러리 호출의 종료이며 실제 NWConnection.cancelled 통지를 직접 확인하는 API는 아닙니다.

실제 LiveRTMPSPublisher.swift를 수정 없이 컴파일·실행한 모의 테스트 17개가 통과했습니다. 서버 ACK 이전 대기, 응답 없는 handshake의 기한, TCP 준비 전 중지 후 연결 도착, 호출 Task 취소, 늦은 publish 응답, 첫 A/V 동일 시각과 PCM 바이트, 명시적 검정/오래되거나 미래인 프레임 차단, 잘못된·오래된·미래·중복 PCM, 25개 오디오 대기열 초과, 진행 중 append/종료 감시 완료 대기, 중복 중지/재시작 거부, 픽셀 생성 오류, 전송 압력·bitrate·서버 오류, 설정 실패를 포함합니다. 증거와 fixture는 Verification/rtmps-harness.json 및 같은 이름 폴더에 있습니다. 기존 Core 853개 실행 증거와 소스 해시는 유지했습니다.

모의 HaishinKit/Apple 타입은 실제 SPM 빌드나 Apple SDK 타입 검사가 아닙니다. CGImage/CoreVideo 픽셀 생성은 fixture로 대체했고, 실제 RTMPS 서버/키/영상·음성을 사용하지 않았습니다. 실제 AAC/H.264 인코더, 서버 수신·A/V sync, TLS/소켓 물리 종료, iPhone 화면 잠금 검증은 남아 있습니다.

근거: [고정 버전 RTMPConnection](https://github.com/HaishinKit/HaishinKit.swift/blob/2.2.5/RTMPHaishinKit/Sources/RTMP/RTMPConnection.swift), [RTMPSocket](https://github.com/HaishinKit/HaishinKit.swift/blob/2.2.5/RTMPHaishinKit/Sources/RTMP/RTMPSocket.swift). 읽은 파일의 해시는 Verification/rtmps-reference.json에 있습니다.


## 방송 중 HFP 입력 복구·무음 유지 — 2026-10-07

Android LiveStreamController.suspendGlassesHfpForRecovery/scheduleGlassesHfpRecovery/startGlassesHfpCapture의 실제 흐름을 기준으로 추가했습니다. 송출 전 첫 HFP 실패는 여전히 시작 실패이며, 이미 공개 송출 중인 경우에만 기존 영상·RTMPS 연결을 유지하고 마이크를 복구합니다. 권한 오류는 종료하고, 나머지 HFP 오류는 기존 입력의 실제 close/오디오 세션 반납이 끝난 다음 1.5초 간격으로 새 입력을 시작합니다. 입력마다 별도 UUID를 부여해 이전 마이크의 늦은 PCM/실패 콜백이 현재 방송을 바꾸지 못하게 했습니다. 사용자가 중지하거나 BLE/영상/서버가 종료되면 재시도도 무효화됩니다. Android와 같이 이 HFP 재시도에는 임의의 총 횟수 제한을 추가하지 않았습니다.

송출기는 서버 ACK 이후 명시적 복구 모드에서만 20ms/640-byte의 16kHz mono PCM16 무음을 생성합니다. 시작 전 사전검사를 무음으로 대신하지 않습니다. 모드 진입 시 대기하던 입력을 비우고 이전 HFP PCM을 받지 않으며, 새 입력의 첫 실제 PCM 뒤 무음 pacer를 중지합니다. 마지막 무음 시각과 겹치는 초기 PCM은 버리고 새로운 시각부터 실제 입력으로 돌아갑니다. HFP 입력의 sample counter가 새로 시작해도 송출기 자체 sample counter는 계속 증가합니다. 긴 scheduler 정지 뒤 무음 catch-up이 무한히 쌓이지 않으며 기존 25-packet 대기열 상한과 오래된 입력 거절을 유지했습니다. 종료는 무음 pacer 반환도 기다립니다.

실제 LiveBroadcastModel + 모의 입력/송출 23개, 실제 LiveRTMPSPublisher + 모의 Apple/HaishinKit/pixel API 22개가 통과했습니다. 새 검사는 같은 송출/영상 유지, 이전 HFP close barrier, 반복 실패와 권한 오류, 오래된 콜백, 중지 중 재연결 금지, 실제 무음 바이트, 시작 전 무음 금지, 복귀 시 중복 시간 제거·sample counter 유지와 무음 종료를 포함합니다. Core 853개는 변경 없이 기존 실행·해시 증거를 유지했고 App 두 구성의 구문 검사와 정적 검사 82개가 통과했습니다.

실제 iPhone HFP 경로 재선택, 무음/음성 경계 음질·A/V sync, Apple AAC 시간 처리·백그라운드와 Android 시각 비교는 미검증입니다. 영상/RTSP/BLE 및 RTMPS 서버 재연결은 이 HFP 복구와 별개로 아직 남아 있습니다. Android RTMPS 서버 복구는 8회/2초 간격/20초 응답 기한이며, 장치 LIVE 복구의 별도 제한과 혼동하지 않습니다.


## 송출 중 RTMPS 재연결·새 얼굴 검출 — 2026-10-07

서버가 한 번 방송을 승인한 뒤 연결/전송 압력 오류가 발생하면, LiveBroadcastModel은 재연결 상태로 바뀌고 같은 안경 영상·HFP 소유자를 유지합니다. Android LiveStreamController의 최대 8회, 2초 간격, 회차별 20초 응답 기한을 적용했습니다. 이전 publisher.close가 반환하기 전에는 다음 publisher를 만들지 않으며, 20초 기한 중 종료 작업이 지연돼도 자원 소유권을 임의로 풀지 않습니다. 인코더/미디어 오류는 네트워크 재시도로 숨기지 않고 종료합니다. 승인 전 첫 네트워크 시작 실패는 아직 재연결 대상이 아니며 후속 보완이 필요합니다.

송출기별 UUID로 폐기된 송출기의 성공/실패/bitrate 콜백을 차단했습니다. 이미 시작한 방송의 비공개 target을 메모리에 유지해 방송 중 설정/키 삭제가 현재 세션의 목적지를 바꾸지 않게 했으며 중지 시 참조를 지웁니다. 재연결 중 UI는 '재연결 중'이며 이전 미리보기를 비웁니다. 서버 승인 뒤에는 보호 worker의 세대와 대기 프레임을 무효화하고 새 얼굴 검출을 요구합니다. 계속 살아 있던 tracker와 중앙 모델 ID를 보존하되, 기존에 추적을 잃어 재지정이 필요했던 상태는 풀지 않습니다. 오래된 보호 픽셀만으로 복귀하지 않습니다.

HFP 복구는 서버 재연결과 함께 진행할 수 있습니다. 새 서버가 승인했는데 HFP가 아직 복구 중이면 송출기는 명시적 무음을 사용합니다. 루트의 백그라운드 소유권 조건도 실제 송출/재연결 상태를 유지하도록 바꿨습니다. 이는 iOS 배경 실행 검증이 아닙니다.

실제 App 모델 + 모의 입력/송출 32개가 통과했습니다. 새 9개는 같은 영상·마이크 유지/승인 후 보호 재검사, 이전 송출기 종료 대기, 오래된 콜백, 시작 시 target 유지, 8회 제한, 20초 기한, 종료 도중 사용자 중지, 미디어 오류 종료, HFP와 네트워크 동시 복구를 포함합니다. 기존 송출 어댑터 22개와 Core 853개의 해당 소스 해시는 유지됐고 App 두 구성 구문 검사와 정적 검사 83개가 통과했습니다.

Android는 encoder/source holder를 유지한 채 socket을 재시도합니다. 현재 iOS는 영상/HFP를 유지하되 HaishinKit publisher/encoder를 종료 후 새로 생성합니다. 실제 YouTube 동일 방송 연속성, 첫 keyframe, A/V sync, 실제 Vision 재검출과 백그라운드 동작은 미검증입니다. 초기 연결 실패·인증 오류 분류와 재시도, RTSP/SDK/BLE 영상 복구·UDP도 남아 있습니다. 소스/Android 기준 해시와 한계는 Verification/live-network-recovery-reference.json에 기록했습니다.


## 초기 RTMPS 재시도·실패 분류 — 2026-10-07

앞 절의 '첫 연결 실패는 재연결 대상 아님' 제한을 보완했습니다. 실제 영상/HFP 8초 공존 사전검사를 마친 뒤 첫 RTMPS 연결에 일시적 오류가 나면, 입력 소유자를 유지하고 최대 8회의 기존 재시도 흐름으로 진입합니다. 최초 시도와 재시도 모두 서버 ACK 없이 송출 중으로 표시하지 않습니다. pending start의 실패 콜백이 먼저 복구를 시작한 뒤 await가 실패해도, 뒤늦은 startup catch가 새 복구를 종료하지 않도록 처리했습니다. 사전검사를 마친 connecting 상태도 백그라운드 입력 소유권을 유지하지만, 이 상태는 실제 publishing과 구분합니다. 첫 서버 응답을 기다리는 동안 HFP만 끊긴 경우도 입력을 다시 열고 승인 뒤에는 필요할 때만 명시적 무음을 사용합니다.

LiveRTMPSPublisher는 라이브러리의 타입/상태 코드로 오류를 축약합니다. connectRejected/callProhibited/stream connectRejected/publishBadName/recordNoAccess는 서버 거절, connectInvalidApp/unsupportedCommand는 설정, unsupportedCodec/인코더 설정 실패는 미디어 실패로 분리합니다. 서버 거절·설정·미디어·명시적 중지는 재시도하지 않고, connection/overloaded만 재시도합니다. 서버 응답의 description이나 raw error 문자열은 읽어 화면/로그에 전달하지 않습니다. 일반 connectRejected가 반드시 잘못된 키를 뜻하지 않으므로 안내도 서버 주소와 키 확인이라는 일반 문구입니다.

실제 App 송출 어댑터 + 모의 Apple/HaishinKit 28개와 실제 App 라이브 모델 + 모의 입력/송출 40개 테스트가 통과했습니다. 새 검사는 각 오류 분류, 최초 연결 실패 복구/횟수 제한, 거절·코덱 오류에서 재시도 중단, 첫 실패 콜백과 await 경쟁, 준비 중 중지, 첫 ACK 전 HFP 복구를 포함합니다. Core 853개 소스는 변경하지 않았고 해시 일치를 유지했습니다. App 두 구성 구문 검사 및 정적 검사 84개도 통과했습니다.

고정 버전의 RTMPResponse/RTMPStatus 공개 멤버도 실제 소스로 확인하고 URL/해시를 Verification/rtmps-reference.json에 추가했습니다. 모의 API는 Apple/HaishinKit 실제 빌드·서버 응답의 대체 증거가 아닙니다. 실제 서버 거절·재연결/YouTube 연속성, Apple 인코더, 안경 RTSP/SDK/BLE 영상 복구, 백그라운드 및 디자인 실기기 비교는 여전히 남아 있습니다.


## 안경 영상 단절의 제한 복구 — 2026-10-07

사전검사를 마친 connecting/publishing/reconnecting 상태에서 영상 입력이 실패하면 기존 RTMPS 세션을 유지하고 보호 화면과 명시적 무음으로 전환합니다. 이전 영상과 HFP callback 세대를 즉시 무효화하며 진행 중 HFP 재시도도 취소합니다. 기존 HFP의 실제 close와 영상/SDK/핫스팟 close 확인을 기다린 후에만 교체 LIVE 입력을 엽니다. 각 하위 입력이 고장 시 자체 종료를 먼저 시작할 수 있으므로 모든 SDK exit보다 HFP가 먼저 종료된다는 뜻은 아닙니다. 보장 범위는 다음 LIVE enable 전에 두 종료 장벽을 통과하는 것입니다. 종료 확인 실패는 재시도로 우회하지 않습니다.

Android M08LiveRecoveryPolicy와 M08EConnection에서 단일 incident의 3회 교체, 120초 기한, 250ms/2s/5s 지연을 확인해 적용했습니다. 실제 첫 디코딩 프레임을 의미하는 입력 start 반환 후에만 incident를 초기화하고 HFP를 다시 엽니다. SDK ACK/URL/RTSP PLAY만으로 성공 처리하지 않습니다. stop, 시간 초과, 반복 실패, 현재 안경 변경 시 새 입력 생성이 중단됩니다. 사전검사 이전 실패는 가짜 방송이나 복구 무음을 만들지 않습니다.

새 입력은 새로운 얼굴 tracker를 가지므로 중앙 모델 모드에서는 이전 인물 지정을 이어받지 않습니다. 명시적인 '중앙 모델 다시 지정' 또는 보호 방식 선택 전까지 가공된 프레임도 공개하지 않습니다. 전체 얼굴 블러 모드는 신선한 보호 프레임에서 복귀할 수 있습니다. 서버 재연결과 영상/HFP 복구의 동시 실행도 입력·송출기별 세대로 구분합니다. 취소된 HFP 복구 작업의 뒤늦은 catch가 새 마이크 상태를 지우던 경쟁 조건도 차단했습니다.

실제 App LiveBroadcastModel 원본을 모의 입력/송출과 컴파일·실행해 55개 검사가 통과했습니다. 새 15개는 HFP와 영상 종료 장벽, 오래된 callback, 사전검사 전 실패, 교체 3회 소진·디코딩 후 예산 초기화, 120초 제한, 미확인 종료 차단, 복구 중 stop, 중앙 인물 재지정, 신선한 보호 프레임, HFP/서버 복구 경쟁, 첫 ACK 전 상태를 포함합니다. App 두 구성은 구문 파싱만 수행했고, Core 853개와 송출기 28개는 변경하지 않은 소스의 기존 실행 증거를 유지했습니다. 정적 검사 85개가 통과했습니다.

현재 iOS는 단일 incident 소진 뒤 종료합니다. Android 방송은 그 다음 공개 task 종료·기기 재시작의 제한 승격과 15초 cooldown 뒤 extended incident까지 지원하므로 전체 영상 복구 동등성이 완료된 것은 아닙니다. BLE 재연결, 저전력 유예, UDP, iOS의 실제 Wi-Fi 종료 관찰, 물리 안경/HFP, 송출 연속성·화면/인물 픽셀·백그라운드 실행도 남아 있습니다. 근거와 소스 해시는 Verification/live-video-recovery-reference.json에 기록했습니다.


## 안경 촬영 TANOCI Photos 앨범 저장 — 2026-10-07

Android MediaStoreVideoDestination은 사진은 Pictures/TANOCI, 영상은 Movies/TANOCI에 저장합니다. iOS PhonePhotoLibrary의 안경 원본 내보내기도 전체 readWrite 접근일 때 TANOCI 사용자 앨범을 찾아 추가하거나 생성하도록 연결했습니다. 앨범 생성/자산 생성/앨범 소속 추가는 하나의 performChanges에 제출하며 실제 성공 callback과 생성 asset ID가 있어야 영구 receipt를 성공 처리합니다. 원본 파일은 이동하지 않습니다. 기존 앨범 변경 request를 만들지 못하면 asset request 전에 중단해 확실한 실패로 처리하고, 실제 commit 성공 후 ID가 없으면 결과 불명 상태를 유지합니다.

[Apple의 제한 접근 설명](https://developer.apple.com/videos/play/wwdc2020/10641/)에 따르면 limited 접근에서는 사용자 앨범을 조회하거나 만들 수 없습니다. 수동 전경 저장에서 아직 정하지 않은 readWrite 권한을 요청하며, limited 또는 기존 addOnly 권한에서는 앨범 API를 호출하지 않고 사진 앱에 저장합니다. 자동·배경 내보내기는 권한 창을 띄우지 않습니다. 안내 문구와 NSPhotoLibraryUsageDescription을 추가했고, 앨범 메타데이터만 확인하며 다른 사진의 내용은 읽지 않습니다. 휴대폰 사진의 saveJPEG는 기존 추가 전용 경로입니다. 따라서 앞선 기록의 '읽기 권한을 추가하지 않았다'는 설명은 당시 구현이며 현재 안경 앨범 저장에는 해당하지 않습니다.

actor 함수의 await 중 재진입으로 두 저장이 모두 '앨범 없음'을 보고 중복 생성하지 않도록, 모든 PhonePhotoLibrary 인스턴스가 공유하는 gate에서 실제 Photos 완료까지 안경 촬영 저장을 순차 실행합니다. 대기 중 취소는 제출 전에 확인하고, 이미 제출한 요청의 취소는 실제 성공 receipt를 실패로 바꾸지 않습니다. 외부 앱/사용자 편집 경쟁은 PhotoKit의 실제 트랜잭션 결과로 처리하며 임의로 두 번째 자산을 재제출하지 않습니다.

실제 App 어댑터를 모의 Photos/UIKit/UTType과 Windows에서 컴파일·실행해 16개 검사가 통과했습니다. 생성/재사용, 사진·영상 타입, 원본 보존 옵션, full/limited/addOnly/denied, 전경 요청/배경 무요청, 서로 다른 writer 동시 저장, 제출 전후 취소, 수정 불가 앨범, commit 실패, ID 누락 불명 상태, Opus 거절, JPEG 경로를 확인했습니다. App 두 구성 구문 검사와 정적 검사 86개도 통과했습니다. Core 853개는 변경 없이 기존 실행 증거와 해시를 유지합니다.

실제 Apple API 타입 검사·권한 창·앨범 생성/소속·저장 원자성·파일 복사는 아직 검증하지 않았습니다. 제한 접근으로 이미 저장된 파일을 권한 상승 뒤 다시 저장하거나 자동 이동하지 않으며 기존 중복 방지 receipt를 유지합니다. 근거는 Verification/photos-harness.json과 capture-album-reference.json입니다. 불명 receipt 해소, Opus 재생, TimeMachine 갤러리와 실기기 디자인 비교는 별도 남은 작업입니다.


## 불명 Photos receipt의 원본 대조 복구 — 2026-10-07

사용자가 '저장 다시 확인'을 실행하면 CaptureExportCoordinator는 pending 파일에 대해 읽기 전용 recoverReceipt를 요청합니다. 이미 saved인 파일이나 자동·배경 작업은 이 검사를 수행하지 않습니다. 확인된 기존 asset ID만 현재 pending attempt에 저장하며, 결과 없음·오류·잘못된 ID는 기존 불명 상태를 유지합니다. 어떤 조회 실패도 새 Photos 자산 제출이나 retryable 전환을 허용하지 않습니다. 이미 확인된 양성 receipt는 호출자 취소 후에도 영구 기록을 보존합니다.

PhonePhotoLibrary는 전체 접근일 때 TANOCI 앨범에서 생성한 파일명(TANOCI-UUID.확장자)과 원본 photo/video 리소스 종류가 일치하는 항목만 읽습니다. 파일 이름만으로 성공하지 않고 저널의 바이트 수와 SHA-256이 모두 일치해야 저장됨으로 복구합니다. CryptoKit SHA256에 도착한 청크를 순서대로 공급하므로 전체 동영상을 메모리나 임시 파일로 복사하지 않습니다. 원본 요청의 네트워크 접근은 끄고, 바이트 상한 초과·취소·15초간 데이터가 오지 않을 때 요청을 취소하며 늦은 청크/완료 callback은 버립니다. Photos에 대한 쓰기 요청은 없습니다.

Android MediaStoreVideoDestination의 original fingerprint 확인과 같은 양성 확인 원칙을 사용합니다. [Apple 원본 데이터 요청 API](https://developer.apple.com/documentation/photos/phassetresourcemanager/requestdata(for:options:datareceivedhandler:completionhandler:))를 사용했으나 iOS에서는 앨범 이동·이름 변경·삭제, 이전 add-only/limited 저장, 제한된 접근, 기기에 없는 iCloud 원본이면 확인하지 못할 수 있습니다. '못 찾음'은 '저장 안 됨'의 증거가 아니므로 그 항목은 계속 불명으로 남습니다.

Core 신규 7개 포함 전체 860개가 Windows에서 통과했습니다. 양성 복구와 영구 receipt, 조회 없음/실패/ID 오류의 pending 보존, 자동 작업의 조회 금지, 이미 saved인 항목, 취소 후 실제 양성 결과 저장을 검사했습니다. 정확한 App PhonePhotoLibrary와 CapturePhotosReceiptLookup의 모의 검사는 기존 16개에서 29개로 늘었습니다. 원본 필터링·분할 청크·길이/해시 불일치·과대 입력·리소스 오류·권한·취소·실제 15초 무진행 기한·16초 이상 정상 청크 진행·늦은 callback을 포함합니다. 큰 원본이 정상적으로 읽히는 동안에는 전체 처리 시간이 15초를 넘어도 계속 검증합니다. 동기 완료가 request ID 반환보다 먼저 오는 경우 이미 완료한 요청을 취소하지 않도록 구분했습니다. 이 모의 검사의 CryptoKit 대역은 비암호학적 digest이며 실제 SHA-256 검증이 아닙니다.

App의 iPhone/Simulator 구문 검사와 정적 검사 86개를 갱신했습니다. Core 인터페이스 변경에 영향을 받는 기존 통합 harness도 다시 실행했습니다(갤러리 18, 배경 저장 8, 사진 읽어주기 10, 음성 메모 모델 10, RTSP 수신 9, 프로세스 강제 종료/재시작 4개 시나리오 통과). 실제 Apple PhotoKit 타입 검사, 원본 리소스 이름·바이트, 실제 CryptoKit과 Photos 저장/조회·권한·기기 잠금은 아직 미검증입니다. 근거는 Verification/photos-harness.json, capture-album-reference.json, windows-core-tests.json입니다.

## Gemma 이미지 런타임 어댑터 — 2026-10-07

Android GemmaLiteRtProvider/GemmaOnDeviceRouter와 공식 LiteRT-LM v0.18.0 소스를 확인해 사진 분석 포트에 GemmaPhotoRuntime을 연결했습니다. E4B 우선·E2B 대체, 새 대화마다 사진과 질문만 전달, GPU 초기화 실패 시 CPU 대체와 이미지/오디오 CPU 구성을 반영했습니다. 준비된 모델이 없을 때만 기존 OCR 답변을 사용하고, 준비된 모델의 실패·빈 답변·도구 호출을 OCR 성공으로 바꾸지 않습니다. 취소 요청 뒤 실제 엔진 작업이 돌아올 때까지 불러오기·해제를 차단합니다.

Android manifest의 파일명·크기·SHA-256을 그대로 사용하며, 모델 검증기는 2 GiB 미디어 제한과 분리해 64 KiB 청크로 전체 파일을 검사합니다. 공식 바이너리 124,129,650 bytes의 SHA-256을 실제 계산해 Package.swift checksum과 대조했습니다. iPhone arm64와 arm64 시뮬레이터만 제공되므로 Mac 검증 스크립트도 arm64를 지정했습니다. 두 앱 타깃에 LiteRTLM 0.18.0을 정확한 버전으로 고정했습니다.

정확한 런타임/카탈로그 소스를 격리된 Windows 모의 SDK에서 실행한 17개 검사가 통과했습니다. 실제 CryptoKit 검증기·공식 Swift/C 패키지 타입 검사/링크·대형 모델 실행·메모리/취소·Apple UI 실행은 검증하지 않았습니다. 모델 가중치는 다운로드하지 않았으며 설치/다운로드/불러오기 제어 화면은 후속 작업입니다. 따라서 현재 일반 앱 실행에서는 모델이 준비되지 않아 OCR 경로를 사용합니다. Android 고객 화면에는 모델 관리 카드를 표시하지 않으므로 고객 UI를 새로 만들지 않습니다. 근거와 테스트 범위는 Verification/gemma-runtime-reference.json 및 gemma-runtime-harness.json에 있습니다.

## Gemma 모델 설치 저장소 — 2026-10-07

Android GemmaModelStore를 기준으로 앱 전용 모델 저장소와 HTTP 스트리밍 어댑터를 추가했습니다. 다운로드는 호출 시에만 시작하며, 부분 파일의 길이로 Range 이어받기를 요청합니다. 206 응답은 시작 위치·끝 위치·전체 길이를 확인하고, 서버가 200으로 전체 파일을 반환하면 부분 파일을 비운 뒤 처음부터 씁니다. 잘못된 HTTP 상태·범위·압축·길이·최대 바이트 초과를 거절합니다. 다운로드 전체를 Data로 보관하지 않습니다.

사용자가 선택한 파일은 64 KiB씩 복사하고 원본을 유지합니다. 완료 크기와 SHA-256을 검증한 뒤 같은 볼륨에서 이름을 바꿔 설치 파일로 공개합니다. 중지·짧은 응답은 부분 파일을 유지하며, 완성됐지만 무결성이 틀린 부분 파일은 다음 다운로드가 처음부터 시작할 수 있도록 해당 파일만 지웁니다. 기존 설치 파일은 덮어쓰지 않습니다. 기존 파일이 손상됐으면 명시적 삭제 후 다시 설치하도록 오류를 반환합니다. 삭제는 런타임을 먼저 내린 제어 계층에서 호출해야 합니다.

실제 HTTP 전송은 전용 ephemeral URLSession, 쿠키/인증 저장소·공용 캐시 제외, HTTPS 리디렉션 8회 제한, 30초 요청 제한과 6시간 전체 제한을 사용합니다. 취소 시 실제 task.cancel을 호출하고 didCompleteWithError까지 저장소의 소유권을 유지합니다. iOS 저장 폴더는 백업 제외·첫 잠금 해제 이후 접근 보호를 지정합니다.

정확한 설치/카탈로그/HTTP 소스를 Windows Swift로 컴파일했습니다. 작은 파일과 주입한 바이트 비교 검증기·모의 전송을 사용한 18개 테스트가 통과했습니다. 이어받기/200 재시작, 크기·범위 오류, 손상 정리, 파일 가져오기, 원본 보존, 기존 설치 보존, 취소 후 실제 전송 완료 전 삭제/중복 작업 차단을 실행했습니다. 실제 SHA-256·수 GB 파일·URLSession delegate·Apple 보호/백업 제외·앱 종료/재시작은 아직 검증하지 않았습니다. 실제 모델 다운로드나 고객 데이터 접근은 하지 않았습니다. 개발자 설정 제어기·화면·불러오기·워밍업 연결은 후속 작업이며 현재 고객 기능의 모델 설치/실행 완료를 뜻하지 않습니다.

## Gemma 개발자 설정·불러오기·워밍업 연결 — 2026-10-07

GemmaModelController와 모델 관리 카드를 사진 분석과 같은 GemmaPhotoRuntime 인스턴스에 연결했습니다. 모델 선택/설정 유지, 명시적 다운로드·파일 가져오기, 진행률·검증 표시, 일시 중지·부분 파일 삭제, 불러오기·워밍업, 메모리 해제·설치 파일 삭제, 연속 두 응답 속도 측정이 연결됐습니다. 파일 가져오기의 security-scoped 접근은 복사·검증이 돌아올 때까지 유지합니다. 기본값으로 다운로드하거나 모델을 불러오지 않습니다. 사용자가 빠른 응답 준비를 켰거나 워밍업을 완료한 경우에만 설정을 저장하며, 다음 앱 시작 700ms 뒤 선택한 설치 모델만 불러옵니다. 모델이 없으면 자동 다운로드하지 않습니다.

워밍업은 Android와 같은 짧은 문구로 새 대화를 실행합니다. 속도 측정은 별도 새 대화에서 같은 짧은 질문을 두 번 실행하며 사진/사용자 대화 기록을 섞지 않습니다. 취소 뒤 실제 생성이 끝나기 전에는 모델을 내리지 않습니다. 다운로드 일시 중지/취소 뒤에는 전송·파일 작업이 실제 돌아올 때까지 중복 작업과 선택 변경을 차단하고, 그 뒤에만 부분 파일을 지웁니다. 완료 후 진행률 콜백은 봉인하고, 최종 파일/엔진 상태 확인이 끝난 뒤 버튼을 다시 활성화합니다.

Android의 고객 설정 분기는 모델 카드를 숨깁니다. iOS도 기본 고객 빌드의 메뉴를 유지하며 `DEBUG && TANOSI_DEVELOPER_TOOLS`를 함께 설정한 빌드에서만 설정 → 앱 정보 안에 모델 카드를 표시합니다. Mac의 `Scripts/verify-macos.sh`는 기본 및 개발자 설정 시뮬레이터 빌드를 모두 검사하도록 갱신했습니다. 수동 개발용 빌드는 `SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG TANOSI_DEVELOPER_TOOLS`를 지정할 수 있습니다. 이 플래그는 기본 Base.xcconfig에 넣지 않았습니다.

정확한 엔진 어댑터 22개, 설치 저장소 18개, 제어기 19개 검사가 Windows에서 통과했습니다. 제어기는 모의 Combine/저장소/엔진과 별도 UserDefaults로 검증했습니다. 실제 SwiftUI 렌더·Apple Combine·파일 선택 권한·대용량 다운로드·CryptoKit·LiteRT 엔진 실행은 검증하지 않았습니다. iPhone/arm64 시뮬레이터의 고객/개발자 4개 구문 구성은 파싱했으며, 이는 Apple 타입 검사나 링크가 아닙니다. Core 변경은 없으며 기존 860개 통과 증거의 소스 해시는 유지됐습니다.

남은 차이: iOS 메모리/배터리/발열 기반 모델 추천 프로파일, 개발자 카드의 장치 사양/아이콘·실제 배치 대조, 수 GB 모델 실행·추론 품질·취소/메모리/앱 재시작 검증. 저장된 모델 선택이 없는 iOS는 E2B로 시작합니다. 고객 앱의 사진 분석 소스 흐름은 준비된 E4B 우선/E2B 대체, 준비된 모델이 없는 경우 OCR 분기를 유지합니다. 모델 가중치는 산출물에 포함하거나 이 PC에서 다운로드하지 않았습니다.

## 음성 메모 로컬 모델 요약·원본 우선 보존 — 2026-10-07

Android RecordsController → AIProviderManager → SilentContextAIProvider → GemmaOnDeviceRouter 경로를 추가 대조했습니다. RecordTranscript는 E4B 우선/E2B 대체이며, 개인 문맥 준비를 건너뜁니다. Gemma 실패·미로드 시 MockAIProvider의 원문 발췌로 돌아가고 실제 Gemma 결과의 taskCandidates는 기본 빈 배열입니다. 사진 분석의 모델 실패 경로와 달리 음성 메모는 결정적 발췌를 허용합니다. ResponseDisclosureGuard의 동일한 표현 검사/대체 문구도 메모 응답에 적용했습니다.

iOS 음성 메모에 공유 Gemma 런타임의 요약 포트를 연결했습니다. 매번 별도 대화에 Android의 원문 요약 요청과 인식 텍스트만 전달하고 사용자 대화·사진·도구·네트워크를 추가하지 않습니다. 비어 있거나 100,000 UTF-16을 초과한 입력은 엔진에 보내지 않습니다. 모델이 없거나 다른 생성 중이거나 실행에 실패하면 발췌를 반환하며, 빈 결과·도구 호출·32,768 UTF-16 초과 결과도 발췌로 처리합니다. 원본 메모 텍스트는 이 조건으로 잘라 저장하지 않습니다. 취소된 생성은 실제 네이티브 반환까지 모델 소유권을 유지합니다.

오디오 종료 후 마이크/스피커 사용권을 반환하고, 최종 제목·인식 텍스트·발췌·오디오 무결성을 먼저 draft에 원자적으로 저장합니다. 그 뒤 모델 요약을 기다리며, 성공한 요약만 같은 draft에 갱신하고 영구 저장소에 전달합니다. 요약 실패나 잘못된 결과는 원본 저장을 막지 않습니다. 추론 중 앱이 종료되면 완료 draft를 기존 복구 버튼에서 저장할 수 있습니다. 복구는 모델을 다시 호출하지 않습니다.

첫 영구 저장 요청 전에 publication-started 표시를 남겨 이후 요약 변경을 금지합니다. 저장소가 실제로 기록을 만든 뒤 응답을 잃은 경우에도 재시도가 같은 UUID/같은 내용으로 이루어집니다. 완료 draft의 요약만 변경할 수 있으며 원본 텍스트·시각·파일 무결성·종류를 바꾸지 않습니다. 기록 JSON은 읽기 한도와 같은 1 MiB를 넘지 않도록 쓰기 전에 검사합니다. 기존 draft/기록은 그대로 읽습니다.

Core에 7개 검사를 추가해 전체 **867개가 통과**했습니다. 요약 갱신/재열기, 원본 메타데이터 보존, 잘못된 답변과 바뀐 오디오 거절, 미완료 capture 거절, 전달 실패/응답 유실 뒤 내용 고정, 큰 결합문자의 JSON 바이트 제한을 검사했습니다. 실제 App 음성 메모 제어기의 모의 오디오/요약 검사 **16개**, 정확한 Gemma 어댑터의 이미지/워밍업/메모 모의 검사 **31개**가 통과했습니다. 추론 대기 중 원본 draft 조회·오디오 사용권 반환·늦은 인식 차단·요약 실패 후 원본 발행·재추론 없는 복구도 검증했습니다.

이 결과는 실제 AAC/Speech, Apple 파일 보호·잠금·강제 종료, 공식 LiteRT-LM 패키지 빌드·모델 추론 품질/성능/메모리를 검증한 것이 아닙니다. Android와 같은 녹음의 background 지속, 미완료 draft 재전사/내보내기, 실기기 전체 실행 동등성은 남아 있습니다.

## 음성 메모 백그라운드 녹음·저장 시간 관리 — 2026-10-07

Android RecordsController는 KeiOneApp의 remember로 유지되고 화면 배경 전환의 ON_STOP에서 명시적으로 녹음을 종료하지 않습니다. root 구성 해제의 release와 명시적 stopAndSave가 별도입니다. iOS의 suspend는 이제 이미 시작한 녹음을 유지하고, 준비 중인 새 녹음은 취소합니다. 백그라운드에서는 새 녹음을 시작할 수 없습니다. 전경 복귀는 같은 녹음과 텍스트를 유지하며, 종료·오디오 인터럽트/오류·기존 용량/시간 제한은 원래 종료/보관 경로를 사용합니다. 백그라운드 진입 시 편집한 제목을 보존합니다.

이미 활성화된 AVAudioSession.record와 기존 UIBackgroundModes/audio를 사용합니다. 이 구성으로 배경/잠금 녹음을 지속하는 방식은 [Apple의 record 카테고리 문서](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/record)에 근거했습니다. 무음 재생으로 실행 시간을 늘리는 경로를 추가하지 않았습니다. 녹음 AAC와 복구 draft의 메타데이터/기록 파일은 잠근 후에도 마무리할 수 있도록 completeUntilFirstUserAuthentication으로 지정했습니다. [이 보호 등급](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication)은 첫 잠금 해제 전 접근을 막고 이후 재잠금에도 접근을 허용합니다. 영구 라이브러리의 보호 등급은 그대로입니다.

종료/복구 작업은 시작 전에 UIKit의 제한된 저장 시간을 요청하고 완료 시 반환합니다. [Apple의 배경 작업 지침](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)에 맞춰 만료 callback에서 시스템 식별자를 즉시 종료합니다. 그 뒤 선택적인 Gemma 요약만 취소하고 실제 생성 반환을 기다리며, 이미 끝낸 원본 draft를 버리지 않습니다. 만료/거절된 배경 작업은 새로운 영구 저장을 시작하지 않고 복구 가능한 원본을 남깁니다. 전경에서 기존 복구 버튼으로 저장을 마칠 수 있습니다. 전경 복구는 배경 시간 허가가 없어도 실행됩니다. 영구 라이브러리가 잠금 때문에 접근 불가하면 원본 draft를 유지하며, 이를 저장 성공으로 표시하지 않습니다.

음성 메모 제어기와 정확한 VoiceMemoSaveWindow 소스를 별도 Windows 검사 프로젝트로 옮겨 모의 UIKit/Combine/오디오/요약으로 **25개가 통과**했습니다. 녹음/사용권 유지, 배경 새 녹음 거절, 종료 전 저장 시간 확보, 실제 오디오 종료 후 1회 반환, 거절/만료 뒤 원본 보존과 복구, 이전 작업의 만료 무시, 초기화 중 즉시 만료, 거절된 식별자 미종료, 전경 복구를 검사했습니다. Core **867개**도 현재 소스로 다시 통과했습니다.

실제 iPhone 화면 잠금, Apple 파일 보호, UIKit 시간 부여/만료, AVAudioEngine·Speech 배경 동작, iOS 강제 종료와 장시간 녹음은 아직 검증하지 않았습니다. 이 단계는 source-connected이며 실제 Android/iOS background 동등 완료가 아닙니다. 미완료 AAC draft의 재전사/내보내기는 후속 작업입니다.

## 첫 사용 안내 현재 기능 문구 정리 — 2026-10-07

이미 소스 연결한 갤러리 수입·영상 설정에 남아 있던 초기 준비 안내를 제거하고 Android FirstUseGuide.kt의 사진·영상 확인/내게 맞게 설정 설명 두 문장을 그대로 반영했습니다. 화면 구조는 변경하지 않았습니다. 운영 연결이 미확인인 AI·통역 안내는 유지했습니다. IMPLEMENTATION-TRACKER의 현재 Core 수치와 사진·갤러리 한계를 갱신했으며 누적 과거 결과는 당시 기록으로 구분했습니다.

두 설명의 원본 일치와 소스 해시는 Verification/onboarding-copy-review.json에 기록했습니다. App 83개 파일의 고객/개발자 × 기기/시뮬레이터 네 구문 검사 조합은 통과했습니다. 실제 iOS 화면 비교·SDK 실행은 미검증입니다.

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

## 개인화 서버 계약과 관심 저장 조건 — 2026-10-08

Android HermesProtocol/HermesOmniBridge의 개인화 응답 규격을 Core로 옮겼습니다. 등록 자격은 익명 corpus lease와 구분하며, 고정된 관심·기능 목록, 64KiB 응답 제한, 정수형 세대/횟수, 91일 이내 자격 만료, 기존 검토 출처의 정확한 URL·라이선스·유효기간을 검사합니다. 런타임 결과는 Android와 같은 버전·커밋·memory 도구·작업 ID를 확인합니다. 자료 준비 requested를 완료로 바꾸지 않습니다.

AI 전달 자료에는 토큰·설치 ID·권한 세대를 넣지 않으며, 행동 횟수를 확정 관심으로 바꾸지 않습니다. 한 분야의 명시적인 본인 기억 요청만 허용하고 인용·부정·타인·질문·소유 추측과 중복 JSON 필드를 거부합니다. 재시작한 동의 검증기는 비활성으로 시작하며, 꺼짐/삭제 대기·만료 상태에서는 활성화하지 않습니다.

추가 검사 20개를 포함한 전체 Core 1,959개/271개 소스 해시가 Windows에서 통과했습니다. 이전 시계 체크포인트의 기존 Swift 파일은 모두 그대로이며 새 Core 2개와 검사 파일 1개만 추가했습니다. 개인화 통신·자격 저장·동의 화면·실제 도구 연결은 다음 구현 범위입니다. 고객 연결 도구는 여전히 20개이며 개인화 3개를 완료로 표시하지 않습니다. 이 단계에서 서버 요청·등록·동의 변경은 수행하지 않았습니다.

## 개인화 기기 자격·동의·해제와 설정 화면 — 2026-10-08

Android HermesPersonalization을 기준으로 고정된 등록/상태/프로필/동의/관심/이벤트/도구/삭제 요청과 기기별 자격 저장을 구현했습니다. 설정의 개인화 자리표시자를 Android 항목·문구·순서·색상·20 여백·24 모서리·입체 표면·세로 선택 칩으로 교체했습니다. 화면 표시만으로 등록하거나 동의를 갱신하지 않습니다. ‘동의하고 연결·켜기’에서만 등록/활성화를 시작합니다.

자격은 동기화하지 않는 WhenUnlockedThisDeviceOnly Keychain에 저장하고, 삭제 후에도 재등록 이력이 남습니다. 읽기/손상 실패 시 자동 새 등록을 하지 않습니다. 다시 시작하면 저장된 켜짐을 바로 사용하지 않고 status와 정확히 일치하는 profile로 검증합니다. 로컬 꺼짐은 서버 status로 다시 켜지지 않습니다.

끄기/삭제는 먼저 로컬 사용을 중단하고 늦은 결과를 폐기합니다. 기기 저장이나 서버 요청 실패 시 확인 대기 상태와 요청 ID를 유지합니다. 409 응답은 꺼짐을 유지한 채 한 번만 상태 동기화/재요청합니다. 서버 삭제 응답과 Keychain 제거가 모두 성공해야 삭제 확인으로 바꿉니다. 등록→켜기는 하나의 작업으로 유지해 중간 끄기가 후속 켜기로 되돌아가지 않습니다.

새 상태 검사 24개 포함 전체 Core **1,983개/273개 소스**와 실제 HTTP 어댑터의 URLProtocol 모의 검사 **12개**가 통과했습니다. HTTP 검사는 고정 URL/자격 헤더·크기/MIME/URL 제한·리디렉션 차단·실제 요청 취소·3초 전체 제한·재시작/401 흐름을 포함합니다. 별도 1초 연결 제한은 구현했다고 주장하지 않습니다. App 114개+공유 2개는 네 구문 설정을 통과했습니다. Keychain/SwiftUI는 소스·구문 확인이며 Apple 타입 검사·실제 서버·화면 렌더링 결과가 아닙니다. 이 개발 검증에서 실제 개인화 서버 요청은 0건입니다.

고객 대화 도구는 여전히 20개입니다. 개인화 3개 도구의 조건부 등록, 대화 시작 재검증, 동의 철회 시 대화 정리, 기능/검색분야 이벤트 연결, 첫 사용 동의, 준비 자료 활용은 다음 연결 범위입니다. 설정에서 수동 관심 저장/상태 확인/중지/삭제 소스는 연결됐지만 전체 개인화 동등성 완료는 아닙니다.

## 개인화 음성 도구·대화 시작 재검증·철회 연결 — 2026-10-08

기본 도구 20개에 더해, 현재 동의와 서버 검증이 유효한 세션에만 read_personalization / remember_interest / prepare_personalized_sources를 등록합니다. 처음 재검증은 6.5초 이내로 제한하고 status/profile과 실제 Hermes read_profile 작업을 확인합니다. 꺼짐·미등록·미리보기는 개인화 도구를 등록하거나 새 기기를 자동 등록하지 않습니다. 통신 복구는 최초 동의 범위를 그대로 유지합니다.

개인화 끄기·삭제·동의/인증 변경은 진행 중 준비·도구·음성 대화를 취소합니다. 전송·수신·도구·결과 음성 및 주기 검사에서 만료도 확인합니다. 데이터 갱신만으로 대화를 종료하지 않으며 다음 관심 저장은 최신 데이터 버전을 사용합니다. 전화·문자 작성 흐름의 우선순위와 기존 단일 실행 도구 제한을 보존했습니다.

관심 저장은 본인의 명시적 원문 요청만 허용하며 같은 발화의 저장·자료 준비는 한 번만 실행합니다. requested와 completed를 구분하고, 결과가 길면 출처 전체를 생략해 남기는 출처의 라이선스를 자르지 않습니다. 등록 진행 중 삭제 요청을 서버 삭제 성공으로 표시하던 경계도 수정했습니다.

전체 Core **1,999개/276개 소스** 통과(개인화 대화 15개 + 삭제 회귀 1개 추가). 실제 LiveVoiceConversation 소스를 모의 오디오/권한/서버에 연결한 **8개** 검사에서 승인 설정·마이크 거부·미리보기·동의 철회·삭제·중지·늦은 응답과 오디오 사용권 반환을 확인했습니다. HTTP **12개**도 현재 소스로 재실행했습니다. App 114개+공유 2개의 네 설정 구문 검사는 통과했습니다. 모두 Windows 검사이며 Apple 타입 검사·실제 WSS·오디오·Keychain·서버·화면 렌더링 성공을 뜻하지 않습니다.

기능/검색분야 이벤트 연결, 첫 사용 개인화 동의, 준비 자료의 검색 활용은 남았습니다. 일시적인 worker 전송 실패 때 검증을 유지하는 Android 분기도 추가 대조해야 합니다. 이전 절의 ‘3개 도구 미연결’은 당시 단계 기록이며 현재 연결 상태는 이 절과 Verification/hermes-voice-reference.json을 따릅니다.

## 개인화 일시 통신 오류의 Android 동작 정합성 — 2026-10-08

Android execute의 IOException 및 인증/동의 충돌 외 HTTP 오류 처리에 맞춰, 개인화 worker 조회 중 일시적인 네트워크·시간 초과·429/5xx는 기존에 검증한 동의를 유지합니다. 결과는 실패로 반환하며 이전 성공 영수증을 재사용하거나 자동 재요청하지 않습니다. 초기 worker 조회가 일시적으로 실패해도 이미 검증된 메타데이터로 대화를 시작할 수 있지만 worker 실행 성공 문구는 넣지 않습니다.

401/403/409, 잘못된 MIME/URL/응답 크기, 파싱·작업 증거·프로필·저장 오류는 계속 검증을 해제합니다. 설정 변경·등록·새 status/profile 재검증·삭제에는 이 예외를 적용하지 않습니다. 실제 HTTP 어댑터는 개인정보가 없는 오류 종류만 전달합니다.

Core 회귀 4개를 추가해 전체 **2,003개/276개 소스** 통과. 실제 HTTP 어댑터 **13개**, 실제 음성 App 소스 **9개** 모의 검사도 통과했습니다. App 네 구문 설정 통과. 서버·Apple·실기기 실행은 미검증입니다. 앞 절의 일시 오류 차이는 이번 수정으로 해소했습니다.

## 개인화 기능·검색 분야 기록과 음성 분리 — 2026-10-08

Android MainOmniPanel 기준으로 검색·사진 질문·날씨·위치·길 안내·전화·카메라·통역·알람·타이머의 수락된 결과를 기록합니다. 검색은 실제 조회가 실패해도 시도 횟수를 기록하되 원문/인수/의도 검증 실패와 전화 작성 흐름의 검색 거절은 제외합니다. 같은 발화의 같은 기능은 한 번만 집계합니다.

검색 분야는 별도 동의가 있어야 스포츠/낚시/음악/GitHub 중 하나로 로컬 분류합니다. 비공개·인용·타인·보유 추정·모호한 복수 분야는 분류하지 않으며 GitHub 음악 프로그램은 GitHub 분야입니다. 서버에는 기능/분야 코드·UUID·동의 버전만 보내고 원문·인수·결과 내용은 전송하지 않습니다.

음성·전화 인계는 기록 전송을 기다리지 않습니다. 앱 소유의 메모리 대기열은 최대 64개이고, 수락된 기록은 음성 종료 후에도 원래 동의가 유효할 때 마무리합니다. 동의 철회/삭제는 대기 항목을 버리고 진행 중 기록을 취소합니다. 기기 저장을 바꾸는 동안에는 기다리며, 새 개인화 음성 요청은 현재 기록의 실제 전송 종료 후 최신 데이터 버전으로 후속 기록보다 우선 실행합니다. 자동 재시도·영구 대기열은 만들지 않았습니다.

신규 Core **18개**, 전체 **2,021개/278개 소스** 통과. 같은 발화 중복·전송 자료 제한·기록과 음성 분리·설정 경합·철회/늦은 결과·한도·실패·종료된 세션·관심 저장 우선순위를 확인했습니다. 실제 HTTP **13개**, 실제 음성 App 소스 **9개** 대역 검사와 App 네 구문 설정도 현재 소스로 통과했습니다. 실제 Apple/서버/화면 검증은 남았습니다. 첫 사용 개인화 동의와 준비 자료의 검색 활용이 다음 연결 범위입니다.

## 첫 사용 개인화 동의 화면 — 2026-10-08

네 단계 사용 안내 다음에 Android의 별도 개인화 동의 화면을 연결했습니다. 여섯 안내 문단을 원문과 대조했으며 기존 어두운 표면·주황색 테마, 제목 26 bold, 가로 24/세로 28 여백, 항목 간격 16, 최소 52 버튼을 적용했습니다. 동의/사용 안 함이 정리되기 전에는 앱 기기·오디오 작업 공간을 만들지 않습니다. 같은 개인화 인스턴스를 설정·음성에 전달합니다.

화면 표시는 서버 등록이나 권한 요청을 하지 않습니다. 수락은 accepted_pending 저장 → 서버 등록/동의 확인 → accepted 저장 순서입니다. 이전 미완료 시도를 명시적으로 재시도하면 OFF 확인 뒤 ON을 요청합니다. 마지막 선택 저장 실패는 개인화를 멈추고 재시도 화면에 남습니다. 사용 안 함은 등록하지 않으며, 일부 연결된 기기는 먼저 끕니다. 서버 응답 실패 상태로 넘어가려면 로컬 OFF가 실제 저장돼 재시작 후에도 유지됨을 확인해야 합니다. 손상·기존 연결 이력은 새 등록으로 바꾸지 않습니다.

새 Core 18개 포함 전체 **2,039개/280개 소스** 통과. Windows 파일 읽기/쓰기·선택 저장 실패·연속 버튼·취소·재시도·서버 실패와 로컬 OFF 영속성을 확인했습니다. 실제 PhonePersonalizationConsent/PhoneHermesPersonalization 모델의 대역 검사 2개 추가로 음성/모델 **11개**, HTTP **13개** 통과. App 116개+공유 2개 네 설정 구문 통과. Apple 빌드·화면 렌더링·Keychain·백업 제외·실서버 실행은 미검증입니다. 준비 자료의 검색 활용과 나머지 전체 동등성 작업은 남았습니다.

## 개인화 준비 자료의 공개 검색 활용 — 2026-10-08

Android HermesPreparedEvidence와 MainOmniPanel의 검색 경로를 기준으로 준비 자료를 연결했습니다. 자료가 맞아도 Kakao/일반 공개 검색을 실행하고, 기존 Corpus 보조 경로에만 준비 자료를 사용합니다. 일치하지 않으면 익명 Corpus 조회를 유지합니다. 정확한 URL·만료·전체 라이선스 고지와 Node 문서 버전/페이지, 행안부 발표 주제/날짜, 지정 작품을 검사하며 최대 세 출처를 사용합니다. 최신·가격 질문은 수집본으로 대체하지 않습니다.

같은 음성 세션의 동의가 유효할 때 실제 read_profile을 공개 검색과 함께 시작합니다. 제어기 대기 시간을 포함해 최대 1.5초로 제한하고 검증된 worker 결과만 personalization_context에 덧붙입니다. 지연/일시적 실패는 일반 검색 결과를 유지합니다. 취소·철회·인증 변경 후 늦은 결과는 폐기하며, 취소를 무시하는 전송의 물리적 작업 소유권은 응답 종료까지 유지합니다. 대기 중 취소로 다른 설정/기능 기록 작업을 취소하지 않습니다.

추가 Core **18개** 포함 전체 **2,057개/282개 소스** 통과. 실제 PhoneMainPublicSearch 조합 대역 **12개**(추가 3개), HTTP **13개**, 음성/첫 사용 모델 **11개**, App 116개+공유 2개 네 설정 구문 검사 통과. 일반 검색 유지·버전 불일치 대체 조회·취소 세션의 개인 정보 미조회도 검증했습니다. Apple 빌드·UI·실제 서버/음성 실행은 미검증입니다. 근거는 `Verification/hermes-search-reference.json`과 변경 diff에 있습니다.

## 첫 사용 안내 글자 크기·간격 대조 — 2026-10-08

Android FirstUseGuide.kt와 KeiTypography를 대조해 제목 26 bold, 브랜드 21 black, 기본 본문 16, 단계/통역 설명 14, 큰 라벨·버튼 15 semibold, 작은 라벨 12로 맞췄습니다. 기기 연결 그림의 추가 가로 간격을 제거하고 화살표를 21 bold로, 페이지 점은 원본의 4 여백으로 맞췄습니다. 각 글자 역할에는 iOS Dynamic Type 스케일을 적용했습니다. 문구·버튼 동작·저장 관문은 이전 작업본과 동일함을 비교했습니다.

App 네 가지 설정의 Swift 구문 검사 통과. Core 소스는 변경하지 않았으며 기존 2,057개 실행 증거의 282개 소스 해시도 유지됩니다. 이 작업은 소스의 크기·굵기·간격 대조입니다. iOS 글꼴의 실제 줄 높이·줄바꿈·렌더링 및 화면 전체 픽셀 일치는 아직 검증하지 않았습니다. `Verification/guide-typography-reference.json`과 이전 소스 diff에 범위를 기록했습니다.

## 일반 대화 기억 저장·복원·조회 — 2026-10-08

Android RecordsRepository/MainOmniPanel과 같은 일반 대화 저장·복원 경로를 연결했습니다. 기존 LocalLibrary에 질문/답변 한 쌍을 AI 대화 기록으로 저장하고, read_memory는 회의 질문과 일반 기억을 분리해 조회합니다. 최근 24개 중 모델 제어 표식이 든 전체 쌍을 먼저 제외하고 최근 네 쌍과 그 이전 최대 12개 주제(각 56 UTF-16)를 읽습니다. 고객 기록 목록에서 AI 대화를 숨기는 Android 정책도 유지합니다.

완료된 응답이라도 음성 재생·검증된 결과 음성이 끝나야 저장 대상으로 받습니다. 중단·미완료·거절된 안내, 전화/문자 및 성공한 Google Places 내용은 제외하고 같은 응답을 중복 저장하지 않습니다. 저장은 앱이 소유하는 직렬 작업이며 음성 종료·화면 이동 후에도 이미 받은 작업은 끝냅니다. 빠르게 다시 시작할 때는 이전 저장이 끝난 뒤 읽습니다. 실패는 알림을 남기고 자동 재시도하지 않습니다.

마이크 권한 확인 뒤 저장된 대화 표시를 복원하고, 새 연결/유휴 재연결에 완료된 최근 대화를 최대 6,000 UTF-16 참고 자료로 붙입니다. 응답 생성 요청·음성·도구를 재실행하지 않습니다. 미리보기는 복원·저장하지 않고 일반 기억 도구의 읽기도 앱에서 차단합니다.

새 Core **23개** 포함 전체 **2,080개/284개 소스** 통과. 실제 Windows 파일 재열기·삭제, 중단·늦은 자막·중복·저장 실패·저장 중 재시작/취소를 확인했습니다. 실제 LiveVoiceConversation 모의 검사 **14개**(기억 관련 3개 추가), 영향을 받은 기존 23개 검사 묶음과 App 네 설정 구문 검사를 갱신했습니다. Apple 파일 보호·실제 음성/WSS·화면 검증은 남습니다. 굴러가는 상태 요약과 전체 개인 문맥 추출은 별도 미구현입니다. 상세 근거는 `Verification/conversation-memory-reference.json`에 있습니다.

## 날씨 조회 실패 후 지역 웹 검색 — 2026-10-08

Android MainWeatherLookup처럼 현재 위치의 현재/오늘 날씨 제공자 오류 때 지역 웹 검색으로 보완합니다. 기본 조회 성공, 위치 권한·위치 취득 실패는 검색으로 바꾸지 않습니다. 지정 도시와 미래 날짜는 기존 명시적 조회 경로를 유지합니다. 검색도 실패하면 기본 조회의 안내·HTTP 상태를 보존합니다.

별도 PhoneWeatherWebSearch가 허용된 위치를 지명으로 변환한 뒤 행정구역과 고정 검색어만 검색 서비스에 전달합니다. 권한 요청 창을 띄우지 않으며 일반 장소 검색의 길 안내 후보를 지우지 않습니다. 시작 전후의 화면·권한·세션을 검사하고 취소된 작업이 실제 반환하기 전에는 다음 작업을 열지 않습니다.

출처·본문·실제 검색 여부가 있는 weather_web_evidence만 외부 자료로 답할 수 있습니다. 그 밖의 날씨 성공/실패와 기기 도구는 기존 앱 안내문 음성 검증을 유지합니다. 출처 개수나 검색 성공을 실시간 기상 관측의 검증으로 취급하지 않습니다. 전체 결과의 16,000 UTF-16 제한과 출처 고지 보존도 적용합니다.

Android와 같은 50초 날씨 도구 제한을 연결했습니다. 현재 날씨는 기본 7초+검색 최대 37초, 오늘 날짜 조회는 기본 28초+검색 최대 20초로 구성했습니다. 새 Core **23개**, 새 App 모의 **4개**가 통과했고 전체 Core **2,103개/286개 소스**, 검색 App **16개** 및 영향을 받은 검사 묶음을 갱신했습니다. Apple 빌드·실제 GPS·검색 서비스·화면 검증과 주기 사전 조회는 남습니다. 상세 근거는 `Verification/weather-search-fallback-reference.json`에 있습니다.

## 날씨 주기 사전 조회 — 2026-10-08

Android WeatherPrefetchWorker의 기존 권한·마지막 위치·강제 갱신·한 시간 주기·기존 예약 유지 흐름을 iOS에 연결했습니다. 앱 시작 시 별도 weather-prefetch BGProcessingTask를 등록하고, 이미 대기 중인 예약은 날짜를 바꾸지 않습니다. 네트워크 연결을 요구하고 저전력 모드와 확인 가능한 배터리 부족(충전 중 제외)에서는 조회를 건너뜁니다. 첫 예약은 최소 지연 없이, 완료 후에는 최소 한 시간 뒤, 일시 실패 후에는 최소 30초 뒤 요청을 둡니다. 실제 실행 시각은 iOS가 정합니다.

현재 날씨·현재 위치·장소 검색·경로 시작·보행의 이미 허용된 위치 측정과 OS 마지막 위치 중 최신 위치를 메모리에서 재사용합니다. 기존 권한의 위치 정밀도와 원래 측정 시각을 유지하고, 디스크 캐시는 종전처럼 0.1도 단위 좌표만 저장합니다. 사전 조회가 GPS나 권한 창을 새로 열지 않습니다. 앱이 새로 시작되어 재사용할 위치가 없으면 건너뜁니다. 도시 지명 검색 결과를 사용자 위치로 사용하지 않습니다. 위치 권한 설명에도 사전 조회를 반영했습니다.

사전 조회는 신선한 캐시가 있어도 제공자를 갱신합니다. 실패했을 때 기존 캐시 시간을 새로 찍지 않고, 다른 요청이 캐시를 먼저 갱신하거나 삭제했다면 늦은 요청이 덮어쓰지 않습니다. 권한을 조회 전후에 확인합니다. OS 작업 만료는 취소 표식을 즉시 남기고 OS 완료를 한 번만 알리며, 실제 요청이 반환하기 전까지 실행 소유권을 유지합니다. 예약 목록 확인 중 완료가 겹쳐도 다음 예약을 잃지 않게 했습니다.

새 Core **16개**, 실제 앱 소스를 사용한 사전 조회 모의 검사 **23개** 통과. 전체 Core **2,119개/288개 소스**, 영향받은 기존 23개 검사 묶음과 앱 네 설정 구문 검사를 갱신했습니다. UserDefaults 사전 조회 결과를 실제 PhoneWeatherService가 다시 읽는 경로와 다섯 위치 제공 경로도 모의 실행했습니다. Apple SDK 빌드·OS 스케줄·배터리/권한·실제 GPS·Open-Meteo·화면 검증은 남습니다. iOS 예약/재시도는 운영체제에 맞춘 구현이며 정확한 한 시간 실행을 보장하지 않습니다.

근거: `Verification/weather-prefetch-reference.json`, `Verification/weather-prefetch-harness.json`. Apple [마지막 위치](https://developer.apple.com/documentation/corelocation/cllocationmanager/location), [최소 실행 시각](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate), [대기 중 요청 조회](https://developer.apple.com/documentation/backgroundtasks/bgtaskscheduler/getpendingtaskrequests(completionhandler:)) 문서를 확인했습니다.

## 대화 상태 요약 생성·보관 — 2026-10-08

Android MainOmniPanel의 onMemoryTurn은 대화 상태 요약을 예약하지만, 온라인 대화의 프롬프트는 기존 기록 저장소를 그대로 읽습니다. 상태 요약을 합치는 곳은 Android 로컬 음성 대화 로더입니다. iOS도 완료·재생 종료된 대화에서 요약을 갱신하되 온라인 프롬프트에 임의로 넣지 않습니다. 로컬 음성용 합치기 정책은 구현했고 전체 로컬 음성 소비 경로는 별도 연결 대상입니다.

최근 대화가 끝난 뒤 4초 동안 조용하면 준비된 E2B 모델로만 요약합니다. 모델이 없거나 바쁘면 이전 상태를 유지하며 다운로드·원격 요청으로 대체하지 않습니다. 사용자 사실·결정·화제만 남기고 비서의 질문·제안·끝난 일은 버리도록 Android와 같은 한국어 지시문을 사용합니다. 질문/답변 각 200 UTF-16, 요약 120 UTF-16 제한 및 문장 경계 정리를 적용합니다.

상태는 대화 기록과 분리한 UserDefaults 항목에 시각·출처와 함께 저장합니다. 24시간 초과, 미래/시각 없음, 평가용 출처, 손상되거나 모델 제어 표식이 있는 저장값은 원본을 바꾸지 않고 사용에서 제외합니다. 새 발화·새 대화 준비·화면 전환·백그라운드·다른 작업 시작은 예약/생성을 취소합니다. 기존 완료 대화의 저장·미리보기·전화/Google Places 제외 규칙을 유지합니다.

네이티브 생성은 요청마다 별도 대화를 만들고 그 요청의 취소만 호출합니다. 실제 생성 반환 전까지 모델 소유권을 유지하며 늦은 결과가 새 상태나 지운 상태를 덮어쓰지 않습니다. 음성 종료만으로 이미 받은 앱 소유 요약을 버리지는 않습니다.

새 Core **22개**, 실제 Gemma 어댑터의 추가 모의 검사 **7개** 포함 **38개** 통과. 전체 Core **2,141개/290개 소스**와 영향받은 기존 검사 묶음을 갱신했습니다. 실제 Apple/모델 추론·취소 성능·보호된 설정 저장과 전체 로컬 음성 소비 경로·개인 문맥 그래프는 남습니다. 근거는 `Verification/rolling-conversation-state-reference.json`입니다.

## 미리보기 대화의 도구 제외 — 2026-10-08

Android는 미리보기 세션에 도구를 전혀 선언하지 않습니다. iOS 대화 제어기도 기본 도구와 개인화 도구를 모두 제외하도록 수정했습니다. 권한 창을 기다리기 전에 미리보기 여부를 한 번만 읽고, 대화 기록·개인화 프로필·도구 선택에 동일한 값을 사용합니다. 종료 시 활성 도구를 비우며 새 시작에서 다시 선택합니다. 일반 대화의 기본/조건부 도구는 유지됩니다.

실제 `LiveVoiceConversation` 소스로 추가 5개 포함 총 19개 모의 검사를 통과했습니다. 실제 소유 중인 프로토콜의 `session.update`를 생성해 빈 도구 목록, 일반 대화의 도구 유지, 권한 대기 중 모드 변경, 재시작, 선언되지 않은 도구 호출 거절을 검사합니다. 테스트에서만 리플렉션으로 프로토콜 값을 읽으며 제품 코드에 검사 전용 접근자를 추가하지 않았습니다.

고객 화면의 체험 모드는 기존처럼 오프라인 시뮬레이션입니다. 이 수정으로 체험 모드에서 네트워크 대화를 새로 시작하지 않습니다. Core 소스는 변경되지 않아 기존 2,141개 통과 증거가 유효하고, App 구문 검사 4설정도 통과했습니다. iOS 타입 검사·실제 WSS/오디오는 별도 검증 대상입니다. 근거는 `Verification/voice-preview-reference.json`입니다.

## 통역 오디오 세션 해제 실패 수정 — 2026-10-08

통역 종료의 `setActive(false)` 오류를 무시하고 소유권을 해제하던 문제를 수정했습니다. 입력·콜백을 먼저 닫고 재생기 반환을 기다린 뒤 iOS 세션 해제를 재시도합니다. 실제 해제 성공 전까지 기존 종료 작업과 오디오 소유권을 유지합니다. 종료 요청 취소나 중복 종료가 이 대기를 우회하지 않으며 새 통역 시작도 대기 중에는 거절합니다.

실제 전체 `TranslationAudioSession`을 모의 AVFoundation/재생기와 실행한 **10개 검사**가 통과했습니다. 그중 **2개**는 실제 Core `LiveTranslationSession`·`ActivityCoordinator`와 함께 실행해, 일반 종료와 시작 실패 모두에서 다른 기능이 마이크/스피커를 먼저 얻지 못함을 확인합니다. 성공 후 재시작, 재생기 해제 순서, 권한 응답 지연, 활성화 실패 시 무관한 세션을 해제하지 않는 경우도 포함합니다.

Core는 변경하지 않았고 기존 **2,141개/290개 소스** 통과 증거가 유효합니다. App 구문 검사 4설정 통과. 이 검사는 실제 iOS 세션·A2DP·오디오 변환/출력·SDK 타입 검사를 대신하지 않습니다. 근거는 `Verification/translation-audio-harness.json`과 `Verification/translation-audio-retirement-reference.json`입니다.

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

## 일정·메모 등록 허용 — 2026-10-09

Android 최종본의 선택 설정을 연결했습니다. 기본값은 꺼짐이며 일정과 메모를 각각 허용합니다. 현재 입력과 저장할 원문 또는 제목·날짜·시각·명시한 길이가 정확히 일치해야 반복 확인을 생략합니다. 읽기·연락처·전화·문자·OS 권한·백그라운드 실행을 허용하는 설정이 아닙니다.

설정을 끄거나 다시 켜면 이전 요청의 허용을 폐기합니다. OS 권한 대기 또는 저장 대기 중 철회도 반영하며, 이미 저장된 결과를 취소했다고 주장하지 않습니다. 모호한 요청은 기존 확인 화면을 사용합니다.

Core **2,200개**(신규24개), 대화 App **106개**(설정 저장 신규3개), frontend 파싱 **4개 구성** 통과. 네이티브 OS 저장·권한, iPhone 렌더링 및 Xcode 빌드는 미검증입니다. Android 검색·통역 등 나머지 변경과 기존 참조21개 실패는 별도로 남겨두었습니다. 근거는 `Verification/tool-write-consent-reference.json`과 저장한 전체 변경 diff입니다.

## 공개 검색 클라이언트·검색 계획 — 2026-10-09

Perplexity 공개 검색 클라이언트, 실제 HTTP 어댑터, 별도 동의 저장·메뉴와 뉴스·가격 검색 계획을 구현했습니다. 요청한 날짜를 임의로 오늘로 바꾸지 않고 모델별 요금 필드를 분리합니다. 동의 철회·재허용으로 예전 요청이 되살아나지 않으며, 보낸 요청의 실행 여부가 불명확하면 미실행으로 단정하지 않습니다. 실패한 유료 검색은 자동 재시도하지 않습니다.

Core2,255개(신규55개), 실제 App110개(동의 신규4개), HTTP 오프라인13개, frontend 파싱4개 구성 통과. HTTP 테스트는 실제 어댑터와 클라이언트에 합성 응답을 넣었으며 외부 검색은 실행하지 않았습니다.

현재 고객 검색 도구에 새 제공자를 병렬 연결하는 작업은 아직 남았습니다. 메뉴 동의 상태는 연결됐지만 실제 Perplexity 검색을 시작하지 않습니다. Android의 동의 안내는 다음 요청부터 적용한다고 쓰고 런타임은 현재 질문에서 대기하는 차이가 있어, iOS는 안내에 맞춰 현재 질문을 자동 재전송하지 않는 방식으로 구현했습니다. 최신 검색 조정기·출처 관측·주장 비교·출력 예산의 나머지 변경을 이어서 반영해야 합니다. 네이티브·화면 렌더·실서버·전체 Android 동일성은 미검증입니다.

## 공개 검색 병렬 연결 검증 — 2026-10-09

Android 최종 소스의 카카오·Perplexity 병렬 검색 흐름을 고객 대화 도구에 연결했습니다. 동일한 동의 설정을 공유하며, 동의를 껐다 켜도 이전 질문은 다시 보내지 않습니다. 전체 시간 예산과 취소 소유권을 유지하고, 실제 검색 실행 횟수가 불명확하면0회로 표시하지 않습니다. 장소 선택은 카카오에서 받은 실제 장소ID를 유지합니다.

부족한 근거를 다시 평가하는 로직, 뉴스별 본문 보존, 출력 축약 시 연결된 주장 정보 제거, 같은 URL의 제공자·조회 시점별 관측 기록을 반영했습니다. 관측 기록과 출처 수는 사실 검증 완료를 뜻하지 않습니다.

검증: Core2,292개(이번 단계37개 추가), 실제 앱 검색24개, 대화 처리110개, 검색 HTTP13개, frontend 구문4개 구성 통과. 테스트는 Windows에서 실제 소스와 합성 응답·OS 모형을 사용했습니다. 전부 현재 소스 해시와 일치합니다. 동시 실행 테스트의20ms 설정으로 발생한 간헐 실패는 일반 사례와 시간 초과 사례의 대기 시간을 분리해 수정했습니다.

남은 항목: 구조화 주장 비교, 이전 출처 재사용, 원문 조회 네트워크 어댑터, 시장 기능 설명, 검색 진행 음성, Android 통역·설정 변경의 나머지 반영. 기존 Android 참조21개 불일치는 숨기거나 통과로 바꾸지 않았습니다. iOS 네이티브 빌드·화면 렌더·안경 SDK 물리 경로·실서버 성공은 미검증입니다. 최종 배포본이 아닌 개발 검증본입니다.

## 검색 출처별 주장 검증 — 2026-10-10

검색 제공자가 명시적으로 반환한 주장만 실제 출처·관측 기록에 연결합니다. 반환되지 않은URL, 위조 관측ID, 잘못된 형식은 제외합니다. 대상·항목·단위·시장·기준 시점이 맞아야 수치 비교 힌트를 만들며, 값이 같아도 사실 검증이나 독립된 교차 확인으로 표시하지 않습니다. 출력이 축약되면 주장과 출처 연결 정보를 함께 제거합니다.

수치는 최대64자리의 정확한 십진 문자열로 보존하고 value_type=number로 명시합니다. Android의 BigDecimal JSON 숫자 표현과는 직렬화 방식이 다르지만, 부동소수점 반올림을 거쳐 다른 값이 같아지는 문제를 피합니다. 지원 범위를 넘는 값은 거절합니다. 시각은 나노초까지 비교하며 날짜만 있는 자료와 시각이 있는 자료를 같은 기준으로 간주하지 않습니다.

검증: 신규16개 포함 Core2,308개, 앱 검색24개, 대화110개, 검색 HTTP13개 통과. 정적194/215 통과, 기존 Android 참조21개 불일치는 유지했습니다. 전부 현재 소스 해시 기준이며 네이티브 빌드·화면 렌더·실기기·실서버 성공은 미검증입니다.

다음 작업은 이전 출처 재사용, 원문 조회 연결, 시장 기능 설명, 검색 진행 안내와 Android 통역·설정 변경의 나머지 반영입니다. 최종 배포본이 아닌 개발 검증본입니다.

## 후속 검색 출처 기억 — 2026-10-10

같은 대화에서 공개 대상·날짜·주제가 일치하는 경우에만 이전 검색에서 실제 반환된 출처 도메인을 다음 공개 검색의 참고 조건으로 사용합니다. 최대5개,10분 한도이며 실패·만료·시계 역행·대화 종료·새 대화 때 과거 정보가 다시 사용되지 않도록 했습니다. 대화 이력이나 개인 프로필을 추가 전송하지 않습니다.

과거 원문 참고 자료는 현재 검색 성공·실행 횟수·주장과 분리하는 Core 정책을 추가했습니다. 이전 페이지를 다시 읽어도 보관 시간이 갱신되지 않습니다. 실제 원문 조회 네트워크 어댑터와 과거 페이지를 기다렸다 합치는 고객 경로는 아직 미연결입니다.

검증: 신규10개 포함 Core2,318개, 앱 검색26개, 앱 구문4개 구성 통과. 이번 변경과 무관한 대화110개·HTTP13개는 기존 통과 기록을 유지하며 이번 단계에서 다시 실행했다고 주장하지 않습니다. 정적197/218 통과, 기존 Android 참조21개 불일치는 유지했습니다. 네이티브 빌드·화면·실기기·실서버 및 전체 Android 동일성은 미검증입니다.

## 시장 검색 출처와 기능 표시 — 2026-10-10

국내 증시 뉴스는 Android의5개 매체 선택 규칙을 사용하며, 가격 질문과 해외·복수 시장 질문은 국내 신문으로 검색을 제한하지 않습니다. 이전 출처를 지정한 질문은 현재 대화에서 확인한 도메인만 참고합니다. English NIKKEI/HANG SENG 등 해외 지수를 국내 기사로 제한할 수 있는 Android 분류 누락은 그대로 복제하지 않고 보완했습니다.

시장 검색 결과에는 실시간 시세 미연결, 검색 참고 자료만 제공한다는 범위, 가격의 출처·기준 시점 필요 여부를 명시합니다. 출처 목록을 검색 성공이나 기사 이용 허가로 취급하지 않습니다. 실패와 실제 실행 여부가 불명확한 검색 횟수도 보존합니다.

검증: 신규10개 포함 Core2,328개, 앱 검색27개, 앱 구문4개 구성 통과. 정적200/221 통과, 기존 Android 참조21개 불일치 유지. 이번 변경과 무관한 앱·HTTP 검사를 모두 다시 실행했다고 주장하지 않습니다. 원문 조회, 진행 안내, Android 통역·설정 나머지 차이 및 네이티브·실기기·실서버 검증은 계속 남아 있습니다.

## 공개 원문 조회와 후속 질문 — 2026-10-10

현재 검색 결과에서 부족한 내용을 확인할 때 반환된 공개 HTTPS 출처 중 최대 두 곳의 원문을 읽습니다. Android의 기사 발췌 전용 매체 제외 규칙을 적용했습니다. 현재 대화에서10분 이내에 확인한 정적 출처는 후속 질문에서 다시 읽을 수 있습니다. 새 검색 결과가 충분하면 이전 출처를 추가로 기다리는 시간은0.5초이며, 늦은 조회는 취소하고 종료를 기다립니다. 예전 자료를 새 검색 성공이나 검색 횟수로 바꾸지 않으며, 예전 출처의 기억 시간을 갱신하지 않습니다.

앱 전송 구현은 DNS의 첫 응답 묶음을 검사한 뒤 한 개의 숫자 IP에 연결합니다. 원래 출처 도메인으로 TLS 인증서를 검증하도록 설정하며 기본 신뢰 검증을 끄지 않습니다. 조회 전체2.5초, 본문128KiB, 헤더16KiB, 전송160KiB 제한과 취소 처리를 구현했습니다. 리디렉션·압축 응답·쿠키·인증 정보·스크립트 실행은 사용하지 않습니다. 이 항목들은 소스와 모의 수명 검사 범위이며, 실제 iOS DNS·TLS 성공을 확인했다는 의미가 아닙니다.

Apple의 IANA 문자 인코딩 변환으로 EUC-KR 등 선언된 인코딩을 처리하도록 구현했습니다. Windows 테스트 환경에는 해당 CoreFoundation 모듈이 없어, UTF8/ASCII/Latin1과 지원하지 않는 EUC-KR의 거부를 검사했습니다. **Apple에서 EUC-KR 변환이 성공하는 경로는 아직 실행하지 못했습니다.** 한국어가 Swift의 UTF8 표현으로 커지는 것만으로 정상적인 원문이 누락되지 않도록, 전송 바이트 제한과 변환 후 문자 제한도 구분했습니다.

검증: 신규33개 포함 Core2,361개, 앱 검색33개, 원문 전송 모의19개, 앱 구문4개 구성 통과. 정적203/224 통과, 기존 Android 참조21개 불일치 유지. 이전 음성·다른 HTTP 검사를 모두 다시 실행했다고 주장하지 않습니다. 검색 진행 음성 안내, Android 통역·설정의 남은 변경, 네이티브 빌드·화면·안경·실서버 검증은 계속 남아 있습니다.

API 대조: [Apple DNS 조회](https://developer.apple.com/documentation/dnssd/dnsservicegetaddrinfo(_:_:_:_:_:_:_:)), [DNS 콜백 큐](https://developer.apple.com/documentation/dnssd/dnsservicesetdispatchqueue(_:_:)), [TLS 원래 호스트 검증 이름](https://developer.apple.com/documentation/security/sec_protocol_options_set_tls_server_name(_:_:)), [IANA 문자 인코딩](https://developer.apple.com/documentation/corefoundation/cfstringconvertianacharsetnametoencoding(_:)).

## 검색 진행 음성 안내 — 2026-10-10

안드로이드 최종본의 안내 음성9개를 원본 PCM 그대로 연결했습니다. 검색이0.7초보다 짧으면 안내를 재생하지 않으며, 이후 안내 간격은10초이고 추가 안내는 최대3회입니다. 실제 원문 조회·추가 확인 단계에 맞춰 고정 안내를 선택합니다. 사용자 질문이나 개인 정보를 음성 생성 서비스로 보내지 않습니다.

진행 안내는 대화에서 이미 선택한 출력으로 재생합니다. 무음 채팅에서는 자산을 읽거나 마이크를 요청하지 않습니다. 도구 결과와 답변 음성을 내보내기 전에 안내를 취소하고 종료를 기다립니다. 자산을 읽은 뒤에도 대화·질문·단계를 다시 확인하며, 이전 재생 완료나 취소한 검색 콜백이 새 답변과 검색에 영향을 주지 않도록 했습니다. 큰 파일은 출력 버퍼에 맞춰 나눠 재생하고, 재생 완료가 오지 않으면7초 후 해당 안내를 중단합니다.

검증: 신규19개 포함 Core2,380개, 기존110개와 신규12개를 포함한 실제 음성 코드 모의122개, 검색 앱35개, 앱 구문4개 구성 통과. 자산9개 원본 바이트·SHA256 일치 확인. 정적206/227 통과, 기존 Android 참조21개 불일치 유지. 실제 iOS 자산 로딩·소리·화면·안경·실서버는 검증하지 못했습니다. 통역·설정의 남은 최종본 변경과 안경 버튼 입력 수집 연결 등은 계속 남아 있습니다.

## 통역 선택창과 원문 확인 경고 — 2026-10-10

안드로이드 최종본과 달랐던 통역 언어 격자를 드롭다운으로 변경했습니다. 기존12개 언어의 순서·저장값은 유지하고 미얀마어 지원 제외 표시, 대만 표준중국어 안내, 카드 그림자와 간격을 반영했습니다. 선택·바깥 터치·접근성 닫기·화면 이동 시 선택창을 닫습니다. 화면 렌더링과 VoiceOver 실기 동작은 미검증입니다.

원문 확인 시간 초과·언어 불확실·대기 용량 초과 경고를 구분했습니다. 착용자와 상대방 경고를 각각 추적하므로 한쪽의 회복이나 입력 종료가 다른 쪽의 경고를 지우지 않습니다. 실제로 원문과 연결된 비어 있지 않은 PCM이 승인된 경우에만 회복 처리하며 이는 물리적 재생 성공을 뜻하지 않습니다. 경고 회복은 이후 발생한 연결·재생 오류 문구를 지우지 않습니다. 입력을 껐다 켠 뒤 늦은 콜백, 경고 처리 중 다시 입력을 전환한 경우, 정상 종료 중 늦게 도착한 경고를 차단했습니다.

검증: 새20개 포함 Core2,400개, 실제 통역 오디오 어댑터 모의10개, 앱 Swift 구문4개 구성 통과. 정적209/230 통과, 기존 Android 참조21개 불일치 유지. 기존 음성122개·검색35개 등 다른 모의 검사는 이번 통역 변경 후 전체 재실행하지 않았으며 과거 검사 범위와 변경 검토 기록을 구분했습니다. Apple 빌드·화면·안경·실서버와 남은 Android 기능 차이는 계속 미검증입니다.

## 검색 출처 상한 정규화 — 2026-10-10

검색 제공자의 결과를 정규화할 때 일반 검색12개, 뉴스20개의 출처 상한을 적용했습니다. 하나라도 출처를 제외하면 그 출처에 의존했을 수 있는 본문과 구조화된 주장을 함께 제외합니다. 한도 초과를 검색 성공이나 사실 확인으로 표시하지 않으며, 검색 실행 여부·횟수와 원본 출처 생략 수는 유지합니다. 중복 URL은 상한 적용 전에 합치고 남은 라이선스 고지는 자르지 않습니다.

첫 검색이 출처 한도 초과로 제외돼도 다른 제공자의 온전한 대체 자료를 사용할 수 있게 했습니다. 앞선 실패 결과의 생략 표시나 주장이 대체 결과에 섞이지 않으며, 각 제공자의 실행 기록은 계속 남습니다. 내부 병합용 출처 수집 함수는 전체 제한된 후보를 유지해 별도 호출에서 출처 누락이 숨겨지지 않도록 했습니다.

검증: 새12개 포함 Core2,412개, 실제 앱 검색 코드 모의35개 통과. 앱 소스와 구문4개 구성 검증 해시는 이전 저장본과 동일합니다. 정적211/232 통과, 기존 Android 참조21개 불일치 유지. 다른 과거 모의 검사는 이번 변경 후 모두 재실행한 것이 아니며 변경 검토 범위를 별도 기록했습니다. iOS 빌드·화면·실서버·안경과 나머지 기능 동일성은 아직 미검증입니다.

## 잠금 중 음성 대화와 종료 알림 — 2026-10-10

시작이 완료된 일반 음성 대화는 앱을 벗어나거나 화면을 잠가도 입력과 재연결을 유지합니다. 텍스트 채팅·체험·시작 전 권한 또는 출력 선택은 종료합니다. 진행 중 대화의 알림에서 종료하거나 앱으로 돌아올 수 있습니다. 과거 알림과 늦은 시스템 응답은 새 대화에 영향을 주지 않으며 보행 안내 알림과 별도로 처리합니다. 알림 권한이 없으면 앱의 종료 버튼을 안내합니다. 앱의 Bluetooth 연결은 해당 SDK 종료와 오디오 반환이 끝난 뒤 정리합니다.

검증: 실제 앱 음성 코드 모의132개(새10개 포함), 알림 제어14개, 실제 알림 팩터리·공유 처리기 모의 통합1개 통과. Swift 구문4개 구성 통과. Core2,412개는 소스 해시가 동일합니다. 다른 과거 검사 전체를 재실행한 것은 아니며 변경 검토·이전 해시를 보존했습니다. 정적 검사에서 기존 Android 참조21개 불일치는 유지합니다.

현재 환경은 Windows입니다. Apple SDK 타입 검사·링크·iPhone 잠금 실행·시스템 알림 전달·실서버·안경 실물 검증과 전체 기능 동일성은 완료되지 않았습니다. 설치용 최종본으로 표시하지 않습니다.

## 안경 음성 강화 — 2026-10-10

안드로이드 최종본과 같은 설정 카드와 PCM16 음량 처리식을 연결했습니다. 기본값은 꺼짐이며 대화·통역의 확인된 안경 출력에만 적용합니다. 시스템 볼륨, 폰 출력과 마이크 원음은 바꾸지 않습니다. 설정은 응답 경계에서 고정하며 재생 중인 음성은 도중에 바꾸지 않습니다. 시작 안내도 같은 안경 출력 처리를 사용합니다.

검증: 독립 JVM Float 계산과 PCM16의65,536개 전체 입력값 일치. 새10개 포함 Core2,422개, 실제 앱 음성 모의132개, 안경 출력18개, 폰 오디오33개, 통역 세션10개, 실제 통역 세션+재생기6개 통과. 앱 구문4개 구성 통과. 과거 다른 모의 검사를 전부 재실행한 것은 아니며 이전 해시와 변경 검토를 보존했습니다. 기존 Android 참조21개 불일치 유지.

Windows에서 실제 Apple SDK 타입 검사·링크·화면 렌더·iPhone 음질·안경 실물·실서버 검증은 할 수 없었습니다. 이 묶음은 설치용 최종본이 아닙니다. 호출어·버튼 이벤트 등 남은 기능 차이를 계속 작업합니다.

## 안경 음성 호출 설정 — 2026-10-10

안드로이드의 호출어 설정 카드와 펌웨어 읽기·쓰기·재확인 흐름을 연결했습니다. 기기별 기본값은 꺼짐이며, 변경 의도를 먼저 저장해 실패한 끄기 요청도 재연결 때 복구합니다. 먼저 현재 상태를 읽고 값이 다를 때만 쓰며,500ms 간격으로 최대3번 확인합니다. 총8초 안에 답이 없으면 현재 상태를 알 수 없다고 표시하고 기기에 쓰지 않습니다.

공개 SDK의 읽기 콜백에는 요청 번호가 없어 응답하지 않은 슬롯은 같은 물리 연결에서 재사용하지 않습니다. 실제 연결이 바뀌면 다시 조회할 수 있고, 이전 요청의 콜백은 새 상태를 바꾸지 않습니다. 저장값·요청값과 실제 확인값을 구분합니다.

검증: 새16개 포함 Core2,438개, 실제 VendorGlassesDriver를 실행한 모의41개(새9개), 앱 구문4개 구성 통과. 다른 오디오 소스는 그대로이며 모든 과거 모의 검사를 재실행한 것은 아닙니다. 이전 해시와 변경 검토를 보존했습니다. 기존 Android 참조21개 불일치는 유지합니다.

이 단계는 펌웨어 설정입니다. 안경 버튼·호출 발화의 완료 PCM/디코더 종료 이벤트를 앱 대화에 연결하는 작업은 아직 남았습니다. Apple 빌드·실제 펌웨어·음성 호출 성공·화면 렌더링은 검증하지 못했습니다. 설치용 최종본이 아닙니다.

## 잠금 중 공개 검색·날씨 — 2026-10-10

앱에서 이미 시작한 음성 대화의 동일 소유자가 유지되는 동안 공개 검색과 날씨 도구를 잠금 상태에서도 실행하도록 연결했습니다. 새 백그라운드 대화 시작이나 연락처·일정·촬영 승인 범위를 넓히지 않았습니다. 유료 검색은 기존 동의가 있는 경우에만 사용하며, 잠금 중 새 동의창을 열지 않습니다.

위치는 질문 한 건의 제한된 시간 동안만 확인합니다. 잠금 중 새 GPS 조회는 기존 ‘항상’ 위치 권한이 필요하며 권한창을 자동으로 띄우지 않습니다. 요청 종료 시 백그라운드 위치 갱신 플래그와 delegate를 해제합니다. 도시를 지정한 날씨에는 휴대폰 위치가 필요하지 않습니다. 대화 종료·교체·권한 회수 후 늦게 도착한 위치, 검색 결과, 날씨 응답과 캐시 저장을 차단했습니다.

안드로이드는 전경에서 시작한 위치 세션도 활용합니다. iOS 구현은 그러한 위치 세션을 가정하지 않고 기존 Always 권한을 요구합니다. 실제 잠금 동작, Apple 권한/위치 전달, 오디오 지속과 네트워크는 iPhone에서 확인해야 합니다.

검증: Core 2,446개(추가 8), 실제 App 소스의 모의 위치 16개·날씨 36개·검색 41개(추가 합계 20) 통과. 날씨 HTTP 뒤 소유자 교체 시 캐시 미저장, 잠금 중 동의 UI 금지, 위치 권한 하향 시 측정 종료를 포함합니다. 앱 구문은 4개 구성 통과. Apple 타입 검사·링크·화면 렌더링·실기기·운영 서버 성공을 의미하지 않습니다.

기존 Android 참조 21개 불일치는 그대로 유지합니다. 과거 모의 검사 전체를 재실행하지 않았으며 검증 JSON의 이전 해시와 변경 검토를 보존했습니다. 이번 실행 기록은 windows-core-tests, search-location-harness, weather-harness, main-public-search-harness 및 swift-frontend-parse입니다.

‘잠금 중 주변 검색’ 메뉴는 설명과 iPhone 설정 열기로 연결했습니다. AI 설정 상태는 실제 번들 설정에 따라 표시하며 운영 broker 승인값은 바꾸지 않았습니다. SDK 버튼 발화 완료 연결, Apple 빌드와 실기기 확인은 아직 남아 있어 설치용 최종본은 아닙니다.

## 버그 신고 — 2026-10-10

Android 최종본의 설정 → 앱 정보 → 버그 신고를 연결했습니다. 화면 진입 시 최근 기록을 고정하고, 설명 입력 → 첨부 미리보기 → 공유·저장 동의 → 카카오톡·이메일 공유 또는 TXT 직접 저장 순서를 유지합니다. Android 테마의 21 bold 제목·12 본문·15 semibold 버튼,20 여백·12 간격·16 모서리를 사용하고 iOS 글자 확대에 대응합니다. 실제 화면 렌더링과 픽셀 비교는 아직 없습니다.

최근 10분·최대 1,024개의 허용된 상태/숫자만 저장합니다. Android의 숫자 키 25개·불리언 키 43개·마커 22개·사유 31개·도구 10개 목록과 순서를 대조했습니다. 대화/통역 단계, 앱/연결 상태와 검색 결과 수를 연결했으며, 원문·음성·사진·좌표·연락처·키·기기 ID·임의 오류 문자열은 자동 첨부하지 않습니다. 설명은 사용자가 입력한 최대 1,000 UTF16 단위입니다.

메타데이터 기록은 메모리에서 처리하고 2초 단위로 파일에 모읍니다. 신고 파일은 매번 새 이름으로 생성하고 실제 내용을 다시 읽어 확인합니다. 직접 저장 뒤에도 선택한 파일을 비교하며, 확인 실패는 저장 성공으로 표시하지 않습니다. 공유 화면을 열거나 닫은 것을 전달 완료라고 말하지 않습니다. 자동 업로드는 없습니다. 전용 폴더에서 7일·최대 10개를 유지하고 다른 파일/하위 폴더/심볼릭 링크를 따라 삭제하지 않습니다.

iOS에서는 이전 native crash/OS 강제 종료를 수집하지 않으며 화면과 파일에 명시합니다. Android의 JVM 종료 오류 기록과 동일하게 구현했다고 주장하지 않습니다. Apple 파일 보호·백업 제외는 소스에 적용했으나 Windows 실행으로 검증할 수 없습니다.

검증: Core 2,471개(새 25)·실제 음성 소스 모의 133개·검색 42개(각 새 1)·진단 어댑터 7개 통과. 파일 변조/크기/보관/심볼릭 링크/이전 파일 불변성은 Windows 실제 파일 I/O로 검사했습니다. App 138개+공유 2개의 구문 4개 구성 통과. 병렬 검색 진단 누락을 검사에서 발견해 최종 결과의 숫자 기록을 연결했습니다.

Apple 빌드·UI·실제 권한·파일 선택기/iCloud/공유 수신자·실기기 성공은 미검증입니다. 기존 Android 참조 21개 불일치는 유지하고 과거 실행 해시와 변경 검토를 보존했습니다. 모든 과거 모의 검사를 재실행한 것은 아닙니다. 설치용 최종본은 아직 아닙니다.

## 위치·연락처 권한 설정 — 2026-10-10

Android 최종 소스의 설정 → 권한과 연결 유지에 맞춰 ‘위치 권한’과 ‘전화·연락처 권한’을 연결했습니다. 두 카드의 순서·제목·상태 문구와17 제목/14 위치 본문/16 연락처 본문/12 설명/15 버튼 글자,20 여백,24 모서리 및 양방향 그림자 토큰을 적용했습니다. SwiftUI와 Android의 실제 그림자/글꼴 렌더링 차이는 아직 화면 비교하지 못했습니다.

설정을 열 때는 OS 권한 상태만 읽습니다. 위치 버튼을 직접 누르면 미결정 상태에서 사용 중 권한을 요청하거나, 기존 대략적 허용에서 임시 정확도 권한을 요청합니다. 첫 허용 뒤 두 번째 창을 자동으로 띄우지 않습니다. 정확도 콜백 오류가 없다는 이유로 허용 처리하지 않고 실제 정확도 상태를 다시 읽습니다. 일시적 권한 설명을 Info.plist에 추가했습니다. 거절·기기 제한·위치 서비스 꺼짐은 별도 안내하며 GPS 측정/지명 조회/서버 전송/항상 허용 요청은 하지 않습니다.

연락처는 전체 허용과 iOS18의 선택한 연락처만 허용을 구분합니다. 직접 누른 미결정 상태에서만 요청하고, 응답 Bool 대신 OS 상태를 재확인합니다. 연락처 자체를 읽거나 전화·문자를 실행하지 않습니다. Android의 CALL_PHONE 권한을 iOS에 있는 것처럼 표시하지 않고 실제 발신 시 iOS 확인 절차를 안내합니다.

권한 창 때문에 앱이 inactive가 되어도 요청을 유지합니다. 백그라운드/화면 닫기/30초 시간 초과는 소유권을 종료하고 늦은 응답이 새 요청을 덮지 못하게 했습니다. 앱 설정에서 돌아오면 취소된 권한도 다시 반영합니다. OS 권한 창 자체를 앱이 강제로 닫는 것은 아닙니다.

검증: 실제 위치 설정 소스20개(0.719초)·연락처 설정 소스14개(0.425초) 모의 검사 통과. Apple API를 명시적인 모형으로 대체해 실제 어댑터 코드를 실행했으며, 모형에는 GPS/연락처 읽기/발신 API가 없습니다. 앱143개+공유2개 구문 검사4구성 통과. Core 소스는 변경하지 않았으며 이전2471개 검사 기록은 그대로 유지했습니다. 이번 단계에서 Core와 모든 과거 검사들을 재실행한 것은 아닙니다.

Apple SDK typecheck/링크/권한 창/SwiftUI 렌더링/실기기 성공은 아직 미검증입니다. 기존 Android 참조21개 불일치를 유지합니다. 최종 설치본은 아닙니다. 개인화 그래프/교정 기록/안경 버튼 PCM 완료 연결 등 나머지 차이는 계속 구현 대상입니다.

API 계약: [Apple 임시 정확도 권한](https://developer.apple.com/documentation/corelocation/cllocationmanager/requesttemporaryfullaccuracyauthorization(withpurposekey:completion:)), [Apple 연락처 접근](https://developer.apple.com/documentation/contacts/accessing-the-contact-store).

## 일정·연락처 개인화 기반 — 2026-10-10

이 단계는 내부 파생 규칙과 저장소입니다. 아직 ‘맞춤 정보 만들기’ 화면, 실제 일정/연락처 읽기, 생산용 암호화 키, 대화의 로컬 개인화 사용을 연결하지 않았습니다. 고객에게 사용할 수 있는 개인화 기능이 완성됐다고 표시하지 않습니다.

Android PhoneContextDerivation/KoreanRoleLexicon을 이식했습니다. 반복3회·시간대 표본6건/점유율50%·활동12/장소8/호칭10/즐겨찾기15·계획 최대50개·90일 유효기간을 유지합니다. 같은 횟수의 순서, 대표 이름 선택, UTF16 길이, Kotlin 공백 처리, 분해형 문자 구분과 호칭29개의 원본 순서를 보존했습니다. 큰아빠→아빠, 외삼촌→삼촌처럼 원본의 선행 일치도 임의 변경하지 않았습니다. Int64 최댓값 주변의 유효기간 오버플로만 안전하게 포화 처리합니다.

Android 기존 검사16개를 포함한 파생32개를 실행했습니다. 별도로 Android Kotlin 원본4개를 수정 없이 Kotlin2.3.21/JVM17에서 컴파일하고175개의 입력·결과를 생성했습니다. 실제 Swift 결과와 전체 관계/개수 필드를 대조해 모두 일치했습니다. 3개 시간대×24시간, 수 제한, 동률, 호칭 변형·중첩, UTF16/공백/분해형 문자를 포함합니다. 비교 자료·Kotlin 실행기·컴파일/Swift 검사 로그는 Verification/phone-context-oracle에 있습니다.

PhoneContextStore는 휴대폰 파생 관계만 담당하는 actor 저장소입니다. Android 신뢰도 강화 수식, 첫 대표 이름 유지, 별칭 병합과 증거 누적을 구현했습니다. 만료 전/후 조회와 저장 개수를 구분하며, 기기 시계가 뒤로 가도 마지막 관측 시각이 줄어들지 않습니다. 전체 배치를 원자적으로 저장하고 암호문을 다시 읽어 확인합니다. 암호화는 호스트가 주입하는 계약이며 아직 생산용 제공자를 연결하지 않았습니다.

손상/복호화 실패 파일을 빈 데이터로 덮지 않고, 전용 일반 파일만 삭제하며 다른 파일/하위 폴더/심볼릭 링크는 삭제하지 않습니다. 50계획·5,000관계·50,000증거·8MiB 제한을 추가했습니다. Android의 계획별 부분 성공과 달리 배치 실패는 전체 저장을 취소합니다. 기존 메모 저장소는 별도입니다.

Core 전체2,527개(새 파생32+저장24) 통과. 저장 검사는 실제 Windows 파일 작업에 명시적 비암호화 테스트 코덱을 사용합니다. AES-GCM/Keychain/iOS 파일 보호를 검증한 결과가 아닙니다. Android JVM 대조175개도 통과했습니다. 앱 소스는 이전 권한 설정 단계 이후 변경하지 않았습니다. Apple 빌드·실기기·최종 동등성 검증과 기존 Android 참조21개 불일치는 남아 있습니다.

다음 연결 시 지킬 사항: 플랫폼 읽기는 과거56일/미래14일, 일정1,000건/연락처500건을 기준으로 제한하고 본문/전화번호는 가져오지 않습니다. EventKit 조회 순서는 보장되지 않으므로 시작 시각 정렬이 필요합니다. iOS Contacts의 즐겨찾기 접근 가능 여부를 확인하고 Android STARRED를 임의 값으로 추정하지 않습니다. 앱에서 설명한 로컬 사용 원칙을 유지하고 그래프 원문을 서버 프롬프트에 자동 삽입하지 않습니다.

## 일정·연락처 읽기 어댑터 — 2026-10-10

PhoneContextDataReader를 추가했습니다. 기존에 허용된 권한만 사용하며 권한 창/저장/서버 요청은 없습니다. 작업 스레드에서 EventKit/Contacts를 읽고 전송 가능한 최소 샘플만 반환합니다. 아직 개인화 설정의 만들기 버튼·생산용 암호화 키·대화 사용에는 연결하지 않았습니다.

Android와 같은 과거56일/미래14일, 일정1,000건/연락처500건 제한을 사용합니다. EventKit은 날짜순 반환을 보장하지 않으므로 제한된 배열에서 시작 시각 기준으로 가장 이른1,000건을 유지합니다. 동일 시작 시각은 읽은 순서를 보존합니다. 연락처는 전체 이름 포맷에 필요한 키만 요청하며 전화번호/본문/메모/식별자를 읽거나 저장하지 않습니다.

읽기 전후 권한을 다시 확인하고, 일정/연락처 변경 알림과 백그라운드 전환 시 현재 읽기를 무효화합니다. 취소/권한 철회/변경 이후의 결과를 전달하지 않습니다. 일반적인 한 소스 읽기 실패는 해당 결과를 버리고 다른 성공 소스와 짧은 사유만 반환합니다. 원본 오류 문자열을 노출하지 않습니다.

플랫폼 차이: iOS 읽기에서는 Android STARRED를 가져오거나 추정하지 않습니다. 연락처는 모두 starred=false이며 호칭 기반 관계만 파생 대상입니다. 이름만 읽으므로 Android HAS_PHONE_NUMBER 필터도 재현하지 않습니다. 일정20,000건/연락처10,000건의 추가 스캔 한도와 필드 길이 제한을 두며, 한도 초과 소스의 부분 결과를 저장 대상으로 전달하지 않습니다.

실제 App 소스를 대상으로 한 모의 검사22개(0.062초) 통과: 부분 허용, 제한된 연락처, 정렬/수 제한, 잘못된 데이터, 권한 철회, 변경 알림, 읽는 도중 취소, 알림 없이 바뀐 앱 상태의 최종 확인을 포함합니다. 앱144개+공유2개 구문4구성 통과. Core는 이전2,527개 검사 이후 변경하지 않았습니다. 생산용 Apple API typecheck/권한/주소록·캘린더/화면/실기기는 아직 검증하지 못했습니다. 기존 Android 참조21개 불일치도 유지합니다.

API 근거: [EventKit 조회와 정렬](https://developer.apple.com/documentation/eventkit/retrieving-events-and-reminders), [EventKit 동기 열거](https://developer.apple.com/documentation/eventkit/ekeventstore/enumerateevents(matching:using:)), [Contacts 제한 접근](https://developer.apple.com/documentation/contacts/accessing-the-contact-store).

## 개인화 생성·삭제 컨트롤러 — 2026-10-10

PhoneContextBootstrapController를 추가해 권한 준비 → 읽기 → 파생 → 저장/개수 확인과 삭제를 묶었습니다. 하나의 실제 작업이 끝날 때까지 소유권을 유지합니다. 45초 시간 초과나 화면 종료로 취소해도 아직 반환하지 않은 OS 권한/읽기/저장 작업과 새 작업을 겹치지 않습니다. 취소된 읽기는 저장하지 않고, 이미 저장 중이었다면 실제 작업이 반환한 뒤 다시 조회하도록 합니다.

저장 완료 후 개수 조회만 실패하면 저장된 요약은 유지하고 개수를 미확인으로 표시합니다. 저장/재읽기 자체가 실패한 경우에도 아무것도 저장되지 않았다고 단정하지 않습니다. 삭제 성공을 확인한 뒤에만 개수를0으로 표시하며 삭제 범위는 일정·연락처 파생 저장소입니다. 기존 사용자 메모를 삭제하지 않습니다.

PhoneContextCrypto는 별도 AES-GCM 키 계정/인증 문맥/디렉터리를 구성합니다. 키는 기기 잠금 해제 시 이 기기에서만 접근하며 동기화하지 않습니다. 기존 파일의 키를 찾지 못하면 새 키로 교체하지 않습니다. 이 부분은 Apple API 소스 구성과 구문 검사만 확인했으며 실제 Keychain/암호화/파일 보호는 검증하지 못했습니다.

실제 컨트롤러·읽기·Core 소스를 사용한 모의 검사17개(0.659초) 통과. 중단에 즉시 응답하지 않는 읽기/저장, 동시 요청, 시간 초과, 저장 후 조회 실패, 권한 거절·취소, 삭제 실패를 포함합니다. 권한 준비와 생산용 암호화 의존성은 명시적인 모형입니다. live factory 검사에 쓰인 저장 코덱은 비암호화 테스트 대역이며 암호화 성공 근거가 아닙니다. 앱146개+공유2개 구문4구성 통과. Core2,527개와 읽기22개는 이전 단계의 변경 없는 검사 기록입니다.

개인화 고객 설정과 답변 반영은 아직 연결하지 않았습니다. 연결할 때 FeatureWorkspace 등 앱 수명의 단일 컨트롤러/저장소를 유지해야 합니다. 여러 컨트롤러를 같은 디렉터리에 따로 만들면 actor 간 잠금이 공유되지 않습니다. Android 안내의 ‘AI 답변에 사용’은 실제 답변 연결을 끝낸 뒤 노출해야 합니다. Apple 빌드·화면·실기기·전체 Android 동등성 및 기존 Android 참조21개 불일치는 아직 남아 있습니다.

## Play36 기준 고정 및 1차 차이 수정 — 2026-10-10

목표는 Android `1.0.0-test.20261009.live101.play36` / versionCode `2026100247`입니다. 실제 AAB 221,961,960바이트의 SHA256 `250ad3581ab59bf33457f3d0f6ddc531f409fe3f3042a7b870413aa62e433cc2`가 릴리스 완료 기록과 일치했습니다. 배포 당시 공개 입력 목록 중 app/src와 app/build.gradle.kts의 1,519개 파일은 현재 E:/project/workspace와 빌드 스냅샷 양쪽에서 모두 일치합니다. 해당 바이트를 work/android-play36-app-reference.zip에 고정했습니다. 이는 참조 버전의 근거이며 iOS 기능 동등성의 증거가 아닙니다. 기존 Android 참조 불일치21건은 해결했다고 바꾸지 않았습니다.

## 이번 수정

- 대화 메뉴를 연결 설정 → 퍼플렉시티 → 잠금 중 주변 검색 순서로 맞추고 대화 중 메뉴 전체를 비활성화했습니다.
- 텍스트 채팅 빈 화면 문구, 말풍선90% 폭, 발화자11pt, 키보드 표시 시 대화 버튼40pt/기본54pt를 반영했습니다.
- 대화 화면에 기존 도보 안내 세션의 목적지·상태·지도 보기/접기·종료를 연결했습니다. 별도 GPS 세션을 생성하지 않으며 실제 진행/도착 안내 중에만 노출합니다. 지도는 사용자가 펼쳐야 생성됩니다. 기존 iOS 정적 지도 컴포넌트를 사용하므로 Android 지도 렌더링과 동일하다고 주장하지 않습니다.
- 설정의 정보 이용 안내를 카드로 묶고 일정·메모 등록 승인, 서버 개인화를 Android의 보기/접기 행으로 배치했습니다. 닫힌 내용의 view lifecycle은 실행되지 않습니다. 처음 사용 안내를 앱 정보 카드 앞으로 옮기고 설치된 iOS 버전값을 표시합니다. Android 버전으로 위장하지 않습니다. 개발용 지도/모델/체험/시계 확인은 명시적인 개발자 설정에서만 노출합니다.
- play36의 핵심 발화 종료 처리를 보완했습니다. 사용자의 실제 발화 종료 전에 response.created가 도착해도 검색 안내를 재생하지 않습니다. 다른 발화나 식별자가 없는 종료 이벤트는 현재 발화를 해제하지 못합니다. 발화 identity는 도구 문맥의 identity와 분리했습니다. 기존 iOS의 불일치 이벤트 시 개인 문맥 폐기 규칙은 유지하므로 Android의 단순 무시와 이 부분은 다릅니다.

## 검증

Core 신규7개 포함 전체2,534개 통과. 실제 대화 앱 소스의 모의 검사 신규1개 포함134개 통과. 새 통합 검사는 발화 중 검색 도구가 시작된 경우와 식별자 없는 종료에서 안내 자산을 읽지 않다가 일치하는 종료 뒤에만 재생하는지를 검사합니다. 플랫폼·서버·음성 자산은 모형이며 실제 iPhone/안경 소리 검증이 아닙니다. 앱 구문4구성 통과. 과거 검사의 실행 해시/횟수는 보존하고 변경된3개 파일의 검토 차이만 별도 기록합니다. 다른 플랫폼 하네스를 모두 재실행한 것은 아닙니다.

## 남은 차이와 완료 조건

| 영역 | 아직 남은 일 |
| --- | --- |
| 메인 대화 | 실제 화면·키보드·Google 출처 표기·지도 동등성, SDK 버튼 입력/완료 음성 수집 |
| 설정 | 일정·연락처 개인화 UI와 답변 연결, 호출어/사용자 명령, 교정 기록·원음 보관, 문제 확인용 대화 기록 |
| 플랫폼별 설정 | 다른 앱 알림 읽기와 Android 배터리/Play 업데이트는 iOS와 다름. 작동하지 않는 동일 버튼을 만들지 않음 |
| 통역·나머지 화면 | play36 고정 소스로 변경 항목 재대조 및 실제 화면 확인 필요 |
| 기존 참조21건 | 파일별 검토·기능 수정·검증을 마친 뒤에만 해결 처리. 이번 버전 고정으로 자동 해결하지 않음 |
| Apple 및 서비스 | Xcode 빌드·서명·iPhone·안경·백그라운드·라이브 서버 미검증. iOS broker 매핑 미확정/이전403 유지 |

이 저장본은 개발 중 소스이며 설치·테스트 가능한 iOS 최종본이 아닙니다. 전체 동등성, 화면 렌더링, Apple 빌드 확인을 완료하기 전 최종본으로 표시하지 않습니다.
