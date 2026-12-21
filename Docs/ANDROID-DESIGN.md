# Android 디자인 대응 — 2026-10-06

기준은 `E:/project/workspace/app/src/main`의 현재 고객용 UI입니다. `KeiOneApp.kt`의 실제 라우팅과 `CustomerExperiencePolicy`를 함께 확인했습니다. 파일만 존재하고 현재 경로에서 사용하지 않는 `HomeScreen`과 `DeviceHubScreen`은 화면 기준에서 제외했습니다. Android 원본은 수정하지 않았습니다.

2026-10-07 `MainOmniPanel.kt` 외부 변경을 해시 검사로 감지했습니다. 현재 고객 UI 부분을 다시 검토했으며 전날 명세와 재검토 기록을 모두 보존했습니다. `Verification/android-reference-review-20261007.json`에 범위를 기록했습니다. iOS 카메라는 실제 휴대폰 촬영 경로와 330pt 미리보기/28pt 모서리·다시 촬영 상태를 추가했습니다. 여전히 전체 시각적·기능적 동등 완료를 의미하지 않습니다.

| 영역 | Android 기준 | iOS 반영 |
| --- | --- | --- |
| 색상 | `core/ui/theme/Color.kt`, `Theme.kt` | 배경 #101214, 강조 #FF914D, 보조 #FFB783 및 surface/text/outline 값, 고정 dark 테마 |
| 홈 | `home/ui/DiscoveryScreen.kt` | TANOCI 헤더, 연결 pill, 146 높이 제품 이미지, 배터리 표시, 2열 카드, 18 여백·10 간격·22 모서리 |
| 홈 메뉴 | `CustomerExperiencePolicy.kt`를 적용한 `homeFeatureCards()` | 통역 → 뚜벅이 길 안내 → 카메라 → 유튜브 라이브 → 찍은 것 → 회의 기록 |
| 하단 탭 | `AppDestination.primaryEntries`, `KeiOneApp.kt` | 홈 → AI 대화 → 설정, 80 높이, 주황색 선택·회색 비선택, 투명 선택 배경 |
| AI 대화 | `ai/remote/MainOmniPanel.kt` | 제목·부제·더보기, 마이크 아이콘과 빈 화면 문구, 아래 상태·위치·대화 시작 버튼 |
| 설정 | 고객용 `SettingsScreen.kt`, `CustomerSettingsSection.kt`, `DesignSystem.kt` | 설정 제목, 동일한 6개 섹션과 요약 문구, 기본 접힘·열기/접기, 20 가로 여백 |

## 이미지와 아이콘

- `tanoci_glasses_front.webp` 원본을 같은 크기 1400×469 RGBA PNG로 변환했습니다. 디코딩한 픽셀 전체 일치를 검사했습니다. 새로 그린 제품 사진이 아닙니다.
- 홈·하단 탭·AI·통역·뒤로가기·첫 사용 안내·회의의 32개 아이콘은 Android 프로젝트 Gradle 캐시에 있는 AndroidX Compose Material 1.7.8의 `classes.jar`에서 PathBuilder 좌표를 추출해 SwiftUI Path로 옮겼습니다. 상대 좌표와 반사 곡선을 절대 좌표로 변환했습니다. SF Symbols 대체 아이콘을 사용하지 않습니다.
- `Verification/android-design-reference.json`에 참조 파일 SHA-256, 이미지 원본/변환 해시, 아이콘 원 좌표, 생성 파일 해시를 기록했습니다. Android 화면 전체를 캡처한 증거는 아닙니다.
- 아이콘의 Apache-2.0 고지는 `THIRD-PARTY-NOTICES.txt`, 라이선스 전문은 `LICENSES/Apache-2.0.txt`에 있습니다. TANOCI 이미지의 권리는 원 권리자에게 있습니다.

## 구현 차이와 미검증 범위

