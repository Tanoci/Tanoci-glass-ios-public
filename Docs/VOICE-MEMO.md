# 음성 메모 구현과 검증 범위

## 휴대폰 음성 메모 연결 — 2026-10-07

현재 Android의 RecordsController에 들어가는 SmartGlassesDevice는 KeiOneApp의 PhoneSimulatorDevice입니다. 이 음성 메모 경로는 PhoneAudioRecorder의 44,100 Hz/128,000 bps AAC m4a 파일 녹음이며, 안경 SDK 녹음이 아닙니다. 음성인식은 한국어 시스템 인식기를 별도로 사용하고 사용할 수 없거나 실패해도 파일을 저장합니다. 종료 뒤 1,500 ms 최종 결과를 기다리며, 일반 음성 메모는 회의처럼 인식기를 반복 재시작하지 않습니다.

iOS의 준비 안내 버튼을 VoiceMemoRecorderModel → PhoneVoiceMemoAudio → VoiceMemoDraftStore/LocalLibrary에 연결했습니다. 한 AVAudioEngine 입력을 mono 44.1 kHz float로 변환한 뒤 128 kbps AAC 작성기와 SFSpeechAudioBufferRecognitionRequest에 나눠 줍니다. 오디오 tap에서 디스크/인식 호출을 직접 기다리지 않고 최대 32개의 새 변환 버퍼를 직렬 처리합니다. backlog 또는 2시간 한도에 도달하면 중지하고 완료된 부분을 저장합니다. 파일은 최대 128 MiB입니다. 종료는 tap 제거·engine 중지·이미 허용된 쓰기 drain·AAC writer 해제·인식 종료/최대 1.5초 대기·세션 비활성화 순서이며, 물리 정리가 끝나기 전 microphone/speaker 사용권을 반환하지 않습니다.

한국어 온디바이스 인식이 가능하면 requiresOnDeviceRecognition을 사용하고, 불가능하면 시스템 권한에 따라 Apple 인식 서비스를 사용할 수 있습니다. NSSpeechRecognitionUsageDescription에 이 경로를 명시했습니다. 거절/미지원 시 녹음은 진행합니다. 인식 결과는 회차 ID로 구분하고 저장 후나 다음 녹음에 이전 결과가 섞이지 않게 했습니다. 실제 권한창·Apple 연결·인식 가용성·음향은 미검증입니다.

목록 저장 전에 draft 폴더의 AAC와 완성된 기록을 보존합니다. 같은 UUID로 영구 사본을 복사/검증한 뒤에만 published 표시와 draft 정리를 합니다. 영구 저장 실패는 파일·인식 텍스트·제목을 보존하고 ‘보존된 음성 메모 복구’에서 같은 ID로 재시도합니다. 영구 사본의 삭제는 기존 작업 저널을 통해 수행하며 외부 원본을 삭제하지 않습니다. AAC container 완결·크기·해시를 Core에서 검사하고, 실제 오디오 track과 duration은 플랫폼 어댑터가 검사합니다. Core 테스트의 작은 ISO fixture는 실제 AAC 음원이 아닙니다.

제목은 공백 제거 후 사용하고 빈 제목은 Android처럼 ‘음성 메모 M월 d일 HH:mm’입니다. 현재 요약은 준비된 Gemma E4B/E2B를 사용하도록 연결했습니다. 모델 미준비/실패 시에는 Android MockAIProvider의 120 UTF-16 원문 발췌 분기를 사용합니다. 실제 모델 추론은 아직 검증하지 않았습니다. 읽은 내용이 없으면 원본의 ‘임시 AI 요약을 만들지 못했습니다.’ 문구를 사용합니다. 새 할 일을 임의로 만들지 않습니다. 저장 후 표시를 비우고 기존 다른 기록/음성 메모 필터·텍스트 상세에서 다시 엽니다. 버튼 문구·58 높이·중지 색상을 원본에 맞춰 소스 반영했습니다. 실제 렌더 비교는 미검증입니다.

**검증:** Core 저장/정책 17개 추가를 포함한 전체 **745개 통과**. 실제 App VoiceMemoRecorderModel + 실제 Core 저장소 + 모의 Combine/오디오 포트 실행 **10개 통과**. 중복 시작, 오디오 경합, 권한 거절, 물리 종료 지연, 준비 취소, 늦은 인식 결과, 저장 실패 후 복구, 시작 도중 캡처 중단을 검사했습니다. App/모의 API의 검사 범위와 소스 해시는 Verification/voice-memo-model-harness.json, Android 참조는 voice-memo-reference.json에 있습니다.

**남은 차이:** 실제 AAC 인코딩/AVAudioEngine/Speech API 타입 검사와 iPhone 실행, 녹음 품질·세션 인터럽트·잠금 상태, 언어 모델 요약의 실제 추론은 미검증입니다. 로컬 소스 연결은 아래 후속 절에 기록했습니다. 현재 iOS background 진입은 이미 시작한 녹음을 유지하도록 소스를 수정했습니다. 실제 Apple 배경 녹음 동작은 아직 검증하지 않았으며 아래 후속 절의 범위를 따릅니다. 미완료/디코딩 불가 draft는 보존하고 개수를 표시하지만 완료 기록으로 자동 등록하지 않습니다. 그 파일의 재전사/내보내기 UI는 남아 있습니다. 따라서 음성 메모 전체 실행 동등 완료를 주장하지 않습니다.

Apple 근거: [AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile), [live audio recognition](https://developer.apple.com/documentation/speech/sfspeechaudiobufferrecognitionrequest), [on-device availability](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition), [on-device request](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition).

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
