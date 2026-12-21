# 안경 라이브 구현 — 2026-10-07

현재 SDK LIVE→Wi-Fi/RTSP→VideoToolbox→CPU 얼굴 보호→HFP→8초 공존 검사→RTMPS의 소스와 고객 화면을 연결했습니다. Core 853개 테스트와 App 모델의 모의 실행 증거가 있으며, 최신 HFP·RTMPS 복구 범위와 남은 차이는 이 문서 마지막 절들에 있습니다. Apple SDK 빌드·실제 영상/마이크·송출·화면 잠금 검증은 남아 있으므로 최종 기능 완료가 아닙니다. 아래의 단계별 기록과 당시 테스트 수는 구현 이력입니다.

## Android 기준

`streaming/LiveStreamController.kt`, `streaming/ui/LiveStreamSection.kt`, `streaming/LiveStreamConsentController.kt`, `timemachine/GlassesRtspBridge.kt`를 확인했습니다. Android는 안경 RTSP 영상을 받고 HFP 안경 마이크 PCM을 별도로 확인합니다. 안경 마이크 실패 시 휴대폰 마이크로 자동 대체하지 않습니다. 얼굴 보호는 중앙 모델 한 명 유지 또는 전체 얼굴 블러이며, 검출 중단 시 전체 화면을 닫습니다. 프리뷰는 기본 꺼짐입니다. 실제 방송에는 RTMPS 인코딩/전송과 얼굴 보호·마이크 준비 확인이 필요합니다.

Android는 라이브 HFP와 Wi-Fi의 동시 사용 때문에 UDP 우선 후 TCP 대체를 지원합니다. 이번 iOS 입력은 TCP interleaved만 구현했고 UDP와 로컬 transport 재시도는 아직 없습니다. 이 차이를 동등 구현으로 표시하지 않습니다.

## 이번 구현

- `GlassesSDP`: H.264/90000 트랙 선택, session/track control URI와 Content-Base/Location 처리, 같은 안경 host/port 제한, packetization-mode 0/1, SPS/PPS 검증. in-band SPS/PPS도 허용합니다. 다른 코덱/모드·중복 속성·깨진 파라미터·과대 응답은 거절합니다.
- `GlassesRTSPSession`: DESCRIBE → SETUP → PLAY, 협상된 RTP/RTCP 채널, Session/CSeq 검증, 단조 시계 기반 응답 만료, 세션 timeout 기반 keepalive, GET_PARAMETER 미지원 시 OPTIONS, TEARDOWN/EOF. 기존 wire decoder와 H264RTPAssembler에 연결했습니다. 응답 성공은 디코딩 성공이 아닙니다.
- `GlassesRTSPReceiver`: Network.framework TCP/Wi-Fi 어댑터. 수신 한 건씩 처리, 연결 시작/영상 정지 watchdog, 회차별 콜백 격리, 실제 NWConnection cancelled 통지 뒤에만 retired 이벤트를 전달합니다. 호출자는 그때까지 SDK/핫스팟 소유권을 유지해야 합니다. 이 계층은 압축 영상만 내보내며 UI에 직접 그리지 않습니다.
- 소비자가 negotiated 콜백에서 중지하면 같은 수신 데이터에 포함된 후속 parameter-set/영상 이벤트도 버립니다.

## 실행 검증과 한계

Core 신규 20개를 포함해 전체 765 XCTest를 Windows Swift 6.0.2에서 실행했습니다. App 어댑터 원본은 실제 Core와 모의 Network.framework로 9개 테스트를 실행했습니다. 연결 순서, 분할 SDP, 종료 통지 대기, 교체 연결의 늦은 콜백, EOF/프로토콜/송신 오류, 협상 콜백 중 중지를 검사했습니다. 근거와 소스 해시는 `Verification/rtsp-receiver-harness.json`에 있습니다.

실제 Apple Network.framework 타입 검사, 소켓/Wi-Fi/로컬 네트워크 권한, M08E 펌웨어 RTSP 협상, 디코딩, 화면 렌더, 얼굴 보호, HFP 오디오, RTMPS 전송은 실행하지 않았습니다. 모의 API와 SDK 실제 API의 차이는 Xcode 검사에서 확인해야 합니다. 플랫폼 디코더의 성공/첫 화면/프레임 신선도는 추후 별도로 확인하며 RTSP negotiated를 화면이나 개인정보 보호 준비로 사용하지 않습니다.

