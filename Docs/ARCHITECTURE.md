# 앱 구조 — 0.6.0

전체 화면과 상태의 소유권을 먼저 구성하고, 기능별 서비스 구현과 실기기 검증을 순서대로 연결합니다. Android 고객용 화면을 기준으로 하며 이 문서는 완성 기능 목록이 아닙니다.

## 코드 경계

| 위치 | 책임 |
| --- | --- |
| `App/TanosiApp.swift` | 앱 수명, 한 번 생성하는 AppModel/FeatureWorkspace/LiveVoiceConversation, 백그라운드 중지 |
| `App/RootView.swift` | Android 기준 홈·AI·설정과 영구 하단 탭 |
| `App/Features/FeatureNavigation.swift` | 여섯 기능 화면 연결과 뒤로가기 |
| `App/Features/FeatureWorkspace.swift` | 탭 간 상태, 설정 저장, 저장소·사진 작업 조합, 취소·오래된 결과 차단 |
| `App/Features/{Translation,Navigation,Camera,Live,Gallery,Records}` | 각 기능 화면. 화면 생성만으로 촬영·녹음·네트워크를 시작하지 않음 |
| `App/DesignSystem/FeatureComponents.swift`, `AndroidTheme.swift`, `AndroidIcons.swift` | 공통 화면·카드·선택 요소, Android 팔레트와 도형 |
| `App/AppModel.swift`, `VendorGlassesDriver.swift` | 기존 기기 연결의 단일 소유자. SDK delegate, 검색, 정보 조회, Debug 체험 |
| `App/Platform/LocalPhotoProcessor.swift` | iOS 사진 선택 파일 처리, ImageIO 정규화, Vision OCR |
| `App/Platform/PhoneCamera.swift`, `Sources/TanosiCore/CameraController.swift` | 카메라 권한·미리보기·촬영·직렬 큐, 취소 세대, 물리 중지 완료 후 lease 반환 |
| `App/Services/AIAccessBroker.swift`, `LiveVoiceConversation.swift` | 명시적 서버 설정, HTTP 임시 인증, WebSocket/큐/취소 수명과 자막 |
| `App/Platform/PhoneConversationAudio.swift` | 휴대폰 마이크 권한, PCM 변환, 제한된 입력/재생, 오디오 중단 |
| `Sources/TanosiCore/OmniProtocol.swift` | 준비 순서, 응답 식별, 음성/자막 검증과 전송 FIFO |
| `Sources/TanosiCore/KakaoPlaces.swift`, `App/Services/KakaoPlaceSearch.swift` | 검색 동의 epoch·요청 인코딩·결과 검증, 고정 gateway HTTP·크기/취소 제한 |
| `App/Services/MeetingRecorderModel.swift`, `SilentMeetingClient.swift`, `App/Platform/PhoneMeetingAudio.swift` | 명시적 회의 수음·조용한 분석·최종 요약·복구 수명 |
| `Sources/TanosiCore/MeetingJournal.swift`, `MeetingProtocol.swift`, `MeetingRecordPolicy.swift` | 구간 원음/결과 저장, 회의 전용 응답 계약, Android 제목/날짜 규칙 |
| `Sources/TanosiCore/AppFeatures.swift` | 타입이 정해진 화면 경로·선택 설정, 공용 자원 소유권 |
| `Sources/TanosiCore/FeatureServices.swift` | 텍스트 읽기·장소 검색·사진 답변·안경 수입 서비스 경계, 외부 지도 URL 생성 |
| `Sources/TanosiCore/LocalLibrary.swift`, `LibraryModels.swift` | 앱 소유 사진/글자/회의 기록 저장소와 플랫폼 독립 형식·검증. UIKit·SDK에 의존하지 않음 |
| `LiveTranslateProtocol.swift`, `App/Services/LiveTranslationSocket.swift` | 전용 통역 프로토콜과 소켓 수명. 고객 흐름·물리 경로 연결은 진행 중 |
| `TranslationSourceAdmission`, `TranslationLanguageGate`, `TranslationPlaybackEchoGuard`, `TranslationKoreanSpeechGate` | 원문 승인·언어/에코·한국어 출력 검토. 물리 재생/실제 callback을 연결할 상위 소유자 필요 |
| `TranslationOutputQueue.swift` | 방향+응답 ID의 공용 FIFO, 물리 스피커 계약, 실제 release 대기. 실기기 경로 검증과 상위 고객 흐름 연결은 후속 |
| `App/Platform/TranslationAudioSession.swift`, `TranslationPCMPlayer.swift` | 공용 AVAudioEngine·내장 마이크·A2DP/폰 경로 확인·발화별 PCM 재생/완료. 실제 안경 신원 확인 및 상위 흐름은 미연결 |
| 기존 Core 계약 파일 | 자격 증명·동의·도구 실행·음성 세션·BLE 상태 관문 |