- 기본 화면 및 여섯 기능 화면을 소스 기준으로 구성했습니다. iOS 실행 화면의 픽셀 일치를 확인한 상태가 아닙니다. 시스템 글꼴, 한글 줄바꿈, baseline, safe area, 터치 피드백과 글자 크기 확대는 Mac/iPhone에서 비교해야 합니다.
- 0.4.0에서 홈 6개 메뉴가 각각의 화면을 엽니다. 통역 준비의 언어 배치, 길 안내 입력/이동 수단, 카메라 선택/질문, 라이브 보호 방식/입력, 3열 갤러리, 회의 종류/목록/상세 구조를 대응했습니다. 실제 음성·촬영·송출 등 미연결 동작은 준비 중 안내를 표시합니다.
- 갤러리는 현재 폰에서 선택한 앱 사본을 표시하므로 Android의 ‘안경에서 가져온 일반 사진과 영상’ 대신 ‘앱에 저장한 사진’으로 표기합니다. 저장한 사진이 있을 때만 홈의 최근 장면이 나타납니다. 카메라에는 실제로 구현한 로컬 글자 읽기 버튼을 추가했습니다.
- 0.5.0 AI 화면은 휴대폰 입력 부제, 음성 전송 안내와 자막을 연결했습니다. 기본 빌드는 iOS broker 설정 안내를 표시하며, 설정된 빌드는 서버 준비와 휴대폰 오디오 시작 결과로 상태를 표시하도록 작성했습니다. BLE 연결을 음성 연결로 표시하지 않습니다. 위치 버튼은 아직 준비 중 안내입니다. 실제 통화와 화면 렌더링은 미검증입니다.
- 설정에서 안경 연결 섹션에는 기존 iOS 실제 SDK 제어 UI를 연결했습니다. SDK의 페어링 해제를 일반 연결 종료로 사용할 수 없어 `앱에서 안경 사용 중지` 문구를 유지합니다. 미구현 설정은 준비 중 상태로 안내합니다.
- 개인정보 안내는 현재 iOS가 실제로 하는 작업만 설명합니다. Android의 이미 작동하는 백그라운드 음성·촬영·정보 전송 안내를 그대로 표시하지 않습니다.
- Android 전용 Google Play 링크·배터리 예외 설정은 표시하지 않습니다. iOS 앱 권한 관리는 시스템 설정을 엽니다. 개발용 체험은 Debug의 앱 정보 내부에만 있습니다.

## Mac에서 남은 화면 비교

2026-10-07 회의 화면에 원본 Groups/KeyboardVoice/Delete 도형, #30241D 회의 카드, 날짜별 묶음·키워드 제목, 목록/삭제 버튼과 요약/전체 음성인식 카드 구성을 반영했습니다. 전체 원문은 구간 파일을 읽어 누락 없이 표시합니다. Android에 없는 고객용 원음 재생 버튼은 추가하지 않았습니다. 원본 보관 체크박스가 있는 동의창과 녹음 시간/후보 카드도 반영했습니다. Omni 회의는 원본처럼 후보를 자동 생성하지 않습니다. 다른 기록 필터와 실제 화면 간격·글꼴 비교는 남아 있습니다. `MEETING-INTEGRATION.md`와 참조 해시에 범위를 기록했습니다.

1. 고객용 Android 빌드와 iPhone Simulator의 동일한 논리 화면 크기에서 홈·AI 대화·접힌 설정을 캡처합니다.
2. 이미지 크기, 색상, 아이콘, 카드 순서·줄바꿈, 탭 위치·높이, 설정 버튼 높이를 비교합니다.
3. 작은 화면·가로 화면·큰 글자에서 잘림과 스크롤을 확인합니다.
4. 안경 연결 후 배터리와 음성 미연결 상태를 각각 확인합니다. BLE 연결만으로 음성 연결 완료를 표시하면 안 됩니다.

2026-10-07 정책 재확인: 타임머신 촬영 조작부는 `CustomerExperiencePolicy.timeMachine=false`로 카메라에서 숨김입니다. 독립 갤러리의 기존 타임머신 컷 섹션은 조건 없이 남아 있습니다. 두 경로를 구분하며 숨겨진 촬영 조작부를 iOS 고객 화면에 새로 노출하지 않습니다. 참조 해시는 `Verification/timemachine-reference.json`에 보관했습니다.

2026-10-07 기록 화면의 사진/음성 메모 선택 카드와 공용 FeaturePanel에 Android SoftSurface.keiRaised의 24 모서리·20 blur·8 offset·양방향 그림자 색상을 소스 반영했습니다. 아이콘 배지는 원본의 48 크기 원형이며 사진 색상은 KeiAccent 계열입니다. SwiftUI와 Android blur의 실제 픽셀 결과는 아직 비교하지 않았습니다.
