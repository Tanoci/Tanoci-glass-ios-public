# Firebase 저장 데이터 암호화: 구현 및 QA 계획

## 목표

Firestore 및 Cloud Storage에서 기록 본문과 미디어가 평문으로 노출되지 않도록 앱에서 암호화하고, UID 기반 소유권 규칙과 기존 로컬 기능을 유지한다.

## 사전 점검

- Firebase는 저장 데이터 암호화와 전송 구간 HTTPS를 기본 제공한다. 이 변경은 Firebase 운영자나 프로젝트 권한자의 콘솔 열람에도 본문을 감추기 위한 앱 레이어 암호화다.
- 기존 동기화는 기록 제목·전사·요약, 사진 OCR·분석, 개인 메모를 Firestore 평문 필드로 보냈고 사진과 음성 파일은 원본 바이트로 Storage에 올렸다.
- 동기화는 로컬 저장을 우선하며 클라우드는 백업 경로다. 앱 내 클라우드 복원 구현은 확인되지 않았다.
- Functions는 계정 탈퇴 시 UID 하위 Firestore 및 Storage 데이터를 삭제한다.

## 구현 내용

- Firestore 본문을 AES-GCM 암호문 payload로 저장하고 UID·컬렉션·문서 ID를 AAD로 결합했다.
- 이미지와 음성 파일도 AES-GCM으로 암호화했다. 음성은 청크 단위로 처리해 메모리 사용량을 제한한다.
- 256비트 데이터 키는 UID별 동기화 Keychain 항목으로 보관하고 Firestore에는 SHA-256 지문만 기록한다. 등록 키가 있는데 기기에 키가 아직 동기화되지 않았으면 새 키를 만들지 않고 클라우드 동기화를 보류한다.
- 업로드 manifest 버전을 올려 로컬에 있는 기존 기록을 다시 올리도록 했다. Firestore 및 Storage 규칙은 새 암호화 형식과 구버전 형식을 함께 허용하는 전환 규칙이다.
- 온보딩 및 설정 화면에 앱 레이어 암호화, 키체인 동기화, 메타데이터 노출 가능성을 알린다.

## 배포 및 호환성 유의점

- 2026-10-30 `tanosi-glass` 프로젝트에 Firestore 및 Storage 전환 규칙을 배포했다. Functions는 배포하지 않았다.
- 구버전 앱 호환을 위해 이전 Firestore schema 1/2 및 이미지·오디오 MIME 쓰기를 계속 허용한다. 이 구버전 앱이 쓰는 데이터는 평문일 수 있으므로, 전체 사용자가 암호화 앱으로 전환한 뒤 legacy 허용 규칙을 제거해야 한다.
- 로컬에 남아 있는 기존 기록은 새 앱에서 암호문으로 덮어쓴다. 로컬에 없는 클라우드 전용 구형 문서는 현재 자동 마이그레이션/복원 경로가 없어 평문이 남을 수 있으므로 별도 내보내기·변환·삭제 작업이 필요하다.
- iCloud Keychain 동기화가 비활성화된 사용자는 다른 기기에서 키를 받지 못할 수 있다. 키가 없으면 로컬 기록은 유지되고 클라우드 업로드가 보류된다.
- 새 암호화 앱 코드는 로컬 브랜치에서 실기기에 직접 빌드·설치했다. App Store 배포 및 PR은 아직 진행하지 않았다.
- Firebase Emulator에서 Firestore/Storage 규칙 로드 확인은 통과했지만 허용·거부 행위 테스트는 아직 수행하지 않았다.

## 검증 항목

- 2026-10-30 실기기 확인: 동의와 Apple 로그인이 활성화됐고 로컬 기록 9건·사진 6건을 읽었다. 현재 로그인 UID의 `encryptionKeys/v1`이 생성됐으며 Firestore 기록 9건과 사진 6건 모두 `schemaVersion: 3` 및 암호문 `payload`만 저장됐다. Storage 사진 6개도 `application/octet-stream`, `encryption: AES-256-GCM`으로 저장됐다.
- 새 계정에서 사진 1건과 AI 대화 1건이 `schemaVersion: 3`으로 저장됐고, Storage 사진도 암호화 메타데이터를 확인했다.
- 회원탈퇴 QA에서 `users/{uid}` 및 Storage는 삭제됐지만 UID 해시 기반 사용량 제한 문서가 남는 것을 발견했다. `deleteAccountData`가 `kakaoRateLimits`, 기존 `speechRateLimits`, `chirpTtsRateLimits` 문서까지 삭제하도록 수정해 2026-10-30 함수만 배포했다. 이미 탈퇴한 계정의 남은 문서 2건도 삭제 후 `NOT_FOUND`를 확인했다.
- 배포 후 임시 익명 계정에 Auth·Firestore 사용자 문서/하위 문서·Storage 파일·사용량 제한 문서 3종을 생성하고 실제 callable을 호출했다. `deleted=true` 응답 후 모든 항목의 삭제를 재조회로 확인했다.
- 앞서 발견한 `schemaVersion: 2` 평문 문서는 **다른 UID**에 속했다. 현재 기기의 계정과 혼동한 것이며, 해당 계정의 기존 평문은 별도 이전·정리 대상이다.
- 남은 QA: 새 사진·채팅 후 문서 증가와 암호화 확인, 음성 파일·개인 메모 업로드, 두 번째 기기의 키 동기화, 오프라인 재시도, 기존 계정의 서버 전용 평문 데이터 이전 정책 확인.

- CryptoKit payload/file 왕복, 인증 실패, 손상 감지 테스트 3건 통과. 실기기 Xcode 실행 빌드 및 `git diff --check` 통과.
- arm64 iOS Simulator 빌드는 통과했다. 전체 Swift 테스트는 기존 `ConversationMemoryTests.testVoiceTurnsShareOneSessionAndPersistVoiceMode` 실패로 중단됐다.
- Firebase Emulator 또는 별도 QA 프로젝트에서 Firestore/Storage 규칙의 허용·거부 사례를 확인한다.
- 실기기에서 iCloud Keychain 활성·비활성, 재설치/두 번째 기기 키 동기화, 탈퇴, 오프라인/재시도, 사진 및 음성 업로드를 확인한다.
- 실기기 QA 전에는 PR을 생성하지 않는다.
