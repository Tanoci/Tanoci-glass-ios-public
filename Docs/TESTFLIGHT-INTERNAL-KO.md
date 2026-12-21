# TANOCI TestFlight 내부 테스트 안내

2026-10-10 기준. 비교 대상 Android는 `1.0.0-test.20261009.live101.play36`입니다. 현재 iOS 소스 버전은 `0.6.0 (6)`이며 숫자 버전이 다른 것 자체가 기능 차이는 아닙니다. 현재 ZIP은 소스 인계용입니다. 서명된 IPA, Xcode archive, TestFlight 업로드 완료본은 없습니다.

## 1. 먼저 준비할 것

- Apple Developer Program에 가입된 계정과 App Store Connect 접근 권한.
- Mac과 정식 Xcode. 현재 업로드 기준은 Xcode 26 이상 및 iOS 26 이상 SDK입니다. 앱 최소 지원 버전은 iOS 17이고 알람·타이머 확장은 iOS 26입니다. Xcode 26.4 계열을 사용할 Mac의 지원 macOS는 Apple 호환표에서 확인합니다. [업로드 요구사항](https://developer.apple.com/news/upcoming-requirements/), [Xcode 시스템 요구사항](https://developer.apple.com/xcode/system-requirements)
- 실제 소유한 앱 Bundle ID, Apple Team ID, 앱 아이콘 1024×1024 PNG. `com.example.tanosi.dev`는 임시값이므로 배포에 사용하지 않습니다.
- 안경 기능 검증용 iPhone과 대상 안경. 화면만 설치해서 확인하는 시험과 음성·블루투스 전체 시험을 구분합니다.

현재 미확정 사항은 서명 계정/식별자, 아이콘, SDK 개인정보 선언, iOS broker 매핑입니다. Mac 빌드 및 SDK 실기기 연결도 검증되지 않았습니다. 따라서 이 문서는 준비를 마친 뒤의 실행 절차이며, 지금 즉시 업로드할 수 있다는 뜻이 아닙니다.

## 2. Mac에서 소스와 서명 설정

ZIP을 Mac의 쓰기 가능한 폴더에 풀고 `TanosiIOS` 폴더에서 Terminal을 엽니다. Python 3와 Ruby/Bundler가 필요합니다. 폴더 경로에 공백이 있으면 따옴표를 사용합니다.

처음 설치한 Xcode는 먼저 한 번 열어 라이선스와 추가 구성요소 설치를 마칩니다. Xcode의 Settings → Components에서 필요한 iOS 플랫폼을 설치합니다. 여러 Xcode가 있다면 아래 경로를 실제 설치 위치로 바꾸고 선택합니다. `xcodebuild -version`과 `xcrun` 출력에서 선택한 버전을 확인합니다.

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
```

```bash
cd "/실제/압축을/푼/경로/TanosiIOS"
cp Config/Local.xcconfig.example Config/Local.xcconfig
open -e Config/Local.xcconfig
```

`REPLACE_WITH_REGISTERED_BUNDLE_ID`를 등록한 앱 식별자로, `REPLACE_WITH_APPLE_TEAM_ID`를 실제 Team ID로 바꿉니다. `MARKETING_VERSION`은 예를 들어 `0.6.0`이며 `CURRENT_PROJECT_VERSION`은 업로드마다 증가시킵니다. 이미 빌드 6을 올렸다면 다음은 7로 올립니다. Android의 긴 버전명을 iOS 버전 필드에 넣지 않습니다.

`Local.xcconfig`는 Git 제외 파일입니다. Apple 인증서·암호·API 키를 코드나 ZIP에 넣지 않습니다. broker의 `NO / 0`은 서버의 iOS 매핑이 실제 준비되기 전까지 유지합니다. 이를 YES로 바꾸는 것만으로 AI 연결이 준비되지는 않습니다.

Xcode의 Settings → Accounts에 Apple 계정을 추가합니다. 앱 타깃과 `TanosiClockWidget` 타깃 모두 Signing & Capabilities에서 같은 Team을 선택합니다. 앱은 등록한 Bundle ID를, 확장은 그 뒤에 `.widget`이 붙은 ID를 사용합니다. 자동 서명을 사용할 경우 계정이 두 App ID와 프로파일을 만들거나 사용할 권한이 있어야 합니다. 앱의 Hotspot Configuration 및 Access Wi-Fi Information entitlement가 프로파일과 맞는지도 확인합니다.

## 3. 아이콘·종속성·기본 빌드

Xcode에서 `App/Assets.xcassets`에 `AppIcon`이라는 iOS App Icon 세트를 추가하고 승인된 1024×1024 이미지를 넣습니다. 투명도 없이 준비하며, 각 크기는 Xcode의 Single Size 설정으로 생성할 수 있습니다. 임의 이미지를 브랜드 최종 아이콘으로 대신 넣지 않았습니다. [Apple 아이콘 설정](https://developer.apple.com/documentation/xcode/configuring-your-app-icon)

프로젝트 파일은 이미 생성되어 있습니다. 소스를 추가해서 재생성할 일이 생긴 경우에만 `python3 Scripts/generate_project.py`를 **pod install 전에** 실행합니다. pod install 뒤 재생성하면 CocoaPods의 프로젝트 수정을 지우므로 다시 pod install해야 합니다.

```bash
bash Scripts/verify-macos.sh
bash Scripts/prepare-device-macos.sh
open Tanosi.xcworkspace
```

첫 명령은 Core 시험과 시뮬레이터 앱 빌드, 둘째는 CocoaPods 설치와 서명 없는 기기용 빌드입니다. 실패하면 이후 업로드로 넘어가지 않고 로그를 해결합니다. `Verification/ios-build.log`, `Verification/ios-developer-build.log`, `Verification/device-build.log`에 결과가 남습니다. 현재 이 명령들은 Mac에서 실행되지 않았습니다.

실기기/배포는 **Tanosi.xcworkspace → Tanosi scheme**을 선택합니다. 이 스킴은 안경 SDK가 포함된 iPhone 앱을 실행합니다. `TanosiSimulator`는 SDK를 사용할 수 없는 시뮬레이터 검증용입니다. iPhone을 연결하고 Developer Mode를 켠 뒤 실행해 기본 동작을 확인합니다.

`Docs/PRIVACY-RELEASE-AUDIT.md`의 SDK 선언 누락을 해소한 다음 아래 사전 검사를 실행합니다.

```bash
python3 Scripts/release_preflight.py --require-macos --output Verification/release-preflight-mac.json
```

PASS는 구성 검사 통과만 의미합니다. 서명, 앱 실행, Apple 업로드 승인까지 보장하지 않습니다. AFNetworking 매니페스트는 소스 검토 후 CocoaPods framework 리소스로 포함하며, 최종 아카이브의 포함 여부는 별도로 확인합니다.

## 4. App Store Connect에 앱 만들기

App Store Connect → Apps → `+` → New App에서 iOS, 앱 이름, 기본 언어, 등록한 Bundle ID, 내부 관리용 SKU, 사용자 접근 범위를 입력합니다. 기존 앱 레코드가 있으면 같은 Bundle ID의 레코드를 사용합니다. 새 앱 생성은 Account Holder/Admin/App Manager 권한이 필요하고 최신 계약 동의는 Account Holder가 처리합니다. [새 앱 등록](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)

SKU는 고객에게 보이지 않는 관리값입니다. Bundle ID와 Xcode 설정이 정확히 같아야 빌드가 그 앱에 연결됩니다. 이름 중복이나 계약 문제는 여기에서 해결합니다.

## 5. Archive 생성 및 업로드

Xcode에서 `Tanosi` scheme, 일반 iOS 기기 대상(Any iOS Device/Generic iOS Device)을 선택한 뒤 Product → Archive를 실행합니다. 시뮬레이터 대상으로는 배포 Archive를 만들지 않습니다. Archive action은 Release 구성입니다. 기존 `TanosiDevice` 스킴이나 준비된 스크립트도 동일한 기기용 타깃을 사용합니다.

```bash
bash Scripts/archive-testflight-macos.sh
```

결과는 `.build/TestFlight/<실행시각-프로세스번호>/Tanosi.xcarchive`입니다. 스크립트는 계정 입력, 자동 업로드, 테스터 초대를 하지 않습니다. 성공한 Archive가 실제로 있을 때 Finder에서 열거나 Xcode Window → Organizer → Archives에서 선택합니다.

Organizer에서 Validate App을 실행하고 오류를 해결합니다. 이어 Distribute App → **TestFlight Internal Only**를 선택하여 내부 테스트용으로 올립니다. Xcode 버전에 따라 후속 화면 표기가 달라질 수 있습니다. 내부 전용으로 올린 빌드는 외부 TestFlight 또는 App Store 공개 심사용으로 사용할 수 없습니다. 그 용도가 필요하면 일반 App Store Connect 배포 방식으로 새 빌드를 올립니다. [Xcode 배포 안내](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases)

업로드 후 App Store Connect에서 빌드 처리가 끝날 때까지 기다립니다. 처리 중에는 그룹에 추가할 빌드가 바로 보이지 않을 수 있습니다. 실패 알림을 받으면 처리 오류를 해결하고 빌드 번호를 높여 다시 Archive/업로드합니다. 업로드 권한은 Account Holder/Admin/App Manager/Developer가 사용할 수 있습니다. [빌드 업로드](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds)

`Missing Compliance`가 보이면 빌드의 Manage에서 실제 암호화 사용에 맞게 답합니다. 이 프로젝트는 암호화 SDK도 사용하므로 무조건 “아니오”로 답하지 않습니다. 필요 문서가 있다면 승인까지 진행합니다. [수출 규정 문서 판정](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation)

## 6. 내부 테스터 등록과 빌드 배정

내부 테스터는 일반 이메일 초대만 받는 외부 사용자가 아니라 **해당 앱에 접근 가능한 App Store Connect 사용자**입니다. 최대 100명이며 Account Holder/Admin/App Manager/Developer/Marketing 역할이 대상입니다. 본인 계정만으로도 내부 시험을 시작할 수 있습니다. 내부 시험에는 외부 테스트용 Beta App Review 단계가 적용되지 않지만 업로드 처리·규정 확인은 필요합니다. [내부 테스터 추가](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers)

1. 다른 팀원을 추가한다면 Users and Access → People → `+`에서 이름, 이메일, 필요한 역할과 앱 접근 범위를 지정하고 초대합니다. 상대가 먼저 계정 초대를 수락해야 합니다. 계정 초대는 3일 후 만료되므로 만료되면 재초대합니다. [사용자 관리](https://developer.apple.com/help/app-store-connect/manage-your-team/add-and-edit-users/)
2. Apps → TANOCI 앱 → TestFlight → Internal Testing 옆 `+`에서 예를 들어 `TANOCI 내부검증` 그룹을 만듭니다.
3. Add Testers에서 본인 또는 팀원을 선택합니다. 계정이 안 보이면 역할, 앱 접근 범위, 초대 수락 상태를 확인합니다.
4. Add Builds에서 처리 완료된 버전을 선택합니다. What to Test에는 비교 기준, 확인할 항목, 알려진 제한을 적고 추가합니다. 초기 검증에서는 자동 배포보다 수동으로 시험할 빌드를 지정하는 편이 결과 추적에 편리합니다.
5. 내부용 그룹을 사용합니다. 불특정 다수에게 배포하는 공개 링크는 이 절차에 필요하지 않습니다.

What to Test 예시:

```text
Android 기준: 1.0.0-test.20261009.live101.play36
iOS 버전/빌드: 실제 업로드 번호 기입
시험: 홈/대화/설정 화면, 권한 허용·거부, 안경 연결·재연결,
음성·통역, 촬영·갤러리·회의 기록, 길 안내, 라이브, 백그라운드 복귀.
알려진 제한: RELEASE-VERIFICATION-20261010.md의 현재 미완료 항목 참고.
broker 미준비 빌드라면 실제 AI 대화는 시험 불가라고 명시.
문제 보고: 기종, iOS, 안경 펌웨어, 버전/빌드, 재현 순서, 화면 캡처.
```

## 7. iPhone에 설치하고 문제 보고하기

iPhone의 App Store에서 Apple TestFlight 앱을 설치합니다. 초대 이메일 링크를 iPhone에서 열고 수락 → 설치합니다. 계정 초대와 TestFlight 앱 설치 초대는 서로 다른 단계입니다. TestFlight의 앱 화면에서 실제 빌드 번호를 확인한 뒤 시험합니다.

동일한 Android 시나리오를 같은 계정/안경 상태에서 실행하고, 첫 설치·권한 거부·재허용·재실행·백그라운드·통신 단절을 함께 확인합니다. 상세 시험표는 `Docs/DEVICE-ACCEPTANCE-PLAY36.md`에 있습니다. 결함은 TestFlight의 Send Beta Feedback 또는 스크린샷 피드백으로 보냅니다. 대화 내용·연락처 등 개인 내용은 가립니다. 빌드는 업로드 뒤 최대 90일간 시험할 수 있습니다. [TestFlight 개요](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)

개발 쪽에서는 App Store Connect → 앱 → TestFlight → Feedback의 Screenshots 또는 Crashes에서 보고를 확인합니다. 버전·빌드·기종·OS로 필터링하고 상세 화면의 다운로드 버튼으로 로그와 피드백 ZIP을 보관합니다. 다음 빌드에서는 같은 재현 순서로 수정 여부를 확인합니다. [피드백 확인 방법](https://developer.apple.com/help/app-store-connect/test-a-beta-version/view-tester-feedback/)

## 8. 자주 막히는 지점

| 증상 | 확인할 내용 |
| --- | --- |
| Archive 메뉴가 안 됨 | Tanosi scheme과 실제 기기용 대상을 선택했는지 |
| framework/module 오류 | .xcodeproj 대신 .xcworkspace인지, pod install 성공 여부와 지정한 SDK 파일 존재 |
| Signing/Provisioning 오류 | Team, 앱/확장 Bundle ID, 유료 멤버십, 인증서 및 entitlement와 프로파일 일치 |
| 아이콘/개인정보 manifest 오류 | 실제 AppIcon 등록, SDK 공급자 선언, Xcode Privacy Report 및 Validate 결과 |
| 빌드가 안 보임 | 업로드 처리 상태, 같은 Bundle ID인지, 사용자의 앱 접근권한 |
| Missing Compliance | 실제 암호화 답변 및 요구 문서 처리 |
| 테스터가 목록에 없음 | App Store Connect 사용자 등록·초대 수락·허용 역할·앱 접근권한 |
| 앱은 열리지만 AI 연결 불가 | iOS broker 매핑/서버 설정. TestFlight 설치 성공과 서비스 준비는 별개 |
| 기존 Android와 화면/기능이 다름 | 미완료 목록과 재현 절차를 기록. 현재 동일성 판정은 미통과 |
