> **공개 저장소 안내**: 제조사 SDK 바이너리(`Vendor/Frameworks/`)는 재배포하지 않습니다. 빌드하려면 제조사에서 받은 M08E iOS SDK 1.1.5를 `Vendor/Frameworks/`에 직접 넣어야 합니다. 파일 목록과 해시는 `IMPORT-MANIFEST.json`에 있습니다.

# 제조사 iOS SDK 1.1.5

사용자가 제공한 M08E SDK 자료에서 로컬 개발용으로 가져온 framework입니다. 원본과 파일별 해시는 `IMPORT-MANIFEST.json`에 기록했습니다. 원본 데모의 녹음·네트워크·로그 코드는 가져오지 않았습니다.

Xcode의 Embed Frameworks 단계에서 다시 서명하므로 기존 `_CodeSignature`와 중복 nested `JLLogHelper.framework`는 가져오지 않았습니다. 최상위 JLLogHelper를 한 번만 링크/임베드합니다. 바이너리 자체는 변경하지 않았습니다.

`TanosiDevice` 타깃에만 7개 framework가 연결됩니다. 바이너리 검사 결과 CRPSmartGlasses와 SpeexKit만 동적 라이브러리여서 이 2개만 앱 번들에 임베드합니다. JLLogHelper, JL_HashPair, JL_OTALib, MZEncryptSDK, openssl은 정적 archive이므로 링크만 합니다. SwiftProtobuf 1.29.0 및 AFNetworking 4.0.1은 Podfile로 연결합니다. SDK와 종속 라이브러리 배포 조건은 실제 제품 배포 전에 확인해야 합니다.
