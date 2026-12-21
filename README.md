# TANOCI — 안경 너머, 새로운 일상

<p align="center">
  <img src="Docs/images/readme/tanoci-header.png" alt="TANOCI AI GLASSES 헤더 이미지" width="100%" />
</p>

<p align="center">
  <strong>보고, 듣고, 기록하는 순간을 TANOCI와 함께하세요.</strong>
</p>

<p align="center">
  <a href="https://apps.apple.com/kr/app/tanoci/id6821277244">
    <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="App Store에서 TANOCI 다운로드" height="40" />
  </a>
</p>

TANOCI는 AI 안경과 iPhone을 연결해 실시간 통역, AI 대화, 보행 길안내와 일상 기록을 한곳에서 이용하는 iOS 앱입니다.

## TANOCI 1.3.8 업데이트

### 안경 사진·영상을 백그라운드에서도 끝까지

- 가져오는 중에 다른 앱으로 가거나 화면을 잠가도 끊기지 않고 끝까지 받습니다.
- 잠금화면과 다이나믹 아일랜드에서 원형 진행 바로 현황을 보고, 다 받으면 알림을 눌러 바로 사진을 봅니다.

### 화면 밖에서도 계속되는 타임머신

- 다른 화면이나 다른 앱으로 가도, 화면을 잠가도 타임머신이 계속 보관합니다.
- 잠금화면과 다이나믹 아일랜드에서 상태를 보고 바로 촬영합니다.

### 잠금화면에서 보는 통역

- 통역 내용을 잠금화면과 다이나믹 아일랜드에서 보고 문장을 넘기거나 바로 종료합니다.
- 상대 언어가 23개로 늘었고, 통역 기록을 PDF로 공유합니다.

### 더 안정적인 AI 대화와 안경 연결

- 안경 연결이 잠깐 흔들려도 대화를 이어 가고, 오류 창 대신 할 일을 알려 줍니다.
- 데이터·소리·마이크가 모두 연결됐을 때만 "연결됨"으로 표시합니다.

