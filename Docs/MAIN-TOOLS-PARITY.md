# AI 대화 도구 이식 범위 — 2026-10-08

현재 Android MainOmniPanel의 실제 합성 기준은 기본 20개이며, 개인화 동의 lease가 있으면 3개를 더합니다. preview는 0개입니다. 과거 문서의 “18개”는 현재 목록이 아닙니다. MainOmniTools 11개 + ChinaDeviceActionTools 10개 중 구형 연락처 작성기 2개 제외 + phone_action 1개입니다. 참조 파일 해시는 Verification/omni-tools-reference.json에 있습니다.

현재 iOS에는 호출/결과 프로토콜과 기존 동의·중복 방지 기반이 있습니다. navigation_state/stop_navigation/device_location_state와 read_memory의 회의 조회, clarify_device_request/open_feature/open_app_screen/read_today_schedule/save_note/read_recent_notes/create_calendar_event/find_contacts/phone_action/control_glasses/current_location/current_weather/public_search/navigate_place/inspect_view/set_clock를 소스 연결했습니다. read_memory의 일반 대화 저장·복원·조회와 개인화 준비 자료 검색 활용도 소스 연결했습니다. current_weather의 주기 사전 조회도 연결했습니다. 대화 상태 요약 생성·보관은 연결했습니다. 전체 로컬 음성 소비 경로·개인 문맥 추출은 남았습니다. 개인화 3개 도구는 현재 동의가 검증된 세션에만 조건부로 연결했습니다. 23개 모두 실제 iOS/provider 동작 검증은 남았습니다. 수동 화면에서 가능한 기능을 음성 도구 연결 완료로 세지 않습니다.

