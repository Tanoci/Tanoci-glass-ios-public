# 실제 안경 연결 구현

## 코드와 완료 판정

- `VendorGlassesDriver`는 제조사 `CRPSmartGlassesSDK.sharedInstance`를 한 곳에서 소유한다. delegate는 강하게 보관하고 실제 SDK API 이름을 사용한다. 원본 데모의 미정의 `webSocketManager` 참조는 가져오지 않았다.
- `scan(10,...)`의 결과를 peripheral UUID로 중복 제거하고 RSSI순으로 보여준다. `MGlasses` 문자열에만 의존하지 않는다. 이름 없는 기기와 빈 배열, 최대 64개 결과를 처리한다.
- 현재 검색에서 발견한 UUID만 연결하며 연결 중 중복 요청을 차단한다. `connect()` 반환만으로 성공 처리하지 않고 `didState` 및 actual `CBPeripheral.state`를 확인한다.
- Bluetooth 권한/전원은 별도 읽기 전용 CBCentralManager로 관찰한다. 이 monitor는 검색/연결에 사용하지 않는다. SDK 초기 권한 이벤트와 재진입 상태를 구분하기 위한 것이다.
- 사용자가 조회를 누르면 battery → JL firmware → QZ firmware를 순차로 요청한다. 12초 제한, request ID/기기 ID/lifecycle 세대 및 실제 link 상태 검증 후 표시한다. 응답이 없으면 성공으로 채우지 않는다.
- 앱 사용 중지/백그라운드에서는 scan/query ticket을 폐기한다. `remove()`, `clearPairInfo()`, `reset()`, OTA는 사용하지 않는다. 실제 Bluetooth 연결을 끊었다고 표시하지 않는다.
- 복귀한 연결은 cached ready 표시를 재사용하지 않고 actual link와 fresh battery callback으로 준비 상태를 확인한다. 5초 내 callback이 없으면 미확정 상태로 남겨 사용자가 다시 확인할 수 있다.
- Bluetooth 권한창으로 scene이 일시 inactive가 될 때는 검색을 취소하지 않는다. background에서만 suspend한다.
- 음성/통역/사진 delegate는 protocol 적합성 때문에 구현했지만 payload를 저장·로그·전송하지 않는다. 실제 음성/미디어의 지원 완료로 표시하지 않는다.

## 빌드 타깃

| 타깃 | 플랫폼 | 제조사 SDK | 의존성 |
|---|---|---|---|
| Tanosi | iOS / Simulator | 링크 없음, unavailable adapter + fake 체험 | 로컬 TanosiCore |
| TanosiDevice | iPhoneOS | 7개 framework 링크, 동적 2개만 임베드 | TanosiCore + SwiftProtobuf 1.29.0 + AFNetworking 4.0.1 |

`TANOSI_VENDOR_SDK && !targetEnvironment(simulator)` 조건에서만 실제 SDK 코드를 컴파일한다. 기기 빌드에서 SDK import가 실패하면 가짜 성공으로 전환하지 않고 컴파일 오류로 드러난다. CocoaPods 설정은 제공 데모의 고정 dependency 버전을 따른다.

archive hash 검증 후 framework만 가져왔다. 바이너리의 bytes는 보존하고 중복 nested JLLogHelper와 vendor 서명 폴더만 제외했다. 앱 빌드 때 최상위 동적 framework를 Xcode가 서명한다. 제조사 demo 전체, 사용자 데이터 및 OTA 이미지는 앱에 들어가지 않는다.

Mach-O/archive 검사 결과 CRPSmartGlasses와 SpeexKit만 동적이며, 나머지 5개는 정적 archive다. 원본 demo의 6개 임베드 설정을 복제하지 않고 실제 바이너리 종류에 맞춰 수정했다. SpeexKit의 두 arm64 계열 slice는 iOS용으로 확인했다.

## 추가 회귀 시험

기기 관련 12개 테스트 함수: Bluetooth 준비 전 검색/중복 금지, 권한 거절, scan 중복/세대 차단, 발견된 기기만 연결 및 callback 대기, suspend 후 late callback 차단, 올바른 기기/요청 receipt만 표시, disconnect 중 늦은 정보 차단, 잘못된 배터리 거부, 연결 timeout 후 재시도 금지, 조회 timeout 후 late 정보 차단, simulator unavailable, Bluetooth OFF 후 late connected 거부. 0.6.0 현재 전체 작성 111개 중 Windows에서 100개가 통과했습니다. 이 12개 기기 상태 테스트도 포함됩니다. Apple 저장소 테스트 11개와 실제 제조사 SDK/iPhone 실행은 미검증입니다. `CORE-VERIFICATION.md`를 참조합니다.

## 남은 검증 및 구현

1. Mac에서 pod install, 기기용 빌드 및 SDK import/link/서명 확인. iPhone Bluetooth 허용/거절/전원OFF 및 foreground resume 시험.
2. M08E 실제 광고 이름·firmware·배터리 callback 및 타임아웃 확인. SDK delegate 호출 스레드와 current peripheral 업데이트 순서도 검증.
3. 페어링을 보존하는 제조사 disconnect/cancel-connect 지원 확인. 현재는 앱 접근을 중지할 뿐 실제 연결 종료를 보장하지 않는다.
4. 실제 PCM 포맷과 Qwen 입력/출력 경로, broker 버전 매핑 확정 후 음성 연결.
5. 별도 동의·출처/실행 영수증을 포함한 검색·개인화·미디어·통역 구현.

현재 산출물은 **실제 SDK를 참조하는 연결 코드 및 빌드 구성**이다. Windows 구문·정적 검사는 iOS 빌드/실기기 성공 증거가 아니다.

구성 참고: [CocoaPods Podfile](https://guides.cocoapods.org/syntax/podfile), [Apple Core Bluetooth](https://developer.apple.com/documentation/CoreBluetooth).
