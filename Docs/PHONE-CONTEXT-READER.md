# 일정·연락처 읽기 어댑터 — 2026-10-10

PhoneContextDataReader를 추가했습니다. 기존에 허용된 권한만 사용하며 권한 창/저장/서버 요청은 없습니다. 작업 스레드에서 EventKit/Contacts를 읽고 전송 가능한 최소 샘플만 반환합니다. 아직 개인화 설정의 만들기 버튼·생산용 암호화 키·대화 사용에는 연결하지 않았습니다.

Android와 같은 과거56일/미래14일, 일정1,000건/연락처500건 제한을 사용합니다. EventKit은 날짜순 반환을 보장하지 않으므로 제한된 배열에서 시작 시각 기준으로 가장 이른1,000건을 유지합니다. 동일 시작 시각은 읽은 순서를 보존합니다. 연락처는 전체 이름 포맷에 필요한 키만 요청하며 전화번호/본문/메모/식별자를 읽거나 저장하지 않습니다.

읽기 전후 권한을 다시 확인하고, 일정/연락처 변경 알림과 백그라운드 전환 시 현재 읽기를 무효화합니다. 취소/권한 철회/변경 이후의 결과를 전달하지 않습니다. 일반적인 한 소스 읽기 실패는 해당 결과를 버리고 다른 성공 소스와 짧은 사유만 반환합니다. 원본 오류 문자열을 노출하지 않습니다.

플랫폼 차이: iOS 읽기에서는 Android STARRED를 가져오거나 추정하지 않습니다. 연락처는 모두 starred=false이며 호칭 기반 관계만 파생 대상입니다. 이름만 읽으므로 Android HAS_PHONE_NUMBER 필터도 재현하지 않습니다. 일정20,000건/연락처10,000건의 추가 스캔 한도와 필드 길이 제한을 두며, 한도 초과 소스의 부분 결과를 저장 대상으로 전달하지 않습니다.

실제 App 소스를 대상으로 한 모의 검사22개(0.062초) 통과: 부분 허용, 제한된 연락처, 정렬/수 제한, 잘못된 데이터, 권한 철회, 변경 알림, 읽는 도중 취소, 알림 없이 바뀐 앱 상태의 최종 확인을 포함합니다. 앱144개+공유2개 구문4구성 통과. Core는 이전2,527개 검사 이후 변경하지 않았습니다. 생산용 Apple API typecheck/권한/주소록·캘린더/화면/실기기는 아직 검증하지 못했습니다. 기존 Android 참조21개 불일치도 유지합니다.

API 근거: [EventKit 조회와 정렬](https://developer.apple.com/documentation/eventkit/retrieving-events-and-reminders), [EventKit 동기 열거](https://developer.apple.com/documentation/eventkit/ekeventstore/enumerateevents(matching:using:)), [Contacts 제한 접근](https://developer.apple.com/documentation/contacts/accessing-the-contact-store).
