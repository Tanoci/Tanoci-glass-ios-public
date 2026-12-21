import SwiftUI
import TanosiCore

/// Android HermesPersonalizationCard content/order, within the existing settings
/// section and TANOCI palette. Rendering alone never enrolls or renews consent.
@MainActor struct HermesPersonalizationCard: View {
    @ObservedObject var model: PhoneHermesPersonalization
    @State private var selected = Set<String>()
    @State private var confirmingDelete = false
    private var state: HermesPersonalizationState { model.state }
    private let interests = [("tech","기술"),("arts","예술"),("shopping","쇼핑"),("news","뉴스"),("people","인물"),
        ("travel","여행"),("finance","금융"),("sports","스포츠"),("fishing","낚시"),("music","음악")]
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            Text("서버 개인화 · 기기별 선택").font(.system(size:17,weight:.semibold))
            notice("동의하면 이 기기 연결과 함께 개인화가 켜집니다. 동의 전이나 사용 안 함을 선택한 뒤에는 꺼져 있으며, 나중에 직접 끈 설정도 유지됩니다. 사람 계정이나 다른 휴대폰과 동기화되지 않습니다.")
            Spacer().frame(height:8)
            notice("켜면 앱에서 접수한 기능 요청 횟수와 직접 확인한 관심 분야만 암호화해 별도 서버에 저장합니다. 서버는 이를 복호화해 처리하고 관련 정보는 타노시 AI 서버의 답변에 참고로 쓰입니다. 대화 원문·음성·질문·사진·GPS 위치값·메일·일정·연락처·알림은 이 기능으로 보내지 않습니다. 기존 AI 대화에서 음성·질문·사진을 별도 전송하는 것과는 구분됩니다.")
            notice("검색 분야 기억에 동의하면 휴대폰이 검색을 스포츠·낚시·음악·GitHub 분야로 분류해 분야별 횟수만 저장합니다. 질문 원문은 보내지 않으며, 이 횟수는 관심 후보이지 확정된 취미나 보유 내역이 아닙니다.")
            notice("공개 검색의 익명 접속 자격과는 별개입니다. 허용된 분야별 일부 공개 자료만 미리 준비할 수 있고, 부족하거나 최신 확인이 필요하면 기존 실시간 검색을 사용합니다. 답변 정확성을 보장하지 않습니다.")
            notice("기능 횟수·관심 분야는 설치 자격 만료까지 최대 90일, 준비 자료는 최대 1시간 또는 원자료의 더 빠른 만료 시각까지 보관됩니다. 설정에서 사용 중지·삭제할 수 있습니다.")
            Spacer().frame(height:12)
            if !state.paired {
                Text(state.storageUnavailable ? "저장된 기기 자격을 읽을 수 없습니다. 개인화는 꺼졌으며 관리자 확인이 필요합니다." : "연결되지 않음 · 개인화 꺼짐")
                if !state.storageUnavailable {
                    Button("동의하고 연결·켜기") { Task { await model.consentAndEnable() } }.buttonStyle(HermesSettingsButtonStyle(filled:true)).disabled(state.busy)
                }
            } else {
                if state.credentialExpired { notice("기기 자격 기간이 만료됐습니다. 개인화가 중지됐으며 관리자 확인이 필요합니다.") }
                if state.pendingServerOff || state.pendingServerDelete {
                    notice(state.pendingServerDelete ? "이 기기에서는 삭제·사용 중지됨. 서버 삭제 확인 대기 중" : "이 기기에서는 꺼짐. 서버 정리 확인 대기 중")
                    Button("서버 정리 다시 확인") { Task { await model.refresh() } }.buttonStyle(HermesSettingsButtonStyle(filled:false)).disabled(state.busy)
                } else {
                    if state.verificationRequired {
                        notice("저장된 동의는 유지돼 있어요. 서버 상태 확인 중에는 개인화를 잠시 사용하지 않으며, 이 표시가 기억 삭제를 뜻하지는 않습니다. 대화 시작 시 다시 확인하거나 새로고침해 주세요.")
                    }
                    Toggle("개인화 사용",isOn:Binding(get:{ state.enabled },set:{ value in Task { await model.setEnabled(value) } }))
                        .disabled(state.busy || state.credentialExpired).tint(TanosiTheme.primary)
                    notice(state.enabled ? "켜짐 · 선택한 구조화 정보만 저장" : state.verificationRequired ? "저장된 동의 유지 · 서버 확인 대기" : "꺼짐 · 새 기능 기록 안 함")
                    if state.enabled {
                        notice(state.runtimeMode == "original_agent_external_driver" ? "최근 작업에서 Hermes 기억 도구 실행 확인됨" :
                            state.runtimeMode == "original_tool_runtime" ? "최근 작업에서 Hermes 도구 런타임 실행 확인됨" : "Hermes 실제 작업 확인 대기")
                    }
                    if state.enabled && !state.searchDomainLearning {
                        Button("검색 분야 기억에 동의") { Task { await model.setEnabled(true,learnSearchDomains:true) } }.buttonStyle(HermesSettingsButtonStyle(filled:false)).disabled(state.busy || state.credentialExpired)
                    } else if state.searchDomainLearning { notice("검색 분야 기억 켜짐 · 원문 없이 분야별 횟수만 사용") }
                    Button("저장된 기억 보기·새로고침") { Task { await model.refresh() } }.buttonStyle(HermesSettingsButtonStyle(filled:false)).disabled(state.busy || state.credentialExpired)
                    if state.enabled {
                        Text("기능 요청 횟수 · 실제 동작 성공 여부는 검증하지 않음").font(.system(size:14,weight:.semibold))
                        if state.featureCounts.isEmpty { notice("아직 저장된 기능 기록이 없습니다.") }
                        ForEach(state.featureCounts.keys.sorted(),id:\.self) { key in notice("\(featureLabel(key)) \(state.featureCounts[key] ?? 0)회") }
                        Spacer().frame(height:8)
                        Text("내가 확인한 관심 분야").font(.system(size:14,weight:.semibold))
                        ForEach(interests.filter { state.searchDomainLearning || !["sports","fishing","music"].contains($0.0) },id:\.0) { key,label in
                            Button {
                                if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
                            } label: {
                                HStack { if selected.contains(key) { Image(systemName:"checkmark") }; Text(label) }
                                    .font(.system(size:14,weight:.medium)).padding(.horizontal,12).frame(minHeight:32)
                                    .foregroundStyle(selected.contains(key) ? TanosiTheme.accent : TanosiTheme.muted)
                                    .background(selected.contains(key) ? TanosiTheme.accentSoft : .clear,in:RoundedRectangle(cornerRadius:8))
                                    .overlay(RoundedRectangle(cornerRadius:8).stroke(selected.contains(key) ? .clear : TanosiTheme.outline,lineWidth:1))
                                    .padding(.vertical,8)
                            }.buttonStyle(.plain).disabled(state.busy).accessibilityAddTraits(selected.contains(key) ? .isSelected : [])
                        }
                        Button("선택한 관심 저장") { Task { await model.interests(selected) } }.buttonStyle(HermesSettingsButtonStyle(filled:true))
                            .disabled(state.busy || selected == Set(state.confirmedInterests))
                        if !state.preparedSources.isEmpty {
                            Spacer().frame(height:8)
                            Text("미리 준비된 제한적 공개 자료").font(.system(size:14,weight:.semibold))
                            ForEach(state.preparedSources,id:\.url) { source in notice("\(source.title) · \(source.checkedAt)") }
                        }
                    }
                    Spacer().frame(height:8)
                    Button("서버 개인화 기억 삭제") { confirmingDelete = true }.buttonStyle(HermesSettingsButtonStyle(filled:false)).disabled(state.busy)
                }
            }
            if let message = state.message { Text(message).font(.system(size:12)).foregroundStyle(TanosiTheme.danger) }
        }.frame(maxWidth:.infinity,alignment:.leading)
            .tint(TanosiTheme.primary).foregroundStyle(TanosiTheme.text)
            .onAppear { selected = Set(state.confirmedInterests) }
            .onChange(of:state.confirmedInterests) { _,values in selected = Set(values) }
            .task(id:"\(state.pendingServerOff)-\(state.pendingServerDelete)") {
                if state.pendingServerOff || state.pendingServerDelete { await model.refresh() }
            }
            .systemAlert("서버 개인화 기억 삭제",isPresented:$confirmingDelete) {
                Button("삭제 요청",role:.destructive) { Task { await model.delete() } }.tint(.red)
                Button("취소",role:.cancel) {}.tint(.red)
            } message: { Text("이 기기에서 즉시 사용을 멈추고 서버에 저장된 기능 기록·관심 분야 삭제를 요청합니다. 네트워크 실패 시 서버 삭제는 완료로 표시하지 않고 다시 확인합니다.") }
    }
    private func notice(_ value: String) -> some View { Text(value).font(.system(size:12)).foregroundStyle(TanosiTheme.text).fixedSize(horizontal:false,vertical:true) }
    private func featureLabel(_ key: String) -> String {
        ["public_search":"검색","inspect_view":"사진 확인","current_weather":"날씨","current_location":"현재 위치 확인",
         "navigate_place":"길 안내","translation":"통역","camera":"카메라 관련 요청","phone":"전화",
         "timer":"타이머","alarm":"알람","sports_search":"스포츠 검색","fishing_search":"낚시 검색",
         "music_search":"음악 검색","github_search":"GitHub 검색"][key] ?? "기타 기능"
    }
}

private struct HermesSettingsButtonStyle: ButtonStyle {
    let filled: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:15,weight:.semibold))
            .foregroundStyle(filled ? TanosiTheme.onPrimary : TanosiTheme.primary)
            .padding(.horizontal,24).frame(minHeight:40)
            .background(filled ? TanosiTheme.primary : .clear,in:Capsule())
            .overlay(Capsule().stroke(filled ? .clear : TanosiTheme.outline,lineWidth:1))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.38).padding(.vertical,4)
    }
}
