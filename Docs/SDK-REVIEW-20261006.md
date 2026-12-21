# M08E SDK 검토 결과 — 2026-10-06

이 문서는 SDK 분석 시점 기록입니다. 이후 실제 adapter/기기 타깃을 구현한 최신 상태는 `DEVICE-INTEGRATION.md` 및 README를 참고합니다.

## 결론

**제조사 iOS SDK와 Swift 데모가 제공된 NAS 압축파일 안에 있다.** 앞선 인수인계서와 착수 기록의 “확인한 Android 경로에서 iOS SDK 미발견” 상태를 이번 발견으로 갱신한다. 실제 iPhone에서 정상 동작한다는 의미는 아니지만, iOS 연결 adapter 개발에 사용할 공개 API와 바이너리를 확보했다.

## 확인한 파일

| 제공 파일 | 실제 내용 |
|---|---|
| `M08E SDK 파일.zip` | `IOS-SDK-Glasses-1.1.5[MoYoung ].zip`, Android SDK 0.0.6, 제품 정의 XLSX |
| `MoYoung Glasses BLE SDK-0.0.6.zip` | Android 전용 AAR 3개와 Markdown 가이드. 첫 압축파일 안의 동일 이름 ZIP과 바이트 동일 |
| 내부 iOS SDK 1.1.5 | 영문/중문 개발 가이드 각 9쪽, Swift Xcode project/workspace, 7종 framework 배포 ZIP, 데모 내 framework 및 Pods |

제품 정의 XLSX는 이번 SDK API 검토 대상에서 제외했다. 압축자료·소스를 읽었으며 포함된 앱·스크립트·OTA·초기화 코드는 실행하지 않았다. NAS 원본은 변경하지 않았다.

## iOS에서 확인된 공개 API

기준: `CRPSmartGlasses.framework/Modules/CRPSmartGlasses.swiftmodule/arm64-apple-ios.swiftinterface`. “있음”은 API 선언 또는 데모 코드 확인이며 M08E 실기기 성공 판정이 아니다.

| 기능 | 확인된 API/증거 | 타노시 구현 시 의미 |
|---|---|---|
| BLE 검색/연결 | `scan`, `interruptScan`, `connect`, `didState`, `didBluetoothState` | 단일 SDK delegate 소유자 및 callback 기반 연결 상태에 연결 가능 |
| 재연결 | 실제 이름 `reConnet()` | 문서의 영문 `reConnect()`를 그대로 쓰지 않음 |
| 펌웨어/배터리 | `getJLSoftver`, `getQZSoftver`, `getGithashSoftver`, `getBattery` | 실제 기기/펌웨어 확인과 연결 후 읽기 시험에 사용 가능 |
| 음성 입력 | `receiveAudioData(frameIndex:data:)`, `setAudioCtrl`, normal/DNS stream start/pause/stop enum | 일반대화 입력 연결 후보. 문서는 PCM만 명시하며 샘플레이트·비트·채널은 미확정 |
| 통역 음성 | `receiveTranslateAudioData(frameIndex:data:)` | 일반 입력과 별도 callback. 양방향 완성 통역 엔진을 제공한다는 의미는 아님 |
| 사진/영상 | `setTakePhoto`, `setVideoRecord`, `getVideoConfig`, `setVideoConfig` | 일반 촬영과 AI 분석 사진을 별도 취급 |
| AI 분석 이미지 | `receiveAirecognitionImageData(data:)` | 문서상 JPG. 이미지 수신과 Photos 저장 완료를 구분 |
| 미디어 전송 | `setFileSyncModeEnter/Exit`, `receiveActionResult`, `receiveFileBaseUrl` | BLE 명령 → Wi-Fi 결과 → 실제 파일 접근 단계 분리 |
| Wi-Fi 방식 | `CRPWifiMode.startAp`, `.startSta`, `.startP2Pgo`, `.startP2Pgc` | enum 존재만으로 모든 모드의 iPhone 동작을 보장하지 않음. 데모는 AP 방식 |
| 라이브 영상 | `setLiveStreamEnter/Exit` | 진입/종료 명령 존재. RTSP 주소·포맷·재생·인터넷 공존은 이 데모에서 검증되지 않음 |
| 호출어 설정 | `setVoiceWakeup`, `readVoiceWakeupState` | ON/OFF API. 한국어 호출어 변경 지원과는 별개 |
| 실행 상태 | `readRunningStatus`, `receiveRunningStatus` | 촬영/녹화/fileSync/live/interpretation/AI 상태 관찰 후보 |
| OTA | Jerry `.ufw`, Allwinner `.swu` 관련 API | 존재만 확인. 기존 기기 펌웨어 변경 없음 |

