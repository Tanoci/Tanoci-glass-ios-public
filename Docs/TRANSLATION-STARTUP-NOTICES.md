# 통역 준비·시작 안내

Android의 `StartupGlassesNotice.kt`와 NativeTranslationRuntime/Bindings를 읽고 동일한 공개 Tina PCM 두 개를 가져왔습니다. `translation_preparing.pcm`은 96,000바이트, `translation_ready.pcm`은 72,960바이트이며 Android player의 24kHz·모노 PCM16 경로를 사용합니다. 변환하거나 새로 합성하지 않았습니다. 원본 경로·해시는 `Verification/translation-notice-assets.json`에 있습니다.

App asset catalog에 두 data set을 넣고 `TranslationNoticeAssets`에서 정확한 길이와 SHA-256을 확인합니다. 두 Xcode target이 기존 asset catalog를 포함합니다. Core의 `TranslationStartupNotices`는 최대 336,000바이트의 짝수 PCM만 받고 9,600바이트 단위로 기존 안경 출력 speaker에 전달합니다. 실제 재생 완료 바이트가 파일 길이와 같아야 완료로 계산합니다.

## 입력과 수명

`LiveTranslationSession`은 오디오 경로 준비 뒤 preparing 안내를 재생하고, 두 소켓 협상 뒤 ready 안내를 재생합니다. 안내가 끝나고 speaker의 물리 release 및 250ms tail이 끝나야 SDK 입력을 엽니다. 준비 안내 동안에는 아직 소켓이 없고, 시작 안내 동안 휴대폰 입력은 같은 길이의 무음으로 바뀝니다. 안경 입력은 두 안내가 끝나기 전 열지 않습니다.

음소거 상태이면 asset을 읽거나 speaker를 만들지 않고 해당 안내를 소비합니다. 재생 중 음소거·취소는 speaker를 즉시 중단하고 물리 해제/tail을 기다립니다. 준비/시작은 명시적 실행마다 각각 한 번만 시도합니다. 재생 완료 대기는 7초로 제한하며 파일·재생 실패가 폰 스피커나 새 TTS 요청으로 이어지지 않습니다. 재생기 자체의 오디오 경로 오류는 기존 세션 오류 경로로 처리됩니다.

정상/즉시 중단은 notice cancel을 먼저 호출하고 notice release가 끝난 뒤 오디오와 자원을 해제합니다. 준비 취소 중 안내가 반환해도 이를 새 준비 실패로 저장하지 않습니다. 사진 해석 이동은 Android처럼 정상 통역 tail과 오디오 해제를 기다린 뒤 기존 카메라 화면으로 넘어갑니다.

## 검증과 남은 차이

안내 Core 10개와 실제 Core 세션 연결 2개를 추가했습니다. 동일 바이트/조각 크기, 재생 바이트 확인, 음소거/취소, 기한, 실패 후 재시도 금지, 다음 안내와 물리 release의 직렬화, 두 안내 동안 SDK 차단/휴대폰 무음, notice 해제 전 lease 유지와 명시적 취소의 실패 상태 오표시 방지를 실행했습니다. 전체 Core 346개 통과입니다. 음향을 듣거나 iOS 재생을 실행한 검증은 아닙니다.

현재 `LiveTranslationRun`이 자동 복구 시 안내 소비 상태를 공유합니다. 재접속마다 새 오디오/안내 재생기를 만들지만 이미 소비한 preparing/ready는 반복하지 않습니다. 자막 유지와 PCM 재전송 방지는 `TRANSLATION-RECOVERY.md`에 기록했습니다.

Android의 완료된 안경 버튼 발화는 최대 30초, 1600표본 단위의 실시간 속도로 한 착용자 소켓에 전송됩니다. iOS는 아직 해당 SDK 구간의 시작/완료·모드 전환·decoder tail 소유권을 연결하지 않았습니다. 현재 정상 통역 중 다른 SDK 음성 모드가 들어오면 중단합니다. background 지속과 실제 SDK/오디오/화면 시험도 남아 있습니다.