이전 버전의 변경 내용은 아래 [버전 업데이트 기록](#버전-업데이트-기록)에서 볼 수 있습니다.

## 미리보기

<p align="center">
  <img src="Docs/images/readme/tanoci-preview-02.jpg" alt="AI 안경 연결 및 배터리 상태" width="30%" />
  <img src="Docs/images/readme/tanoci-preview-03.jpg" alt="실시간 통역 화면" width="30%" />
  <img src="Docs/images/readme/tanoci-preview-04.jpg" alt="AI 대화 화면" width="30%" />
</p>
<p align="center">
  <img src="Docs/images/readme/tanoci-preview-05.jpg" alt="보행 길안내 지도" width="30%" />
  <img src="Docs/images/readme/tanoci-preview-06.jpg" alt="사진과 영상 갤러리" width="30%" />
  <img src="Docs/images/readme/tanoci-preview-07.jpg" alt="회의 기록과 AI 요약" width="30%" />
</p>

## 주요 기능

### 1. AI 안경 연결

M08I 안경을 연결하고 연결 상태, 배터리와 오디오 출력을 확인합니다. 안경의 카메라와 마이크로 앱 기능을 사용할 수 있습니다.

### 2. 실시간 통역

상대방의 말을 번역해 화면에서 확인하고, 필요하면 번역 음성을 재생합니다. 대화 방향과 언어를 선택할 수 있습니다. 휴대폰 카메라로 찍은 사진 속 글자도 번역합니다.

### 3. AI 대화

음성이나 텍스트로 질문하고 답변을 확인합니다. 공개 정보 검색, 출처 표시, 사진을 활용한 질문 등 대화 흐름을 지원합니다. 대화 상태는 잠금화면과 다이나믹 아일랜드에서도 확인할 수 있습니다. 안경 설명서의 음성 명령에 바로 반응하고, 내 Claude·ChatGPT를 연결해 그 앱에서 TANOCI 기능을 쓸 수도 있습니다.

### 4. 보행 길안내

장소를 검색하고 지도에서 목적지와 경로를 확인합니다. 위치 권한과 전송 동의를 거쳐 보행 안내를 시작할 수 있습니다.

### 5. 갤러리

안경으로 남긴 사진과 영상을 살펴보고 iPhone에 저장하거나 공유합니다. 추억 앨범을 만들어 영상으로 재생하고 공유할 수 있습니다.

### 6. 회의 기록

회의 음성을 기록하고 전사와 요약으로 주요 내용을 다시 확인합니다.

## 기술 스택

| 영역 | 사용 기술 |
| --- | --- |
| iOS UI | SwiftUI, UIKit, WebKit, ActivityKit(Live Activity) |
| 앱 로직 | Swift, `TanosiCore` Swift Package |
| 안경·기기 | CRPSmartGlasses SDK, AVFoundation, Core Location |
| AI 음성·대화 | Qwen 실시간 음성 인식·통역, Claude 대화 판단, Chirp 3 HD 음성 합성 |
| 지도·장소 | Kakao 지도, 장소 검색 및 경로 API |
| 인증·데이터 | Firebase Authentication, Firestore, Storage, Functions |

## 아키텍처

```mermaid
flowchart LR
    Glasses["M08I AI 안경"] -->|카메라·마이크·연결 상태| Platform["iOS 플랫폼 어댑터"]
    Phone["iPhone 사용자"] -->|입력·화면| Views["SwiftUI 기능 화면"]
    Platform --> Workspace["FeatureWorkspace"]
    Views --> Workspace
    Workspace <--> Core["TanosiCore<br/>상태·정책·계약"]
    Workspace <--> Services["앱 서비스"]
    Services -->|음성 인식·통역| Qwen["Qwen 실시간 모델"]
    Services -->|대화 판단·도구| Claude["Claude"]
    Services -->|인증·동기화| Firebase["Firebase"]
    Services -->|장소·경로| Kakao["Kakao"]
    Services -->|음성 출력| Chirp["Chirp 3 HD"]
    Workspace -->|사진·기록| Library["기기 내 보관함"]
```

화면은 사용자 입력과 상태 표시를 담당하고, `FeatureWorkspace`가 기능 흐름을 조정합니다. `TanosiCore`는 플랫폼과 분리된 상태·정책·서비스 계약을 담으며, `App/Services`와 `App/Platform`이 외부 서비스와 기기 기능을 연결합니다.

### 프로젝트 구조

```text
App/
├── Features/       # 통역·길안내·갤러리·기록 등 기능 화면
├── Services/       # AI, 인증, 지도, 데이터 서비스 연결
├── Platform/       # 안경, 오디오, 카메라 등 iOS 연동
└── DesignSystem/   # 공통 UI 요소
Sources/TanosiCore/ # 플랫폼 독립 로직과 서비스 계약
ClockWidget/        # 시계 위젯
Docs/               # 개발·기기 연동 문서
Verification/       # 기능별 검증 자료와 하네스
```

## 개발 환경

- macOS와 Xcode, 연결된 iPhone
- `Tanosi.xcworkspace`와 `TanosiDevice` 스킴
- 프로젝트에 맞는 서명 팀, Firebase 구성 및 지도 설정

저장소를 클론한 뒤 `Config/Local.xcconfig.example`을 참고해 Git에서 제외되는 `Config/Local.xcconfig`에 개발 환경 값을 설정합니다. 의존성을 준비한 후 Xcode에서 `Tanosi.xcworkspace`를 열고 기기를 선택합니다. 기기용 준비 스크립트와 세부 절차는 [기기 연동 문서](Docs/DEVICE-INTEGRATION.md)를 참고하세요. 인증 정보와 서비스 키는 저장소에 추가하지 않습니다.

## 버전 업데이트 기록

이전 버전에서 달라진 점은 [버전 업데이트 기록](Docs/releases/README.md)에서 볼 수 있습니다.

- [1.3.8](Docs/releases/1.3.8.md) · 백그라운드 사진·영상 가져오기, 타임머신·통역 라이브 액티비티, 통역 23개 언어, 권한 안내 화면
- [1.3.7](Docs/releases/1.3.7.md) · AI 대화 라이브 액티비티, Claude 기반 AI 대화, 사진 번역, 안경 왼쪽 버튼
- [1.3.6](Docs/releases/1.3.6.md) · 백그라운드 안경 버튼·호출어, 안경 사진·영상 알림 가져오기
- [1.3.5](Docs/releases/1.3.5.md) · 첫 AI 채팅 가이드, 갤러리 AI 사진 분석, 재설치 후 데이터 복원
- [1.3.4](Docs/releases/1.3.4.md) · Claude·ChatGPT 커넥터 연결, 설명서 음성 명령, 추억 앨범
- [1.3.3](Docs/releases/1.3.3.md) · 해외 보행 길안내, Gmail 질문, 음악 라이브러리, 타임머신 컷
- [1.3.2](Docs/releases/1.3.2.md) · 회의 기록 백그라운드 녹음, Live Activity, 회의록 PDF 공유
- [1.3.1](Docs/releases/1.3.1.md) · 길안내·음성 인식·음성 합성·계정 화면 개선
- [1.3.0](Docs/releases/1.3.0.md) · 회의 기록·음성 메모, 갤러리 개편, 새 앱 아이콘

## 문서와 링크

- [App Store에서 TANOCI 보기](https://apps.apple.com/kr/app/tanoci/id6821277244)
- [권한 및 설정 안내](Docs/PERMISSION-SETTINGS.md)
- [기기 연동](Docs/DEVICE-INTEGRATION.md)
- [개인정보·출시 점검](Docs/PRIVACY-RELEASE-AUDIT.md)