| 분류 | Android 선언 | iOS에 필요한 연결 |
| --- | --- | --- |
| 검색 | public_search | 확정 발화/공개 입력·국내 주변 카카오 장소/식당·일반 웹/텍스트 연구·Corpus/GitHub 제공자와 도구 등록 연결. 출처 펼침 UI·검색/날씨 근거 누락 음성 보류/한 번 재조회 연결. 검색 위치 대역 10개·제공자 조합 12개·새 음성 보호 Core 8개. 해외 Google/Naver·시장 전용·원문 보강·저장 선호·이전 장소 사실·실제 서비스/Apple/UI 검증은 남음 |
| 모호한 기기 요청 | clarify_device_request | 원문 의도에 따른 앱 작성 되묻기 연결. 촬영·시계 실행과 분리; 의도/인수/도구 검사 18개 |
| 기억 | read_memory | 최근 회의 최대 5개 및 일반 대화 최근 네 쌍/이전 주제 조회 연결. 완료·재생 종료된 대화의 저장·시작 시 복원·재연결 참고 자료 연결(Core 23개, 음성 App 추가 3개). 실제 Apple/음성/WSS 및 전체 개인 문맥 추출 남음 |
| 시각 | inspect_view | 원문 의도·SDK 새 AI 사진·ImageIO 정규화·독립 분석·대화 답변 소스 연결. Core 추가 31개, driver 대역 32개·분석 흐름 대역 14개. Apple/ImageIO/서버/실기기/음성 검증 남음 |
| 위치 권한 상태 | device_location_state | 실제 권한·서비스·정확도 조회 소스 연결, 좌표 미조회. 모의 검사 8개, 네이티브 검증 남음 |
| 현재 위치/날씨 | current_location, current_weather | current_location 명시적 원문·권한·신선한 위치·지역 변환 연결(Core 20개, 어댑터 대역 16개). current_weather 현재/도시/날짜·짧은 후속 질문·HTTP/캐시 연결(Core 80개, 대역 28개). 웹 대체·주기 사전 조회는 미연결. 실제 Apple GPS/지명 변환/provider 검증 남음 |
| 길 안내 | navigate_place, navigation_state, stop_navigation | 현재 세션·5분 이내 검색 ID, 실제 좌표·신선한 위치·보행 경로·대화 유지 시작/상태/종료 소스 연결. Core 20개·제어기/위치 대역 14개 추가. 실제 Apple/GPS/서버/안내 음향 검증 남음 |
| 기능 화면 | open_feature | 통역·카메라·길 안내 준비 화면 요청 연결. 완료 답변·재생·오디오 해제 후 이동; Core 검사 15개, 실제 화면 검증 남음 |
| 일정 | read_today_schedule, create_calendar_event | read_today_schedule 권한·20초 전송 확인·최대 10개 조회·결과 음성 검증 연결. Core 15개/어댑터 모의 10개 통과. create_calendar_event 입력 검증·확인·단일 저장 연결(Core 16개, 생성 모의 9개 추가). 두 기능의 네이티브 실행 검증 남음 |
| 연락처/통신 | find_contacts, phone_action | find_contacts의 확인·이름/종류·세션 임시 참조 연결(Core 15개, Contacts 모의 13개). phone_action 다중 발화 Core 29개와 확인/준비 경계 18개 통과. 연락처 재검사 App 소스 포함 Contacts 모의 총 18개. App 합성·OS 인계 소스와 잘못된 도구 차단 연결(Core 추가 8개, UIKit/MessageUI 모의 21개). 누락 도구 한 번 재요청·자막/음성 보류·잘못된 도구 사전 차단 추가(Core 23개). 실제 OS/오디오/provider 및 늦은 ASR 검증 남음 |
| 메모 | save_note, read_recent_notes | 메모 사용자/관계/근거 저장·정규화 보강·확인·최근 5개 조회 연결. Core 22개 통과. 실제 AES-GCM/Keychain/잠금·provider 검증과 전체 개인 문맥 그래프 남음 |
| 안경 | control_glasses | Core 원문/확인/연결 세대 24개 + 매체 정책/기기 기한 25개, 실제 driver 대역 32개 통과(저장 16개·AI 사진 16개). App·SDK·저장 설정 readback·사용권 연결. 필수 도구 결과 확인·누락 한 번 재요청 연결(공용 추가 Core 19개). 실제 기기/파일/녹화 및 전역 잠금 UI 남음 |
| 시계 | set_clock | iOS 26 AlarmKit 원문 일치·확인·단일 예약·정확한 ID/시간 readback·확장 및 설정 관리 소스 연결. Core 16개·실제 어댑터 대역 21개. 이전 OS 미지원, Apple/위젯/실제 울림 미검증 |
| 앱 화면 | open_app_screen | 공용 20초 확인 화면과 7개 준비 화면 요청 연결. 답변·재생·오디오 해제 후 이동; Core 18개, 네이티브 UI 검증 남음 |
| 개인화 | read_personalization, remember_interest, prepare_personalized_sources | 현재 동의·status/profile/실제 worker 재검증 후 조건부 등록, 명시적 관심 저장·자료 준비 결과·철회 시 음성 중단 소스 연결. 개인화 대화 Core 16개·제어기 Core 28개·음성 App 대역 9개·HTTP 13개. 기능/검색 분야 기록 추가 Core 18개 연결. 준비 자료 보조 검색·1.5초 worker 문맥 Core 18개/검색 App 대역 12개 연결. Apple/실서버 검증 남음 |

공통 선행 조건은 정확한 완료 원문과 발화/응답 대응, 중복 실행 방지, 실행 전 사용자 의도·권한 재검사, 세션 취소 후 늦은 결과 폐기, 전체 결과 묶음 전달, 실제 결과와 음성 설명의 일치입니다. 도구 선언이나 모델 호출만으로 동작 성공을 표시하지 않습니다. iOS 운영 broker 매핑과 실제 서버 연결도 별도 미완료입니다.

기기 결과 음성 검증: open_app_screen 및 단일 실패 도구 결과를 보류하고 앱 message와 최종 음성 자막이 일치할 때만 재생하도록 연결했습니다. 불일치·중단 시 폐기하며 작업을 재실행하지 않습니다. Core 21개 검사를 추가했습니다. 실제 음향·서버·iPhone 재생은 미검증입니다.

