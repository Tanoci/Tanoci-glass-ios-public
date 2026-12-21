import EventKit
import SwiftUI
import UIKit
import FirebaseAuth
import FirebaseCore
import GoogleSignIn
import AuthenticationServices
import TanosiCore

// FirstUseGuide.kt uses its own light mint palette, unlike the main app.
@MainActor struct FirstEntryPermissionView: View {
    let title: String
    let message: String
    let primaryTitle: String
    var secondaryTitle: String? = nil
    var secondaryIsText = false
    var onSwitchAccount: (() -> Void)?
    var busy = false
    var errorText: String?
    let primaryAction: () -> Void
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text("TANOCI").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let onSwitchAccount {
                    Button("다른 계정") { onSwitchAccount() }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("switch-account")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(message).font(.body).foregroundStyle(.secondary).lineSpacing(6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 32)
            }
            if busy { ProgressView().frame(maxWidth: .infinity) }
            if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
            Button(action: primaryAction) {
                Text(primaryTitle).frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(.white)
            }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            if let secondaryTitle, let secondaryAction {
                if secondaryIsText {
                    Button(action: secondaryAction) {
                        Text(secondaryTitle)
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                } else {
                    Button(action: secondaryAction) { Text(secondaryTitle).frame(maxWidth: .infinity, minHeight: 44) }
                        .buttonStyle(.bordered)
                        .disabled(busy)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TanosiTheme.background.ignoresSafeArea())
        .foregroundStyle(TanosiTheme.text)
        .tint(TanosiTheme.text)
        .preferredColorScheme(.light)
    }
}

/// Cloud storage is the default: there is no device-only choice here. The agree button
/// appears only after the checkbox is ticked. It can still be turned off in Settings.
@MainActor struct CloudStorageConsentView: View {
    var onSwitchAccount: (() -> Void)?
    let onAgree: () -> Void
    @State private var agreed = false
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text("TANOCI").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let onSwitchAccount {
                    Button("다른 계정") { onSwitchAccount() }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("switch-account")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("기록을 클라우드에\n안전하게 보관해요").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("AI 대화·메모·회의·사진·영상·녹음을 암호화해 클라우드에 보관해요. 앱을 다시 설치하거나 같은 계정으로 로그인하면 그대로 이어서 볼 수 있어요. 기록 내용은 보호되지만 종류·크기·저장 시각은 서비스 운영에 사용될 수 있고, 모바일 데이터가 사용될 수 있어요.")
                        .font(.body).foregroundStyle(.secondary).lineSpacing(6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 32)
            }
            HStack(alignment: .top, spacing: 10) {
                Button {
                    EntryHaptics.tap()
                    agreed.toggle()
                } label: {
                    Image(systemName: agreed ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("클라우드 저장과 개인정보 처리에 동의합니다")
                .accessibilityAddTraits(agreed ? .isSelected : [])
                .accessibilityIdentifier("cloud-consent-checkbox")
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        EntryHaptics.tap()
                        agreed.toggle()
                    } label: {
                        Text("클라우드 저장과 개인정보 처리에 동의합니다")
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                    Button {
                        if let url = URL(string: "https://tanoci.co.kr/privacy") { openURL(url) }
                    } label: {
                        Text("개인정보 처리방침")
                            .font(.footnote)
                            .underline()
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("privacy-policy-link")
                }
            }
            // Always visible; it only becomes tappable once the checkbox is ticked.
            Button(action: onAgree) {
                Text("동의하기")
                    .font(.body.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!agreed)
            .accessibilityIdentifier("cloud-consent-agree")
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: agreed)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TanosiTheme.background.ignoresSafeArea())
        .foregroundStyle(TanosiTheme.text)
        .tint(TanosiTheme.text)
        .preferredColorScheme(.light)
    }
}

@MainActor enum EntryHaptics {
    private static let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private static let typingGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let eraseGenerator = UIImpactFeedbackGenerator(style: .medium)
    static func soft() {
        softGenerator.impactOccurred(intensity: 0.28)
        softGenerator.prepare()
    }
    static func typing() {
        typingGenerator.impactOccurred(intensity: 0.85)
        typingGenerator.prepare()
    }
    static func erase() {
        eraseGenerator.impactOccurred(intensity: 1.0)
        eraseGenerator.prepare()
    }
    static func prepareTyping() { typingGenerator.prepare() }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55) }
}

@MainActor struct AnimatedEntryPhrase: View {
    let phrases: [String]
    var typing = false
    var strongEraseHaptics = false
    var emphasizedPhrases: [String] = []
    var delayNanoseconds: UInt64 = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed = ""
    @State private var phraseIndex = 0

