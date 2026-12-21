# 통역 iOS 오디오 어댑터 — 2026-10-07

`App/Platform/TranslationAudioSession.swift`와 `TranslationPCMPlayer.swift`는 실제 AVFoundation API를 사용하는 소스입니다. 상위 `LiveTranslationSession` 계약과 SDK 입력 port까지 소스 연결했으며 고객 시작 버튼과 사용자 확인에 따른 출력 선택도 연결했습니다. 실제 오디오 경로 시험은 남아 있습니다. Windows에서 Apple 프레임워크를 타입 검사하거나 실행한 결과가 아닙니다.

## 소유권과 물리 경로

상위 소유자는 마이크/스피커 활동 lease를 획득하고, 두 LiveTranslate 소켓 및 공용 `TranslationOutputQueue`를 관리해야 합니다. `TranslationAudioSession`은 하나의 AVAudioSession과 하나의 AVAudioEngine을 소유합니다. 폰 입력은 선택한 내장 마이크 UID에 고정하며 16kHz mono PCM16으로 변환합니다. 입력 콜백은 기존 32KB/64개 mailbox를 거쳐 전달합니다.

출력은 이 공용 엔진의 믹서 앞에 발화별 AVAudioPlayerNode를 연결합니다. 발화 종료/취소 시 플레이어와 관찰 tap을 정리하고 폰 수음 엔진은 유지합니다. 다음 방향의 플레이어 생성은 Core 공용 큐의 실제 release 대기 이후입니다. [Apple AVAudioEngine 문서](https://developer.apple.com/documentation/avfaudio/avaudioengine)는 실행 중 노드 연결/분리가 가능하며 재연결은 믹서 앞쪽에서 수행해야 한다고 설명합니다. [detach 문서](https://developer.apple.com/documentation/avfaudio/avaudioengine/detach(_:))에 따라 해당 플레이어 노드만 분리합니다.

통역 시작 시 상위 소유자가 **연결된 안경임을 확인한 A2DP 출력 UID**를 제공해야 합니다. `TRANSLATION-CUSTOMER-FLOW.md`의 OS 출력 선택과 사용자 귀속 확인을 구현했습니다. 기기 자체가 BLE/A2DP 신원을 증명하는 방식은 아닙니다. BLE UUID나 표시 이름, 현재 Bluetooth 출력이라는 이유만으로 안경이라고 간주하지 않습니다. 안경 재생 조건은 입력 1개가 지정한 내장 마이크이고 출력 1개가 해당 A2DP UID인 경우입니다. 폰 재생 조건은 같은 입력과 내장 스피커입니다. 다른 UID·HFP·스피커로 바뀌면 재생을 멈추고 상위에 실패를 전달합니다.

`playAndRecord` + `allowBluetoothA2DP`를 사용하며 HFP 옵션을 넣지 않았습니다. [Apple A2DP 문서](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/allowbluetootha2dp)는 A2DP가 출력 전용이며 HFP도 함께 허용하면 HFP 경로가 우선한다고 설명합니다. 폰 출력은 speaker override, 안경 출력은 override 해제 후 확인한 UID의 정상 경로 복귀를 요청합니다. [QA1754](https://developer.apple.com/library/archive/qa/qa1754/_index.html)에 따라 override는 일시적이고 입력도 바꿀 수 있으므로 요청 성공 자체를 경로 성공으로 처리하지 않습니다. 최대 2초 동안 실제 입력/출력 경로를 확인합니다.

의도적인 출력 전환 중 수음 엔진이 중단되거나 포맷이 달라진 경우에만 수음 변환기를 다시 만듭니다. 이때 입력 연결은 내장 마이크를 유지합니다. **실제 기기에서 포맷 전환의 공백/지연과 연속 수음은 미검증입니다.** 예상 밖의 경로 변경·중단·미디어 서비스 재설정은 자동 복구하지 않습니다. 외부 변화가 생기면 재생/수음을 멈추고 상위가 큐를 닫은 뒤 오디오 세션을 해제해야 합니다.

## 재생과 완료

플레이어는 PCM16 little-endian 24kHz mono를 Float32로 변환합니다. 대기 원음 상한은 공용 큐와 같은 1.44MB입니다. 긴 공급자 프레임도 100ms 이하 버퍼로 나눠 재생 완료를 확인하므로 재생 중인 바이트를 점진적으로 반환할 수 있습니다. 입력 PCM 크기와 홀수 길이를 검사합니다.

`dataPlayedBack` callback만 완료 바이트로 계산합니다. [Apple 완료 API 문서](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/dataplayedback)는 오디오 장치로 렌더링할 때 처리 및 재생 장치 지연을 포함한다고 설명합니다. 중지 전에 callback 세대를 무효화하고 버퍼별 UUID를 제거하므로 취소 후 완료 callback이나 중복 callback이 재생 성공으로 계산되지 않습니다. finish는 남은 모든 버퍼의 정상 완료를 기다리며 취소/실패 시 대기를 종료합니다.

큐에 넣었다는 이유로 재생 참조를 시작하지 않습니다. 믹서 tap에서 실제로 렌더링된 nonzero 표본을 관찰하고, 표본은 보관하거나 다른 스레드로 복사하지 않습니다. 관찰 신호만 하나의 예약된 MainActor 작업으로 합칩니다. [Apple tap 문서](https://developer.apple.com/documentation/avfaudio/avaudionode/installtap(onbus:buffersize:format:block:))에 따라 오디오 스레드에서 온 콜백을 직접 UI에 전달하지 않습니다. 이 신호는 오디오 그래프의 렌더링 증거이며 **사람이 들었다는 증거나 음향 에코 제거 보장은 아닙니다.** 출력 장치의 지연과 실제 에코 입력은 기기 시험이 남습니다.

개별 재생기의 음소거는 앱의 player volume만 바꾸며 시스템 볼륨을 바꾸지 않습니다. 50ms 감시와 버퍼 수락/완료 시점에 경로와 엔진을 다시 확인합니다. 전체 발화·입력 대기 timeout은 상위 Core 출력 큐가 담당합니다.

## 남은 연결과 검증

- 연결된 BLE 안경과 실제 A2DP 출력 UID의 확인 및 사용자 재연결 흐름.
- 안경 SDK PCM의 실제 포맷·수신 상태·시작/정지 receipt 연결.
- wearer enable epoch, 두 소켓/입력/출력 정책의 상위 조정, 오류/정상 종료 시 오디오 lease 해제.
- 고객 통역 시작 버튼과 상태/자막/음소거 UI 연결.
- Xcode 타입 검사/기기 링크와 실제 폰↔안경 반복 전환, 수음 연속성, 렌더·완료 callback, 음소거·중단·블루투스 단절 검증.

현재 검사 증거는 36개 App 소스의 두 조건 Swift frontend 구문 파싱입니다. 기존 Core 346개 실행 검증은 출력 FIFO·정책과 모의 스피커의 상태 처리를 검증하며 이 새 AVFoundation 어댑터를 실행하지 않습니다. 전체 기능 완료나 테스트용 최종 앱으로 분류하지 않습니다.
