import SwiftUI
import TanosiCore

@MainActor struct ToolWriteConsentCard:View {
    @ObservedObject var model:PhoneToolWriteConsent
    @State private var pending:MainToolWriteConsent.Capability?
    private func label(_ capability:MainToolWriteConsent.Capability)->String {capability == .calendarWrite ? "캘린더 일정 등록" : "앱 메모 저장"}
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("켜면 AI 대화에서 요청한 일정·메모를 바로 등록해요.")
                .font(.system(size:14)).foregroundStyle(TanosiTheme.muted)
            ForEach(MainToolWriteConsent.Capability.allCases,id:\.self) {capability in
                Toggle(label(capability),isOn:Binding(get:{model.allowed(capability)},set:{ enabled in
                    if enabled {pending=capability} else {model.choose(capability,allow:false)}
                })).font(.system(size:14))
            }
            if model.saveFailed {Text("설정을 저장하지 못했어요. 다시 확인해 주세요.").font(.system(size:12))}
        }
        .systemAlert(pending == .calendarWrite ? "일정 등록 확인을 줄일까요?" : "메모 저장 확인을 줄일까요?",
            isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),presenting:pending) {capability in
                Button("이 등록 기능만 허용") {model.choose(capability,allow:true);pending=nil}.tint(TanosiTheme.alertAction)
                Button("취소",role:.cancel) {pending=nil}.tint(.red)
            } message: {capability in
                Text(capability == .calendarWrite ? "현재 요청에서 제목·날짜·시각·길이가 확인된 일정만 실제 캘린더에 등록합니다. OS 캘린더 권한은 그대로 필요하고, 조회·전화·문자나 백그라운드 등록은 허용하지 않습니다. 빠진 조건은 기존 확인 화면에서 확인합니다. 설정을 끄면 즉시 철회됩니다." : "현재 직접 말한 내용과 일치하는 메모만 앱 저장소에 저장합니다. 개인 기록 조회·전화·문자나 백그라운드 저장은 허용하지 않습니다. 설정을 끄면 즉시 철회됩니다.")
            }
    }
}
