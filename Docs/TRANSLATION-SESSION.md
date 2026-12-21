# 일반 통역 상위 세션 — 2026-10-07

`LiveTranslationSession`과 `TranslationRouter`는 Android 일반 통역의 두 소켓, 준비·입력 차단, 착용자 ON/OFF, 원문 판정·한국어 출력 승인·공용 재생·기록을 조합합니다. `LiveTranslationSocket`, `TranslationAudioSession`, `GlassesTranslationCapture`가 연결/오디오/SDK 입력 계약을 구현합니다. **현재 고객 화면에서 세션을 생성하며, OS 출력과 BLE 기기의 사용자 귀속 확인을 요구합니다. 실제 안경 출력/화면 실행은 미검증입니다.** 실행한 통합 테스트의 연결·마이크·스피커 및 SDK port는 모의 구현입니다. SDK 종료 관찰의 한계는 `SDK-TRANSLATION-CAPTURE.md`를 참고합니다.

## 소유권과 흐름

- 마이크·스피커·안경 미디어 자원을 한 번에 획득합니다. 충돌하면 연결이나 수음을 시작하지 않습니다.
- 안경의 한국어 입력→휴대폰 외국어 출력, 휴대폰 상대방 입력→안경 한국어 출력으로 두 LiveTranslate 연결을 준비합니다. 두 연결은 각각 새로운 임시 인증을 얻습니다.
- 오디오 경로는 호출자가 확인한 안경 A2DP UID를 요구합니다. 임의의 Bluetooth 출력이나 BLE UUID를 같은 신원으로 취급하지 않습니다.
- 두 연결이 협상을 마치고 선택적 준비 안내가 끝날 때까지 휴대폰 입력은 같은 길이의 무음으로 clock을 유지합니다. SDK 입력 transport는 그 후 시작하며, 명령을 보냈다는 사실만으로 준비 성공 처리할 수 없습니다.
- 착용자 OFF는 휴대폰 출력 방향과 해당 소켓만 취소합니다. 상대방 마이크·소켓은 유지합니다. ON마다 새 소켓/임시 인증을 사용하며, ON 재접속 실패는 OFF로 돌아가고 경고를 전달합니다.
- 원문 승인→언어 필터→한국어 음성 관문→공용 출력 순서를 유지합니다. 상대방 자막은 수락된 음성의 승인된 최종 자막만 표시합니다. late final·늦은 원문 연결·취소에 따른 기존 자막 철회를 처리합니다.
- provider ID는 해당 소켓 세대로 범위를 한정합니다. 새 연결이 이전 ID를 다시 써도 과거 원문이나 출력 완료 기록에 붙지 않습니다. 같은 세대 내부의 source/output/response ID 관계는 그대로 보존합니다.
- 재생 에코 판정에는 실제 speaker render callback만 사용합니다. 수신/큐 삽입만으로 재생했다고 보지 않습니다. 일반 번역 출력 중 두 마이크를 전역 음소거하지 않습니다.

## 종료와 실패

정상 종료는 입력을 먼저 동기적으로 닫고 휴대폰 tap을 제거합니다. 안경 transport stop을 기다린 뒤 두 소켓의 session.finish→finished와 남은 출력을 최대 25초 동안 마칩니다. 이후 출력 해제, SDK 종료, 오디오 세션 종료가 모두 끝난 후 자원 lease를 반환합니다. SDK stop 자체는 물리 중지 계약이므로 transport 어댑터가 자기 중지 기한과 확인을 제공해야 합니다.

즉시 중단은 SDK stop 대기 전에 두 소켓과 재생을 취소합니다. 이미 정상 종료가 진행 중이어도 즉시 중단으로 전환할 수 있습니다. 새 오디오 소유자는 기존 물리 해제 완료 전 자원을 획득하지 못합니다. 종료 후 늦은 준비·PCM·응답으로 다시 열리지 않습니다.