카카오 음식 이유/그룹별 후기 수집: Core 23개 및 실제 웹/블로그 client 연결 fixture 통과. 현재 국내 대화 경로는 Kakao-only이며 고객 public_search 연결은 미완료. Verification/restaurant-food-evidence-reference.json 참조.

현재/오늘 날씨 제공자 실패의 지역 웹 검색 보완은 연결했습니다(Core 23개, App 추가 4개). 50초 도구 제한, 위치 실패 제외, 출처 기반 답변과 기존 안내문 음성 검증의 구분을 적용했습니다. 주기 사전 조회도 연결했으며 실제 서비스/iPhone 검증은 남았습니다.

날씨 OS 사전 조회와 기존 위치 재사용, 동일 캐시의 충돌 방지를 연결했습니다(Core 추가 16개, App 모의 23개). 실제 iOS 예약 실행과 라이브 제공자 동작은 별도 검증 대상입니다.

대화 상태 요약의 4초 예약·120자 보관·24시간 유효성 및 E2B 전용 요청별 취소를 연결했습니다(Core 추가22개, Gemma 어댑터 추가7개). Android처럼 온라인 대화 프롬프트에는 새 요약을 임의로 넣지 않습니다.

미리보기 대화의 도구 목록을 Android처럼 비웠습니다. 권한 대기 전 모드 고정·재시작·일반 도구 유지 검사를 포함해 실제 대화 제어기 모의 19개가 통과했습니다.

메인 대화용 안경 입력 소유자·SDK 생성 경로·A2DP 출력 재생기를 구현했습니다(Core 추가23개, 출력 App 모의13개). 메인 화면·소켓·버튼에서 사용하는 연결은 다음 작업이며 실제 기기 검증은 남습니다.

메인 안경 대화의 SDK 입력·A2DP 출력·출력 선택 화면·사진 작업 중 입력 인계/복귀를 연결했습니다. 실제 App 소켓 루프를 실행한 대화 모의40개, 출력13개, SDK드라이버32개를 통과했습니다. 브로커 승인·Apple 빌드·실기기/화면 검증은 남아 있으며 최종본은 아닙니다. 현재 범위는 `Docs/MAIN-CONVERSATION-AUDIO.md`를 참고하세요.

휴대폰 입력과 안경 A2DP 출력을 시작 시 독립적으로 선택하는 경로를 연결했습니다(App 모의48개, 새 휴대폰 오디오 어댑터 모의21개). 실행 중 다음 응답에서 출력 승격, 버튼/백그라운드 및 실기기 검증은 남습니다. 최신 범위: `Docs/MAIN-CONVERSATION-AUDIO.md`.

새 안경 출력은 다음 답변 시작에 확인·전환하고, 기존 폰 입력과 자원 소유권을 유지하도록 연결했습니다(App 모의56개, 오디오/라우터30개). 시작 안내음·버튼 발화·백그라운드 및 실기기 검증은 남습니다. 최신 범위는 `Docs/MAIN-CONVERSATION-AUDIO.md`입니다.

재연결 후 새 연결의 실제 PCM 전송·새 발화 확인을 연결했습니다(App 모의67개). 시작 안내음·버튼·백그라운드 및 실기기 검증은 남습니다. 최신 범위: `Docs/MAIN-CONVERSATION-AUDIO.md`.

안경 대화 시작 안내음을 원본 자산으로 연결하고 입력 전 재생·해제·250ms 대기를 검증했습니다(App 모의79개, 폰 오디오31개). 버튼·백그라운드·실기기 검증은 남습니다. 최신 범위: `Docs/MAIN-CONVERSATION-AUDIO.md`.

완료 버튼 발화의 대화 세션 연결을 추가하고 대화 검사89개·전송부14개를 통과했습니다. SDK 물리 버튼 수집은 미완료입니다. `Docs/MAIN-BUTTON-INPUT.md`에 범위를 기록했습니다.
