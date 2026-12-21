# 통역 고객 화면과 출력 선택

Android `translation/ui/TranslationSetupScreen.kt`, `TranslationScreen.kt`의 고객 경로를 대조했습니다. iOS의 시작 버튼은 이제 placeholder 안내 대신 `LiveTranslationModel` → `LiveTranslationRun` → `LiveTranslationSession` → 두 `LiveTranslationSocket`, `TranslationAudioSession`, `GlassesTranslationCapture`를 생성합니다. 현재 배포 설정의 broker 승인/version 값은 비활성이어서 서버 사용 설정 안내에서 멈춥니다. UI 연결은 실제 서비스 동작 확인을 뜻하지 않습니다.

## 화면 대응

- 준비 화면: 12개 언어, 대만 중국어 안내, Alibaba 음성 전송 고지, 소리 스위치, 하단 고정 방향 카드와 64pt 진입 버튼입니다.
- 통역 화면: 상대 언어와 한국어 두 영역, 기본 180도 마주보기, 내 말은 밝은 색/상대 말은 주황색, 화자별 원문·번역, 확정 전 원문, 한국어 번역 스위치, 음소거·지우기와 76pt 시작/중지 버튼입니다.
- 위쪽 영역은 최신 내용을 따라가며 아래쪽은 기존 내용 근처를 읽는 동안 자동 스크롤을 제한합니다. Android의 240 여유값을 iOS 좌표 단위로 대응했습니다. 실제 기기 스크롤·회전·큰 글꼴·키보드·작은 화면 배치는 렌더 검증 전입니다.
- ‘사진찍어 해석’은 마지막 통역과 출력 해제를 기다린 뒤 기존 카메라 화면으로 이동합니다. 사진 AI 답변은 별도 미완료 항목입니다.

## iOS 출력 확인

BLE ID와 오디오 출력 UID는 서로 다른 체계입니다. [Apple port description](https://developer.apple.com/documentation/avfaudio/avaudiosessionportdescription)은 현재 오디오 경로의 각 포트와 시스템 UID를 설명합니다. 표시 이름만으로 안경이라고 판정하지 않습니다.

시작을 누르면 공용 자원을 확보하고 녹음 tap 없이 playback session을 열어 [AVRoutePickerView](https://developer.apple.com/documentation/avkit/avroutepickerview)를 제공합니다. 실제 `currentRoute`가 단일 Bluetooth A2DP 출력일 때 이름을 보여 주고 ‘이 기기가 안경이에요’ 확인을 받습니다. OS picker의 Bluetooth 노출 여부와 해당 기기/OS에서의 선택 동작은 실기기 검증이 남아 있습니다.

`TranslationOutputConfirmation`은 화면에 표시된 후보 ID·BLE 기기·정확한 오디오 UID를 함께 확인합니다. 경로가 사라졌다 돌아와도 새 후보가 필요하며, 다른 기기나 오래된 버튼으로 통과하지 못합니다. 한 번 소비한 확인은 RAM에서도 폐기합니다. 이 결과는 사용자의 귀속 확인이며 제조사/OS가 BLE와 A2DP를 동일 기기로 증명했다는 의미는 아닙니다.

출력 준비용 session을 정리한 뒤 통역 session이 내장 마이크와 확인한 A2DP UID를 다시 검사합니다. 두 경로 전환 사이에 실제 출력이 달라지면 다른 장치에 재생하지 않고 실패합니다. 실제 양방향 라우팅·재생 지연은 확인하지 않았습니다.

## 취소와 수명

화면 이탈·언어 준비로 돌아가기·체험 모드·BLE 기기 변경은 통역을 중단합니다. 마이크 권한이나 연결 준비가 뒤늦게 끝나도 폐기한 UI 세대의 상태를 다시 적용하지 않습니다. 정상 중지는 Core의 종료 tail을 기다리고, 연결/마무리 중 재차 누르면 즉시 취소로 전환합니다. background에서는 통역 stop을 기다린 뒤 SDK 연결 controller를 suspend하며 빠른 foreground 복귀가 늦은 background 정리로 덮이지 않게 합니다.

현재 background 진입 시 통역을 멈춥니다. Android의 지속 동작과 같다고 주장하지 않습니다. OS의 background 시간 종료, 잠금, 중단 callback, startup 안내 음성은 원본 PCM으로 연결했으며 실제 재생 시험은 남습니다. 자동 재연결은 소스에 연결했으며 `TRANSLATION-RECOVERY.md`에 검사와 차이를 기록했습니다. 하드웨어 버튼 발화와 장시간 수음은 후속 구현·기기 시험 대상입니다. SDK private decoder 완료 receipt와 stop 시 파일 정리는 여전히 미해결입니다.

## 검증

출력 확인 Core 8개를 추가해 Windows Swift 전체 346개를 실행했습니다. 작성된 테스트는 357개이며 Apple CryptoKit 11개는 미실행입니다. 동일 코드 해시와 로그를 기록했습니다. App 36개 파일의 device/simulator 조건 구문 파싱만 통과했으며 **Apple 타입 검사·링크, SwiftUI 렌더, OS picker, 실제 네트워크·음성·안경 실행은 미검증**입니다. 새 App view model의 실행을 Core 정책 테스트로 대신했다고 표시하지 않습니다.