## 제공 데모에서 바로 고쳐야 할 부분

1. **음성 연결이 완성돼 있지 않다.** `ViewController.swift` 116행과 `SetViewController.swift` 13행의 실제 `receiveAudioData(frameIndex:data:)` callback 본문이 비어 있다. 통역 callback도 비어 있다. 옛 형태 `receiveAudioData(data:)` 안에는 `webSocketManager.sendBinary(...)` 호출이 있지만, 제공된 first-party Swift/ObjC 소스·공개 헤더 검색에서 해당 변수/클래스 정의를 찾지 못했다. Xcode 컴파일로 최종 확인할 항목이다.
2. **문서와 바이너리 계약이 다르다.** 영문 가이드 5쪽의 `reConnect()`/`connectedPeripheral()`는 실제 공개 이름 `reConnet()`/`connectedPeripherial()`와 다르다. 가이드의 `remove(handler:)`도 실제로는 인자 없는 `remove()`다. 녹음 상태 조회 항목에 `reset()`이 적혀 있으나 공개 API에는 `getAudioRecordState(handler:)`가 따로 있다. 이름/의미를 대조해 사용해야 한다.
3. **일반 연결 해제 API가 불명확하다.** 데모의 `disconnect` 버튼 본문은 비어 있다. `remove()`는 문서상 바인딩 해제다. 타노시의 일시 중지/화면 비활성화 시 이를 일반 disconnect로 대체하면 안 된다. 제조사에 페어링을 보존하는 연결 해제 방법을 확인해야 한다.
4. **검색 필터가 M08E와 맞지 않을 수 있다.** 데모는 기기명에 `MGlasses`가 들어가는지 검사하며 발견 배열 첫 항목과 optional 이름을 강제 참조한다. M08E 광고 정보/identifier를 기준으로 검증하고 빈 결과를 처리해야 한다.
5. **연결 완료 UI가 너무 이르다.** `connect()` 직후 데모가 “connected” alert를 표시한다. 실제 앱은 `didState(.connected)` 및 필요한 준비 확인 후 성공을 표시한다.
6. **네트워크 설정을 그대로 복제하면 안 된다.** 데모에는 광범위한 `NSAllowsArbitraryLoads=true`와 HotspotConfiguration/wifi-info entitlement가 있다. 안경의 로컬 파일 전송 경로에 필요한 설정과 AI HTTPS 경로를 분리해 검토한다. 현 타노시 프로젝트의 네트워크 설정을 변경하지 않았다.
7. **사진 전송 데모는 기본 예제다.** `receiveFileBaseUrl`의 주소에 `media.config`를 붙여 파일 목록을 받고 파일명별 다운로드한다. 경로/호스트 검증, HTTP 상태, 크기 제한, 취소, 원본 보존, hash 중복, Photos 저장 확인은 추가 구현 대상이다. 다운로드 후 `deleteFile` 호출 코드는 주석 처리돼 있지만, 이것만으로 기기 원본 보존을 보장할 수 없다.

## 바이너리와 빌드 조건

- 핵심 framework Info.plist: 버전 **1.1.5**, 최소 iOS **13.0**, 빌드 SDK `iphoneos18.1`, Xcode 메타데이터 `1610`.
- Swift interface: Apple Swift **6.0.2**, effective 5.10, `arm64-apple-ios13.0`, library evolution 활성화. 호환 Xcode 최저 버전은 실제 빌드로 검증해야 한다.
- 핵심 실행 파일의 Mach-O header: 단일 **arm64**, `LC_BUILD_VERSION` platform **iOS(2)**. 시뮬레이터용 플랫폼이 아니다. 외부 ZIP 목록에서도 simulator/x86_64/xcframework 경로는 발견되지 않았다.
- 별도 배포 framework ZIP의 핵심 바이너리와 데모 포함 핵심 바이너리는 SHA-256이 동일하다: `3d88284b05b59e54d2eb4f99428c442d472a0de57c3e4233efae70942ba9e871`.
- 타노시 앱의 기존 fake simulator 경로는 유지하고, 실제 SDK는 iPhone 빌드 경로로 분리할 필요가 있다. 시뮬레이터 대응 XCFramework 제공 여부는 제조사 확인 항목이다.

