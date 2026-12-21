# 개인정보 배포 점검 — 2026-10-10

`App/PrivacyInfo.xcprivacy`는 이번에 확인한 앱 자체 API 사용 이유만 선언합니다. 개인정보 수집이 없다는 선언, SDK 인증, App Store 승인 완료를 의미하지 않습니다. 앱 및 TanosiCore가 사용하고 시계 확장에는 해당 호출이 없습니다. 두 앱 타깃의 Copy Bundle Resources에 포함했습니다.

| 분류 / 이유 | 코드 근거와 범위 |
| --- | --- |
| UserDefaults / CA92.1 | AppModel, FeatureWorkspace, 음량·날씨·모델·통역 설정 등 앱 자체 키 읽기/저장. 다른 앱 설정이나 MDM을 읽는 코드 없음 |
| SystemBootTime / 35F9.1 | 음성 재생 대기, 타임아웃, 경과 시간, 속도, 프레임 만료 판단. WebSocket heartbeat의 시각은 내부 상태 계산에 사용 |
| SystemBootTime / 8FFB.1 | LiveRTMPSPublisher의 AVAudioTime hostTime 및 영상 샘플 시각 구성. 종속 SDK가 이를 외부로 어떤 형태로 직렬화하는지는 실제 패키지/네트워크 검토 필요 |
| FileTimestamp / C617.1 | 앱 내부 임시 미디어, 모델, 로컬 기록 파일의 크기·속성 검사. 외부 문서 선택으로 임의 파일을 검사하는 범위는 선언하지 않음 |
| DiskSpace / E174.1 | MeetingJournal의 녹음 시작/진행/저장 공간 검사. 공간 부족 시 녹음·저장을 중단하는 동작 |

사용 이유의 정의는 [Apple required-reason API 목록](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)을 기준으로 했습니다. 기능이나 데이터 흐름이 바뀌면 다시 검토해야 합니다.

## 배포 전에 남은 확인

- `Podfile`의 AFNetworking 4.0.1은 [Apple의 필수 개인정보 선언 SDK 목록](https://developer.apple.com/support/third-party-SDK-requirements/)에 해당합니다. upstream 4.0.1에는 매니페스트가 없어 `Vendor/PrivacyManifests/AFNetworking/PrivacyInfo.xcprivacy`를 별도로 관리하고 CocoaPods의 AFNetworking framework 리소스로 포함합니다. AFNetworking 4.0.1 소스에서 수집/추적 코드 및 Required Reason API 사용을 검토했으며, 업로드 요청에 사용자가 전달한 파일의 파일 크기를 읽는 동작만 확인했습니다. 매니페스트는 이를 기록해 수집/추적 및 Required Reason API 선언을 비워 두었습니다. Pods 재생성 후 프레임워크 리소스 등록을 사전 검사하고, 최종 아카이브의 `AFNetworking.framework/PrivacyInfo.xcprivacy`와 Organizer Privacy Report를 확인해야 합니다. 앱 매니페스트를 SDK 선언인 것처럼 복사하지 않습니다.
- SwiftProtobuf 및 Swift Package 종속성도 실제 설치 버전의 선언과 Xcode의 Privacy Report를 확인해야 합니다. 파일 존재만으로 유효한 내용이나 최종 번들 포함을 보증하지 않습니다.
- AI 대화·사진·통역·지도·검색·회의 기능의 실제 서비스 전송, 보관, 삭제, 처리자 관계를 확인한 뒤 App Store Connect의 개인정보 응답과 정책 URL을 작성해야 합니다. 수집/추적이 없다고 임의 입력하지 않습니다.
- MZEncryptSDK, openssl, 앱 암호화 기능이 있으므로 수출 규정 답변을 단순히 생략하지 않습니다. `ITSAppUsesNonExemptEncryption`을 근거 없이 NO로 추가하지 않았습니다. [Apple 암호화 문서 판정 안내](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation)를 따라 실제 용도에 맞게 처리합니다.
- Xcode Organizer의 Privacy Report 생성과 Validate App은 미실행입니다. 현재 Windows 검사는 plist 구조 및 리소스 등록만 확인합니다.
