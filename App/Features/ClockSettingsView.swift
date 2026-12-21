import SwiftUI
import TanosiCore

/// iOS app-owned AlarmKit reservations are managed here; they are not entries
/// in Apple's Clock app. Uses the existing settings style and a modal surface.
@MainActor struct ClockSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var rows: [PhoneClockEntry] = []
    @State private var message = ""
    private let port = PhoneAlarmKitPort()
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("타노시가 iOS에 예약한 알람·타이머입니다. 새 예약은 AI 대화에서 요청할 수 있어요.")
                        .font(.footnote).foregroundStyle(TanosiTheme.muted)
                    if !message.isEmpty { Text(message).font(.footnote) }
                }.listRowBackground(TanosiTheme.surface)
                ForEach(rows) { row in
                    HStack {
                        VStack(alignment:.leading,spacing:6) {
                            Text(row.title).font(.headline)
                            Text(row.state).font(.caption).foregroundStyle(TanosiTheme.muted)
                        }
                        Spacer()
                        Button("종료",role:.destructive) { cancel(row.id) }.accessibilityLabel("\(row.title) 종료")
                    }.listRowBackground(TanosiTheme.surface)
                }
            }
            .scrollContentBackground(.hidden).background(TanosiTheme.background)
            .navigationTitle("알람·타이머").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { Button("닫기") { dismiss() } }
                ToolbarItem(placement:.topBarTrailing) { Button("새로고침") { reload() } }
            }
        }.tint(TanosiTheme.primary).preferredColorScheme(.light)
            .task { reload() }.onChange(of:phase) { _, value in if value == .active { reload() } }
    }
    private func reload() {
        do { rows = try port.entries(); message = rows.isEmpty ? "예약된 타노시 알람·타이머가 없어요." : "" }
        catch { rows = []; message = failure(error) }
    }
    private func cancel(_ id: UUID) {
        do {
            let absent = try port.cancelOwned(id:id)
            rows = try port.entries()
            message = absent ? "선택한 알람·타이머가 더 이상 예약되어 있지 않아요." : "종료 요청을 전달했어요. 새로고침해 상태를 확인해 주세요."
        } catch { message = "종료 결과를 확인하지 못했어요. 자동으로 다시 요청하지 않아요. 새로고침해 상태를 확인해 주세요." }
    }
    private func failure(_ error: Error) -> String {
        switch error {
        case ClockFailure.unsupported: return "알람·타이머 예약은 iOS 26 이상에서 사용할 수 있어요."
        case ClockFailure.permissionDenied: return "알람 권한을 확인해 주세요. 아직 허용하지 않았다면 AI 대화에서 예약을 요청할 때 권한을 허용할 수 있어요."
        case ClockFailure.unavailable: return "앱을 연 상태에서 다시 확인해 주세요."
        default: return "예약 목록을 읽지 못했어요. 예약이 없다는 뜻은 아니에요. 새로고침해 주세요."
        }
    }
}
