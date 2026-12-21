# 구현 범위와 다음 검증

0.5.0 최신 범위는 `ARCHITECTURE.md`, `IMPLEMENTATION-TRACKER.md`, `VOICE-INTEGRATION.md` 기준입니다. 전체 기능 화면, 로컬 사진/OCR/저장소에 이어 휴대폰 AI HTTP/WS/오디오 소스를 추가했습니다. 기본 서버 설정은 미설정이고 실행은 미검증입니다. 아래 초기 단계 표는 이전 설계 경계를 설명하는 기록입니다.

후속 구현: 제조사 SDK를 포함한 실제 기기용 검색·연결·배터리/펌웨어 조회가 추가됐습니다. 최신 사용법은 README 및 `DEVICE-INTEGRATION.md` 기준입니다.

## 이번 단계의 경계

| 항목 | 현재 상태 |
|---|---|
| 홈 / AI / 설정 | SwiftUI 소스 작성, Xcode 렌더링 미검증 |
| BLE 연결 관리자 | fake + 실제 CRPSmartGlasses adapter 및 기기 선택/조회 UI 작성, 기기 빌드 미검증 |
| 음성 세션 | fake 준비/응답 상태 관리, 실제 마이크/재생/WS 없음 |
| 토큰 | 형식·크기·만료·목적지 파서, RAM 값 타입. HTTP 발급·캐시 아직 없음 |
| 개인화 | 로컬 consent gate, 미연결. Keychain·pending OFF/delete·HTTP 재검증·영구 저장 아직 없음 |
| 도구 | 예약/중복/receipt primitive. intent matching·권한 요청·실제 실행·출력 전달 미구현 |
| 검색 / 통역 / 네비 / 미디어 / 알람 | 공개 계약과 다음 작업만 기록, 제품 기능 미구현 |

`requested`, `systemHandoff`, `completed`는 서로 다른 결과입니다. 전화 화면을 열었다는 이유로 실제 통화 연결 완료를 반환할 수 없습니다. 도구 ledger는 응답/call ID 재전송을 막는 기반이며, 다른 ID로 재생성된 의미상 동일 요청은 앞으로 intent/operation ID 정책으로 추가 방지해야 합니다. 앱에 실제 부작용 도구는 연결하지 않았습니다.

개인화 gate는 테스트 가능한 로컬 정책만 제공합니다. 실제 `/enroll`, Keychain 저장, `/status`와 `/profile` 검증, durable 철회 큐, 삭제 영수증을 모두 연결하기 전에는 서버 개인화 토글을 활성화하지 않습니다. data epoch 변경과 auth/consent 변경을 구분합니다. 응답 본문 적용에는 별도의 data revision 검사도 필요합니다.

실제 기기 빌드는 검색 시작 시 Bluetooth 권한을 요청합니다. 다른 개인정보 권한은 아직 요청하지 않습니다. background mode는 선언하지 않았고 백그라운드 진입 시 앱의 SDK 접근을 중지합니다.

## 제조사 SDK 수령 시 확인할 증거

- SDK 파일/버전/해시, 공식 demo의 실제 iPhone 빌드, 배포·재배포 라이선스.
- M08E 펌웨어 지원 표와 BLE 검색→연결→준비 callback 순서. 실제 GATT UUID를 추측하지 않습니다.
- PCM 포맷/샘플링/채널/프레임, 앱 입력과 안경 출력의 동시 경로, HFP/A2DP 라우팅.
- 촬영 요청과 저장 완료 callback의 구분, 원본 file ID와 중복/hash, Wi-Fi AP/STA 전송 및 인터넷 병행.
- 다운로드 원본 삭제 여부, 취소/재개, OTA와 Hello Echo 설정의 actual/verified 응답.

## 첫 실기기 통과 기준

실제 iOS SDK demo에서 안경 연결, 입력 PCM 및 출력, 작은 합성 미디어 수입을 각각 확인합니다. 개발 앱에서는 중복 connect 0건, 중지 후 늦은 callback 반영 0건, BLE만 연결된 상태의 음성/미디어 성공 오표시 0건을 확인합니다. 이후 Qwen 준비 ack → route 준비 → 인사 순서와 실제 3연속 대화를 시험합니다. 현재 fake 상태 전이는 이 통과 기준을 충족했다는 증거가 아닙니다.

