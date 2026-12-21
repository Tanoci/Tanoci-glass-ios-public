# SDK 음성 임시 파일 처리

SDK 1.1.5의 정적 분석에서 `Documents/Audio/Audio.opus`와 `Audio.pcm` 쓰기 경로를 확인했습니다. 앱의 RAM 자막 정책과 별개입니다. 안경을 실행하거나 실제 녹음 파일을 읽은 결과는 아닙니다.

## 연결된 코드

`VendorAudioScratch`는 앱 Documents 루트를 한 번 확정하고 SDK의 두 파일명만 관리합니다. 최초 SDK singleton 접근 전에 Audio 폴더를 준비하고 이전 실행의 두 파일을 삭제합니다. `VendorGlassesDriver`는 활성 중 1초 간격으로 알려진 파일의 보호를 재적용합니다. 준비/보호 실패는 `LiveGlassesController.preparationFailed`로 전달해 현재 수신 세대를 닫고 사용자에게 오류를 표시합니다. 다시 검색하면 새 수신 세대로 재시도합니다.

iOS 분기는 폴더와 존재하는 두 파일에 complete 파일 보호와 백업 제외를 설정하고 속성을 읽어 확인합니다. 파일 재생성 시 다시 적용합니다. 디렉터리 속성의 상속이나 SDK 파일 생성부터 다음 확인 사이의 보호를 보장한다고 주장하지 않습니다. [Apple complete 보호 문서](https://developer.apple.com/documentation/foundation/fileprotectiontype/complete), [백업 제외 속성](https://developer.apple.com/documentation/foundation/urlresourcekey/isexcludedfrombackupkey).

삭제 전에 두 경로를 모두 검증합니다. 예상 파일명에 디렉터리나 hard link가 있거나 루트/폴더 경로가 바뀌면 실패하고 예상 밖 항목은 보존합니다. 디렉터리 전체 삭제나 파일 내용 읽기·업로드·라이브러리 가져오기는 수행하지 않습니다. SDK가 보호 재적용 중 파일을 제거했다면 다음 확인에서 새 파일을 처리합니다. 아직 존재하는 파일의 속성 실패는 숨기지 않습니다.

## 종료 처리에서 남은 연결

`purgeStoppedAudioScratch()`는 SDK 입력 transport가 writer 종료를 확인한 뒤 호출할 경계입니다. 현재 실제 capture transport와 연결되지 않았습니다. `suspend()`에서 writer가 끝났다고 가정하고 파일을 지우지 않습니다. 파일 삭제 성공은 그 시점의 파일 부재만 확인하며 SDK의 뒤늦은 쓰기, 내부 버퍼 해제, 저장 매체의 완전 삭제를 증명하지 않습니다.

추가 수신 경로 분석에서 SDK는 normal/translation 패킷의 모드 플래그를 공유하고, hardware frame index가 없거나 0인 새 구간에서 stopAudio를 호출한 후 callback index를 0으로 되돌립니다. callback index는 안경 패킷 번호나 요청 세대가 아닙니다. decoder의 대기 프레임과 새 모드 변경 사이의 귀속은 실제 시작/종료 조정에서 다뤄야 합니다. 관련 선택 주소와 SHA-256은 `Verification/sdk-audio-static-20261007.json` 및 `ios-audio-receive-excerpts.txt`에 보존했습니다.

SDK의 compressed/decoded Data 누적은 비공개 내부 상태입니다. App 입력 큐 상한으로 SDK 내부 버퍼도 제한했다고 주장하지 않습니다. 비공개 API나 바이너리 변경을 사용하지 않습니다.

## 실행한 검사

Windows Swift에서 실제 임시 파일로 10개 검사를 실행했습니다. 생성/재시도, crash 잔여 파일, 크기 합계, 재생성, 다른 파일과 중첩 폴더 보존, 예상 이름의 디렉터리/잘못된 루트 거부, 실제 hard link 거부를 포함합니다. 별도 1개는 준비 실패 후 이전 callback 무시와 새 검색 복구를 확인합니다. 전체 Core 346개가 통과했습니다.

iOS 전용 보호 속성, 파일 잠금 상태, 백업 제외의 실제 효과, SDK writer 경쟁, 실제 안경 시작/종료는 Windows 테스트에 포함되지 않습니다. App의 두 타깃 조건 구문 파싱은 Apple 타입 검사나 실행을 대신하지 않습니다.
