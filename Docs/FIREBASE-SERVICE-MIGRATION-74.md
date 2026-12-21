# Firebase 서비스 이전 계획과 운영 확인 (#74)

## 계획과 검토

1. WalkOn의 배포 함수와 설정을 조사한다.
2. Tanosi Glass에서 실제 사용하는 카카오 장소·경로·검색 기능만 이전한다.
3. 사용자 계정, Firestore 기록, Storage 파일은 복사하지 않는다.
4. Tanosi Glass의 기존 익명 인증과 App Check를 사용해 호출을 보호한다.
5. iOS 호출부를 전환하고 함수 배포 상태를 확인한다. 실기기 동작은 개발자가 검증한다.

WalkOn의 `meloSpeech`와 `walkon-melotts`는 Tanosi iOS가 사용하는 Tina 음성 서비스가 아니므로 이전 대상에서 제외했다. Tanosi Glass의 기존 Firestore·Storage 규칙과 앱 등록은 유지했다.

## 배포 설정

- Firebase 프로젝트: `tanosi-glass`
- 함수: `kakaoProxy`, `asia-northeast3`, Node.js 22
- 인증: Firebase 익명 인증, Firebase App Check 필수
- 비밀값: Secret Manager의 `KAKAO_REST_KEY`. 키 값은 저장소에 두지 않는다.
- 함수 이미지: Artifact Registry에서 7일 후 정리
- 배포: `firebase deploy --only functions:kakaoProxy --project tanosi-glass`

앱의 카카오 장소·경로·랜드마크·공개 검색 요청은 callable 함수에 전달한다. 기존 HTTP 전송 코드는 Firebase SDK가 없는 검증 하네스에서만 사용된다.

## 이전 결과와 남은 확인

- WalkOn 프로젝트의 결제 계정 연결을 해제해 청구 가능한 활동을 중지했다. 해제 전 사용분은 청구될 수 있다.
- Tanosi Glass의 Secret Manager API와 `KAKAO_REST_KEY` 버전 1을 활성화했다.
- `kakaoProxy` 배포가 성공했고, 함수 목록에서 `asia-northeast3` callable 함수로 확인했다.
- iOS 파일의 Swift 구문과 Xcode 프로젝트 파일 형식을 검사했다. iOS 빌드와 실기기 QA는 개발자가 진행한다.

실기기에서 장소 검색, 도보 경로, 건물명 조회, 공개 검색을 확인한 뒤 문제가 있으면 함수 로그와 App Check/익명 인증 상태를 확인한다.
