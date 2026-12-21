import SwiftUI
import UIKit
import TanosiCore

@MainActor struct BugReportCard: View {
    let report: () -> Void

    var body: some View {
        Button(action: report) {
            Text("버그 신고")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(TanosiTheme.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(Capsule().stroke(TanosiTheme.outline, lineWidth: 1).allowsHitTesting(false))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}


@MainActor struct BugReportDraft: Identifiable {
    let id = UUID()
    let reason: String
    let screenshot: UIImage?
    let diagnostics: BugReportSnapshot

    static func capture(reason: String) -> BugReportDraft {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        let image = window.map { window -> UIImage in
            UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
        }
        return BugReportDraft(reason: reason, screenshot: image,
                              diagnostics: PhoneSupportDiagnostics.shared.snapshot(glassesConnected: nil))
    }
}

@MainActor struct BugReportView: View {
    let draft: BugReportDraft
    let close: () -> Void
    @State private var description = ""
    @State private var email = ""
    @State private var consent = false
    @State private var sending = false
    @State private var result: String?
    @State private var submitted = false
    @State private var showingScreenshot = false
    @FocusState private var focusedField: ReportField?

    private enum ReportField: Hashable { case description, email }

    private var diagnosticText: String {
        let events = draft.diagnostics.events.suffix(12).map { event in
            let values = event.values.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            return "\(event.at) \(event.area.rawValue) \(values)"
        }.joined(separator: "\n")
        return "\n\n[앱 진단 정보]\n앱 \(draft.diagnostics.environment.appVersion) · iOS \(draft.diagnostics.environment.osVersion)\n\(events.suffix(500))"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if submitted {
                        ContentUnavailableView("신고가 접수됐어요", systemImage: "checkmark.circle",
                                               description: Text("오류 내용을 확인하겠습니다."))
                    } else {
                        if let screenshot = draft.screenshot {
                            Button { focusedField = nil; showingScreenshot = true } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("첨부할 화면").font(.headline)
                                        Spacer()
                                        Label("크게 보기", systemImage: "arrow.up.left.and.arrow.down.right")
                                            .font(.footnote)
                                    }
                                    Image(uiImage: screenshot).resizable().scaledToFit()
                                        .frame(maxWidth: .infinity, maxHeight: 320)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("첨부 화면 크게 보기")
                        } else {
                            Text("화면을 캡처하지 못해 이미지 없이 접수됩니다.")
                                .foregroundStyle(.secondary).font(.footnote)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("어떤 상황이었는지 알려주세요.")
                                .font(.system(size: 18, weight: .semibold))
                                .onTapGesture { focusedField = nil }
                            TextEditor(text: $description)
                                .frame(minHeight: 150)
                                .padding(8)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.gray.opacity(0.4)))
                                .accessibilityLabel("오류 설명")
                                .focused($focusedField, equals: .description)
                            Text("문제 상황을 10~1,250자로 적어주세요.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .onTapGesture { focusedField = nil }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("답변받을 이메일 (선택)")
                                .font(.system(size: 18, weight: .semibold))
                                .onTapGesture { focusedField = nil }
                            TextField("name@example.com", text: $email)
                                .textContentType(.emailAddress).keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.plain)
                                .padding(16)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.gray.opacity(0.4)))
                                .focused($focusedField, equals: .email)
                        }
                        DisclosureGroup("첨부할 진단 정보") {
                            Text(diagnosticText).font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        .padding(.top, 8)
                        .simultaneousGesture(TapGesture().onEnded { focusedField = nil })
                        Toggle("화면 캡처와 진단 정보 전송에 동의합니다", isOn: $consent)
                            .tint(TanosiTheme.highlight)
                            .padding(.top, 8)
                            .simultaneousGesture(TapGesture().onEnded { focusedField = nil })
                        Button {
                            focusedField = nil
                            Task { await submit() }
                        } label: {
                            Group {
                                if sending { ProgressView().tint(.white) }
                                else { Text("버그 신고하기") }
                            }
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(.red, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white).font(.headline)
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                        .disabled(sending || !consent)
                        if let result { Text(result).foregroundStyle(.red).font(.footnote) }
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 20)
                .background {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { focusedField = nil }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("오류 신고")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { close() } label: { Label("뒤로가기", systemImage: "chevron.left") }
                }
            }
            .fullScreenCover(isPresented: $showingScreenshot) {
                if let screenshot = draft.screenshot {
                    BugReportScreenshotViewer(image: screenshot) { showingScreenshot = false }
                }
            }
        }
    }

    private func submit() async {
        let detail = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (10...1_250).contains(detail.count) else {
            result = "문제 상황을 10~1,250자로 적어주세요."; return
        }
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.isEmpty || (address.count <= 254 && address.contains("@") && address.contains(".")) else {
            result = "이메일 주소를 확인해 주세요."; return
        }
        sending = true
        defer { sending = false }
        do {
            let boundary = UUID().uuidString
            var body = Data()
            func field(_ name: String, _ value: String) {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            let context = "\(draft.reason.prefix(100))\n\(diagnosticText)"
            field("description", String("\(detail)\n\(context)".prefix(2000)))
            field("replyEmail", address)
            if let screenshot = draft.screenshot {
                guard let image = screenshot.jpegData(compressionQuality: 0.55), image.count <= 5_000_000 else {
                    throw NSError(domain: "BugReport", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "화면 이미지가 너무 커서 전송할 수 없어요."])
                }
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"error.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
                body.append(image)
                body.append(Data("\r\n".utf8))
            }
            body.append(Data("--\(boundary)--\r\n".utf8))
            var request = URLRequest(url: URL(string: "https://tanoci.co.kr/api/bug-report")!)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 201 else {
                let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
                throw NSError(domain: "BugReport", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message?["error"] ?? "신고를 접수하지 못했어요. 다시 시도해 주세요."])
            }
            submitted = true
        } catch { result = error.localizedDescription }
    }
}

