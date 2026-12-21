# 보행 엔진과 경로 개요

Android `WalkingGuidanceEngine`, `WalkingRouteGeometryPolicy`, `WalkingSpeechSafetyPolicy`, `WalkingFixFreshness`, `WalkingGuidancePanel`의 경로 개요를 iOS Core/SwiftUI로 옮겼습니다. **지속 GPS·한국어 시스템 TTS·고객 안내 시작/중지/음소거/다시 듣기를 소스에 연결했습니다. Apple 타입 검사·실행 검증은 아직입니다.** 경로 미리 보기와 진행 카드에는 실제 경로 개요를 연결했습니다. 카카오 도로/건물 배경 지도도 소스에 연결했습니다. 로컬 지도 키와 실제 렌더 검증 범위는 `KAKAO-MAP.md`를 참고합니다.

## 경로와 진행

도보 구간 1~512개, 전체 좌표 50,000개 이내, 각 이동 구간의 실제 선형, 구간 사이 최대 5m, 전체 실제 길이 5~100,000m, 마지막 점과 목적지 최대 100m 조건을 그대로 검사합니다. 첫 실패 구간과 수치만 담은 진단을 반환합니다. 빈 구간을 새 선으로 잇거나 종점에서 건물 중심까지 가상의 마지막 구간을 추가하지 않습니다.

GPS는 최근 10초·오차 0 초과 25m 이하만 진행에 사용합니다. 이미 처리한 timestamp는 도착/이탈 증거로 다시 세지 않습니다. 오래된 표본은 중복 검사보다 먼저 불확실 상태로 바꿉니다. 현재 진행 근처의 제한된 순서 창에서만 위치를 찾으므로 멀리 있는 루프/평행한 복귀 구간으로 건너뛰지 않습니다. 겹치는 후보·큰 도약·긴 갱신 공백·실제 역방향 이동은 방향 안내를 보류합니다.

이탈은 독립적인 3회·2초 이상의 표본이 필요하고 경고는 제한합니다. 경로 복귀도 2회 확인합니다. 도착은 경로의 순차적인 끝 진행과 끝점 부근의 서로 다른 2회·1초 이상의 표본이 필요합니다. 목적지가 끝점에서 30m 밖이라면 ‘지도 경로 끝’으로 종료하며 목적지 도착으로 바꾸지 않습니다. 움직임 방향은 위치 오차보다 충분히 큰 이동과 보행 속도에서만 표시하고 고개·시선·나침반 방향으로 해석하지 않습니다.

## 안내 문구

구간 회전 문구는 해당 구간의 시작점을 기준으로 합니다. 지나간 회전을 뒤늦게 다른 교차로에서 말하지 않습니다. 도착 문구는 실제 도착 판정 전 회전 안내에서 제외합니다. 지도 기준점은 해당 구간 시작에서 40m 이내의 제한된 이름만 받으며, 늦게 받은 이름은 앞으로의 안내에만 반영합니다.

Android와 같은 문구 필터를 적용하여 공급자 텍스트의 차량 없음·안전/신호·횡단 명령·시선 상대 방향을 음성 안내에 넣지 않습니다. 위치가 불확실하면 기존 방향 재생을 취소하고 엔진의 정해진 경고만 허용합니다. 같은 상태의 watchdog 표본이 경고를 계속 잘라 버리지 않도록 한 불확실 구간에서 같은 경고는 한 번만 냅니다. 이는 실제 도로 상황을 판정하는 기능이 아닙니다.

## 화면과 검증 범위

`WalkingRouteOverview`는 Android의 위도/경도 투영, 260pt 높이·24pt 안쪽 여백, 4pt 주황 경로선, 출발/종점·현재 위치·번호 기준점 도형을 대응했습니다. 구간별 path를 독립적으로 그려 누락 구간을 연결하지 않습니다. 북쪽이 위이며 실제 거리 비율을 유지하고 최소 20m 범위를 사용합니다. 배경 지도 연결 후 제목에 ‘위 지도와 별도’를 표시합니다. SwiftUI 실제 렌더·폰트·픽셀 비교는 미검증입니다.

23개의 Core 테스트를 추가했습니다. geometry 실패 원인/상한, 실제 길이, 종점 간격, 오래된/미래/중복/부정확 GPS, 역행, 이탈/복귀, 이동 방위, 루프/평행선/모호성, 도착/경로 끝, 기준점·음성 문구, 음소거/경고 수명, 투영 방향을 합성 위치로 검사합니다. 실제 사용자 위치나 음성을 읽거나 전송하지 않았습니다.