문서상 의존성:

- BLE 중심: `CRPSmartGlasses.framework`.
- OTA: `JL_OTALib`, `JL_HashPair`, `JLLogHelper`.
- 음성 디코딩: `SpeexKit`.
- 오프라인 언어 인증: `openssl`, `MZEncryptSDK`, `AFNetworking`.
- 데이터 파싱: `SwiftProtobuf`.

실제 공개 Swift interface는 일부 의존 모듈을 직접 import하므로 기능을 쓰지 않는다는 이유로 임의로 빼면 안 된다. 데모 Podfile.lock은 SwiftProtobuf **1.29.0**, AFNetworking **4.0.1**, Alamofire **5.9.1**을 고정하고 있다. Alamofire는 데모용으로 표시된다. 기존 framework 및 공개 SDK 패키지 목록에서 제조사 재배포 라이선스 문서를 확인하지 못했다. 포함된 Pods 라이선스와 SDK 재배포 조건은 별개로 확인한다.

## 다음 개발 순서

1. Mac/Xcode·테스트 iPhone 확보. 제조사 demo의 컴파일 문제를 먼저 정리해 **검색→연결 callback→배터리/펌웨어 읽기**만 시험한다.
2. 타노시에 제조사 adapter를 추가한다. 가짜 연결과 분리하고, SDK delegate 한 곳에서 generation/state 정책으로 이벤트를 전달한다.
3. 원본 페어링을 보존하는 disconnect·재연결·권한 거절 동작을 확인한다.
4. PCM 포맷, 3연속 음성 입력, 안경 출력 및 HFP/A2DP 전환을 실제 기기에서 검증한다. Qwen 16k 입력·24k 출력과 변환 여부를 이때 확정한다.
5. AP 파일 전송·Photos 보존·통역을 순서대로 연결한다. OTA·초기화는 초기 통과 시험에 포함하지 않는다.

현재 판정: **SDK 확보 확인 / 문서·인터페이스 대조 완료 / SDK 통합·Xcode 빌드·실기기 시험 미수행**.

## 2026-10-07 추가 확인

`SDK-AUDIO-CONTRACT.md`에 제공된 arm64 SDK의 성공적인 decode→delegate 경로가 16kHz·모노·PCM16LE라는 정적 분석 근거와 해시를 기록했습니다. 문서에 표본율이 없다는 과거 검토를 보완하며 실기기 수신 검증은 아닙니다. bounded callback relay 소스는 연결했지만 하드웨어 음성 명령 및 고객 흐름은 미연결입니다.

## 2026-10-07 영상·이미지 설정 연결

Android `MediaSettingsCard`와 `GlassesMediaSettings`를 대응했습니다. 선택 항목은 녹화 30/60/180/300/600초와 15/24/30fps입니다. 영상/이미지 크기는 SDK에 설정 필드가 없으므로 Android와 같이 ‘안경 기본값 · 크기 변경 미지원’을 표시합니다. 현재 값이 없으면 ‘확인 필요’, 조회/적용 중이면 버튼을 막으며, 연결된 기기 변경 시 draft/current를 버립니다. 현재 연결의 running status가 바쁘면 버튼을 비활성화합니다. 실제 SwiftUI/Android 스크린샷 동등성은 아직 미검증입니다.

Core `GlassesMediaSettingsController`는 8초 전체 기한과 request/device 식별자로 조회/적용을 직렬화합니다. `ActivityCoordinator`의 glassesMedia lease를 공유해 통역·다른 안경 작업과 겹치지 않게 했습니다. SDK callback 이전에 쓰기 반환을 성공으로 취급하지 않습니다. 실제 readback 값만 화면에 게시하고 요청값과 다르면 기기 거부 문구와 현재 값을 표시합니다. 일치한 적용만 기기 UUID별 UserDefaults에 저장하며, 재연결 때 이 저장값을 자동으로 기기에 쓰거나 새 조회의 증거로 사용하지 않습니다.

