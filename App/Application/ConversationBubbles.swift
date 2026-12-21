import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

struct ConversationHistorySession: Identifiable {
    let id: UUID
    let mode: ConversationRecordMode
    let records: [LibraryRecord]
    var title: String { Self.title(from: records.first?.title ?? "새 대화") }
    var updatedAt: Date { records.last?.createdAt ?? .distantPast }

    private static func title(from question: String) -> String {
        let normalized = question
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "새 대화" }
        let title = String(normalized.prefix(32))
        return normalized.count > 32 ? title.trimmingCharacters(in: .whitespacesAndNewlines) + "…" : title
    }
}

enum ConversationHistoryFilter: String, CaseIterable, Identifiable {
    case all, text, voice
    var id: Self { self }
    var title: String {
        switch self {
        case .all: return "전체"
        case .text: return "텍스트"
        case .voice: return "음성"
        }
    }
    var icon: String {
        switch self {
        case .all: return "bubble.left.and.bubble.right"
        case .text: return "text.bubble"
        case .voice: return "waveform"
        }
    }
}

struct IntrinsicBubbleLayout: Layout {
    let maximumWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let proposedMaximum = proposal.width.map { min($0, maximumWidth) } ?? maximumWidth
        let idealSize = content.sizeThatFits(.unspecified)
        let width = min(idealSize.width, proposedMaximum)
        return content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        content.place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

struct ConversationMessageBubble: View {
    let line: VoiceLine
    let width: CGFloat
    @State private var showingPhoto = false
    private var displayText: String { line.user ? line.text : line.text.replacingOccurrences(of: "*", with: "") }

    var body: some View {
        HStack(alignment: .bottom) {
            if line.user { Spacer(minLength: 36) }

            VStack(alignment: line.user ? .trailing : .leading, spacing: 8) {
                if let jpeg = line.photoJPEG, let photo = UIImage(data: jpeg) {
                    Button { showingPhoto = true } label: {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: min(width * 0.45, 160), height: 120)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("안경으로 촬영한 사진 크게 보기")
                    .fullScreenCover(isPresented: $showingPhoto) {
                        ZStack(alignment: .topTrailing) {
                            Color.black.ignoresSafeArea()
                            Image(uiImage: photo)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Button { showingPhoto = false } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.65), in: Circle())
                            }
                            .accessibilityLabel("사진 닫기")
                            .padding(.top, 12)
                            .padding(.trailing, 16)
                        }
                    }
                }
                IntrinsicBubbleLayout(maximumWidth: line.user ? width * 0.84 : width) {
                    Text(displayText)
                        .font(.system(size: 16))
                        .lineSpacing(line.user ? 0 : 3)
                        .multilineTextAlignment(line.user ? .trailing : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    .padding(.horizontal, line.user ? 14 : 20)
                    .padding(.vertical, line.user ? 14 : 8)
                    .background {
                        if line.user {
                            RoundedRectangle(cornerRadius: 22).fill(TanosiTheme.primarySoft)
                        }
                    }
                }
            }

            if !line.user { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, alignment: line.user ? .trailing : .leading)
        .id(line.id)
    }
}

struct ConversationThinkingBubble: View {
    var label = "생각 중"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animate = false

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 16))
                .foregroundStyle(TanosiTheme.muted)
            ForEach(0..<3) { index in
                Circle()
                    .fill(Color.gray)
                    .frame(width: 5, height: 5)
                    .opacity(reduceMotion ? 0.7 : (animate ? 1 : 0.3))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.6).repeatForever(autoreverses: true).delay(Double(index) * 0.18), value: animate)
            }
        }
        .padding(.leading, 20).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .onAppear { animate = true }
    }
}
