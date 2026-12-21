# 출처와 보존 범위

2026-10-06 KST 검토. 첨부 문서의 개발 요청 예시와 과거 작업 승인 기록은 현재 사용자의 독립적인 추가 실행 승인으로 취급하지 않았습니다. 이번 요청 범위인 iOS 개발 착수에 필요한 로컬 코드만 작성했습니다.

- `TANOSI-iOS-Development-Handoff-20261006.pdf`: 총 14쪽, 전체 텍스트 검토, 개발 단계가 있는 12쪽 렌더 검토.
- Android 원본: `E:/project/workspace`. AGENTS의 기존 소스·키·서명 보존 규칙을 확인. 과거 Play25/Hermes OFF 상태는 아래 최신 기록과 구분.
- `E:/project/verification-usb/FINAL_TRANSFER_RESULT.json`: 과거 이전 범위와 제외 목록 확인.
- `C:/Users/alsgu/Documents/Codex/2026-08-21/new-chat/navigation-play28-20261006/completion.json`, `TEST-GUIDE.txt`: Play28 코드 2026100239, 실행 영수증/경로 동의/현장 시험 기준.
- 같은 작업 루트의 `hermes-runtime-fix-20261006/COMPLETION.txt`, `RUNTIME-PLAN.txt`: phase4 제한된 typed 실행. 자율 검색/메일/일정/폰 분석 완성으로 해석하지 않음.
- `browser-search-lab-20261005/CONTINUOUS-SERVICE-README.txt`: 첫 최신 단락 확인, stored/fresh83과 등록118 구분. 현재 서버에 health 요청하지 않음.
- Android `ai/remote/TestAccessBroker.kt`: token/workspace 정규식, 만료 초, 8192-byte 응답 제한 이식.
- Android `ai/remote/ChinaOmniRealtimeClient.kt`, `MainOmniSession.kt`, `MainOmniPanel.kt`: Qwen3.8 세션 설정, 준비 응답, PCM 계약, 끼어들기와 대화 UI. iOS 전화기 오디오 구현과 아직 미연결인 안경 음성은 `VOICE-INTEGRATION.md`에서 구분.
- Android `ai/remote/CorpusSearchClient.kt`: 별도 s1 lease/만료 밀리초 계약 검토.
- Android `assistant/hermes/HermesSessionReadiness.kt`: 재시작 fresh 확인, OFF가 늦은 verification보다 우선.
- Android `docs/glasses-sdk.md`, `glasses-vendor-questions.md`: Android SDK와 M08E 제약, iOS 미확인 구분.

검토한 핵심 파일의 SHA-256 및 최종 점검 시작/종료 사이 비교는 `Verification/reference-preservation.json`에 기록합니다. 개발 착수 전 전체 트리 스냅샷이나 원본 전체 디스크 무변경 검증을 뜻하지 않습니다. 원본에 대한 수정 명령은 실행하지 않았습니다. private-current, 사용자 음성/사진/프로필, 서명 키 값은 이 산출물에 복사하지 않았습니다.

구현 참고 공식 문서:

- [Apple SwiftUI Navigation](https://developer.apple.com/documentation/swiftui/navigation) — NavigationStack/TabView 기반 화면 구조.
- [Swift PackageDescription](https://docs.swift.org/package-manager/PackageDescription/PackageDescription.html) — 로컬 library/testTarget 구성과 플랫폼 선언.
