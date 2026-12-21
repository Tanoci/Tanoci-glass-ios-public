import SwiftUI
import CoreLocation
import FirebaseFunctions
import FirebaseAuth
import FirebaseAppCheck
import GoogleMaps
import TanosiCore

@MainActor struct NavigationAIQuestionSheet: View {
    @ObservedObject var voice: LiveVoiceConversation
    let walking: WalkingGuidanceSession?
    let destination: PlaceCandidate?
    @Environment(\.dismiss) private var dismiss
    @Binding var question: String
    @Binding var sessionID: UUID?
    @Binding var voiceSessionID: UUID?
    @Binding var textInput: Bool
    @Binding var persistSession: Bool
    @Binding var sheetDetent: PresentationDetent
    @State private var starting = false
    @State private var sessionStarted = false
@State private var microphoneActivated = false
    @State private var protocolRecoveryAttempted = false
    @State private var queuedQuestion: String?
    @State private var queuedQuestionRecoveryAttempted = false
    @FocusState private var questionFocused: Bool
    @State private var responseScrollTask: Task<Void, Never>?
    @State private var promisedDestinationTask: Task<Void, Never>?
    @Binding var routeConfirmationPlace: PlaceCandidate?
    let startGuidance: (PlaceCandidate) async throws -> ConversationWalkingResult
    let onGuidanceStarted: () -> Void
    let preparePromisedDestination: (String) async throws -> Void
    var openRouteOptions: ((PlaceCandidate) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                HStack(spacing: 6) {
                    Image("walkon_ai_sparkle")
                        .resizable().scaledToFit().frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    Text("AI에게 물어보기")
                        .font(.system(size: 18, weight: .bold))
                }
                .allowsHitTesting(false)
                HStack {
                    HStack(spacing: 0) {
                        Button { changeMode(to: true) } label: {
                            Image(systemName: "bubble.left.fill")
                                .foregroundStyle(textInput ? TanosiTheme.primary : TanosiTheme.muted.opacity(0.75))
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("텍스트 대화")
                        .accessibilityAddTraits(textInput ? .isSelected : [])
                        Button { changeMode(to: false) } label: {
                            Image(systemName: "mic.fill")
                                .foregroundStyle(textInput ? TanosiTheme.muted.opacity(0.75) : TanosiTheme.primary)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("음성 대화")
                        .accessibilityAddTraits(textInput ? [] : .isSelected)
                    }
                    .offset(x: -5, y: 6)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("닫기")
                }
            }
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            if let walking {
                Text("보행 중 · \(walking.destination.name) · \(walking.guidance.status)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if voice.lines.isEmpty && !voice.isThinking {
                VStack(spacing: 12) {
                    Spacer()
 Image(systemName: textInput ? "bubble.left" : "mic.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(TanosiTheme.highlight)
                        .frame(width: 86, height: 86)
.contentTransition(.opacity)
 Text(textInput ? "메시지로 대화해요" : "음성으로 대화해요")
                        .font(.title3.bold())
.contentTransition(.opacity)
 Text(textInput
                         ? "질문을 입력하거나 마이크를 눌러 말해 보세요."
                         : "연결된 안경을 우선 사용하고, 없으면 iPhone으로 대화해요.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
.contentTransition(.opacity)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(voice.lines) { line in
                                    ConversationMessageBubble(line: line, width: geometry.size.width)
                                }
                                if let queuedQuestion {
                                    HStack {
                                        Spacer(minLength: 36)
                                        Text(queuedQuestion)
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 12)
                                            .background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 20))
                                    }
                                }
                                if voice.isThinking || voice.isSearching {
                                    ConversationThinkingBubble(label: voice.isSearching ? "검색중" : "생각 중")
                                        .id("thinking")
                                }
                                Color.clear.frame(height: 1).id("navigation-ai-bottom")
                            }
                            .padding(.bottom, 20)
                            .frame(minHeight: geometry.size.height, alignment: .bottom)
                        }
                        .scrollIndicators(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .onTapGesture { questionFocused = false }
                        .onAppear {
                            scrollToLatest(using: reader, delayNanoseconds: 120_000_000)
                        }
                        .onChange(of: voice.lines.count) { _, _ in
                            scrollToLatest(using: reader)
                        }
                        .onChange(of: queuedQuestion) { _, _ in
                            scrollToLatest(using: reader)
                        }
                        .onChange(of: voice.lines.last?.text) { _, _ in
                            if voice.lines.last?.user == false { protocolRecoveryAttempted = false }
                            scrollToLatest(using: reader, delayNanoseconds: 180_000_000)
                            if let line = voice.lines.last, !line.user { preparePromisedDestination(from: line) }
                        }
                        .onChange(of: voice.isThinking) { _, thinking in
                            scrollToLatest(using: reader, delayNanoseconds: thinking ? 0 : 120_000_000)
                            if !thinking {
                                submitQueuedQuestionIfReady()
                                if let line = voice.lines.last, !line.user { preparePromisedDestination(from: line) }
                            }
                        }
                        .onChange(of: geometry.size.height) { _, _ in
                            scrollToLatest(using: reader, delayNanoseconds: 120_000_000)
                        }
                        .onChange(of: questionFocused) { _, focused in
                            if focused {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    sheetDetent = .large
                                }
                            }
                            scrollToLatest(using: reader, delayNanoseconds: focused ? 450_000_000 : 0)
                        }
                        .onChange(of: voice.phase) { _, phase in
                            if phase == .active {
                                submitQueuedQuestionIfReady()
                            }
                        }
                        .onChange(of: voice.textPending) { _, pending in
                            if !pending { submitQueuedQuestionIfReady() }
                        }
                        .onChange(of: question) { _, text in
                            if let queuedQuestion, text != queuedQuestion {
                                self.queuedQuestion = nil
                                queuedQuestionRecoveryAttempted = false
                            }
                        }
                    }
                }
            }
        }
            .padding(.horizontal, 20)
            .padding(.top, 18)
        .padding(.bottom, 20)
        .foregroundStyle(TanosiTheme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TanosiTheme.surface)
        .overlay {
            if routeConfirmationPlace != nil && openRouteOptions == nil {
                Color.black.opacity(0.68).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .onChange(of: routeConfirmationPlace?.id, initial: true) { _, _ in
            guard let place = routeConfirmationPlace, let openRouteOptions else { return }
            openRouteOptions(place)
        }
        .sheet(item: Binding(
            get: { openRouteOptions == nil ? routeConfirmationPlace : nil },
            set: { routeConfirmationPlace = $0 }
        )) { place in
            MapAIRouteConfirmationSheet(place: place) {
                voice.stop()
                await voice.awaitStoppedAudio()
                return try await startGuidance(place)
            } onGuidanceStarted: {
                onGuidanceStarted()
            }
            .presentationDetents([.height(270)])
            .presentationDragIndicator(.visible)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if starting || voice.phase == .preparing || voice.phase == .reconnecting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(TanosiTheme.primary)
                        Text(voice.phase == .reconnecting ? "다시 연결 중입니다. 잠시만 기다려 주세요." : "연결 중입니다. 잠시만 기다려 주세요.")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(TanosiTheme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                } else if sessionStarted && voice.phase == .failed {
                    Text(voice.message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                }
                HStack(spacing: 0) {
                        TextField("메시지 보내기", text: $question, axis: .vertical)
                        .lineLimit(1...2).submitLabel(.send).onSubmit(sendQuestion)
                        .textFieldStyle(.plain)
                        .focused($questionFocused)
                        .onTapGesture {
                            questionFocused = true
                        }
                        .padding(.vertical, 8)
                        .padding(.leading, 15)
                        .accessibilityIdentifier("navigation-ai-question-input")
let hasDraft = !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
 let isQueued = queuedQuestion == question.trimmingCharacters(in: .whitespacesAndNewlines)
 Button(action: { hasDraft ? sendQuestion() : toggleVoiceMode() }) {
                        Group {
                            if starting && !hasDraft { ProgressView().tint(TanosiTheme.background) }
                            else { Image(systemName: hasDraft ? "arrow.up" : "mic.fill").font(.system(size: 17, weight: .bold)) }
                        }
                        .frame(width: 42, height: 42)
                        .foregroundStyle(.white)
.background(!textInput && microphoneActivated && voice.isRunning ? Color.red : TanosiTheme.primary, in: Circle())
                    }
 .disabled(starting && !hasDraft)
 .accessibilityLabel(hasDraft ? "질문 보내기" : textInput ? "음성 대화 시작" : voice.isRunning ? "음성 대화 종료" : "음성 대화 시작")
                    .padding(.trailing, 4)
                }
                .frame(minHeight: 50)
                .background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 25))
                .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(TanosiTheme.outline.opacity(0.8), lineWidth: 1))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .background(TanosiTheme.surface)
        }
        .preferredColorScheme(.light)
        .task {
            starting = true
            voice.stop()
            let selectedSessionID = textInput ? sessionID : voiceSessionID
            if selectedSessionID == nil { voice.clearVisibleHistory() }
            await voice.awaitStoppedAudio()
            guard !Task.isCancelled, persistSession else { starting = false; return }
            if textInput {
                voice.startTextChat(speakReplies: false, freshConversation: selectedSessionID == nil, continuingSessionID: selectedSessionID)
            } else {
                voice.start(freshConversation: selectedSessionID == nil, continuingSessionID: selectedSessionID)
            }
            sessionStarted = true
            starting = false
        }
        .onChange(of: voice.phase) { _, phase in
            if phase == .active, persistSession {
                if textInput { sessionID = voice.currentSessionID }
                else { voiceSessionID = voice.currentSessionID }
                textInput = voice.textInput
            }
            if phase == .failed, voice.message == VoiceFailure.invalidProtocol.message,
               !protocolRecoveryAttempted, sessionStarted, persistSession {
                protocolRecoveryAttempted = true
                starting = true
                Task {
                    await voice.awaitStoppedAudio()
                    guard sessionStarted, persistSession else { starting = false; return }
                    if textInput {
                        guard let continuingID = sessionID ?? voice.currentSessionID else { starting = false; return }
                        voice.startTextChat(freshConversation: false, continuingSessionID: continuingID)
                    } else {
                        guard let continuingID = voiceSessionID ?? voice.currentSessionID else { starting = false; return }
                        voice.start(freshConversation: false, continuingSessionID: continuingID)
                    }
                    starting = false
                }
            } else if phase == .failed, queuedQuestion != nil, !queuedQuestionRecoveryAttempted,
                      sessionStarted, persistSession, !starting {
                queuedQuestionRecoveryAttempted = true
                starting = true
                Task {
                    await voice.awaitStoppedAudio()
                    guard sessionStarted, persistSession else { starting = false; return }
                    guard let continuingID = sessionID ?? voice.currentSessionID else { starting = false; return }
                    voice.startTextChat(freshConversation: false, continuingSessionID: continuingID)
                    starting = false
                }
            }
if phase == .idle || phase == .failed { microphoneActivated = false }
        }
        .onChange(of: voice.textReady) { _, ready in
            if ready { submitQueuedQuestionIfReady() }
        }
