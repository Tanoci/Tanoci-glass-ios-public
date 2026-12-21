import SwiftUI
import TanosiCore

@MainActor struct PerplexityConsentMenu:View {
    @ObservedObject var consent:PhonePerplexityConsent
    var body:some View {
        Button(consent.choice == .allowed ? "퍼플렉시티 검색 끄기" : "퍼플렉시티 공개 검색") {
            if consent.choice == .allowed {consent.choose(false)} else{consent.present()}
        }
    }
}

/// Attach to the conversation surface so a closed menu cannot hide the prompt.
@MainActor struct PerplexityConsentPresenter:ViewModifier {
    @ObservedObject var consent:PhonePerplexityConsent
    func body(content:Content)->some View {
        content.systemAlert(consent.saveFailed ? "설정을 저장하지 못했어요" : "퍼플렉시티 공개 검색",
            isPresented:Binding(get:{consent.showingChoice || consent.saveFailed},set:{if !$0 {if consent.saveFailed {consent.acknowledgeFailure()} else{consent.dismiss()}}})) {
                if consent.saveFailed {Button("확인"){consent.acknowledgeFailure()}.tint(TanosiTheme.alertAction)}
                else {Button("공개 검색 허용"){consent.choose(true)}.tint(TanosiTheme.alertAction);Button("사용 안 함",role:.cancel){consent.choose(false)}}
            } message:{Text(consent.saveFailed ? "공개 검색을 허용하지 않았어요. 설정을 다시 확인해 주세요." : PhonePerplexityConsent.disclosure)}
    }
}
