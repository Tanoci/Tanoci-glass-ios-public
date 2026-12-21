# 공개 원문 조회와 후속 질문 — 2026-10-10

현재 검색 결과에서 부족한 내용을 확인할 때 반환된 공개 HTTPS 출처 중 최대 두 곳의 원문을 읽습니다. Android의 기사 발췌 전용 매체 제외 규칙을 적용했습니다. 현재 대화에서10분 이내에 확인한 정적 출처는 후속 질문에서 다시 읽을 수 있습니다. 새 검색 결과가 충분하면 이전 출처를 추가로 기다리는 시간은0.5초이며, 늦은 조회는 취소하고 종료를 기다립니다. 예전 자료를 새 검색 성공이나 검색 횟수로 바꾸지 않으며, 예전 출처의 기억 시간을 갱신하지 않습니다.

앱 전송 구현은 DNS의 첫 응답 묶음을 검사한 뒤 한 개의 숫자 IP에 연결합니다. 원래 출처 도메인으로 TLS 인증서를 검증하도록 설정하며 기본 신뢰 검증을 끄지 않습니다. 조회 전체2.5초, 본문128KiB, 헤더16KiB, 전송160KiB 제한과 취소 처리를 구현했습니다. 리디렉션·압축 응답·쿠키·인증 정보·스크립트 실행은 사용하지 않습니다. 이 항목들은 소스와 모의 수명 검사 범위이며, 실제 iOS DNS·TLS 성공을 확인했다는 의미가 아닙니다.

Apple의 IANA 문자 인코딩 변환으로 EUC-KR 등 선언된 인코딩을 처리하도록 구현했습니다. Windows 테스트 환경에는 해당 CoreFoundation 모듈이 없어, UTF8/ASCII/Latin1과 지원하지 않는 EUC-KR의 거부를 검사했습니다. **Apple에서 EUC-KR 변환이 성공하는 경로는 아직 실행하지 못했습니다.** 한국어가 Swift의 UTF8 표현으로 커지는 것만으로 정상적인 원문이 누락되지 않도록, 전송 바이트 제한과 변환 후 문자 제한도 구분했습니다.

검증: 신규33개 포함 Core2,361개, 앱 검색33개, 원문 전송 모의19개, 앱 구문4개 구성 통과. 정적203/224 통과, 기존 Android 참조21개 불일치 유지. 이전 음성·다른 HTTP 검사를 모두 다시 실행했다고 주장하지 않습니다. 검색 진행 음성 안내, Android 통역·설정의 남은 변경, 네이티브 빌드·화면·안경·실서버 검증은 계속 남아 있습니다.

API 대조: [Apple DNS 조회](https://developer.apple.com/documentation/dnssd/dnsservicegetaddrinfo(_:_:_:_:_:_:_:)), [DNS 콜백 큐](https://developer.apple.com/documentation/dnssd/dnsservicesetdispatchqueue(_:_:)), [TLS 원래 호스트 검증 이름](https://developer.apple.com/documentation/security/sec_protocol_options_set_tls_server_name(_:_:)), [IANA 문자 인코딩](https://developer.apple.com/documentation/corefoundation/cfstringconvertianacharsetnametoencoding(_:)).