.onChange(of: voice.isListening) { _, listening in
if listening && !textInput { microphoneActivated = true }
}
        .onDisappear {
            responseScrollTask?.cancel()
            if persistSession, voice.phase == .active || voice.phase == .reconnecting {
                if textInput { sessionID = voice.currentSessionID }
                else { voiceSessionID = voice.currentSessionID }
                textInput = voice.textInput
            }
            sessionStarted = false
            voice.stop()
        }
    }

    private func toggleVoiceMode() {
if textInput { changeMode(to: false) }
else if voice.isRunning {
 voiceSessionID = voice.currentSessionID ?? voiceSessionID
microphoneActivated = false
 voice.stop()
} else { changeMode(to: false, restart: true) }
}
private func changeMode(to typed: Bool, restart: Bool = false) {
guard !starting, sessionStarted, persistSession, restart || textInput != typed else { return }
microphoneActivated = false
withAnimation(.easeInOut(duration: 0.25)) { textInput = typed }
starting = true
Task {
 if voice.isRunning {
  if typed { voiceSessionID = voice.currentSessionID ?? voiceSessionID }
  else { sessionID = voice.currentSessionID ?? sessionID }
  let targetSessionID = typed ? sessionID : voiceSessionID
  await voice.switchInputMode(typed: typed, continuingSessionID: targetSessionID)
 } else {
  await voice.awaitStoppedAudio()
  guard sessionStarted, persistSession else { starting = false; return }
  let targetSessionID = typed ? sessionID : voiceSessionID
  if targetSessionID == nil { voice.clearVisibleHistory() }
  if typed { voice.startTextChat(freshConversation: targetSessionID == nil, continuingSessionID: targetSessionID) }
  else { voice.start(freshConversation: targetSessionID == nil, continuingSessionID: targetSessionID) }
 }
 starting = false
 submitQueuedQuestionIfReady()
}
    }

    private func sendQuestion() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if voice.submitText(text) {
            queuedQuestion = nil
            queuedQuestionRecoveryAttempted = false
            question = ""
            return
        }
        queuedQuestion = text
        guard sessionStarted, persistSession, !starting else { return }
        guard voice.phase == .failed || voice.phase == .idle else { return }
        queuedQuestionRecoveryAttempted = true
        starting = true
        Task {
            await voice.awaitStoppedAudio()
            guard sessionStarted, persistSession else { starting = false; return }
guard let continuingID = sessionID ?? voice.currentSessionID else { starting = false; return }
voice.startTextChat(freshConversation: false, continuingSessionID: continuingID)
            starting = false
        }
    }

    private func submitQueuedQuestionIfReady() {
        guard let queuedQuestion, voice.textReady, sessionStarted, persistSession else { return }
        // The user may have edited or cleared the box while waiting; never send text that is no longer there.
        guard question.trimmingCharacters(in: .whitespacesAndNewlines) == queuedQuestion else {
            self.queuedQuestion = nil
            queuedQuestionRecoveryAttempted = false
            return
        }
        guard voice.submitText(queuedQuestion) else { return }
        self.queuedQuestion = nil
        queuedQuestionRecoveryAttempted = false
        question = ""
    }

    private func scrollToLatest(using reader: ScrollViewProxy, delayNanoseconds: UInt64 = 0) {
        responseScrollTask?.cancel()
        responseScrollTask = Task { @MainActor in
            await Task.yield()
            if delayNanoseconds > 0 {
                do { try await Task.sleep(nanoseconds: delayNanoseconds) } catch { return }
            }
            guard !Task.isCancelled else { return }
            reader.scrollTo("navigation-ai-bottom", anchor: .bottom)
        }
    }

    private func preparePromisedDestination(from line: VoiceLine) {
        guard destination == nil,
              let name = ConversationNavigationRequest.promisedDestination(in: line.text) else { return }
        promisedDestinationTask?.cancel()
        promisedDestinationTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled, destination == nil, !voice.isThinking,
                  voice.lines.last?.id == line.id, voice.lines.last?.text == line.text else { return }
            do { try await preparePromisedDestination(name) } catch { return }
        }
    }
}

