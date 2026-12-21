# SDK 통역 수음 제어

`GlassesTranslationCapture`가 `TranslationGlassesInput`을 구현하고, `VendorGlassesDriver`가 `GlassesCapturePort`를 구현합니다. AppModel의 `makeTranslationCapture()`는 BLE 연결에 쓰는 같은 driver를 사용합니다. 별도 SDK singleton/delegate는 만들지 않습니다. 고객 통역 화면의 세션 생성·사용자 귀속 확인에 따른 출력 선택은 `TRANSLATION-CUSTOMER-FLOW.md` 범위로 연결했습니다. 실제 실행은 미검증입니다.

## 상태와 SDK 연결

Core의 `GlassesCaptureCommand`는 DNS start raw 3과 DNS stop raw 5만 표현합니다. 제공 SDK의 공개 `CRPAudioAction`으로 변환하여 `setAudioCtrl(model:)`을 호출하는 App 소스를 연결했습니다. 녹음 시간 API, 일반 스트림 start/stop, reset/unbind/OTA를 대신 호출하지 않습니다. Android AAR와 iOS 바이너리의 정적 매핑 증거는 `SDK-AUDIO-CONTRACT.md`에 있습니다.

시작은 먼저 DNS stop을 요청하고 같은 상태 응답을 기다립니다. 이후 300ms 동안 두 SDK PCM 채널에서 입력이 관찰되지 않으면 DNS start를 보냅니다. start 응답 다음 유효한 translation PCM이 도착해야 준비 완료가 됩니다. start 응답 이전 데이터는 버리고 나중에 재생하거나 업로드하지 않습니다. SDK frameIndex의 첫 값은 임의 값일 수 있으며 이후 순서는 연속이어야 합니다.

baseline stop과 실제 stop은 각각 5초의 절대 기한을 가집니다. 조용한 관찰 시간은 늦은 PCM마다 다시 시작하지만 절대 기한을 늘리지는 않습니다. start 응답/첫 PCM에는 10초, 활성 중 PCM 단절에는 15초 기한을 적용합니다. 타이머가 지연돼도 기한 뒤 응답이 성공으로 바뀌지 않습니다.

통역은 start 응답도 translation PCM도 없이 10초가 지나면 세션을 닫지 않고, 그 자리에서 stop을 보낸 뒤 baseline과 같은 조용함 확인을 거쳐 start를 다시 보냅니다(`startRetryLimit`, 통역은 최대 2번). AI 번역 연결은 그대로 유지합니다. 기한 뒤 도착한 이전 start의 응답과 PCM은 준비 완료가 아니라 활동으로만 봅니다. 다시 보낸 start도 응답이 없으면 `startResponse` 시간 초과로 실패하고, 통역 세션 전체 재구성은 이 경우 1번만 합니다. 메인 대화의 안경 입력은 다시 보내지 않습니다(기본값 0).

중단 요청은 상위 PCM 전달을 즉시 닫고 stop 응답·관찰을 기다립니다. 시작 중 취소도 대기 중인 stop을 재사용하며 뒤늦게 start를 보내지 않습니다. 모드 변경·프레임 불연속·손상 PCM은 입력을 닫고 종료합니다. 콜백 큐 유실이나 SDK 오류는 종료 관찰의 신뢰도도 무효화해 stopObserved=false로 종료합니다.

## 콜백과 소유권

`VendorCaptureRelay`와 `GlassesCaptureInbox`는 제어/PCM 도착을 하나의 큐에 넣습니다. MainActor에 넘기기 전에 64이벤트·32KB, 프레임당 3200바이트로 제한합니다. 다른 음성 채널은 payload를 보관하지 않고 활동 신호로만 전달합니다. 큐 유실 시 대기 음성을 전부 폐기하고 한 번 실패시킵니다. 단일 drain 작업과 바인딩 ID를 사용해 닫힌 binding이 새 수신자에 전달되지 않게 합니다.

driver는 한 capture owner만 허용합니다. 명령 전송 때 owner·기기·Bluetooth/프로토콜 준비 상태를 재확인합니다. 종료를 관찰하지 못하면 같은 물리 연결에서 즉시 다시 수음을 열 수 없습니다. 실제 연결 해제 후 새 연결 세대로 넘어가면 이전 owner의 늦은 종료가 새 연결을 다시 차단하지 않습니다. 앱 중단은 링크를 비활성화하기 전에 현재 owner에게 오류를 보내 가능한 stop을 요청합니다.

## 검증의 한계

stopObserved=true는 SDK의 state 5 응답과 300ms PCM 미수신 관찰입니다. 공개 SDK에는 내부 Opus decoder의 작업 완료 receipt가 없습니다. 이 값을 내부 버퍼가 완전히 비었거나 오래된 프레임이 다시 나오지 않는다는 보장으로 사용하지 않습니다. callback 자체에도 요청 ID가 없으므로 물리 음원·세대의 완전한 증명은 아닙니다. `purgeStoppedAudioScratch()`는 이 관찰만으로 호출하지 않습니다. 시작 전 crash 복구와 활성 중 파일 보호 재적용은 별도로 유지합니다.

Windows에서는 실제 Core 정책/Task/큐에 모의 SDK port를 연결한 20개 검사를 실행했습니다. 시작 응답과 PCM의 순서, 취소, 늦은 응답, 조용한 구간 경계에 도착하는 PCM, 절대 기한, 데이터 유실, 종료 확인 여부, 닫힌 수신자와 재사용을 포함합니다. 전체 346개가 통과했습니다. 실제 Bluetooth/SDK 응답, 큐 스레드 타이밍, 안경 마이크, Apple framework 타입 검사와 실행은 확인하지 않았습니다. 최종 사용자 시험본으로 분류하지 않습니다.