45초 시작 기한, 활성 중 휴대폰 입력 15초 정지 감시, 정상 종료 25초 기한을 사용합니다. 소켓은 자체 협상/종료/ping 기한도 가집니다. 실패 시 자동 재접속, 원음 재전송, 휴대폰 전용 입력이나 TTS 대체 경로를 만들지 않습니다. 하드웨어 버튼의 완료 음성 업로드와 foreground/background 복구는 추가 연결 대상입니다.

`TranslationAudioSession.sealInput()`은 입력 tap과 callback을 닫고 출력용 엔진을 유지합니다. 종료 tail의 출력 경로 전환으로 엔진을 재구성해도 입력 tap을 다시 설치하지 않습니다. 실제 iPhone에서 이 경로 전환을 검증한 결과는 아직 없습니다.

## 실행 증거

통합 XCTest 22개를 추가해 전체 346개를 Windows Swift에서 실행했습니다. 테스트는 실제 Core 라우터·관문·FIFO·Task·세션 소유권을 사용하며 네트워크/오디오/SDK 경계만 모의 객체입니다.

두 언어 협상과 입력 분리, 준비 안내 중 무음 clock, 준비 중 취소, 협상 실패 정리, 상대방 전용 시작, OFF→ON 중 상대방 유지와 오래된 응답 차단, ON 실패, 새 소켓의 provider ID 재사용, 같은 ID의 양방향 FIFO/기록, 최종 한국어 자막 승인, 비한국어 출력 철회, 실제 재생/미재생 에코 구분, 정상 종료 tail, 오디오/SDK 중지 barrier, 종료 timeout, 잘못된 PCM, 휴대폰 수음 정지, 예기치 않은 session.finished, 자원 충돌, 즉시 취소와 정상 종료 중 취소 전환을 검사합니다.

후속 점검에서 즉시 중단이 SDK stop 뒤까지 재생을 유지할 수 있는 순서 문제를 고쳤습니다. 두 회귀 테스트를 추가한 현재 소스와 실행 증거 해시를 보존했습니다. 현재 App 36개 파일은 두 타깃 조건의 Swift frontend 구문 파싱만 수행했으며 Apple 타입 검사·링크·렌더링·기기 실행 증거가 아닙니다.


## SDK 통역 수음 제어 연결

`GlassesTranslationCapture`를 단일 SDK delegate의 DNS 3/5 명령, 제어 응답 및 translation PCM에 연결했습니다. 초기 stop 응답/관찰 구간 → start 응답/PCM → active 순서, 즉시 입력 차단, 종료 관찰과 기한, 실패 후 같은 물리 연결 재사용 차단을 구현했습니다. 정렬된 bounded callback 큐는 PCM과 제어 응답을 함께 처리합니다. 새로운 상태/큐 16개와 모의 port 통합 4개를 포함해 Core 346개가 통과했습니다. 총 357개 작성 중 Apple 저장소 11개는 미실행입니다. 36개 App 파일은 구문 파싱만 했습니다. 실제 SDK 응답·내부 decoder 완료·출력 신원·고객 화면 연결은 남아 있으며 `SDK-TRANSLATION-CAPTURE.md`에 명시했습니다.


## 원본 통역 안내 음성

Android의 translation_preparing/translation_ready PCM을 그대로 가져와 번들 asset catalog에 넣고 SHA-256·길이를 검증합니다. 준비 안내→두 소켓 준비→시작 안내/물리 해제·250ms tail→SDK 입력 순서입니다. 음소거/취소/7초 재생 기한과 해제 barrier를 구현했고 안내 10개·상위 세션 2개를 추가해 전체 Core 346개가 통과했습니다. 취소 중 안내 반환이 실패 화면으로 바뀌는 경합도 고쳤습니다. `TRANSLATION-STARTUP-NOTICES.md`에 실행 범위와 Android 자동 복구/버튼 미이식 차이를 기록했습니다.

## 자동 복구 상위 실행

현재 `LiveTranslationRun`이 이 일회성 세션을 감싸 재연결·자막 유지·안내 소비를 담당합니다. `TRANSLATION-RECOVERY.md`에 새 테스트와 Android SDK 수음 유지 방식과의 차이를 기록했습니다.