## 30개 회귀 항목

모든 실기기 항목은 현재 미실행입니다. raw 발화·음성·GPS·키 없이 버전/OS/기기/firmware/상태 enum/결과/시간/receipt 검증 여부만 기록합니다.

| 번호 | 시나리오 | 기대 검증 |
|---|---|---|
| 01 | 인사/설명 | native 응답 및 음성 실제 재생 |
| 02 | 짧게 요청 | 길이 강제 확장 없음 |
| 03 | 준비 중 취소 | 늦은 인사·입력 시작 차단 |
| 04 | 무음/감탄 | 이전 응답 반복 없음 |
| 05 | 답변 중 중지 | 늦은 audio 폐기 |
| 06 | 사진 요청 | 요청/저장 완료 구분 |
| 07 | 영상 시작/정지 | 정확한 명령·callback·중복 0 |
| 08 | 내일 6시 알람 | 시각/권한/OS 지원/실제 receipt |
| 09 | 전화 요청 | 사용자 확인·system handoff 구분 |
| 10 | 문자 초안/취소 | 본문 확인·최종 사용자 전송 |
| 11 | 근처 식당 | 신선한 정확한 위치/거리 |
| 12 | 근처 낚시터 | 범위와 장소 적합성 |
| 13 | 축구 순위 | 리그/시즌/날짜/근거 |
| 14 | T1 gate3 흡연실 | 공항/터미널/보안구역/공식시설 일치 |
| 15 | GitHub 음악 AI | 요구 기능을 실제 지원하는 저장소 |
| 16 | 후속 GitHub에서 | 앞 질문 대상 유지 |
| 17 | corpus 지원 밖 | 적합성 거부와 fallback |
| 18 | 현재 주가 | 뉴스와 실시간 시세 구분 |
| 19 | GPS denied/no-fix | 권한·서비스·fix 별도 상태 |
| 20 | provider timeout | 제한 시간·typed failure |
| 21 | 첫 개인화 동의 | 동의 전 전송 없음 |
| 22 | 거절/OFF | 로컬 차단과 서버 동기화 |
| 23 | 철회 중 in-flight | late result 폐기 |
| 24 | 재시작/만료 | fresh status/profile 재검증 |
| 25 | A/B 격리/삭제 | namespace 격리·삭제 receipt |
| 26 | 통역 언어 교대/OFF | 두 lane 분리·늦은 결과 폐기 |
| 27 | 잠금/BT 끊김/5분 idle | 중지/route/재연결 bounded 처리 |
| 28 | 사진 가져오기 중단 | partial 정리·hash 중복·재개 |
| 29 | 동일 앱 업데이트 | 상대경로/원본/ledger/Keychain 보존 |
| 30 | 네비+대화/신고파일 | 공존·실제 안내 receipt·확인된 공유 |

30분/2시간 실행, 저전력, 외부 네트워크와 업데이트 전후 검증은 별도입니다. Android JVM 통과 결과를 iOS 통과 수에 포함하지 않습니다.

## 공개 계약

일반 대화 `qwen3.8-omni-flash-realtime`, 통역 `qwen3.5-livetranslate-flash-realtime`(안경 입력 한국어·iPhone 입력 선택 외국어), Singapore, Tina를 기준으로 유지합니다. 입력 PCM16LE mono 16kHz, 일반대화 출력 PCM16 mono 24kHz이며 SDK 형식은 별도 실측합니다. 검색 전담 text-only 세션의 `enable_search`와 앱 도구 세션을 분리합니다.

AI broker는 `{installationId, versionCode}`이며 응답 만료 epoch 초, 15초 초과 90초 이하입니다. Corpus lease는 epoch 밀리초, 5초 초과 15분 이하입니다. Hermes capability와 search lease는 공유하지 않습니다. iOS 버전 매핑 합의가 없으면 broker request 생성은 실패합니다. 영구 provider key는 앱에 포함하지 않습니다.

Kakao gateway validator와 테스트 fixture 이식, 서버 경유 좌표 전송 별도 동의, 요청 제한/redirect/취소 정책은 네트워크 adapter 단계에서 구현합니다. 공개 endpoint 문자열이 있다는 사실은 실제 연결 구현이나 현재 서버 health 확인을 뜻하지 않습니다.
