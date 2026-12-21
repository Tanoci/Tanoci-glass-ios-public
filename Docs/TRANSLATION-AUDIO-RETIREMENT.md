# 통역 오디오 해제 소유권

## 통역 오디오 세션 해제 실패 수정 — 2026-10-08

통역 종료의 `setActive(false)` 오류를 무시하고 소유권을 해제하던 문제를 수정했습니다. 입력·콜백을 먼저 닫고 재생기 반환을 기다린 뒤 iOS 세션 해제를 재시도합니다. 실제 해제 성공 전까지 기존 종료 작업과 오디오 소유권을 유지합니다. 종료 요청 취소나 중복 종료가 이 대기를 우회하지 않으며 새 통역 시작도 대기 중에는 거절합니다.

실제 전체 `TranslationAudioSession`을 모의 AVFoundation/재생기와 실행한 **10개 검사**가 통과했습니다. 그중 **2개**는 실제 Core `LiveTranslationSession`·`ActivityCoordinator`와 함께 실행해, 일반 종료와 시작 실패 모두에서 다른 기능이 마이크/스피커를 먼저 얻지 못함을 확인합니다. 성공 후 재시작, 재생기 해제 순서, 권한 응답 지연, 활성화 실패 시 무관한 세션을 해제하지 않는 경우도 포함합니다.

Core는 변경하지 않았고 기존 **2,141개/290개 소스** 통과 증거가 유효합니다. App 구문 검사 4설정 통과. 이 검사는 실제 iOS 세션·A2DP·오디오 변환/출력·SDK 타입 검사를 대신하지 않습니다. 근거는 `Verification/translation-audio-harness.json`과 `Verification/translation-audio-retirement-reference.json`입니다.
