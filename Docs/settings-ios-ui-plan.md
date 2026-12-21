# 설정 화면 iOS UI 개선 계획

## 범위
- 현재 설정 섹션의 큰 캡슐 버튼을 iOS 설정의 그룹형 행으로 변경한다.
- 제목, 보조 설명, 셰브런, 구분선으로 정보 구조를 정리한다.
- 섹션과 하위 항목을 열고 닫을 때 짧은 애니메이션을 적용한다.
- VoiceOver 상태, 충분한 터치 영역, 다크모드와 큰 글씨 대응을 유지한다.

## 검토
- 변경 지점은 `App/RootView.swift`의 `SettingsView`, `CustomerSettingsSection`, `CustomerSettingsDetails`다. 내부 카드와 연결·권한·데이터 로직은 기존 구현을 사용한다.
- 펼침 상태가 바뀔 때 내부 카드의 기존 생성·작업 시점은 그대로 유지한다. 설정 저장이나 권한 요청 동작을 바꾸지 않는다.
- QA: iOS Simulator 빌드, 설정 섹션과 하위 항목 펼침·접힘, 다크모드·큰 글씨·VoiceOver 확인, `git diff --check`.