## 남은 주요 검증·동등성 작업

1. 실제 SDK URL/상태 콜백, Wi-Fi 및 HFP 동시 사용, 네이티브 타입 검사·링크와 첫 영상 확인.
2. Apple 얼굴 검출/추적 및 Core Graphics 픽셀 방향·색·블러, Android 화면 비교와 기기 처리 성능.
3. 실제 RTMPS 서버 ACK·수신 화면·음성·A/V 동기화, Keychain 재실행과 권한 동작.
4. Android UDP 우선/TCP 대체, 검정·무음 유지 복구 정책, 실제 화면 잠금/복귀·장시간 실행.

프로토콜 근거: [RTSP 1.0 RFC 2326](https://www.rfc-editor.org/rfc/rfc2326), [H.264 RTP RFC 6184](https://www.rfc-editor.org/rfc/rfc6184). Apple API 참조: [NWConnection](https://developer.apple.com/documentation/network/nwconnection). 최신 RTSP 표준 전체를 구현한다는 뜻이 아니라 현재 안경 입력에 필요한 1.0 subset입니다.

## SDK 연결 추가

`GlassesLiveLinkPolicy`는 기존 모드가 동작 중이면 진입/종료 명령을 보내지 않습니다. 자신의 enter 이후에 LIVE 상태와 검증된 RTSP 주소가 모두 관측되어야 opened를 알립니다. 일반 action success는 주소·영상 준비를 증명하지 않습니다. 시작 실패/기한/연결 소실에는 자기 모드만 종료하고, 종료 상태를 확인하지 못하면 driver의 link epoch에 차단 상태를 유지합니다. FILE·설정·SDK 수음 경로도 이 LIVE 소유권/차단을 확인합니다.

`GlassesLiveConnection`은 glassesMedia lease와 한 회차 자격 증명을 소유합니다. SDK 열린 뒤 Wi-Fi에 합류하고, RTSP PLAY 협상 후 open을 반환합니다. 이는 디코딩/프리뷰/얼굴 보호 성공이 아닙니다. 일반 close에서는 소켓의 retired를 기다린 뒤 SDK LIVE 종료와 Wi-Fi 구성 제거를 요청합니다. 소켓 취소 통지가 없으면 임의 시간 경과로 사용권을 풀지 않습니다. SDK/핫스팟 정리가 미확인인 경우 false로 반환하며 해당 하위 소유권의 차단이 유지됩니다. BLE 소실/드라이버 suspend처럼 하위 연결이 먼저 사라지는 상황은 별도 실패 경로입니다.

정책 14개 추가로 전체 Core 779개 통과, 실제 App 연결 관리 소스 + 모의 SDK/Wi-Fi/RTSP 9개 및 실제 App M08LiveEndpoint 주소 처리 3개, 합계 12개 통과입니다. 시작 순서, 경합, 권한 실패, 준비 중 취소, 지연된 소켓 취소 확인, 이후 영상 차단, 중복 콜백, 미확인 종료를 검사했습니다. 제조사 문서 4.9는 LIVE Wi-Fi 활성화 결과만 설명합니다. 공용 `receiveFileBaseUrl`의 RTSP 주소 도착은 아직 실제 펌웨어에서 확인하지 못한 전제이며, 없거나 잘못된 주소면 timeout/failure로 종료합니다. 임의 주소를 만들어 성공 처리하지 않습니다.

## VideoToolbox 디코더와 실제 출력 대기

`GlassesH264Decoder`가 SPS/PPS와 access unit을 받아 serial queue에서 CMFormatDescription/CMSampleBuffer를 만들고 VideoToolbox로 BGRA pixel buffer를 요청합니다. asynchronous/temporal decode 플래그를 사용하지 않아 반환 전에 출력 콜백이 끝나는 Apple 계약을 사용합니다. MainActor는 코덱을 동기 호출하지 않습니다. 최대 8건/총 16 MiB 입력, AU 4 MiB, parameter set 4 KiB, 최대 4,096 축/8,847,360 화소를 제한합니다. 과부하는 성공 프레임으로 대체하지 않고 해당 시도를 실패시킵니다.

동일 SPS/PPS는 재설정하지 않습니다. 변경·RTP discontinuity·코덱 dropped frame은 기존 세션을 폐기하고 새 IDR을 기다리며 보호 단계에 discontinuity를 알립니다. 현재 안경 경로는 한 활성 SPS/PPS 쌍을 사용합니다. 여러 parameter-set ID를 동시에 쓰는 스트림에 대한 동등 지원은 확인하지 못했습니다. RTP 90 kHz timestamp 순환과 제한된 B-frame presentation time 역행을 처리하지만 실제 M08E frame reorder/render는 미검증입니다. 픽셀 내용이나 파일을 영구 저장하지 않습니다.

`GlassesLiveVideoSource`는 owned LIVE connection → decoder를 연결합니다. RTSP PLAY 응답만으로 start를 완료하지 않으며 첫 실제 decoded output을 최대 10초 기다립니다. 취소/종료는 외부 frame 전달을 먼저 막고 디코더 작업을 drain한 뒤 연결/안경 사용권을 종료합니다. raw frame은 얼굴 보호 단계 내부 입력으로만 설계했으며 공개 미리보기·송출 연결은 없습니다.

원본 App decoder에 모의 CoreMedia/CoreVideo/VideoToolbox를 넣은 10개 테스트와 원본 video source에 모의 연결/decoder를 넣은 6개 테스트가 통과했습니다. 증거: `Verification/h264-decoder-harness.json`, `Verification/live-video-source-harness.json`. 해당 모의 NAL/SPS/PPS는 재생 가능한 영상 fixture가 아니며 Apple SDK 타입 검사나 실제 디코딩/화면 검증을 대신하지 않습니다.

Apple API 근거: [VTDecompressionSessionDecodeFrame 출력 콜백](https://developer.apple.com/documentation/videotoolbox/vtdecompressionsessiondecodeframe(_:samplebuffer:flags:infoflagsout:outputhandler:)), [VTDecompressionSessionCreate](https://developer.apple.com/documentation/videotoolbox/vtdecompressionsessioncreate(allocator:formatdescription:decoderspecification:imagebufferattributes:outputcallback:decompressionsessionout:)).

## 얼굴 선택 정책과 보호된 프레임 처리

`LiveFacePrivacyPolicy`는 Android 고객 화면의 두 선택(중앙 모델 한 명 유지/전체 얼굴 블러)을 구현합니다. 중앙 후보 영역 x 0.25…0.75, y 0.15…0.85, 최소 면적 0.02, 차순위 후보와 중앙 거리 차이 0.08, 같은 ID 3회 연속 확인을 사용합니다. 초기 대기 중에는 검출된 얼굴 전부를 블러합니다. 건강한 빈 결과는 초기 대기/전체 블러 모드에서 빈 마스크를 허용하는 Android 정책을 유지합니다.

고정된 ID가 사라지거나 중복되거나, 이동 거리 0.18 초과/면적 비율 0.45 미만/IoU 0.05 미만으로 바뀌면 재지정 전까지 전체 프레임을 닫습니다. 뒤에 같은 ID가 나타나도 자동 해제하지 않습니다. 일반 검출 실패·held 결과는 화면을 닫고 초기 후보 표본을 초기화합니다. 코덱/추적기 교체는 이전 ID를 다시 쓰지 못하게 합니다. 블러 영역에는 가로·세로 25%와 이동 거리×1.5(최대 0.15)를 더하고 8개를 넘으면 일부를 생략하지 않고 전체를 닫습니다. 검출 결과는 1.5초 뒤 만료됩니다.

`LivePrivacyProcessor`는 Vision face rectangles와 object tracking을 250ms 간격으로 처리합니다. 최대 640 축의 검사 영상 좌표를 top-left 정규화 좌표로 옮깁니다. 예측 상자와 새 검출의 IoU 0.2 이상/차순위 차이 0.1 이상인 단일 대응만 이전 ID를 유지합니다. 새로운 얼굴·모호한 교차에는 새 임시 ID를 발급합니다. ID와 상자는 메모리에만 있고 얼굴 특징/생체 정보/영상 파일을 저장하거나 업로드하지 않습니다. 빈 검출의 기존 상자는 최대 400ms 유지하며 중앙 예외 모드에서는 그 유지 결과로 화면을 열지 않습니다.

작업 중에는 다음 최신 프레임 하나만 보관합니다. Core Image가 padded face 마스크 안에 Gaussian blur를 적용하고, 계획이 blocked이면 전체를 검정으로 생성합니다. 최종 createCGImage 성공 뒤의 `ProtectedLiveFrame`만 `GlassesProtectedLiveSource`의 공개 소비자에게 전달합니다. 선택/중지/추적기 교체는 세대 ID를 바꿔 이전 작업 결과를 무시하며, 수신 프레임·작업 출력이 오래되면 blocked 통지를 보냅니다. 사용자 미리보기와 인코더는 이 통지를 즉시 검정 상태로 반영해야 하며 아직 해당 UI/RTMPS 연결은 없습니다.

Core 정책 테스트 22개를 포함한 전체 801개가 통과했습니다. native Vision 객체 추적 + 새 얼굴 대응은 Android MLKit tracking과 다른 구현이며, Core Image Gaussian은 Android 두 패스 shader와 픽셀 단위로 같다고 확인하지 않았습니다. 실제 얼굴 이동·겹침·회전·작은 얼굴·검출 지연·블러 강도/좌표/픽셀을 iPhone에서 검증해야 합니다. 새 얼굴이 검출 전에 들어오는 짧은 구간과 번호판·문서 보호의 제한도 Android의 베타 안내와 동일하게 남습니다. 이 소스를 검증된 개인정보 보호나 완성된 라이브로 표시하지 않습니다.

참조 파일 해시/범위/차이: `Verification/live-privacy-reference.json`. Apple API: [VNSequenceRequestHandler](https://developer.apple.com/documentation/vision/vnsequencerequesthandler), [VNDetectFaceRectanglesRequest](https://developer.apple.com/documentation/vision/vndetectfacerectanglesrequest), [VNTrackingRequest inputObservation](https://developer.apple.com/documentation/vision/vntrackingrequest/inputobservation).


## 라이브 송출 설정 저장 — 2026-10-07

LiveStreamTargetPolicy/Store와 LiveStreamSettings를 고객 화면에 연결했습니다. RTMPS 앱 경로와 별도 스트림 키만 허용하고 주소 속 인증정보/query/fragment/추가 경로를 거절합니다. 빈 주소는 공식 YouTube 서버, 빈 키 입력은 기존 키 유지, 키 삭제는 별도 동작입니다. 잘못된 주소 저장 후 이전 주소로 송출되지 않도록 invalid 상태를 저장하며, 재실행 때도 해제하지 않습니다. Keychain 접근 실패는 키 없음과 구분해 안내하며 전체 오류/URL/키 값을 로그에 남기지 않습니다.

Core 신규 14개 포함 전체 815개 통과입니다. 테스트 중 Foundation이 잘못된 IPv6 [:::] 주소를 받아들인 문제를 발견해 IPv6 그룹/압축과 포트 범위를 독립 검증했습니다. 저장소 재열기, 잘못된 주소·키, 잠긴 저장소, 삭제 실패, 키 별도 보관과 로그용 설명의 가림도 검증했습니다. App Keychain/UserDefaults/SwiftUI는 소스 및 구문 검사만 완료했고 실제 Apple 저장·잠금·화면 검증은 남아 있습니다. 라이브 시작/미리보기는 아직 송출 모델과 연결 전이며 설정 저장을 라이브 완성으로 표시하지 않습니다.

Android 대비 명시적 차이: iOS의 새 저장소에는 이전 RTMP 설정이 없어 Android 기존 사용자 마이그레이션을 실행하지 않습니다. URL 2,048바이트, DNS label/IPv6 검증을 추가하고 키가 단독 `.` 또는 `..`이면 경로 정규화 위험 때문에 거절합니다. 키는 `WhenUnlockedThisDeviceOnly`, iCloud 동기화 없음으로 보관하며 서버 필드만 UserDefaults에 저장합니다. 앱 초기화/복귀는 키를 입력란에 표시하지 않고 존재 여부만 갱신합니다. UserDefaults 즉시 readback은 디스크 정전 내구성 검증이 아닙니다.

RTMPS 후보 조사: 공식 [HaishinKit 2.2.5 Package.swift](https://github.com/HaishinKit/HaishinKit.swift/blob/2.2.5/Package.swift)는 Swift tools 6.0/iOS 15 이상이고 RTMPHaishinKit 제품을 제공합니다. 아직 프로젝트 의존성을 추가하거나 전송을 구현하지 않았습니다. 적용 전 동일 태그의 append/인코더/로그/오디오 시각 API를 확인하고 안경 HFP PCM과 보호된 프레임만 입력하도록 연결해야 합니다.


## 안경 HFP 라이브 마이크 — 2026-10-07

GlassesLiveAudio는 iOS AVAudioSession의 유일한 M08E HFP 입력을 선택하고 실제 입력 UID·HFP 출력 이름을 확인합니다. Android의 M08E 단어 경계 이름 규칙을 따르며 여러 M08E/휴대폰/다른 헤드셋을 임의로 선택하지 않습니다. HFP 입력/출력이 함께 전환되므로 microphone+speaker 활동 lease를 잡습니다. preferred input 설정 성공이 아니라 첫 실제 16kHz mono PCM16LE 20ms packet 후에 start를 완료합니다.

8kHz 입력을 요청하되 iOS가 실제 선택한 8…48kHz mono 형식을 검사하고 AVAudioConverter로 16kHz PCM을 만듭니다. callback host time을 보존하고 단조 sample index로 packet 시간을 계산합니다. 오래되거나 미래/잘못된 timestamp, 중복/큰 시간 단절, 경로 변경, 변환 실패, 버퍼 초과는 PCM 전달을 닫습니다. UI queue 앞에서 32KB/64 callback으로 제한하며 실패 시 대기 오디오를 폐기합니다. 처음 4초 동안 PCM이 없거나 실제 packet이 4초 이상 끊기면 실패합니다.

종료 시 새 callback을 차단하고 tap/engine을 중지한 뒤 진행 중 변환 callback의 반환을 기다립니다. AVAudioSession 비활성화가 성공할 때까지 lease를 유지하여 다른 기능과 겹치지 않도록 했습니다. 대기 중 취소/늦은 권한 응답은 종료한 세션을 다시 활성화하지 않습니다. 전화·오디오 서비스 재설정은 종료하며, 폰 마이크 fallback은 없습니다.

새 Core 정책/packet/inbox 17개를 포함해 전체 832개가 Windows에서 통과했습니다. 실제 App 소스를 모의 AVFoundation에 연결한 10개(first PCM, 경로 손실, 권한 거부/늦은 응답, 취소, 변환/시각 오류, 종료 실패 lease 유지)도 통과했습니다. fixture는 실제 음성을 변환하거나 Apple API를 타입 검사하지 않습니다. Apple HFP/실제 PCM·변환·타이밍·중지·백그라운드/소리 품질은 미검증입니다. 아직 라이브 고객 모델과 RTMPS에는 연결 전입니다.

범위/남은 차이: iOS 포트 UID와 BLE UUID는 연결하지 않으며 이름 규칙은 Android와 같은 기종 추정입니다. HFP input/output 이름이 달라지는 실제 iPhone 표기는 기기에서 확인해야 합니다. Android narrowband 8kHz 강제와 iOS preferred rate는 동등하지 않으며 Core converter fixture도 리샘플링 품질 증거가 아닙니다. Android의 첫 PCM 후 8초 영상·HFP 공존 검사, 송출 중 무음 유지/마이크 복구, LIVE 재진입 복구는 상위 라이브 모델에 구현해야 합니다.

Apple 공식 근거: [setPreferredInput](https://developer.apple.com/documentation/avfaudio/avaudiosession/setpreferredinput(_:)), [HFP 입력/출력 연결](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/allowbluetooth), [AVAudioTime host/sample clocks](https://developer.apple.com/documentation/avfaudio/avaudiotime). 해시 및 검증 범위: Verification/live-hfp-reference.json, Verification/live-hfp-harness.json.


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


## Android 전역 카메라 잠금의 노출 범위 확인

CameraPrivacyLock의 유일한 setEnabled 호출은 RtspGlassCameraFrameProvider.setPrivacyLock이며, 해당 스위치는 SettingsScreen의 BuildConfig.DEBUG 분기 안 CameraPrivacyFrameDebugCard에 있습니다. 기본 false의 프로세스 메모리 상태이며 이유·프레임을 저장하지 않습니다. M08EConnection의 촬영/녹화/LIVE 진입 거부와 녹화 중지, TimeMachineController 및 PoC provider 종료에 연결됩니다. 현재 고객용 iOS 화면에 새로운 잠금 스위치를 추가하지 않았습니다. Android 고객 화면 동등성 범위와 개발자 PoC 도구의 이식을 구분하며, 후자를 도입할 때는 신규 요청 차단과 기존 프레임·녹화의 종료를 함께 연결해야 합니다. 안경 펌웨어의 물리 카메라 차단을 확인한 결과는 아닙니다.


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