`FeatureWorkspace`는 `LibraryRepository`, `TextRecognizing`, `PlaceSearching`을 주입받습니다. 앱의 기본 조합은 로컬 저장소·Vision OCR·동의된 Kakao 장소 검색입니다. 미연결 서비스는 테스트/대체 주입용으로 남았습니다. 더미 결과를 실제 검색 성공으로 표시하지 않습니다. 휴대폰 AI는 별도 `LiveVoiceConversation`이 소유합니다. iOS broker 매핑 기본값은 미설정이며 준비 응답과 실제 오디오 시작 전에 활성 상태를 표시하지 않습니다. 통역 프로토콜/소켓은 작성했으나 고객 버튼·두 음성 경로 연결은 남았습니다. 송출은 아직 미연결입니다.

## 상태와 수명

- 화면 경로와 홈 메뉴를 `AppFeature`에서 함께 정의합니다. 상세 화면에서도 하단 홈 탭 선택이 유지됩니다.
- 언어 등 비민감 선택값은 버전이 있는 UserDefaults 키에 저장합니다. 질문·목적지 초안은 메모리에만 둡니다. 얼굴 보호 선택 저장은 실제 얼굴 보호가 실행됐다는 의미가 아닙니다.
- 탭 이동으로 작업 모델이 재생성되지 않습니다. 사진 작업은 완료/실패/취소를 구분하며, 이전 세대 결과는 화면 상태를 바꾸지 못합니다.
- 백그라운드에서 기기 접근과 사진 작업을 중지합니다. 이미 시작한 저장소의 atomic commit은 완료될 수 있고 다음 활성화 때 다시 읽습니다. Vision의 동기 작업은 작업 경계에서 취소를 확인합니다. 즉시 CPU 작업 중단을 보장하지 않습니다.
- AI 탭 이탈/백그라운드/종료 시 음성 소유자가 HTTP·WebSocket 작업과 오디오를 함께 정리합니다. 이전 세대 callback을 차단하고 자동으로 재시작하지 않습니다. 음성 파일은 저장하지 않으며 자막은 메모리에서만 관리합니다.
- `ActivityCoordinator`는 여러 자원 획득을 한 번에 판단하고, 이전 lease 해제가 새 소유권을 제거하지 못하게 합니다. OCR·휴대폰 카메라·AI 마이크/스피커·회의에 같은 인스턴스를 주입했습니다. 회의는 수음과 조용한 녹음을 보호하기 위해 마이크와 스피커를 함께 예약합니다. 통역/송출과 안경 어댑터에도 같은 관문을 적용해야 합니다.

## 저장소

앱 sandbox의 `Application Support/Tanosi/Library`에 `library-v1.json`과 UUID 이름의 JPEG 사본을 저장합니다. index에서 파일 경로를 직접 받지 않습니다. JPEG 사본의 SHA-256으로 중복을 확인하고, 읽을 때 바이트 수와 해시를 확인합니다. Swift actor가 저장소 작업을 직렬화하며 iOS 쓰기에는 complete file protection을 사용합니다.

선택 파일은 최대 20MB·4천만 픽셀을 허용하고 앱용 JPEG는 긴 변 2048px로 줄입니다. 방향을 보정하고 EXIF/GPS 원본 메타데이터를 복사하지 않습니다. 사용자의 사진 앱 원본은 수정·삭제하지 않습니다. 손상되거나 지원하지 않는 schema는 원본 index를 보존하고 오류를 표시합니다. index 최대 8MB, 사진·회의 기록 각 1,000개, OCR 50,000자 제한이 있습니다.

