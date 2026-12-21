# 목적지에서 경로 미리 보기까지

Android `NavigationController`, `KakaoRouteClient/Codec`, `NavigationLocationAccess/Policy`, `NavigationScreen`을 읽고 iOS의 목적지 검색 다음 단계를 연결했습니다. 참조 파일과 읽은 범위의 해시는 `Verification/android-navigation-reference-20261007.json`에 있습니다.

## 연결된 동작

검색 결과의 **경로 미리 보기** → 별도 위치 전송 동의 → iOS 사용 중 위치 권한/정확한 위치 확인 → 최근 위치 → 고정 타노시 Kakao gateway → 도보/대중교통 경로 카드입니다. 화면을 여는 것만으로 권한을 요청하거나 좌표를 수집하지 않습니다. 이전 검색어 전송 동의를 좌표 전송 동의로 자동 확대하지 않습니다. 두 동의는 별도 key와 세대로 저장됩니다.

`NavigationLocation`은 요청마다 새 CLLocationManager를 사용하며 권한 대기는 최대 60초, 정확한 위치 확인은 최대 12초입니다. 최근 120초 이내·오차 0 초과 100m 이하·유한 WGS84 좌표만 받고 (0,0)은 거부합니다. 잘못된 새 위치가 유효한 이전 후보를 가리지 않도록 후보를 먼저 걸러서 최신값을 고릅니다. 좌표를 디스크에 기록하지 않으며, 취소/완료 후 delegate·위치 업데이트·기한을 정리합니다. 정확한 위치가 거절되면 설정 안내를 표시합니다.

Apple의 [사용 중 위치 권한](https://developer.apple.com/documentation/corelocation/cllocationmanager/requestwheninuseauthorization())과 [권한 변경 callback](https://developer.apple.com/documentation/corelocation/cllocationmanagerdelegate/locationmanagerdidchangeauthorization(_:)) 계약을 참고했습니다. `NSLocationWhenInUseUsageDescription`만 추가했고 항상 위치/background 권한은 요청하지 않습니다. CLLocation의 timestamp는 wall-clock 기반이므로 Android의 monotonic timestamp와 동일하다고 주장하지 않습니다. 실제 permission callback·정확도·설정 왕복은 iPhone 검증 전입니다.

## 경로와 전송

[카카오 공식 경로 계약](https://developers.kakao.com/docs/ko/kakaomap/rest-api)과 Android를 기준으로 walk/publictraffic, x=경도/y=위도, WGS84, 도보 BROAD_FIRST를 그대로 사용합니다. 서버가 발급한 실제 경로만 표시하며 순서·안내문·버스/지하철·정류장·환승·예상 요금을 유지합니다. 대중교통 대안은 제공 순서의 처음 세 개입니다. 라이브 도착 예측이나 음성 안내 시작으로 표시하지 않습니다.

`KakaoNavigationTransport`는 검색과 경로에 재사용하되 각 client가 다른 동의 관문을 가집니다. 고정 HTTPS gateway에 POST하며 로컬 Kakao key, 다른 host, redirect, 자동 재시도, cookie/cache를 사용하지 않습니다. 요청/응답 단계마다 동의 세대와 취소를 검사합니다. 본문 2MiB·경로 100개·표시 대안 3개·구간 512개·공유 좌표 50,000개 상한을 적용합니다. 오류는 고정 enum/message로만 전달합니다.

Boolean을 거리·좌표의 0/1로 읽지 않고 잘못된 숫자·좌표·안내문·교통 종류를 거부합니다. 좌표 없는 이동 구간을 임의로 잇지 않습니다. 0m 종점의 명시된 점만 유지하며, 도보 안내를 시작할 수 있는 경로 형상인지 여부는 후속 geometry/engine 검사에서 판단해야 합니다. landing URL은 HTTPS map.kakao.com의 /link/만 허용하고 자격 정보/query/fragment는 거부합니다.

`NavigationRoutePlanner`는 한 명시적 요청의 위치와 경로를 같은 세대로 묶습니다. 목적지 입력·이동 방식 변경, 새로운 검색, 뒤로/다른 화면, 동의 철회, background에서 취소합니다. 취소를 무시한 이전 위치나 서버 응답도 새 UI에 표시하지 않습니다. 경로 조회 실패가 기억한 도시나 만들어 낸 출발점으로 대체되지 않습니다.

## 검증과 다음 작업

계약/codec/위치 정책 13개와 실제 Core planner의 모의 포트 통합 6개를 추가했습니다. 정확한 gateway body, 좌표 순서·문자 인코딩, 제공 순서·종점, 숫자/크기/URL 오류, 동의/위치/응답 경합을 검사합니다. 실제 XCTest 실행 수와 소스 일치는 `Verification/windows-core-tests.json`을 기준으로 합니다.

Apple 타입 검사·CoreLocation 동작·HTTP 경로 응답·SwiftUI 렌더는 아직 미검증입니다. 사용자의 현재 위치를 도구로 읽거나 외부로 보내지 않았습니다. 경로 카드는 Android 문구/순서를 반영했지만 도보 지도 개요·현재 위치 추적·재경로·안경 음성·대화 인계·background 지속 및 실제 화면 비교는 남았습니다. **현재 경로 미리 보기가 완성된 보행 안내 기능을 대신하는 최종 상태는 아닙니다.**

보행 후속: `WalkingGeometryPolicy`와 `WalkingGuidanceEngine`·발화 정책을 Core로 옮기고 `WalkingRouteOverview`를 도보 미리 보기에 연결했습니다. 실제 지속 GPS/TTS 안내 연결은 아직이며 `WALKING-GUIDANCE.md`를 참고합니다.

전경 안내 연결 후속: 시작/중지/반복/음소거와 지속 CoreLocation·한국어 AVSpeechSynthesizer를 소스에 연결했습니다. 새 안내는 새 출발 위치/경로를 받고 이전 출력 정리가 끝난 뒤 시작합니다. 실행 검증과 background·실제 지도 동등성은 아직이며 현재 범위는 `WALKING-GUIDANCE.md`에 있습니다.
