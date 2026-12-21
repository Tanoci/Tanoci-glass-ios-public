# Swift 실행 검증 — 2026-10-07

작성된 XCTest는 860개입니다. **860개를 Windows Swift 6.0.2에서 실제 컴파일·링크·실행했고 실패는 0개입니다.** LocalLibrary 저장소도 실제 파일로 실행했으며 Windows의 해시 계산은 비암호학적 테스트 대역입니다. 실제 Apple CryptoKit/파일 보호 검증은 아닙니다. iOS 앱 빌드나 실기기 확인을 뜻하지 않습니다.

## 범위와 증거

- `Verification/windows-core-tests.json`: 실행 범위, 제외 파일, 컴파일러, 테스트 수, 원본과 대조한 소스 SHA-256.
- `Verification/windows-core-tests.txt`: 실제 XCTest 출력. 마지막 All tests 결과는 860개/실패 0개입니다. 뒤의 Swift Testing 0개 출력은 별도 테스트 프레임워크이며 XCTest 수가 아닙니다.
- `Verification/swift-frontend-parse.json`: 실제 Swift frontend로 앱의 iPhone/Simulator 조건을 구문 파싱했습니다. **import 해석·타입 검사·링크는 수행하지 않았습니다.**
- `Verification/local-checks.json`: 정적 구조/참조/자료 검사 84개. 실행 증거와 현재 소스의 일치도 검사합니다.

코어와 테스트를 작업 폴더의 임시 패키지로 그대로 복사했고 Package.swift도 변경하지 않았습니다. LibraryModels의 기록 형식/검증은 별도 Foundation 파일로 분리해 Windows에서도 동일 소스를 실행합니다. Core 제품 파일을 제외하지 않습니다. LocalLibrary 해시 포트는 LibraryTestSupport에서 Windows 테스트 대역/Apple CryptoKit을 명시적으로 구분합니다. 실제 테스트 발견 단계에서 MainActor 동기 테스트 6개의 격리 오류를 수정해 비동기 XCTest로 바꿨습니다.

## Windows 검증 환경

Apple 서명이 유효한 공식 Swift 6.0.2 Windows 배포 파일을 작업 폴더에 추출했습니다. MSI 설치나 전역 Windows SDK 수정은 하지 않았습니다. 기존 MSVC 14.44.35207과 Windows SDK 10.0.19041.0을 사용했습니다. Swift의 공식 module map을 작업 폴더 VFS overlay로 연결하고 `-Xcc -D_WINSOCKAPI_`로 WinSock1/2 헤더 충돌을 피했습니다. 링커의 LNK4217 경고 수는 JSON에 남겼으며 실행 결과와 구분합니다. 설치 파일의 해시·서명 확인은 작업 폴더에 보존했습니다.