가져오기는 새 사본을 먼저 저장하고 index commit이 실패하면 새 사본만 정리합니다. 삭제는 앱 소유 사진을 제거한 뒤 index를 갱신합니다. index 갱신 실패 시 남은 행은 재시도로 제거할 수 있습니다. 프로세스 강제 종료 중 생긴 미참조 파일을 자동 복구·정리하는 기능은 아직 없습니다.

회의 원음은 `Application Support/Tanosi/Meetings`에 구간별 저장합니다. 분석 결과 atomic 저장 뒤 보관 설정을 적용하고, 실패 구간은 남겨 명시적 복구만 허용합니다. 제목/날짜 표시는 로컬 결정 규칙이며 최종 요약과 LibraryRecord 저장 후 완료 표시합니다. `MEETING-INTEGRATION.md`에 한계와 실제 검증 범위가 있습니다.

## 현재 외부 연결

화면을 여는 것만으로 서버에 요청하지 않습니다. iOS broker 매핑을 확인해 설정한 빌드에서 대화 시작과 마이크 허용 후 HTTPS 인증·싱가포르 WSS 음성 전송을 수행하는 코드를 작성했습니다. 2026-10-07 Python 합성 인증 probe 2회는 HTTP 403으로 실패했고 앱 자체 실행 검증은 없습니다. 기본 빌드는 설정 관문에서 중단합니다. 상세 계약·제한·검증은 `VOICE-INTEGRATION.md`, 최신 진행은 `PARITY-WORKLOG.md`를 따릅니다.

카카오맵 직접 찾기는 사용자가 버튼을 눌렀을 때 검색어를 고정 HTTPS 검색 URL에 인코딩해 시스템으로 넘깁니다. 외부 화면 열기를 실제 길 안내 시작이나 도착으로 취급하지 않습니다. 자체 서버 경로·GPS 수집은 아직 없습니다. AI provider key나 송출 키를 앱 설정에 저장하지 않습니다.

## 플랫폼 API 참고

- [Apple FileRepresentation](https://developer.apple.com/documentation/coretransferable/filerepresentation/init(importedcontenttype:shouldattempttoopeninplace:importing:)): 시스템이 전달한 파일의 유효 기간 안에 데이터를 읽습니다. 원본을 직접 여는 옵션은 사용하지 않습니다.
- [Apple PhotosPickerItem](https://developer.apple.com/documentation/photosui/photospickeritem): 사용자가 선택한 항목의 전송 경계입니다.
- [Apple VNRecognizeTextRequest](https://developer.apple.com/documentation/vision/vnrecognizetextrequest): 런타임 지원 언어를 확인해 한국어/영어 우선순위와 자동 언어 감지를 설정합니다. 기기별 인식 품질은 미검증입니다.

## 첫 안내와 Photos 저장

`FirstUseGate`는 기기 내 완료 표시를 읽고 안내를 종료한 뒤에만 앱 host를 생성합니다. 첫 안내용 팔레트와 아이콘은 Android 원본 기준이며 안내를 보는 것만으로 권한/연결을 시작하지 않습니다.

`PhotoExportCoordinator`는 화면의 취소와 실제 Photos 트랜잭션 완료를 분리합니다. `PhonePhotoLibrary`의 추가 전용 권한/실제 완료 callback 뒤 receipt를 저장하며, 중복 확인 결과를 현재 사진 존재의 보장으로 표시하지 않습니다. Photos 작업 중에는 새 쓰기를 차단합니다. 메모리 receipt는 앱 재실행 후 유지되지 않으며 자동 재시도/백그라운드 업로드는 하지 않습니다.

## 양방향 통역 소유자

`Sources/TanosiCore/LiveTranslationSession.swift`가 두 `TranslationConnection`, 하나의 `TranslationAudioIO`와 `TranslationGlassesInput`을 소유합니다. `TranslationRouter`는 소켓 세대별 원문/출력 식별, 언어/에코/한국어 승인과 공용 FIFO를 조합합니다. App의 기존 소켓·오디오 어댑터가 계약을 구현하고, 입력 tap을 닫은 뒤에도 종료 tail 출력은 유지합니다. 실제 SDK 입력 및 고객 화면 생성은 후속입니다.