@MainActor private struct BugReportScreenshotViewer: View {
    let image: UIImage
    let close: () -> Void
    @State private var scale: CGFloat = 1
    @GestureState private var pinchScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var dragOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            let magnify = MagnificationGesture()
                .updating($pinchScale) { value, state, _ in state = value }
                .onEnded { value in
                    scale = min(4, max(1, scale * value))
                    offset = clamped(offset, scale: scale, container: geometry.size)
                }
            let drag = DragGesture()
                .updating($dragOffset) { value, state, _ in
                    if scale > 1 { state = value.translation }
                }
                .onEnded { value in
                    guard scale > 1 else { return }
                    offset = clamped(CGSize(width: offset.width + value.translation.width,
                                            height: offset.height + value.translation.height),
                                     scale: scale, container: geometry.size)
                }

            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(scale * pinchScale)
                .offset(x: offset.width + dragOffset.width, y: offset.height + dragOffset.height)
                .gesture(magnify.simultaneously(with: drag))
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scale = scale == 1 ? 2 : 1
                        offset = .zero
                    }
                }
                .accessibilityLabel("첨부 화면. 두 번 탭하거나 두 손가락으로 확대할 수 있습니다")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .overlay(alignment: .topTrailing) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.7), in: Circle())
                    }
                    .accessibilityLabel("닫기")
                    .padding(20)
                }
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func clamped(_ position: CGSize, scale: CGFloat, container: CGSize) -> CGSize {
        let fitted = min(container.width / image.size.width, container.height / image.size.height)
        let horizontal = max(0, (image.size.width * fitted * scale - container.width) / 2)
        let vertical = max(0, (image.size.height * fitted * scale - container.height) / 2)
        return CGSize(width: min(horizontal, max(-horizontal, position.width)),
                      height: min(vertical, max(-vertical, position.height)))
    }
}