@MainActor struct MapAIRouteConfirmationSheet: View {
    let place: PlaceCandidate
    let start: () async throws -> ConversationWalkingResult
    let onGuidanceStarted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var starting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(place.name) 길안내")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(TanosiTheme.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 24)
            Text(place.address)
                .font(.system(size: 16))
                .foregroundStyle(TanosiTheme.muted)
                .lineLimit(2)
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
            Spacer(minLength: 8)
            Button {
                Task {
                    starting = true
                    errorMessage = nil
                    do {
                        let result = try await start()
                        if result.guidanceStarted {
                            dismiss()
                            onGuidanceStarted()
                        } else {
                            errorMessage = result.detail ?? result.failure?.message ?? "길안내를 시작하지 못했어요."
                        }
                    } catch {
                        errorMessage = "길안내를 시작하지 못했어요. 다시 시도해 주세요."
                    }
                    starting = false
                }
            } label: {
                HStack {
                    if starting { ProgressView().tint(.white) }
                    Text("길찾기 시작")
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(.black, in: RoundedRectangle(cornerRadius: 24))
            }
            .disabled(starting)
            .accessibilityIdentifier("map-ai-confirm-guidance")
            Button("취소") { dismiss() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(TanosiTheme.text)
                .frame(maxWidth: .infinity, minHeight: 48)
                .disabled(starting)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TanosiTheme.surface)
        .preferredColorScheme(.light)
        // Swiping the sheet away would not stop the guidance that is already starting.
        .interactiveDismissDisabled(starting)
    }
}
