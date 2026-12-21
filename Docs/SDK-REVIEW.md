
## 안경 일반 사진·녹화 SDK 연결 — 2026-10-07

control_glasses를 Main 도구 합성 → AppModel → VendorGlassesDriver의 실제 SDK 경로에 연결했습니다. 상태/사진/시작/정지 네 동작을 선언하고 단일 호출·확정 원문·휴대폰 확인·앱 message 음성 대조를 적용합니다. 현재 연결 도구는 14개이며 public_search/inspect_view/current_location/current_weather/navigate_place/set_clock 및 개인화 3개는 미연결입니다. 일반 대화 영구 기억도 아직 부분 구현입니다.

GlassesStoredMediaPolicy는 사진·시작 전에 새 running status의 idle 관측을 요구합니다. 일반 사진은 CRPTakePhoto(modeNormal, empty Data) 한 번이며 사진 반환·파일 전송을 시작하지 않습니다. Android와 같은 2초 예약 기간을 지난 뒤 idle 관측을 받아야 다른 안경 작업에 카메라를 넘깁니다. SDK 반환은 저장 완료가 아니며 requested/hardware_completion_verified=false를 유지합니다.

녹화는 기기별로 저장된 1~10분(60~600초, 1분 단위) 및 15/24/30fps 설정 또는 기본 600초/30fps를 적용합니다. setVideoConfig 뒤 getVideoConfig가 정확히 일치해야 startRecord에 같은 설정을 넣습니다. 깨진 저장값이나 readback 불일치·기한 초과를 임의 기본값으로 대체하지 않습니다. stopRecord는 SDK demo의 fps=0/maxDuration=0을 사용합니다. 명시적 정지는 아직 대기 중인 시작을 무효화하며 늦은 설정 callback으로 다시 시작하지 않습니다. Task 취소는 잠금으로 보호한 플래그를 동기적으로 설정해, 먼저 큐에 들어간 설정 응답이 MainActor 취소 처리보다 앞서 실행되더라도 녹화를 시작하지 못하게 합니다.

요청 반환 뒤에도 상태 관측으로 사용권을 유지합니다. 상태 callback의 관측 시각도 단조 증가하도록 검사해, 최신 녹화 true 이후 늦게 처리된 오래된 idle이 사용권을 해제하지 못하게 했습니다. 사진·시작·녹화·정지 기한과 1초 폴링이 있으며, 파일 전송/LIVE/통역/설정 포트는 같은 사용권과 불명 종료 잠금을 검사합니다. 녹화 true 뒤 false는 사용권 해제 관측일 뿐 해당 명령의 인과적 완료 receipt로 내보내지 않습니다. 설정 callback이 미응답이거나 종료 상태를 잃으면 이 물리 연결의 재사용을 막습니다. 안경을 실제로 다시 연결해야 해제되는 제한은 남습니다.

촬영 잠금의 프로세스 내 관문과 AppModel 제어 메서드를 추가했습니다. 잠금은 일반 사진·녹화 시작을 차단하고 이 제어기가 가진 녹화를 중지 요청하며, 명시적 정지는 허용합니다. Android 개발자 Privacy Lock 카드에 대응하는 UI 연결과 다른 카메라 경로의 전역 잠금은 다음 범위로 남습니다. 데모·시뮬레이터는 실제 명령 성공을 반환하지 않습니다. 배터리는 60초, 녹화 상태는 8초 내 관측만 반환하며 미연결/불명 값은 null입니다.

기기 작업 대기는 Android의 65초로 맞췄습니다. 휴대폰 확인 20초와 안경 상태/설정 확인이 기존 35초에 잘리지 않게 했으며, 전화는 110초, 모델 응답은 35초, 별도 최대 180초를 유지합니다. 기기 명령 전체의 누락 도구 재요청은 아직 전화 전용 경로를 일반화해야 합니다.

Core 25개 추가(매체 정책 23 + 기기 기한 2), 전체 1,199개 통과/182개 소스 해시 일치. 실제 VendorGlassesDriver와 두 relay 및 M08LiveEndpoint를 바꾸지 않고 TANOSI_VENDOR_SDK 분기로 컴파일해 CoreBluetooth/CRPSmartGlasses 대역으로 16개 검사 통과. 일반 사진 인수, 설정 일치 후 시작, ACK만으로 시작 금지, 정지 인수, 취소/늦은 callback, 사진 예약, 공유 포트 차단, 같은 기기 재연결, 잠금을 검사했습니다. 임시 SDK scratch는 작업 폴더 안의 주입 경로만 사용해 실제 사용자 Documents를 건드리지 않았습니다. App 91개 파일의 네 가지 구문 검사 통과. 변경된 기기 대기 정책을 포함하는 기존 10종 모의/파일 검사도 다시 통과했습니다.

Apple SDK 타입 검사/링크, 실제 BLE·펌웨어·권한·촬영 파일·녹화·SDK callback 시점·사진의 empty param 동작과 네이티브 UI는 미검증입니다. 모의 SDK는 실제 SDK 실행 증거가 아닙니다. SDK 문서와 공개 interface/demo 인수에 근거한 소스 연결로만 기록하며 최종 배포 완료로 표시하지 않습니다.
