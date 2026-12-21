# 타임머신 컷 iOS 이식 — 진행 중

Android의 타임머신은 일반 안경 녹화/FILE 수입과 별도입니다. LIVE 스트림을 받아 최근 15초를 인코딩된 순환 버퍼에 보관하고, 사용자가 누르면 이전 구간과 이후 영상을 함께 MP4로 저장합니다. 현재 Android 조작부는 마이크를 열지 않는 영상 전용 모드입니다. 출력 기준은 1280×720 / 15fps이며 최근 컷 갤러리는 6개/132폭 타일, 전체 보기는 3열, 썸네일 256px입니다. Android의 결과 앨범은 Movies/KeiOne이며 일반 안경 수입의 TANOCI 앨범과 다릅니다.

SDK 1.1.5의 공개 interface에서 setLiveStreamEnter/Exit와 livingMode, 공용 URL callback을 확인했습니다. 실제 LIVE callback의 RTSP URI/펌웨어 동작은 아직 확인하지 못했습니다. SDK에는 공개 영상 sample/pixel callback이나 RTSP 플레이어 API가 없습니다. 현재 iOS 고객 화면에는 타임머신 시작/버퍼/저장이 연결되지 않았습니다. 기존 갤러리 버튼이 이 기능을 대신한다고 주장하지 않습니다.

## 이번 구현

Core GlassesRTSPEndpoint와 RTSPWireDecoder/RTSPRequest를 추가했습니다. SDK/Wi-Fi 소유자가 제공하는 private IPv4 RTSP endpoint만 허용하고, 상대 SDP control URI를 풀 때 host/port를 유지합니다. 인증정보·공개 host·fragment·요청 줄 주입을 거절합니다. 실제 네트워크 접속을 수행하는 단계는 아닙니다.

TCP의 임의 분할/여러 메시지 결합과 `$` interleaved RTP/RTCP framing을 해석합니다. header 8 KiB, body 64 KiB, 미처리 입력 256 KiB, batch 이벤트 1024개 한도를 두었습니다. CSeq와 body 길이를 검사하고 중요 header 중복/접힌 header/HTTP chunked 표기를 거절합니다. malformed 입력 이후 같은 decoder를 재사용하지 않습니다. SDP body 속 `$`를 영상으로 오인하지 않고 EOF의 불완전 packet을 완료 처리하지 않습니다. 읽기용 OPTIONS/DESCRIBE/SETUP/PLAY/GET_PARAMETER/TEARDOWN 요청만 생성하며 외부 문자열이 CSeq/User-Agent/길이를 덮거나 새 header를 삽입할 수 없게 했습니다. 서버 발신 control도 데이터로 구분하며 그 target을 자동 실행하지 않습니다.

16개 XCTest를 추가해 전체 671개 작성 / Windows Core 660개 실행 통과입니다. 각 TCP 분할 위치, binary/body 경계, URL peer 변경, header 위조·중복·길이 초과·미완료 EOF·오류 후 재사용을 검사했습니다. 이는 **RTSP 규격의 제한된 framing/주소/요청 기반**이며 전체 RTSP 플레이어·실제 안경·iOS 빌드 시험이 아닙니다.

## H.264 패킷과 순환 버퍼

H264RTPAssembler는 RTP v2의 CSRC/extension/padding을 해석하고 single NAL·STAP-A·FU-A를 복원합니다. sequence wrap·중복·늦은 패킷을 구분하고 누락 시 현재 프레임을 폐기합니다. 처음 접속한 프레임의 중간 조각을 IDR로 오인하지 않도록 경계를 확인한 뒤 키프레임부터 내보냅니다. parameter sets는 별도 이벤트이며 프레임은 AVCC 길이 prefix로 변환할 수 있습니다. SSRC가 바뀌면 명시적 세션 reset이 필요합니다. 프레임 4 MiB·NAL 256개·packet 8192개 한도를 적용했습니다. RTP timestamp는 원값으로 보존하며 실제 디코더 검증을 대신하지 않습니다.

RollingVideoBuffer는 Android처럼 최근 15초 이전의 가장 가까운 키프레임부터 보관합니다. 따라서 정확히 15초보다 조금 길 수 있습니다. 실제 인코더의 시간/키프레임 결과를 입력으로 받으며 RTP를 곧바로 저장하지 않습니다. 메모리 48 MiB·단일 프레임 4 MiB·1200프레임 한도를 두고, 다음 키프레임까지 버릴 수 없으면 비운 뒤 새 키프레임을 기다립니다. 시간 역행·중복·2초 초과 공백은 discontinuity로 알립니다. 클립 스냅샷은 원래 시작 시간을 함께 보존하고 프레임 시간을 0부터 다시 맞춥니다. Android 출력은 1280×720·15fps·1초 keyframe·1,728,000bps입니다. iOS 실제 인코더가 이 값을 적용한 상태는 아닙니다.

새 XCTest 30개(H.264/RTP 18개, 순환 버퍼 12개)가 통과했습니다. 전체 Core 671개 작성 중 Windows에서 660개 실행 통과, Apple CryptoKit 11개는 미실행입니다. SDP·Network.framework·실제 디코더/인코더·MP4 연결과 안경/iPhone 검증은 아직 없습니다.

## 현재 Android 노출 범위 정정

현재 CustomerExperiencePolicy.timeMachine은 false입니다. CameraScreen의 타임머신 시작/녹화 조작부와 그 아래 갤러리는 이 값에 의해 숨겨집니다. iOS에서 이 조작부를 새로 노출하지 않습니다. 반면 독립 GalleryScreen에는 기존 타임머신 컷을 보는 TimeMachineGallerySection이 조건 없이 남아 있습니다. 이 갤러리 표시/기존 클립 대응은 별도 디자인 차이이며, 숨겨진 새 촬영 기능을 완성해야만 현재 고객 화면과 같아지는 것은 아닙니다. 이후 개발 우선순위는 현재 노출된 기능의 미연결 동작입니다. 앞선 문서에서 전체 타임머신 촬영 흐름을 필수 고객 UI로 분류한 부분은 이 확인으로 정정합니다.

규격 근거: [RTSP 1.0](https://www.rfc-editor.org/rfc/rfc2326.html), [H.264 over RTP](https://www.rfc-editor.org/rfc/rfc6184.html), [RTP](https://www.rfc-editor.org/rfc/rfc3550.html). 자세한 읽기 범위와 원본 해시는 Verification/timemachine-reference.json에 있습니다. 네트워크/안경/마이크를 실제로 켜지 않았습니다.
