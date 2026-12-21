# 날씨 사전 조회 연결

## 날씨 주기 사전 조회 — 2026-10-08

Android WeatherPrefetchWorker의 기존 권한·마지막 위치·강제 갱신·한 시간 주기·기존 예약 유지 흐름을 iOS에 연결했습니다. 앱 시작 시 별도 weather-prefetch BGProcessingTask를 등록하고, 이미 대기 중인 예약은 날짜를 바꾸지 않습니다. 네트워크 연결을 요구하고 저전력 모드와 확인 가능한 배터리 부족(충전 중 제외)에서는 조회를 건너뜁니다. 첫 예약은 최소 지연 없이, 완료 후에는 최소 한 시간 뒤, 일시 실패 후에는 최소 30초 뒤 요청을 둡니다. 실제 실행 시각은 iOS가 정합니다.

현재 날씨·현재 위치·장소 검색·경로 시작·보행의 이미 허용된 위치 측정과 OS 마지막 위치 중 최신 위치를 메모리에서 재사용합니다. 기존 권한의 위치 정밀도와 원래 측정 시각을 유지하고, 디스크 캐시는 종전처럼 0.1도 단위 좌표만 저장합니다. 사전 조회가 GPS나 권한 창을 새로 열지 않습니다. 앱이 새로 시작되어 재사용할 위치가 없으면 건너뜁니다. 도시 지명 검색 결과를 사용자 위치로 사용하지 않습니다. 위치 권한 설명에도 사전 조회를 반영했습니다.

사전 조회는 신선한 캐시가 있어도 제공자를 갱신합니다. 실패했을 때 기존 캐시 시간을 새로 찍지 않고, 다른 요청이 캐시를 먼저 갱신하거나 삭제했다면 늦은 요청이 덮어쓰지 않습니다. 권한을 조회 전후에 확인합니다. OS 작업 만료는 취소 표식을 즉시 남기고 OS 완료를 한 번만 알리며, 실제 요청이 반환하기 전까지 실행 소유권을 유지합니다. 예약 목록 확인 중 완료가 겹쳐도 다음 예약을 잃지 않게 했습니다.

새 Core **16개**, 실제 앱 소스를 사용한 사전 조회 모의 검사 **23개** 통과. 전체 Core **2,119개/288개 소스**, 영향받은 기존 23개 검사 묶음과 앱 네 설정 구문 검사를 갱신했습니다. UserDefaults 사전 조회 결과를 실제 PhoneWeatherService가 다시 읽는 경로와 다섯 위치 제공 경로도 모의 실행했습니다. Apple SDK 빌드·OS 스케줄·배터리/권한·실제 GPS·Open-Meteo·화면 검증은 남습니다. iOS 예약/재시도는 운영체제에 맞춘 구현이며 정확한 한 시간 실행을 보장하지 않습니다.

근거: `Verification/weather-prefetch-reference.json`, `Verification/weather-prefetch-harness.json`. Apple [마지막 위치](https://developer.apple.com/documentation/corelocation/cllocationmanager/location), [최소 실행 시각](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate), [대기 중 요청 조회](https://developer.apple.com/documentation/backgroundtasks/bgtaskscheduler/getpendingtaskrequests(completionhandler:)) 문서를 확인했습니다.