전체 검사에서 기존 BLE timeout 테스트의 고정 30ms 대기로 발생한 실패를 확인했습니다. 제품 timeout은 바꾸지 않고 최대 500ms 동안 실제 상태 변화를 기다리는 bounded 검사로 수정했습니다. 또 안내 음성 테스트의 모의 Barrier가 MainActor 밖에서 continuation을 등록해 release와 경합하는 문제를 찾았습니다. 이 실행은 중단/실패로 보존하고 모의 Barrier의 소유 actor를 명시했습니다. 검증 실행기도 로그를 즉시 저장하도록 바꿨습니다. 테스트 통과 결과와 현재 소스 해시는 `Verification/windows-core-tests.json`에 있습니다. Windows Core 실행은 Apple 빌드·GPS·TTS·음향·실외 보행 검증을 대신하지 않습니다.

## 실제 안내 소스 연결

`WalkingGuidanceSession`은 1회 시작만 허용하고 위치·음성 콜백의 수명을 묶습니다. 3초 감시, 최초 위치 60초 기한, 오래된 위치에서 방향 발화 취소, 도착 시 GPS 선중지·최종 음성 최대 12초, 음소거·다시 듣기를 구현했습니다. 중지는 즉시 콜백을 무효화하며 물리 음성 정리가 끝나기 전에는 finished로 전환하지 않습니다. 새 안내는 이전 안내 정리 후 현재 위치와 경로를 다시 조회합니다. 기존 미리 보기 경로를 그대로 재사용하지 않습니다. 경로·검색 동의 철회, 목적지/이동 모드 편집, 뒤로 가기·다른 기능 이동·background 진입은 대기 요청을 취소하지만 이미 받은 경로의 안내는 유지합니다. 이는 Android `NavigationScreen`의 서비스/화면 수명 분리에 대응합니다. 명시적 중지·새 안내 시작·외부 카카오맵 연결 성공은 기존 안내를 중지합니다.

`WalkingLocation`은 시작 시 CoreLocation의 fullAccuracy와 전경 상태를 확인해 지속 GPS를 수신합니다. 시작한 세션은 `allowsBackgroundLocationUpdates`와 `showsBackgroundLocationIndicator`를 켜서 잠금 중에도 이어가고, 중지 시 업데이트와 background 플래그를 끕니다. WhenInUse 권한만 요청하며 항상 위치·자동 재실행·저장 좌표 복구는 요청하지 않습니다. Android의 1.5초 요청 주기를 iOS가 보장한다고 표시하지 않습니다. 위치 timestamp는 시작 시 wall-clock/ContinuousClock 쌍으로 고정 변환하여 같은 샘플이 새 시간으로 재사용되지 않게 했습니다. 절전 시간을 포함하는 같은 ContinuousClock을 Core의 now와 TTS 기한에도 전달합니다. 2초를 넘는 실제 wall-clock 변화는 안내를 종료합니다. 위치를 저장하거나 지속 업로드하지 않습니다.

`WalkingSpeech`는 AI 대화와 같은 Omni 실시간 서비스의 Tina 음성으로 보행 문장을 생성해 24 kHz PCM을 재생합니다. 단독 안내는 `.playback/.voicePrompt`, 대화 사이 안내는 기존 대화 오디오 세션을 사용합니다. 마이크는 열지 않으며 안내 문장만 서비스로 전송합니다. 안내별 speaker lease를 얻고 다른 기능이 쓰면 최신 요청만 최대 5초 기다립니다. 대기·합성·재생 중 요청 교체와 음소거는 이전 요청을 취소합니다. 서비스 인증·네트워크·응답 실패는 안내 실패로 알리고 기기 기본 TTS로 자동 대체하지 않습니다. 음성 중단/출력 장치 변경 시 현재 문구를 취소하며 자동 재생하지 않습니다. 실제 Tina 음색·출력 장치·잠금 상태는 실기기 QA가 필요합니다.

24개 모의 GPS/음성 세션 테스트는 시작 실패, 중복 시작, 최초 GPS 기한, stale 경고/반복 제한, mute, 늦은 콜백, 권한 철회, 도착/경로 끝/12초 종료, 음성 실패, 물리 정리 대기와 알림 명령의 세션 범위를 검사합니다. 경로 테스트 2개는 새 위치·새 응답을 받은 뒤에만 시작하고 ready 관찰자에서 취소된 경로는 전달하지 않는지 검사합니다. 기존 23개 엔진 테스트와 합쳐 보행 관련 49개이며 전체 Core 430개 실행/441개 작성입니다.

## 잠금 중 제어

