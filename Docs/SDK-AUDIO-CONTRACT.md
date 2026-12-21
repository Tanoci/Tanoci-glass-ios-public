# SDK 음성 경로 추가 확인 — 2026-10-07

제공된 iOS SDK 1.1.5의 **arm64 바이너리를 읽기 전용으로 분석**했습니다. 성공적으로 디코딩된 음성을 delegate로 전달하는 경로는 16kHz·모노·signed PCM16 little-endian으로 판단할 근거가 있습니다. 이는 해당 바이너리의 정적 분석 결과이며 M08E 실기기 수신이나 마이크 음원 신원을 확인한 결과가 아닙니다. 기존 SDK 검토서의 “문서에는 PCM만 명시” 기록을 보완합니다.

## 추적한 경로

1. SpeexKit의 `+[OpusUnit opusDecoderRun]`에서 `0x3230c`에 16000, `0x32310`에 1을 인자로 넣고 `0x32314`에서 `opus_decoder_create`를 호출합니다.
2. `0x32578`에서 정수형 `opus_decode`를 호출합니다. 성공 경로의 `0x3258c`는 반환 표본 수에 2를 곱하며, `ldrh/strh`로 16비트 표본을 복사하고 `0x325ac`~`0x325bc`에서 표본 수×2 바이트의 NSData를 만듭니다. 이 arm64 경로의 바이트 순서는 little-endian입니다.
3. CRPSmartGlasses의 `CRPSpeechToTextManage`는 `0x9aa20`~`0x9aa40`에서 `kOPUS_DECODE_DATA` 알림을 `notePcmData:`에 연결합니다. 초기화 비동기 작업은 `0x9aa90`~`0x9aa98`에서 위 decoder를 시작합니다.
4. `notePcmData`는 알림 object를 Data로 받고 동일한 데이터를 `receiveTranslateAudioDataWithFrameIndex:data:` 또는 `receiveAudioDataWithFrameIndex:data:`로 전달합니다. 선택 selector는 각각 `0x9b738`, `0x9b790`, 공통 호출은 `0x9b7a0`입니다. `0x9b7bc`에서 frameIndex를 1 증가시킵니다. 추적한 callback 경로에 재표본화는 없습니다.

바이너리·선택한 disassembly의 SHA-256과 분석 주소는 `Verification/sdk-audio-static-20261007.json`에 보존했습니다. 바이너리를 실행하거나 변경하지 않았으며 별도로 decoder를 시작하지 않습니다. 기존 SDK가 decoder를 소유합니다. 다른 SDK 버전이나 오류 경로까지 같은 음성 계약이라고 일반화하지 않습니다.

## 연결한 입력 처리

`VendorGlassesDriver`의 단일 delegate에서 두 PCM callback을 `VendorPCMRelay`로 연결했습니다. 명시적으로 해당 채널 receiver가 등록된 동안에만 전달하며 기본 상태에서는 버립니다. delegate 수명이 바뀌면 이전 relay를 닫고 새 객체를 사용하므로 오래된 delegate가 새 receiver에 접근하지 않습니다. 연결 해제·Bluetooth 비활성·앱 중단에서도 receiver를 닫습니다.

`GlassesPCMInbox`는 MainActor 작업을 예약하기 전에 최대 32KB·64프레임을 제한합니다. 1프레임은 최대 3200바이트, 짝수 길이의 비어 있지 않은 PCM이어야 합니다. 최초 frameIndex는 0이라고 가정하지 않습니다. 이후 중복·역순·누락·정수 끝점은 discontinuity로 처리해 대기 PCM 전체를 버리고 실패를 한 번 알립니다. 임의 무음 삽입, 재표본화, 조각 재정렬, 오래된 음성 재전송은 하지 않습니다. 하나의 drain 작업을 예약하며 수신자가 동기적으로 중단하면 같은 batch의 나머지도 전달하지 않습니다.

**receiver 등록은 하드웨어 시작 확인이 아닙니다.** SDK callback에는 요청 세대가 없으므로 frameIndex만으로 stop/start 사이의 원음을 구분했다고 주장할 수 없습니다. transport의 DNS 시작/종료 명령·응답·기한·직렬화는 이제 `SDK-TRANSLATION-CAPTURE.md` 범위로 소스 연결했습니다. 고객 통역 버튼 연결과 실제 실행 검증은 아직 남습니다.

Android는 실제 `startTranslation`/`stopTranslation`과 translation listener를 사용합니다. 과거 `startAudio(3)`의 3을 DNS 모드로 해석했다가 실제로 녹음 시간임을 확인한 기록이 있습니다. 이 사실을 iOS의 이름이 비슷한 enum에 그대로 대응시키지 않습니다. iOS 명령과 callback 채널 선택의 실제 계약을 더 확인한 뒤 transport에 연결해야 합니다.

## 검증 범위

입력 큐 테스트 11개는 동일 Core 소스를 Windows Swift에서 컴파일·실행합니다. SDK 콜백, 실제 Bluetooth 전송, 음원의 방향, decoder의 오류/무음 처리, iPhone에서의 프레임 간격·연속성은 검증하지 않았습니다. 구현과 검증 상태는 최종 완료로 표시하지 않습니다.

## 동일 날짜의 제어 경로 추가 대조

현재 Android 프로젝트가 사용하는 AAR의 연결 구현 `com.moyoung.h.b`를 javap로 읽었습니다. startTranslation은 `AudioDnsStreamStart`, pauseTranslation은 `AudioDnsStreamPause`, stopTranslation은 `AudioDnsStreamStop`을 보냅니다. `startAudio(3)`의 녹음 시간 인자와는 다른 API입니다. iOS는 `CRPAudioCtrl.action` raw value를 AudioCtrl protobuf로 변환하여 addAICMD로 보냅니다. 이 대응은 이름만으로 추측한 것이 아니라 바이트코드·arm64 제어 경로 대조입니다.

iOS 1.1.5의 `setAudioCtrl` jump table(0x16e130)에서 DNS stop 값 5는 0x4b578로 이동하고 0x4b5a0에서 opusFileToPCMFile을 호출합니다. 이 함수는 내부 compressed Data가 비어 있지 않으면 Documents/Audio 폴더와 Audio.opus 파일을 만들고 Audio.pcm으로 디코딩하는 경로를 포함합니다(0x9ad60의 길이 검사, 0x9adb0의 Documents 디렉터리 값, 0x9ae18 이후 경로 구성, 0x9b2b0의 decoder 호출). 이 코드는 실행하지 않았습니다.

따라서 App의 RAM 전용 기록 정책만으로 SDK도 원음을 저장하지 않는다고 말할 수 없습니다. 실제 입력 transport를 붙이기 전에 SDK 내부 버퍼 수명, 파일 보호·백업 제외·종료/실패/재실행 정리, callback 채널과 시작/종료 확인을 처리해야 합니다. SDK의 내부 파일 쓰기를 없앴다거나 실제 디스크에 파일이 생성됐다고 주장하지 않습니다. 바이너리 패치나 비공개 API 호출도 하지 않았습니다. 관련 증거를 기존 JSON과 선택한 disassembly에 보존했습니다.