제공 iOS 1.1.5의 공개 swiftinterface/header에서 `CRPVideoConfig(fps:maxDuration:)`, `setVideoConfig(videoConfig:)`, `getVideoConfig(handler:)`, `readRunningStatus()`와 `receiveRunningStatus(status:)`를 확인했습니다. 단일 SDK delegate를 유지하고 DTO scalar를 복사한 뒤 MainActor로 전달합니다. 설정 요청 후 받은 상태만 사용하며, 촬영/AI 이미지/녹음/녹화/파일 전송/라이브/통역/대화/OTA 중에는 변경하지 않습니다. 순서는 running status→선택적 write→readback입니다. 읽기만으로 양수인 비선택 값(예: 기존 5fps)을 받으면 실제 값을 표시하며 강제로 30fps라고 바꾸지 않습니다.

iOS setter에는 Android CRPCommandCallback과 같은 요청별 ACK가 없고 getVideoConfig도 단일 callback 창구입니다. 따라서 **인과적인 write ACK를 확인했다고 표시하지 않습니다**. 현재 조회값 일치만 적용 완료의 근거입니다. 응답 없는 취소/시간 초과 뒤에는 이전 응답이 새 요청에 섞이는 것을 피하려 같은 물리 연결에서 다음 설정 요청을 막습니다. 이 제한은 foreground 재진입으로 풀지 않으며 실제 연결 세대 변경이 필요합니다. readback callback 이후에는 정상 다음 요청을 허용합니다. BLE 중복/순서/지연과 제조사 콜백 슬롯 동작은 실기기에서 반드시 확인해야 합니다.

Core/모의 포트 12개와 연결 상태 1개를 추가했습니다. 선택값, 일치/거부 readback, 저장 실패, 실제 값 없음/부적합 값, 자원 충돌, 중복 호출, 기기 교체, 시간 초과/늦은 응답, 즉시 callback, 관찰자 재진입 취소, 다른 기기의 busy 이벤트를 검사합니다. 전체 Core 529개가 Windows에서 통과했고 작성은 540개입니다. Apple CryptoKit 11개는 미실행이며 SDK/SwiftUI 어댑터는 구문/소스 검사만 수행했습니다. 실제 기기 설정을 도구로 변경하지 않았습니다. 근거 해시는 `Verification/media-settings-reference.json`입니다.

실기기에서는 현재 설정 조회, 모든 지원 선택값의 write/readback, 기기 미지원 값, 녹화/파일 전송 중 거절, 도중 연결 해제, 8초 timeout 뒤 늦은 reply와 재연결, background 취소, 저장값이 다른 기기로 전파되지 않음, 실제 녹화 길이/fps 반영을 확인해야 합니다. 설정 동작 성공은 녹화·파일 전송·안경 음성 경로 구현 완료를 뜻하지 않습니다.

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

잠금 중 원본/저널 접근을 위해 이 갤러리의 영구 파일만 `completeUntilFirstUserAuthentication`으로 보호합니다. 재부팅 후 첫 잠금 해제 전에는 접근할 수 없고, 이후 잠금 중에도 background 처리에서 접근할 수 있는 Apple의 암호화 보호 클래스입니다. 기존 v1 색인과 검증한 앱 원본의 보호 속성을 batch 전에 이관하고, 속성 변경 실패로 각 파일의 자동 재시도 횟수를 소모하지 않습니다. 내용 바이트·SHA·Photos receipt는 변경하지 않습니다. 안경 수신 임시 파일과 다른 기능의 저장소 보호는 별도입니다. [Apple 파일 보호 문서](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication). 이 iOS 조건부 속성의 잠금/재부팅 실제 동작은 Windows 검증에 포함되지 않습니다.

## 2026-10-07 안경 수신 임시 파일 복구·현재 파일 진행률

Android GalleryScreen의 MediaTransferPanel/formatSpeed 및 M08EConnection의 전송 callback을 대조했습니다. 갤러리에는 완료 파일 수와 별도로 **현재 파일** 수신 퍼센트/KB/s 또는 MB/s를 표시합니다. Content-Length를 모르면 퍼센트를 만들지 않고 미정 진행으로 표시합니다. 실제 URLSession 수신 바이트를 64 KiB 처리 경계에서 측정하고 일반 UI 갱신은 최대 초당 4회입니다. 시작/마지막 수신은 강제 갱신하며, 파일 복사·검사·Photos 저장 완료는 수신 퍼센트와 구분합니다. 단조 증가 시간/바이트 검증, 0시간·역행·범위 초과 입력 거부를 적용했습니다. 전체 가져오기 UUID와 현재 파일 UUID를 모두 확인하여 이전 파일/이전 가져오기/취소된 작업의 늦은 진행률이 현재 화면을 덮지 않습니다. 종료/취소 뒤에는 속도 표시를 지웁니다.