`WalkingNotifications`는 앱 시작 시 알림 delegate/category를 등록하고, 보행 시작 시 알림 권한을 요청합니다. 거부되어도 GPS 안내는 이어지며 앱에서 중지할 수 있다고 표시합니다. background 진입 때 일반적인 안내 알림 1개를 올리고 전경 복귀·중지 시 제거합니다. GPS 표본마다 알림을 새로 내지 않습니다. 내용에는 목적지/좌표/경로/음성을 넣지 않고 임의 세션 ID만 요청 식별자로 사용합니다. 중지·음소거 전환·다시 듣기는 현재 살아 있는 동일 ID의 세션에만 적용합니다. 종료 후 알림이나 앱 강제 종료 후 새 프로세스의 알림으로 안내를 새로 시작하지 않습니다. 시스템이 알림을 숨기거나 지연할 수 있으므로 알림 표시/잠금 동작은 아직 기기 검증이 필요합니다.

알림 add 응답이 늦는 동안 전경/배경이 빠르게 바뀌면 취소된 게시의 정리가 끝난 후 새 게시를 시작하도록 직렬화했습니다. 이전 안내 알림은 고유 ID로 제거하여 새 안내 알림을 지우지 않습니다. 앱의 background modes는 location/audio만 추가했고 회의/대화/통역은 기존 background 종료 정책을 유지합니다.

