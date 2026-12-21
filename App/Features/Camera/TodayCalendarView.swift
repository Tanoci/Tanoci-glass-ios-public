import SwiftUI
import EventKit

/// Opened only by the user's calendar button. No event data is persisted or sent.
@MainActor struct TodayCalendarView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var rows: [CalendarRow] = []
    @State private var message = "오늘 일정을 확인하고 있어요."
    @State private var loading = true
    @State private var store = EKEventStore()
    private struct CalendarRow: Identifiable {
        let id = UUID()
        let title: String
        let time: String
        let location: String
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(Date().formatted(.dateTime.year().month().day())).font(.headline)
                    if loading { ProgressView() }
                    Text(message).foregroundStyle(TanosiTheme.muted)
                    ForEach(rows) { row in
                        FeaturePanel {
                            Text(row.time).foregroundStyle(TanosiTheme.primary)
                            Text(row.title).font(.headline)
                            if !row.location.isEmpty { Text(row.location).font(.subheadline) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }.background(TanosiTheme.background).navigationTitle("오늘 일정")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
        }.preferredColorScheme(.light)
            .task { await readToday() }
            .onChange(of: scenePhase) { _, phase in if phase == .background { rows = []; dismiss() } }
    }
    private func readToday() async {
        defer { loading = false }
        do {
            guard UIApplication.shared.applicationState == .active else { return }
            let status = EKEventStore.authorizationStatus(for: .event)
            if status == .notDetermined || status == .writeOnly {
                guard try await store.requestFullAccessToEvents() else {
                    message = "오늘 일정을 보려면 설정에서 타노시의 캘린더 접근을 허용해 주세요."; return
                }
            }
            try Task.checkCancellation()
            // The permission alert may still be dismissing (inactive) when its
            // continuation resumes. Only a real background transition cancels.
            guard UIApplication.shared.applicationState != .background else { return }
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                message = "오늘 일정을 보려면 설정에서 타노시의 캘린더 접근을 허용해 주세요."; return
            }
            let calendar = Calendar.current, now = Date()
            let start = calendar.startOfDay(for: now)
            guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            let events = store.events(matching: predicate).filter { $0.status != .canceled }.sorted { $0.startDate < $1.startDate }
            try Task.checkCancellation()
            rows = events.prefix(500).map { event in
                CalendarRow(title: String((event.title ?? "제목 없는 일정").prefix(500)),
                    time: event.isAllDay ? "하루 종일" : event.startDate.formatted(date: .omitted, time: .shortened) + " – " + event.endDate.formatted(date: .omitted, time: .shortened),
                    location: String((event.location ?? "").prefix(500)))
            }
            message = events.isEmpty ? "오늘 저장된 일정이 없습니다." : events.count > 500 ? "오늘 일정 중 처음 500개를 표시합니다." : "이 기기 캘린더의 오늘 일정 \(events.count)개"
        } catch is CancellationError { }
        catch { rows = []; message = "캘린더를 읽지 못했습니다. 잠시 후 다시 시도해 주세요." }
    }
}
