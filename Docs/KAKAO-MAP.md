# 카카오 배경 지도 연결

Android `KakaoStaticMapPolicy`, `KakaoStaticMapClient`, `KakaoWalkingMap`, `WebSearchSettingsStore`를 기준으로 도보 미리 보기와 보행 진행 카드에 지도 이미지 요청을 연결했습니다. 소스 연결이며 실제 카카오 응답·Apple 빌드·Keychain·이미지 렌더는 아직 미검증입니다. 운영 키나 Android 저장 키를 복사하지 않았고 지도 실서버 요청은 실행하지 않았습니다.

## 요청과 화면

공급자 REST 정적 지도는 `https://dapi.kakao.com/v2/maps/staticmap`의 GET 요청입니다. Android와 같은 800×560 PNG, scale 1, WGS84, level 1~15, BOTTOM_RIGHT 로고와 출발·도착지 마커를 보냅니다. 키는 Authorization 헤더에만 들어갑니다. 최초 범위는 실제 요청 출발지·목적지·경로 좌표의 범위로 계산하고, 날짜 변경선 부근에서는 경도를 풀어서 반대편 대륙으로 중심이 튀지 않게 합니다. 추정 줌은 이미지 픽셀 투영으로 사용하지 않습니다.

지도는 전체 이미지를 fit으로 표시하여 로고를 자르거나 덮지 않습니다. 실제 도로/건물 배경에 임의 경로선·현재 위치 점을 그리지 않습니다. 이 표시들은 Android처럼 별도의 북쪽 기준 경로 개요에 남깁니다. 확대·축소·전체·도착지·출발지·내 위치 중심·재시도 버튼을 연결했습니다. GPS 표본 수신만으로 지도 요청이나 중심을 바꾸지 않습니다. 현재 위치 중심 버튼을 눌렀을 때만 해당 좌표로 요청합니다. 같은 안내의 미리 보기/진행 카드 지도가 동시에 중복 요청되지 않게 했습니다.

화면이 보이고 scene이 active인 동안만 요청합니다. 연속 조작은 250ms로 합치고, 새 범위·화면 이탈·background 전환은 이전 작업을 취소합니다. 비협조적인 늦은 응답도 이전 revision이면 표시하지 않습니다. 새 경로/안내에는 새 map model identity를 사용하며, 기존 지도 상태가 다른 목적지에 재사용되지 않습니다.

## 이미지와 키

응답은 image/png와 최대 4MiB로 제한하고 PNG 시그니처/IHDR/800×560 크기를 먼저 검사합니다. 그 뒤 ImageIO로 실제 단일 이미지를 즉시 디코드한 후 전달합니다. Core의 헤더 검사 테스트는 PNG 전체 디코드 성공을 의미하지 않습니다. URLSession은 ephemeral·쿠키/디스크 캐시/credential storage 비사용·redirect 금지·요청 6초/리소스 8초 기한이며 앱 수준 자동 재시도는 하지 않습니다. 오류에 URL·좌표·키·서버 본문을 붙이지 않습니다.

Android와 같이 지도에는 별도의 로컬 카카오 REST 키가 필요합니다. iOS는 `KakaoMapSettings`가 Keychain generic password의 전용 service/account로 보관하고, WhenUnlockedThisDeviceOnly·동기화 꺼짐을 사용합니다. 새 키 저장/삭제는 revision을 바꾸며 기존 요청의 응답을 인정하지 않습니다. UI에는 키 자체를 읽어 내보내지 않습니다. DEBUG 설정의 ‘개발용 카카오 지도 연결’에서 저장·삭제할 수 있고 SecureField 입력은 처리/화면 종료 후 비웁니다. Release에 키 입력 UI나 키가 번들로 포함된다고 가정하지 않습니다. 배포 환경의 지도 키 제공 방식은 아직 정해야 합니다. 키가 없으면 실제 지도를 흉내 내지 않고 설정 오류를 표시합니다. 경로 중계 동의를 지도용 키로 대체하거나 서버가 이미지 중계를 지원한다고 가정하지 않습니다.

## 검사와 남은 확인

18개 Core 테스트는 URL 파라미터/마커·좌표 순서, 레벨/마커 상한, 극단 줌 입력, 수동 중심 변경, 실제 출발지 범위, 날짜 변경선, 키 입력, PNG 크기/헤더, 숨겨진 지도, 연속 조작, 역순 응답, 화면 이탈, 잘못된 이미지·재시도, 요청 취소 spinner, 전체 보기 복원을 검사합니다. 기존 경로 테스트에는 실제 출발지 보존/취소 시 제거 검증을 보강했습니다. 실제 HTTP 상태·ImageIO·Keychain 잠금/교체/삭제·렌더·출처 로고·기기 회전은 Apple 환경에서 검사해야 합니다. 기준점 주변 조회도 로컬 키를 사용하는 별도 클라이언트로 연결했습니다(`WALKING-GUIDANCE.md`). 보행 안내와 AI 대화 사이 음성 조정 소스도 연결했으며 실제 음향은 미검증입니다(`WALKING-GUIDANCE.md`).

근거: [카카오 정적 지도 REST 문서](https://developers.kakao.com/docs/ko/kakaomap/rest-api#static-map), [Apple Keychain 접근 범위](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly), [ImageIO 즉시 디코드](https://developer.apple.com/documentation/imageio/kcgimagesourceshouldcacheimmediately).
