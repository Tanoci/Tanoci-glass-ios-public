# 전체 검증 및 배포 준비 결과 — 2026-10-10

판정: **Android 최종본과 전체 동일성 미통과, 최종 배포 준비 미완료**입니다. 아래 자동 검사는 모두 실행 완료했지만 iOS 네이티브 빌드·화면·실기기·실서버 기능 검증을 대체하지 않습니다. ZIP은 소스 인계본이고 IPA가 아닙니다.

## 확인한 기준과 실행 결과

- Android `1.0.0-test.20261009.live101.play36` / versionCode `2026100247`. 실제 AAB SHA256 `250ad3581ab59bf33457f3d0f6ddc531f409fe3f3042a7b870413aa62e433cc2`. 앱 입력 1,519개가 현재 폴더·배포 스냅샷·고정 ZIP 모두 동일합니다. Android 전체 빌드나 6,174개 JVM 검사를 이번에 다시 실행한 것은 아닙니다.
- Windows 자동 회귀 **50개 실행 묶음 모두 통과**. Core XCTest **2,534개**, 실제 대화 앱 소스의 모의 검사 **134개**를 포함합니다. 50개는 기능 개수나 완료율이 아닙니다. 개별 테스트는 서로 다른 범위에서 겹칠 수 있어 전체 고유 테스트 개수로 합산하지 않습니다.
- 실행 중 제품 Swift 소스 해시는 모두 유지됐습니다. 검사 로그·실행 스크립트·소스 해시는 `Verification/release-suite-20261010/`에 있습니다. 암호화/Apple 프레임워크/SDK/HTTP 일부는 명시적 대역으로 실행했습니다.
- 앱 구문 4구성, 시계 확장 구문 2구성 통과. import 해석·Apple 타입 검사·링크·실행 결과가 아닙니다.
- 기존 정적 검사 **235/256 통과**, **21건 실패**. 과거 Android 참조 변경과 관련된 미해결 판정을 유지했습니다. 실패를 지우거나 원본 Android 해시를 새 값으로 덮어 통과시키지 않았습니다. 이 수치는 버그 개수가 아닙니다.
- 새 배포 도구 회귀 15개 통과. 실제 배포 사전 검사에서는 8개 조건이 막혔습니다. 이것도 배포 성공이 아닙니다.

## 확인한 미완료 및 검증 한계

| 영역 | 현재 판정 |
| --- | --- |
| 디자인 | 홈/대화/설정의 소스 대응은 있으나 iOS 화면을 렌더링해 비교하지 못함. 지도·Google 출처 표시 등 차이 남음 |
| play36 대화 | 발화 중 검색 안내 억제는 Core/앱 모의 검사 통과. 실제 음향·서버 이벤트·기기 경로 확인 필요 |
| 안경 버튼 | 시작·PCM·완료 발화 수집 SDK 계약 연결 미완료. 완료 발화 업로드 API 테스트가 물리 버튼 검증은 아님 |
| 개인화 | 일정·연락처 읽기/생성·삭제 기반은 검사했지만 고객 설정·답변 연결 및 전체 개인 그래프 미완료 |
| 음성 명령·교정 | 상시 수음/사용자 명령, 교정 결정 기록·원음 보관 UI와 연결 미완료 |
| 다른 기능 | 통역·지도·촬영·Photos·회의·라이브·알람·백그라운드는 각 로직/대역 검사 범위만 확인. 실기기 시험표 전 항목 미실행 |
| 서비스 | iOS broker 기본 비활성/매핑 미확정. 이전 HTTP 403 기록 유지, 이번 운영 서버 요청 없음 |
| Apple 실행 | Windows에 Xcode 없음. iOS SDK 타입 검사·링크·서명·설치·iPhone/안경 시험 미실행 |

## 이번 배포 준비 변경

앱 자체의 개인정보 필수 API 이유 선언을 추가하고 두 앱 타깃에 등록했습니다. Local.xcconfig 예제, 읽기 전용 배포 사전 검사, Mac의 서명 Archive 생성 스크립트, 상세 TestFlight 안내와 실기기 시험표를 추가했습니다. 앱 동작 Swift 소스는 이번 회귀 중 변경하지 않았습니다.