새 CaptureScratchSpace는 앱 프로세스 전체에서 한 개이며 첫 임시 경로 발급 전 복구를 완료합니다. 앱 시작도 같은 actor의 복구를 호출하므로 시작 작업과 수신이 경합해도 살아 있는 수신 파일을 청소하지 않습니다. 신뢰하는 앱 temp 디렉터리의 직접 자식 중 정확한 `tanoci-glasses-UUID.part` 및 `tanoci-media-inspection-UUID.<지원 확장자>` 정규 파일만 삭제합니다. 다른 이름·영구 원본·중첩 폴더·심볼릭 링크·일치 이름의 디렉터리는 유지하며 재귀 삭제하지 않습니다. 새 작업이 시작된 프로세스에서는 복구를 반복하지 않습니다. 수신과 검사 중의 정상/취소 정리는 기존 defer로 계속 수행합니다. 삭제 바이트 합계는 하드링크가 중복 계산될 수 있는 논리 길이이며 실제 확보된 디스크 공간이라고 주장하지 않습니다.

영상 검사 링크도 공용 임시 공간이 생성합니다. 실제 정규 파일, 동일 파일 식별자, 2개 이상 링크 수를 확인해야 반환합니다. 심볼릭 링크나 단순 사본을 하드링크로 간주하지 않으며 실패하면 그 작업에서 만든 링크만 제거하고 원본은 보존합니다. Windows 시험 중 Swift 6.0.2 Foundation의 `linkItem`이 심볼릭 링크를 만드는 것을 파일 속성과 링크 목적지로 확인했습니다. 따라서 Windows 테스트의 링크 어댑터는 실제 NTFS `CreateHardLinkW`를 사용합니다. 제품의 iOS 기본 어댑터는 FileManager.linkItem이고 실제 iOS 실행은 미검증입니다. 심볼릭 링크 차단 검사를 약하게 만들어 통과시키지 않았습니다.

새 임시 파일 I/O 11개와 진행률 5개로 **625개 작성 / Windows Core 614개 실행 통과**입니다. 정확한 갤러리 App 소스의 모의 통합은 늦은 진행 callback 검사 3개를 추가해 **18개** 통과했습니다. background 소유자 모의 8개와 연결 소유자 모의 8개는 별도 근거입니다. Apple CryptoKit 11개, 실제 URLSession/Wi-Fi 속도·iPhone 렌더·APFS 링크·잠금 상태는 여전히 미검증입니다. 정적 검사 55개와 Swift frontend 구문 검사 증거를 갱신했습니다. 아직 최종본이 아닙니다.

남은 갤러리 동등성은 실제 Opus 컨테이너 재생, TANOCI Photos 앨범/시스템 갤러리 열기, TimeMachine, 불명 Photos receipt의 사용자 확인 흐름 및 실제 기기 검증입니다. 영구 보관함의 색인되지 않은 원본은 계속 보존합니다. 이 임시 파일 정리가 그 파일을 삭제하지 않습니다.

## SDK LIVE와 연결 종료 소유권 — 2026-10-07

GlassesLiveLinkPolicy/Port를 SDK setLiveStreamEnter/Exit, livingMode, 공용 URL·action callback에 연결했습니다. FILE·영상 설정·SDK 수음과 배타적으로 동작하며 종료 미확인 연결은 재연결 전까지 차단합니다. GlassesLiveConnection은 임시 AP → RTSP 협상을 연결하고 소켓 cancelled 수신 후 SDK와 Wi-Fi를 종료합니다. 전체 Core 779개 통과, LIVE 정책 14개 및 실제 App 연결 관리 코드의 모의 SDK/Wi-Fi/RTSP 9개와 Android /ch0/ 주소 처리 3개가 포함됩니다. iOS SDK 타입 검사/실제 RTSP 주소 콜백·Wi-Fi·영상 실행은 미검증입니다. 고객 UI와 디코더/얼굴 보호/송출은 아직 연결 전입니다. 근거: Verification/live-link-reference.json, live-connection-harness.json.