[Swift 공식 Windows 설치 문서](https://www.swift.org/install/windows/manual/)의 C++ 도구/SDK 의존성을 기준으로 준비했습니다. 이 환경은 Mac/Xcode의 대체물이 아닙니다. Apple 플랫폼에서는 프로젝트 루트에서 `swift test`로 전체 853개를 실행하고 `Scripts/verify-macos.sh` 및 기기 빌드를 별도로 확인해야 합니다.

## 회의 검증

회의 프로토콜 12개, 저널·원음·삭제 11개, Android 제목·날짜 규칙 12개를 추가해 실제 실행했습니다. 저장 경로 비교 실패를 수정했고 raw 정규식 리터럴을 지원하지 않는 보조 parser를 위해 같은 정규식을 일반 문자열 표기로 바꾼 뒤 재검증했습니다. 원본 코드와 상세 검증은 `MEETING-INTEGRATION.md`를 참고합니다.

## 추가 기록 형식과 통역 검증

기록 형식/시간 표시 6개와 LiveTranslate 15개를 추가했습니다. 옛 JSON에 녹음 시간·할 일 후보 필드가 없어도 원문과 요약을 보존하며, summary의 할 일 문구를 자동으로 별도 후보로 만들지 않습니다. 통역은 전용 설정·협상·원문/번역 식별·음성 및 종료 계약을 실행했고, 실제 WebSocket 어댑터/기기 경로는 미실행입니다.

## 통역 발화·출력 정책 회귀

원문 승인 30개, 실제 재생 참조/언어 필터 14개, 한국어 출력 판정/수락/취소 18개를 추가해 실행했습니다. Android와 동일한 한글/외국어/이름 혼합 판정, 도착 순서가 아닌 정확한 source→output→response 연결, 2초 복구 가능 대기/12초 식별 만료, 8개 대기·PCM 상한, 최종 판정 후 부분 결과 역전 차단을 검사합니다. 에코 참조는 같은 기기에서 실제 재생된 음성과 1.5초 잔향 구간만 대상으로 하며 발화 시작 시점의 참조를 30초 유지합니다. 한국어 출력은 실제 큐 수락 뒤에만 자막을 승인하고, 늦은 모순 판정은 해당 응답만 취소합니다. 테스트 sink는 명시적인 모의 큐이며 iPhone·안경의 실제 재생 성공 증거가 아닙니다.

## 공용 출력 FIFO 검증

21개를 추가했습니다. 지연된 release가 완료되기 전 다음 방향을 열지 않음, 두 방향의 같은 ID/서로 다른 PCM 격리, provider 완료 전 스트리밍, 중복 완료/늦은 PCM 처리, 방향별 취소와 취소 대기 슬롯 반환, 30초 PCM/8개 발화 상한, 재생 receipt에 의한 용량 반환, 취소한 현재 발화의 재생량 중복 차감 금지, 실제 render callback 전에는 audible 금지, 음소거, close의 물리 해제 대기, 15초 프레임 대기/180초 전체 발화 timeout, 준비 중 취소 및 지난 스피커 callback 차단을 검사했습니다. 테스트 helper의 MainActor 격리를 수정한 뒤 전체 테스트를 다시 실행했습니다. 모의 스피커가 직접 callback·해제 barrier를 제공하며 Apple 하드웨어 검증은 아닙니다.

## iOS 통역 오디오 어댑터 범위

`TranslationAudioSession`과 `TranslationPCMPlayer`를 추가한 36개 App 파일을 Swift frontend로 iPhone/Simulator 두 조건에서 구문 파싱했습니다. 이후 입력·기록·연결 감시 Core를 추가했으며 현재 346개 실행 증거의 해시가 일치합니다. 새 AVFoundation 구현은 Core 테스트에 포함되지 않으며 Apple 타입 검사/실행도 아직 없습니다. `TRANSLATION-AUDIO.md`의 신원 확인·경로/완료 callback·수음 연속성 검증이 남습니다.

## 새로 검증한 상태 처리

첫 사용 안내 5개: 4페이지 경계, 읽기만으로 완료 표시 생성 금지, 재실행 완료 보존, 손상 표시 거부, 저장 실패 보고. 첫 안내 동안 앱 host를 생성하지 않으며 완료 저장 실패가 앱 진입을 막지 않습니다. iOS 안내 완료 폴더는 백업 대상에서 제외합니다. 설정의 다시 보기는 완료 표시를 변경하지 않습니다.

사진 내보내기 6개: 잘못된 JPEG의 쓰기/권한 요청 차단, 확인된 저장의 중복 방지, 동시 저장 직렬화, UI 취소 후에도 물리 쓰기 완료 대기와 receipt 보존, 불명확한 결과의 재시도 차단, 확정 실패 후 명시적 재시도. 성공/불명확 결과 기록은 이번 앱 실행 동안만 보존합니다. 다른 앱에서 사진을 삭제했는지는 추가 전용 권한으로 조회하지 않습니다. 과거 성공의 재표시는 현재 사진 존재를 단정하지 않습니다.

Photos 어댑터는 [Apple 사진 생성 API](https://developer.apple.com/documentation/photos/phassetcreationrequest)를 사용합니다. `.addOnly` 권한과 `NSPhotoLibraryAddUsageDescription`만 요청하며 전체 사진 보관함 읽기 권한은 추가하지 않았습니다. 사진 리소스 추가 요청을 보낸 것만으로 성공 처리하지 않고 `performChanges` 성공 callback과 생성 ID를 기다립니다. 앱 내부 사본 삭제가 Photos 사본을 삭제하지 않습니다. **실제 권한·저장·용량 부족·백그라운드 검증은 iPhone에서 남아 있습니다.**

## SDK 입력·통역 기록·연결 감시

34개 추가: 입력 큐 11개, 원문/번역 기록 11개, 착용자 세대 4개, ping/pong 8개입니다. 잘못된 채널·PCM 길이·프레임 누락/중복/역순/정수 끝점, 큐 바이트/개수 상한 및 close, 도착 순서 역전·늦은 ID·취소 후 기록 철회·마이크별 격리, OFF→ON의 이전 소켓 차단, pong 누락/늦은 callback/중복/종료를 실행했습니다. 동일 소스 총 346개가 통과했습니다. Core의 시계·큐 검증이며 실제 SDK callback, URLSession control frame, Apple 오디오의 실행 증거는 아닙니다.

## 양방향 통역 세션 통합

실제 Core 라우터/출력 FIFO/원문·언어·한국어 관문에 모의 socket/audio/SDK 경계를 주입한 통합 테스트 22개를 추가했습니다. 전체 346개 실패 0개입니다. 준비 cue 중 무음 입력, 취소 중 늦은 준비, 두 방향 독립성, 착용자 재접속 실패, provider ID 재사용, 실제 render 에코/미재생 구분, 정상 tail, 물리 release 전 lease 유지, 즉시 취소 및 정상 drain 중 취소 전환을 포함합니다. 실제 SDK/URLSession/AVFoundation 호출 검증은 아닙니다. 자세한 범위는 `TRANSLATION-SESSION.md`입니다.


## SDK 임시 파일과 준비 실패 처리

SDK 전용 파일 관리 10개와 준비 실패 후 재시도 1개를 추가했습니다. 현재 전체 357개 작성, Windows 346개 통과, Apple CryptoKit 11개 미실행입니다. 실제 임시 파일 I/O, 두 파일만 삭제, 다른 파일/폴더 보존, hard link 거부, 실패 후 이전 callback 차단을 확인했습니다. SDK 활성화 전 복구와 활성 중 보호 재적용은 소스에 연결했지만 iOS 보호 속성/백업과 SDK 종료 후 정리는 실기기 검증 전입니다. `SDK-AUDIO-SCRATCH.md`에 연결 범위와 남은 동작을 기록했습니다.


## SDK 통역 수음 제어 연결

`GlassesTranslationCapture`를 단일 SDK delegate의 DNS 3/5 명령, 제어 응답 및 translation PCM에 연결했습니다. 초기 stop 응답/관찰 구간 → start 응답/PCM → active 순서, 즉시 입력 차단, 종료 관찰과 기한, 실패 후 같은 물리 연결 재사용 차단을 구현했습니다. 정렬된 bounded callback 큐는 PCM과 제어 응답을 함께 처리합니다. 새로운 상태/큐 16개와 모의 port 통합 4개를 포함해 Core 346개가 통과했습니다. 총 357개 작성 중 Apple 저장소 11개는 미실행입니다. 36개 App 파일은 구문 파싱만 했습니다. 실제 SDK 응답·내부 decoder 완료·출력 신원·고객 화면 연결은 남아 있으며 `SDK-TRANSLATION-CAPTURE.md`에 명시했습니다.


## 통역 고객 화면 연결

`LiveTranslationModel`과 화면이 실제 두 소켓/오디오/SDK 세션을 생성하도록 연결했습니다. Android 화면의 두 언어 영역·마주보기·화자별 색·음소거·내 말 번역·76pt 시작/중지 버튼을 이식했습니다. iOS 출력 선택은 현재 A2DP UID와 연결된 BLE 기기에 대한 사용자 확인을 한 번만 사용하며 경로/기기 변경 시 폐기합니다. 확인 정책 8개 추가, 전체 Core 346개 통과/357개 작성입니다. App 36개는 구문 파싱만 통과했으며 화면/오디오/SDK 실행 증거는 아닙니다. broker 기본 설정은 여전히 비활성입니다. 자세한 흐름·차이·미검증 항목은 `TRANSLATION-CUSTOMER-FLOW.md`에 있습니다.


## 원본 통역 안내 음성

Android의 translation_preparing/translation_ready PCM을 그대로 가져와 번들 asset catalog에 넣고 SHA-256·길이를 검증합니다. 준비 안내→두 소켓 준비→시작 안내/물리 해제·250ms tail→SDK 입력 순서입니다. 음소거/취소/7초 재생 기한과 해제 barrier를 구현했고 안내 10개·상위 세션 2개를 추가해 전체 Core 346개가 통과했습니다. 취소 중 안내 반환이 실패 화면으로 바뀌는 경합도 고쳤습니다. `TRANSLATION-STARTUP-NOTICES.md`에 실행 범위와 Android 자동 복구/버튼 미이식 차이를 기록했습니다.

## 통역 자동 복구

정책 6개와 Core 세션 모의 통합 10개를 추가했습니다. 현재 전체 711개를 Windows에서 실행했으며 저장소 해시는 테스트 대역입니다. `TRANSLATION-RECOVERY.md`에서 검사 내용과 기기 미검증 범위를 구분합니다.

경로 미리 보기: 별도 좌표 전송 동의, CoreLocation 최근 위치, 실제 Kakao 도보/대중교통 요청과 경로 카드를 소스 연결했습니다. `Docs/NAVIGATION-INTEGRATION.md`(Docs 내부에서는 `NAVIGATION-INTEGRATION.md`)에 19개 정책/모의 테스트와 실제 이동 안내 미완료 범위를 기록했습니다.

보행 진행·경로 형상·안내 문구 Core와 도보 경로 개요 표시를 추가했습니다. 새 합성 테스트 23개와 실제 GPS/TTS 미연결 범위는 `WALKING-GUIDANCE.md`(README에서는 `Docs/WALKING-GUIDANCE.md`)에 있습니다.

보행 안내의 전경 GPS·한국어 시스템 TTS·시작/중지/음소거/다시 듣기를 연결했습니다. 새 경로 시작 검증 2개와 세션 검증 18개를 포함한 Core 711개가 통과했습니다. iOS 실행·배경 지도·background 유지·대화 pause/resume은 아직입니다. 자세한 현재 범위는 `Docs/WALKING-GUIDANCE.md`(Docs 안에서는 `WALKING-GUIDANCE.md`)를 참고합니다.

보행 background/잠금 유지와 세션 ID를 확인하는 알림 중지·음소거·반복 제어를 소스에 연결했습니다. 화면을 떠나거나 서버 동의를 철회해도 이미 시작한 로컬 안내는 유지하고 새 요청만 취소하도록 Android 수명에 맞췄습니다. 총 Core 711개 통과이며 Apple 잠금/알림 실행 검증과 지도·대화 pause/resume은 남았습니다. 현재 범위는 WALKING-GUIDANCE 문서를 따릅니다.

카카오 정적 지도 클라이언트·확대/축소/수동 중심·전체 이미지 표시·전경 수명·Keychain 지도 키를 소스에 연결했습니다. 18개 새 Core 검사 포함 711개 통과이며 운영 키 제공/실서버/ImageIO/Keychain/iPhone 렌더는 미검증입니다. 현재 범위는 `KAKAO-MAP.md`(README에서는 `Docs/KAKAO-MAP.md`)를 참고합니다.

선택적 지도 기준점 조회·선별·보행 연결을 추가했습니다. 최대 6개 회전 지점/동시 2개/총 4초이며 GPS를 기다리게 하지 않습니다. 새 22개 검사 포함 Core 711개 통과입니다. 실제 카카오/iPhone/Keychain/음향은 미검증이며 현재 범위는 WALKING-GUIDANCE 문서의 선택적 기준점 절에 있습니다.

보행 안내/AI 대화 음성 조정과 실제 공용 mailbox 검사를 추가했습니다. 새 21개 포함 Core 711개 통과/전체 711개 작성이며 Apple 앱·음향 실행 검증은 남았습니다. 상세 동작과 경합 시 중단 정책은 WALKING-GUIDANCE의 음성 조정 절을 참조합니다.

AI 대화의 응답 35초/180초 제한, WebSocket ping/pong, 유휴 만료 조건의 28초 빈 연결 복구를 소스에 연결했습니다. 새 15개 포함 Core 711개 실행 통과/711개 작성이며 Apple 실제 연결·음향 복구는 미검증입니다. 상세는 VOICE-INTEGRATION의 응답 기한 절을 참조합니다.

AI 대화에 8초 입력 프레임 감시·휴대폰 캡처 1회 재시작·재실패 종료를 연결했습니다. 이전 capture/transport 프레임을 새 입력 증거로 쓰지 않습니다. 새 10개 포함 Core 711개 통과/711개 작성이며 Apple 실제 복구는 미검증입니다. VOICE-INTEGRATION의 입력 프레임 절에 범위를 기록했습니다.

Android의 영상·이미지 설정 화면과 iOS SDK running status→write/readback 경로를 연결했습니다. Core/모의 포트/연결 상태 13개 추가로 전체 711개 실행 통과/711개 작성입니다. 실제 SDK 쓰기 ACK·기기 동작·SwiftUI 렌더는 미검증이며 SDK-REVIEW의 영상·이미지 절에 제한을 기록했습니다.

안경 파일의 주소·목록·HTTP 수신 기반과 12개 Core 검사를 추가했습니다. 갤러리 버튼 연결 및 실제 Wi-Fi 전송은 아직 미완료입니다. SDK-REVIEW의 파일 수신 절을 참고하세요.

FILE 모드/임시 Wi-Fi 정책 24개 추가: Core 711개 통과/711개 작성. 별도로 실제 연결 관리자 소스를 모의 어댑터와 실행한 8개도 통과했습니다. SDK/Wi-Fi/HTTP 연결 기반은 구현했지만 고객 갤러리 수입 흐름은 아직 연결하지 않았습니다. SDK-REVIEW의 FILE 모드 절에 실행 범위와 제한을 기록했습니다.

안경 갤러리 버튼을 원본 수신·보관·Photos 저널·상세 보기 소스에 연결했습니다. Core 22개 추가로 711개 통과/711개 작성입니다. 실제 iOS/안경 실행과 남은 앨범·Opus·백그라운드·TimeMachine 동등성은 SDK-REVIEW의 갤러리 절에 구분했습니다.

갤러리 공용 저장 처리기·권한 창 없는 전경 재개·UIKit 작업 시간·BGProcessing 재예약을 연결했습니다. Core 11개 추가(711개 실행/711개 작성), 별도 갤러리 모의 통합 15개와 background 소유자 모의 8개가 통과했습니다. iOS의 실제 background 실행과 Photos 저장은 미검증이며 SDK-REVIEW의 최신 갤러리 절에 범위를 기록했습니다.

안경 갤러리의 프로세스 종료 후 임시 파일 복구와 현재 파일 퍼센트/전송 속도를 연결했습니다. 새 Core I/O 11개·진행률 5개 포함 711개 통과/711개 작성, 별도 갤러리 모의 실행 18개입니다. Windows hard link 시험은 CreateHardLinkW 어댑터를 쓰며 실제 iOS/HTTP/화면 검증은 아닙니다.

타임머신 LIVE 수신용 RTSP 주소·요청·TCP framing 기반과 16개 Core 검사를 추가했습니다. Core 711개 실행/711개 작성이며 이후 H.264/RTP 복원·15초 순환 버퍼와 30개 검사를 추가했습니다. 실제 스트림/codec/muxer는 미연결입니다. TIMEMACHINE-INTEGRATION 문서에 원래 Android 동작과 남은 연결을 기록했습니다.

현재 Android 타임머신 촬영 조작부는 정책상 숨김이며 iOS에도 추가 노출하지 않습니다. 독립 갤러리의 기존 컷 섹션은 남아 있어 별도 대응 대상입니다. TIMEMACHINE-INTEGRATION의 노출 범위 정정을 따릅니다.

카메라 사진 분석 버튼을 로컬 OCR 답변·결과 저장·재열기에 연결하고 14개 Core 검사를 추가했습니다. 오늘 일정 버튼의 EventKit 소스도 연결했습니다. 실제 이미지 모델/자동 읽기는 미완료이며 Apple 실행은 미검증입니다. 현재 범위는 PHOTO-ANALYSIS 문서를 따릅니다.

사진 분석마다 별도 기록·사진 사본을 보관하고 원본/각 기록의 삭제 수명을 분리했습니다. 새 10개·기존 저장소 11개 포함 Core 711개 전체가 Windows에서 통과했습니다. 해시 포트 대역과 Apple 미검증 범위, 강제 종료의 미참조 사본 한계는 PHOTO-ANALYSIS 문서에 기록했습니다.

사진 답변의 한국어 자동 읽기·저장 실패 시에도 읽기·화면/사진 변경 중지·배타적 오디오 사용권을 연결했습니다. 새 Core 16개 포함 711개 통과, 실제 App 음성 어댑터의 모의 AVFoundation 실행 10개 통과입니다. 실제 Apple 빌드/음향/안경 경로는 미검증이며 보행 안내 중에는 읽기를 시작하지 않는 차이가 있습니다. 현재 범위는 PHOTO-ANALYSIS 문서와 photo-speech-harness 검증을 따릅니다.

사진 수입·분석 사본·이전·삭제에 작업 저널 복구를 연결했습니다. 새 Core 17개 포함 전체 728개와 실제 Windows 프로세스 강제 종료 후 별도 프로세스 복구 4개가 통과했습니다. Apple 종료/잠금/파일 보호 및 전원 차단 검증은 아닙니다. PHOTO-ANALYSIS의 저장·삭제 중단 복구 절과 library-crash-harness 증거를 따릅니다.

음성 메모를 휴대폰 AAC 녹음·한국어 시스템 인식·보존 draft·파일/기록 저장·실패 후 복구에 연결했습니다. Core 17개 추가 포함 765개, 실제 App 제어 모델의 모의 오디오 실행 10개가 통과했습니다. iPhone 인코딩/음성인식/잠금과 실제 언어 모델 요약은 미검증/미구현입니다. VOICE-MEMO 문서의 차이와 검증 범위를 따릅니다.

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

## AI 도구 호출 경계 — 2026-10-07

OmniToolExchange/OmniProtocol 검사 23개 추가, 전체 890개가 Windows Swift에서 통과했습니다. 도구 실행 자체가 아닌 선언·호출/결과 대응·취소·중복·기한·큐 원자성 검사입니다. 현재 고객 도구 실행 어댑터는 미연결이며 실제 provider와 Apple 실행은 미검증입니다. 상세는 VOICE-INTEGRATION 및 omni-tools-reference.json을 따릅니다.

## 보행 AI 도구 연결 — 2026-10-07

보행 도구/발화 대응/작업 실행 19개 추가, 전체 Core 909개 통과. 최종 소스 해시는 windows-core-tests.json과 omni-tools-reference.json에 있습니다. GPS/음성/서버 실제 실행은 미검증입니다. 기준점 만료 검사는 가상 만료로 시간 경쟁을 제거했으며 기본 앱 4초 대기는 유지합니다.

## 조회 도구·분배기 — 2026-10-07

새 Core 검사 23개, 전체 932개 통과. 정확한 PhoneLocationState App 소스의 CoreLocation/UIKit 모의 검사 8개 통과. 해시는 windows-core-tests.json, phone-location-state-harness.json, omni-tools-reference.json에 있습니다. 실제 iOS/provider 동작은 미검증이며 read_memory 일반 대화 영구 기억은 미구현입니다.

## 기기 의도·되묻기 — 2026-10-07

새 18개 포함 전체 950개 Core 통과. 원본 Android의 기기 명령 사례와 엄격한 JSON 인수, clarification_required 결과를 검사했습니다. 실제 하드웨어/시계 실행은 아직 연결하지 않았습니다. 최종 Core 154개 소스/테스트 해시는 windows-core-tests.json에 있습니다.

## 준비 화면 이동 — 2026-10-07

새 15개 포함 전체 965개 Core 통과. 발화/완료 답변/재생 상태와 한 번 소비, 세션·전경·시간 만료를 검사했습니다. 실제 App 음성 종료/Apple 오디오 해제/화면 이동은 소스 연결 및 구문 검사만이며 네이티브 실행은 미검증입니다.

## 공용 확인·앱 화면 도구 — 2026-10-07

새 Core 18개 포함 전체 983개 통과. 입력·확인·취소·만료·실행 중 소유권·단일 기기 묶음과 7개 화면 요청을 검사했습니다. 확인 UI와 실제 플랫폼 동작은 소스/구문 검사 범위이며 미검증입니다.

## 결과 음성 검증 — 2026-10-07

Core 21개 추가, 전체 1,004개 통과. 현재 Core/테스트 162개 파일 해시를 기록했습니다. 음성 메타데이터 일치와 재생 큐 관문은 검증했으나 실제 음향, Apple 오디오 구현 및 네이티브 앱 빌드는 미검증입니다.

## 오늘 일정 조회 — 2026-10-07

Core 15개 추가 포함 전체 1,019개 통과. Core/테스트 164개 소스 해시 일치. 별도 PhoneTodaySchedule 모의 검사 10개 통과. 실제 Apple EventKit·UI·provider·음향은 미검증입니다.

## 개인 메모 저장·도구 — 2026-10-07

Core 22개 추가 포함 전체 1,041개 통과, Core/테스트 소스 167개 해시 일치. Windows 파일 검사는 암호화가 아닌 codec 대역을 사용합니다. 실제 CryptoKit/Keychain 및 Apple 파일 보호는 미검증입니다.

## 일정 등록 — 2026-10-07

신규 Core 16개 포함 전체 1,057개 통과. Core/테스트 169개 소스 해시 일치. EventKit 모의 검사는 조회 10개와 생성 9개, 총 19개 통과. 실제 Apple 캘린더 실행은 미검증입니다.

## 연락처 검색 — 2026-10-07

새 Core 15개 포함 전체 1,072개 통과, Core/테스트 소스 171개 해시 일치. 별도 Contacts/UIKit 모의 13개 통과. 실제 Apple Contacts·권한 UI·provider 실행은 미검증입니다.

## 전화·문자 슬롯 처리 — 2026-10-07

Core 29개 추가 포함 전체 1,101개 통과, Core/검사 소스 173개 해시 일치. 실제 App/Contacts/MessageUI/전화 앱 및 provider 경로는 이번 검사 범위가 아닙니다.

## 통신 확인 경계 — 2026-10-07

새 Core 18개 포함 전체 1,119개 통과, 175개 소스 해시 일치. 실제 연락처 재검사 소스의 모의 검사도 총 18개 통과. UIKit/MessageUI 인계·Apple SDK 타입 검사·실제 발신/문자 전송은 검사 범위에 포함되지 않습니다.

## 통신 라우팅·OS 어댑터 — 2026-10-07

Core 8개 추가 포함 전체 1,127개 통과, 177개 파일 해시 일치. 실제 PhoneCommunicationUI 소스의 UIKit/MessageUI 모의 21개 통과. App 구문은 91개 파일/네 구성 통과. 실제 OS/API 타입/표시/오디오/통신 검증과 모델의 누락 도구 재요청은 남습니다.

## 통신 누락 도구 검사 — 2026-10-07

새 Core 23개 포함 전체 1,150개 통과. 178개 파일 해시 일치. 프로토콜을 함께 컴파일하는 10종 모의/파일 검사 기록을 갱신했습니다. 실제 ASR/음향/네이티브 실행은 미검증이며, 늦은 첫 ASR 이전에 들린 음성을 되돌릴 수는 없습니다.

## 안경 제어 도구 Core — 2026-10-07

24개 추가, 전체 1,174개 통과. 원문/확인/기기 및 연결 세대/중복/취소/실제 소유권/불명 결과를 검사했습니다. 180개 소스 해시 일치. 어댑터는 주입된 대역이며 실제 SDK 실행·상태·파일 생성은 검증하지 않았습니다.

## 저장 촬영 SDK 연결 — 2026-10-07

새 Core 25개 포함 1,199개 통과, 182개 소스 해시 일치. VendorGlassesDriver 실제 소스를 SDK/CoreBluetooth 대역으로 컴파일·실행한 16개 검사 통과. App 4가지 구문 검사와 기존 10종 연관 검사를 갱신했습니다. 실제 Apple/SDK/파일 생성·녹화·UI는 미검증입니다.

## 필수 기기 도구 증거 — 2026-10-07

추가 Core 19개 포함 1,218개 통과/184개 파일 해시 일치. 원래 발화/도구 우선순위/선언된 어댑터 제한/누락 한 번 재요청/잘못된 도구 사전 차단/늦은 ASR 권한 차단을 검사했습니다. 기존 통신 및 연관 11종 검사도 최종 소스로 갱신했습니다. 실제 네이티브/provider 실행을 증명하지 않습니다.

## 현재 위치 조회 — 2026-10-07

Core 추가 20개 포함 1,238개/186개 소스 일치. 현재 위치 어댑터 대역 16개, 연관 11종 갱신. 실제 iOS/CoreLocation/Apple geocoder 검증은 남습니다. 상세 범위는 PARITY-WORKLOG의 현재 위치 항목을 따릅니다.

## 현재 날씨 — 2026-10-07

새 Core 31개 포함 1,269개/189개 파일 일치. 날씨 실제 어댑터 + URLProtocol/CoreLocation 대역 16개 통과, 기존 연관 12종 갱신. 실제 HTTP·Apple 실행은 검증하지 않았습니다. PARITY-WORKLOG의 날씨 항목에 범위와 미완료 차이를 기록했습니다.

## 지정 도시·날짜 날씨 — 2026-10-07

추가 28개 포함 전체 1,297개/192개 파일 해시 일치. 날씨 실제 어댑터 + URLProtocol/CoreLocation 대역 28개 통과, 기존 연관 12종 갱신. 네 가지 App 96개 파일 구문 파싱 통과. Apple 타입 검사·실제 HTTP·실기기는 미검증이며 후속 질문의 대화 연결·검색 대체·주기 조회는 남았습니다.

## 날씨 후속 질문 — 2026-10-07

새 실제 프로토콜/문맥/도구 흐름 21개 포함 전체 1,318개/194개 파일 일치. 기존 13종 모의 검사 갱신. App 96개 파일 네 가지 구문 파싱 통과. 실제 provider 도구 선택·Apple 음성/기기 실행은 미검증입니다.

## 공개 검색 기반 — 2026-10-07

새 공개 검색 입력·출처·프로토콜·주입 연결 31개 포함 전체 1,349개/198개 파일 일치. App 97개 파일 네 가지 구문 파싱 통과. PhonePublicResearch의 실제 Apple 타입 검사·broker/WebSocket 실행은 미검증이며 main public_search는 아직 미연결입니다. 기존 변경 없는 어댑터 검증은 원래 실행 범위와 소스 해시를 보존했습니다.

## 공개 검색 정책 — 2026-10-07

분기/시장 분류/최근 사용자 문맥 47개와 typed 근거 범위 검사 26개를 추가했습니다. 총 1,422개 Core XCTest/204개 파일 해시 일치. 실제 검색 도구·coordinator·Omni 문맥/재생 연결은 미완료이며 native/provider 실행 검증을 뜻하지 않습니다. 기존 App 어댑터 파일의 이전 검증 해시는 유지됩니다.

## 검색 출처/전체 결과 크기 — 2026-10-07

출처/등록표/병합 22개와 전체 JSON 크기/생략 영속성 검사 19개를 추가했습니다. 전체 1,463개 Core 검사와 209개 소스 해시 일치. Android 등록표 83개 exact URL 재생성 해시 일치. 이것은 corpus row 입장·실제 검색·현재 이용 조건 재검토·native 실행의 증거가 아니며 public_search 고객 연결은 미완료입니다.

## 제한 수집본 계약 — 2026-10-07

등록 출처/조건/TTL/전문, 접근권 만료/정수/크기, 원래 질문 관련성 검사 24개를 추가했습니다. 전체 1,487개 검사와 212개 파일 해시 일치. Node MIT 전문은 Android 원문과 공백 정규화 비교 일치. 실제 HTTP·접근권 client·customer 검색은 미연결입니다.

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