근거: [Apple background location](https://developer.apple.com/documentation/corelocation/cllocationmanager/allowsbackgroundlocationupdates), [ContinuousClock](https://developer.apple.com/documentation/swift/continuousclock), [알림 action 처리](https://developer.apple.com/documentation/usernotifications/handling-notifications-and-notification-related-actions), [background modes](https://developer.apple.com/documentation/bundleresources/information-property-list/uibackgroundmodes).

## 선택적 지도 기준점

Android `NavigationLandmarks`, `WalkingLandmarkEnrichment`, `KakaoRouteClient.landmarks`를 대응했습니다. 보행 시작 시 이미 받은 경로의 실제 회전 시작점만 최대 6개 뽑고, 35m 이내 중복 지점·미래 종점 회전 문구·이동 없는 좌표·버스/지하철 구간은 제외합니다. 이전 구간과 이어지는 진입 선형과 다음 구간의 출발 선형을 기준으로 주변 장소를 평가합니다.

기존 로컬 지도 키로 카카오 category API에 직접 요청하며 서버 중계로 대체하지 않습니다. 먼저 편의점(CS2), 적합한 후보가 없으면 은행(BK9)을 조회합니다. 반경 80m·크기 10·응답 최대 128KiB, 동시에 2개 회전 지점, 전체 4초/최대 12요청입니다. GPS 수신 좌표·음성·사진은 이 클라이언트에 전달하지 않습니다. 시작 시의 한정된 조회를 background 전환만으로 새로 시작/반복하지 않습니다. 기기가 잠겨 Keychain을 읽을 수 없으면 결과 없이 진행할 수 있습니다.

후보는 회전점 35m·국소 경로 20m 이내이며 숫자 장소 ID·주소·구체적인 상호가 있어야 합니다. 일반 명칭, 지점 없는 체인 이름, ATM/365/무인/출장소 이름, 중복 이름의 서로 다른 장소, 잘못된 메타데이터는 제외합니다. 구간 순서와 거리/정규화 이름/ID로 결정해 네트워크 응답 순서에 영향을 받지 않고 같은 장소/이름을 여러 회전에 재사용하지 않습니다. 표시·음성은 ‘지도 기준/지도상 … 부근’이며 보이는 물체·시선·횡단 안전을 주장하지 않습니다.

조회는 독립 작업으로 수행되어 GPS 시작과 기본 안내를 기다리게 하지 않습니다. 4초가 지나면 완료된 후보만 확정하고 진행 중 요청을 취소합니다. 취소에 응답하지 않는 공급자 작업을 기다려 기한을 연장하지 않습니다. 새 안내·중지·도착은 조회 revision을 무효화하므로 늦은 결과가 화면/음성을 덮어쓰지 못합니다. 추가 완료 자체를 발화하거나 지난 회전을 재생하지 않고 다음 새 GPS 갱신부터 앞으로의 안내에만 반영합니다.

새 검사는 정책 10개·비동기 조회 9개·세션 통합 3개입니다. URL 파라미터, 회전 시작/진입 선형, 거리/이름/주소 기준, 중복/정렬, 동시성·fallback·기한·부분 결과·취소·교체와 GPS 비차단/중지/도착 후 결과 거부를 검사합니다. 전체 Core 470개가 통과했습니다. 실제 카카오 호출과 iPhone background/Keychain/화면/음향은 미검증입니다. 기준점 관련 키 입력 설명도 지도 설정에 포함했습니다. [카카오 카테고리 검색 문서](https://developers.kakao.com/docs/ko/kakaomap/rest-api#search-by-category)를 확인했습니다.

## 남은 동등성 작업

화면 꺼짐/background 유지·알림 제어는 소스에 연결했고 실제 기기 동등성은 아직 미검증입니다. 기준점 조회도 소스에 연결했습니다. 대화 사이 안내와 마이크 전송 차단도 아래 절처럼 연결했습니다. 실제 카카오 지도 소스는 연결했고 실행 검증은 `KAKAO-MAP.md`에 정리했습니다. 대화 사이 안내의 실제 음향·세션 종료 동등성 검증은 남아 있습니다. 대중교통은 경로 미리 보기·외부 지도 연결만 제공합니다. iPhone CoreLocation/TTS/오디오 interruption·기기 연결 변화·시계 변화·실외 보행·지도 렌더 검증도 필요합니다. 잠금 10분/절전/권한 철회/알림 거부/오래된 알림/빠른 전경 전환/강제 종료 후 알림을 실제로 검사해야 합니다. 앱 전체 PrivacyInfo.xcprivacy와 SDK required-reason API 선언 점검도 최종 Apple 패키징 작업으로 남아 있습니다.

## 보행 안내와 AI 대화 음성 조정

Android `WalkingConversationAudio`/`WalkingGuidanceSpeaker`와 `MainOmniSession.reserveNavigationAudio`의 조건을 대응했습니다. 대화 중 사용자 발화·AI 응답 대기·재생 중에는 안내를 빌리지 않습니다. 16kHz int16 PCM의 평균 제곱 에너지가 600²를 초과한 마지막 프레임 이후 700ms 이상 조용해야 하고, 전송 큐도 비어야 합니다. 서버 speech_stopped 뒤 response.created까지의 틈도 진행 중인 턴으로 처리합니다. 최신 안내는 최대 5초 기다린 뒤 버립니다.

`WalkingAudioGate`는 대화가 없는 경우 navigation speaker lease를 얻습니다. 활성 대화가 동의한 경우에만 그 대화가 유지하는 microphone/speaker lease와 기존 AVAudioSession을 사용합니다. 이 경우 TTS가 `.playback`으로 세션을 재설정하거나 종료 때 비활성화하지 않습니다. 별도의 음성 버퍼를 쌓지 않으며 다른 통역/회의 자원을 가로채지 않습니다. 대화의 마이크 전송은 TTS와 종료 후 250ms 동안 차단합니다. mailbox는 차단 전에 쌓인 프레임, 차단 중 프레임, 이전 capture revision의 늦은 변환 결과를 버립니다. 회의/통역의 같은 mailbox도 기존 FIFO·오버플로 종료 동작을 유지합니다.

예약 후 서버의 늦은 발화/응답이 발견되면 두 음성을 섞거나 답변 일부를 재생하지 않고 대화를 중단시킵니다. 이는 아직 공급자 지연을 실기기로 확인하지 못한 경합 처리입니다. 사용자가 대화를 종료하거나 background로 가면 연결과 캡처/플레이어를 즉시 정리하되, 안내가 쓰는 공유 오디오 세션과 lease는 물리 TTS idle+tail 확인 뒤 정리합니다. AVAudioSession 비활성화 실패 시 lease를 반환하지 않고 재시도합니다. 그동안 새 대화 시작은 거부됩니다. 종료된 세션의 콜백은 새 세션을 재개할 수 없습니다.

Core 검사 21개(게이트/정적 PCM 정책 12, VAD 상태 3, 실제 공용 mailbox 6)를 추가하여 491개 실행이 통과했습니다. 전체 작성 502개 중 CryptoKit 관련 11개는 Windows에서 실행하지 않았습니다. Apple frontend 양쪽 타깃 구문 검사만 수행했고 AVFoundation 타입 검사·링크·TTS/voiceChat 동시 사용·acoustic echo·기기 중단·Bluetooth 출력·background는 아직 미검증입니다. 키/브로커 상태를 변경하거나 음성을 전송하지 않았습니다.

Apple의 [usesApplicationAudioSession](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/usesapplicationaudiosession) 및 [speech experience 설명](https://developer.apple.com/videos/play/wwdc2020/10022/)에 따라 앱의 공유 오디오 세션 사용을 유지했습니다. 이것이 iPhone에서 원하는 음향/경로를 보장한다는 검증 결과는 아닙니다.

실기기 검수: 조용한 대화 사이 안내, 사용자가 말하는 동안 5초 만료, AI 응답/재생 중 거부, 안내 도중 대화 종료/앱 background/출력 경로 변경, 빠른 안내 교체/음소거/중지, TTS 실패, 안내 후 새 대화 시작, 안내 소리가 AI 입력으로 돌아가지 않음, 서버 지연 경합과 재시도 UI를 확인해야 합니다.