iPad 지원 선언에 맞춰 iPad용 네 방향을 Info.plist에 추가했습니다. iPhone의 기존 세 방향은 유지했습니다. [Apple 화면 방향 안내](https://developer.apple.com/documentation/uikit/uiviewcontroller/supportedinterfaceorientations)에 따른 구성 수정이며 실제 iPad 회전·분할 화면은 미검증입니다. 이전 Info.plist와 참조 기록은 `Verification/release-ipad-review/`에 보존했습니다.

실제 배포에는 Mac/Xcode와 등록한 Bundle ID·Team, 1024 아이콘, SDK 개인정보 선언/서명 검토, 종속성 설치와 Apple 빌드 검증이 필요합니다. `App/PrivacyInfo.xcprivacy`는 SDK 선언이나 전체 데이터 수집 정책을 대신하지 않습니다. AI 시험에는 iOS broker도 준비되어야 합니다. 현재 서명된 archive/IPA나 TestFlight 업로드는 없습니다.

절차: `Docs/TESTFLIGHT-INTERNAL-KO.md` → `Scripts/verify-macos.sh` → `Scripts/prepare-device-macos.sh` → `Scripts/release_preflight.py --require-macos` → `Scripts/archive-testflight-macos.sh` → Xcode Organizer Validate/Distribute. 앱에 연결할 Apple 식별자나 운영 서버 설정은 임의로 만들지 않았습니다.

## 실행 묶음별 결과

| 실행 스크립트 | 보고한 검사 수 | 결과 |
| --- | ---: | --- |
| run_background_notification_harness.py | 14 | 통과 |
| run_button_upload_harness.py | 14 | 통과 |
| run_capture_background_harness.py | 8 | 통과 |
| run_clock_harness.py | 21 | 통과 |
| run_contact_permission_harness.py | 14 | 통과 |
| run_conversation_walking_harness.py | 14 | 통과 |
| run_corpus_http_harness.py | 12 | 통과 |
| run_current_location_harness.py | 16 | 통과 |
| run_gallery_integration_harness.py | 18 | 통과 |
| run_gemma_controller_harness.py | 19 | 통과 |
| run_gemma_runtime_harness.py | 38 | 통과 |
| run_gemma_store_harness.py | 18 | 통과 |
| run_github_http_harness.py | 8 | 통과 |
| run_glasses_output_harness.py | 18 | 통과 |
| run_h264_decoder_harness.py | 10 | 통과 |
| run_hermes_http_harness.py | 13 | 통과 |
| run_hermes_voice_harness.py | 134 | 통과 |
| run_inspect_view_harness.py | 14 | 통과 |
| run_kakao_http_harness.py | 19 | 통과 |
| run_library_crash_harness.py | 4개 프로세스 종료 복구 사례 | 통과 |
| run_live_broadcast_harness.py | 55 | 통과 |
| run_live_connection_harness.py | 12 | 통과 |
| run_live_hfp_harness.py | 10 | 통과 |
| run_live_video_source_harness.py | 6 | 통과 |
| run_location_settings_harness.py | 20 | 통과 |
| run_main_public_search_harness.py | 42 | 통과 |
| run_media_connection_harness.py | 8 | 통과 |
| run_perplexity_http_harness.py | 13 | 통과 |
| run_phone_communication_ui_harness.py | 21 | 통과 |
| run_phone_contact_search_harness.py | 18 | 통과 |
| run_phone_context_bootstrap_harness.py | 17 | 통과 |
| run_phone_context_reader_harness.py | 22 | 통과 |
| run_phone_conversation_audio_harness.py | 33 | 통과 |
| run_phone_location_state_harness.py | 8 | 통과 |
| run_phone_today_schedule_harness.py | 19 | 통과 |
| run_photo_speech_harness.py | 10 | 통과 |
| run_photos_harness.py | 29 | 통과 |
| run_rtmps_harness.py | 28 | 통과 |
| run_rtsp_receiver_harness.py | 9 | 통과 |
| run_search_location_harness.py | 16 | 통과 |
| run_source_page_http_harness.py | 19 | 통과 |
| run_stored_media_driver_harness.py | 41 | 통과 |
| run_support_harness.py | 7 | 통과 |
| run_translation_audio_harness.py | 10 | 통과 |
| run_translation_player_harness.py | 6 | 통과 |
| run_voice_memo_model_harness.py | 25 | 통과 |
| run_weather_harness.py | 36 | 통과 |
| run_weather_prefetch_harness.py | 23 | 통과 |
| run_background_notification_bridge.py | 별도 로그 확인 | 통과 |
| run_core_tests.py | 2534 | 통과 |

## 미해결 정적 검사

- Android UI references match reviewed source snapshot
- Android translation references match reviewed source snapshot
- Android navigation references match reviewed source snapshot
- Gemma image, warm-up and memo runtime exact sources pass 31 isolated mock lifecycle tests with pinned upstream evidence
- Omni protocol and 20 base tools retain prior regression evidence; persistent conversation source connected
- Personalization wire/intent contract: 20 Core cases with exact Android source references
- Personalization settings use existing Android theme and per-device non-syncing Keychain source
- Personalization voice preserves Android references and distinguishes unfinished event/onboarding/live scope
- Event composition wraps phone-flow routing and uses shared app metadata owner; native/onboarding/source-use still unverified
- Prepared search: 18 Core cases, 12 actual App search mocks and current source/reference hashes
- Conversation memory: 23 Core and 3 new voice App cases; exact current source and Android reference hashes
- Weather search fallback: 23 new Core and 4 App cases; source and Android reference hashes current
- Rolling conversation state: 22 Core and 7 new runtime mocks; current sources and Android reference hashes
- Preview review and unchanged Core are current; no native/WSS success claim
- Main glasses input: 23 Core cases, exact SDK factory and Android reference source hashes
- Main voice customer source wiring: SDK factory, output selection and current reviewed source/reference hashes
- Independent initial routing review remains covered by current 56 App and 30 phone adapter mocks
- Response-boundary output promotion: actual App56/phone30, unchanged Core and current review/reference hashes
- Recovered speech: App67 exact-source tests, unchanged Core2164 and reviewed source/reference hashes
- Main startup notice assets exactly match Android originals and reviewed App79/phone31 source hashes
- Completed button upload exact source passes14 mocked clock/send tests with reviewed project/source hashes

이름에 있는 과거 검사 개수는 해당 단계 명칭이며 최신 실행 개수는 위 표와 개별 JSON이 기준입니다. 모든 실패의 세부 근거는 `Verification/local-checks.json`, 최신 배포 차단 조건은 `Verification/release-preflight-windows.json`에 있습니다. 이번 패키지 파일 목록·해시는 `Verification/source-handoff-manifest.json`이 기준이며 기존 `SHA256SUMS.json`은 이전 단계 기록으로 보존했습니다. 프로젝트 리소스 등록 때문에 바뀐 16개 현재 참조 기록도 이전 원본과 차이를 `Verification/release-preparation-review/`에 보관했습니다. Android 기준 해시와 과거 실행 결과는 변경하지 않았습니다.