    private var styledText: AttributedString {
        var text = AttributedString(displayed)
        for phrase in emphasizedPhrases {
            if let range = text.range(of: phrase) {
                text[range].foregroundColor = .white
                text[range].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return text
    }

    var body: some View {
        Text(styledText)
            .accessibilityLabel(phrases[phraseIndex])
            .task {
                guard !phrases.isEmpty else { return }
                if reduceMotion { displayed = phrases[0]; return }
                if delayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: delayNanoseconds)
                    guard !Task.isCancelled else { return }
                }
                while !Task.isCancelled {
                    let units = typing
                        ? phrases[phraseIndex].map(String.init)
                        : phrases[phraseIndex].split(separator: " ").map(String.init)
                    for count in 1...max(units.count, 1) {
                        guard !Task.isCancelled else { return }
                        displayed = units.prefix(count).joined(separator: typing ? "" : " ")
                        if typing { EntryHaptics.typing() } else { EntryHaptics.soft() }
                        try? await Task.sleep(nanoseconds: typing ? 75_000_000 : 220_000_000)
                    }
                    guard phrases.count > 1 else { return }
                    try? await Task.sleep(nanoseconds: typing ? 650_000_000 : 950_000_000)
                    guard !Task.isCancelled else { return }
                    let characters = Array(displayed)
                    var remaining = characters.count
                    while remaining > 0 {
                        guard !Task.isCancelled else { return }
                        remaining = max(0, remaining - (typing ? 2 : 1))
                        displayed = String(characters.prefix(remaining))
                        if typing && strongEraseHaptics {
                            EntryHaptics.erase()
                        } else if (characters.count - remaining).isMultiple(of: typing ? 4 : 3) || remaining == 0 {
                            if typing { EntryHaptics.typing() } else { EntryHaptics.soft() }
                        }
                        try? await Task.sleep(nanoseconds: typing ? 22_000_000 : 42_000_000)
                    }
                    guard !Task.isCancelled else { return }
                    phraseIndex = (phraseIndex + 1) % phrases.count
                    try? await Task.sleep(nanoseconds: 130_000_000)
                }
            }
    }
}

/// Small tag on the sign-in button used last on this device.
private struct LastSignInBadge: View {
    let onDark: Bool

    var body: some View {
        Text("마지막 로그인")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(onDark ? Color.black : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(onDark ? Color.white : Color.black, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.black.opacity(onDark ? 1 : 0), lineWidth: 1))
            .offset(x: -14, y: -11)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor struct FirstLoginView: View {
    @ObservedObject var model: FirstUseGateModel

    var body: some View {
        GeometryReader { _ in
            VStack(spacing: 0) {
                Spacer(minLength: 20)
                VStack(spacing: 18) {
                    Image("tanoci_wordmark")
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .foregroundStyle(TanosiTheme.text)
                        .frame(width: 112)
                        .offset(y: 22)
                        .accessibilityLabel("타노시")
                    AnimatedEntryPhrase(phrases: [
                        "AI 글래스로 일상을 더 자유롭게.",
                        "궁금할 땐 바로 물어보세요.",
                        "낯선 말도 자연스럽게 이해하세요.",
                        "지나간 순간도 다시 꺼내세요.",
                        "TANOCI와 함께 시작해요."
                    ], typing: true, strongEraseHaptics: true)
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(TanosiTheme.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 100)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 36)

                Spacer(minLength: 20)

                VStack(spacing: 12) {
                    if model.authenticationFailed {
                        Text(model.authenticationError ?? "로그인하지 못했어요. 연결을 확인하고 다시 시도해 주세요.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                    ZStack {
                        SignInWithAppleButton(.continue) { request in
                            model.prepareAppleSignIn(request)
                        } onCompletion: { result in
                            Task { await model.signInWithApple(result) }
                        }
                        .signInWithAppleButtonStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 60)
                        .overlay {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16).fill(.black)
                                HStack(spacing: 12) {
                                    Image(systemName: "apple.logo")
                                    Text("Apple로 계속하기")
                                        .font(.system(size: 18, weight: .bold))
                                }
                                .foregroundStyle(.white)
                            }
                            .allowsHitTesting(false)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .opacity(model.busy ? 0 : 1)
                        .allowsHitTesting(!model.busy)
                        .accessibilityHidden(model.busy)
                        .accessibilityLabel(model.lastSignInProvider == "apple" ? "Apple로 계속하기, 마지막 로그인" : "Apple로 계속하기")
                        .accessibilityIdentifier("apple-sign-in")
                        if model.busy {
                            HStack(spacing: 12) {
                                ProgressView().tint(TanosiTheme.muted)
                                Text("로그인 중…").font(.system(size: 18, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("sign-in-progress")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .overlay(alignment: .topTrailing) {
                        if !model.busy, model.lastSignInProvider == "apple" { LastSignInBadge(onDark: true) }
                    }
                    if !model.busy {
                        Button {
                            EntryHaptics.tap()
                            Task { await model.signInWithGoogle() }
                        } label: {
                            HStack(spacing: 12) {
                                Image("google_mark").resizable().frame(width: 20, height: 20)
                                Text("Google로 계속하기")
                                    .font(.system(size: 18, weight: .bold))
                            }
                            .foregroundStyle(TanosiTheme.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 60)
                            .background(.white, in: RoundedRectangle(cornerRadius: 16))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16)
                                    .strokeBorder(TanosiTheme.outline, lineWidth: 1.5)
                            }
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .topTrailing) {
                            if model.lastSignInProvider == "google" { LastSignInBadge(onDark: false) }
                        }
                        .accessibilityLabel(model.lastSignInProvider == "google" ? "Google로 계속하기, 마지막 로그인" : "Google로 계속하기")
                        .accessibilityIdentifier("google-sign-in")
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 440)
                .padding(.bottom, 48)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(TanosiTheme.background.ignoresSafeArea())
        .preferredColorScheme(.light)
        .onAppear { EntryHaptics.prepareTyping() }
    }
}
