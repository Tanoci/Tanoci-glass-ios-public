import EventKit
import SwiftUI
import UIKit
import FirebaseAuth
import FirebaseCore
import GoogleSignIn
import AuthenticationServices
import TanosiCore

@MainActor struct FirstUseGuideView: View {
    var busy = false
    var authenticationFailed = false
    let onClose: () -> Void
    @State private var progress = FirstUseGuideProgress()
    @State private var connectionStep = 0
    @State private var selectedButton = 0
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("TANOCI").font(.system(size: 14, weight: .black)).tracking(3)
                    .foregroundStyle(.white)
                Spacer()
                Button("건너뛰기") { EntryHaptics.typing(); onClose() }
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7))
                    .frame(minHeight: 44).disabled(busy).accessibilityIdentifier("guide-skip")
            }
            .padding(.horizontal, 24)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AnimatedEntryPhrase(phrases: [progress.page == 0 ? "먼저 안경을 연결해요." : "두 버튼을 익혀 보세요."], typing: true)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    AnimatedEntryPhrase(phrases: [progress.page == 0
                        ? "순서대로 눌러 연결 방법을 확인하세요."
                        : "안경 옆면의 버튼을 눌러 기능을 살펴보세요."], typing: true)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                    if progress.page == 0 { connectionContent.padding(.top, 48) }
                    else { buttonContent.padding(.top, 48) }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 28)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .id(progress.page)

            VStack(spacing: 14) {
                HStack(spacing: 6) {
                    ForEach(0..<FirstUseGuideProgress.pageCount, id: \.self) { index in
                        Capsule().fill(index == progress.page ? Color.white : .white.opacity(0.25))
                            .frame(width: index == progress.page ? 24 : 7, height: 5)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("2단계 중 \(progress.page + 1)단계")
                HStack(spacing: 12) {
                    if progress.page > 0 || connectionStep > 0 {
                        Button("이전") {
                            EntryHaptics.typing()
                            withAnimation(.easeInOut(duration: 0.25)) {
                                if progress.page > 0 && selectedButton == 1 { selectedButton = 0 }
                                else if progress.page > 0 { progress.previous(); connectionStep = 2 }
                                else { connectionStep -= 1 }
                            }
                        }
                        .frame(minWidth: 72, minHeight: 54)
                        .foregroundStyle(.white.opacity(0.8))
                        .accessibilityIdentifier("guide-previous")
                    }
                    Button {
                        EntryHaptics.typing()
                        withAnimation(.easeInOut(duration: 0.25)) {
                            if progress.page == 0 && connectionStep < 2 { connectionStep += 1 }
                            else if !progress.isLast { progress.next(); selectedButton = 0 }
                            else if selectedButton == 0 { selectedButton = 1 }
                            else { onClose() }
                        }
                    } label: {
                        Text(progress.isLast && selectedButton == 1 ? "계속하기" : "다음")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(.white, in: RoundedRectangle(cornerRadius: 13))
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("guide-next")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
            .frame(maxWidth: 520)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var connectionContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<3, id: \.self) { index in
                HStack(alignment: .top, spacing: 20) {
                    Text("0\(index + 1)")
                        .font(.title2.weight(.bold)).monospacedDigit()
                        .foregroundStyle(connectionStep == index ? .white : .white.opacity(0.4))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(["안경 켜기", "홈에서 연결 화면 열기", "안경 선택·이름 확인"][index])
                            .font(.headline)
                            .foregroundStyle(.white)
                        if connectionStep == index {
                            AnimatedEntryPhrase(phrases: [[
                                "빨간 버튼을 약 3초간 길게 눌러 전원을 켜 주세요.",
                                "iPhone의 Bluetooth를 켜고 홈의 안경 카드를 눌러 연결 화면을 여세요.",
                                "처음 연결할 때는 ‘다른 기기’에서 M08I처럼 표시된 안경 모델명을 누르세요. 연결 후 ‘나의 기기’에서 다시 확인할 수 있어요."
                            ][index]], typing: true, emphasizedPhrases: [
                                ["빨간 버튼", "3초"],
                                ["Bluetooth", "홈의 안경 카드"],
                                ["다른 기기", "M08I", "안경 모델명", "나의 기기"]
                            ][index])
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 22)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(.white.opacity(0.2)).frame(height: 1)
                }
                .accessibilityIdentifier("guide-connection-\(index)")
            }
            Text("안경 연결은 안내를 마친 뒤 홈 화면에서 확인할 수 있어요.")
                .font(.caption).foregroundStyle(.white.opacity(0.5))
                .padding(.top, 26)
        }
    }

    private var buttonContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geometry in
                buttonMarker(selectedButton)
                    .position(x: geometry.size.width * (selectedButton == 0 ? 0.56 : 0.69),
                              y: geometry.size.height * 0.15)
                Image("tanoci_glasses_side")
                    .resizable().scaledToFit()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .frame(height: 190)
            HStack(spacing: 32) {
                buttonLabel("긴 버튼", index: 0)
                buttonLabel("빨간 버튼", index: 1)
            }
            .padding(.top, 32)
            Rectangle().fill(.white.opacity(0.2)).frame(height: 1)
                .padding(.top, 34)
            AnimatedEntryPhrase(phrases: [selectedButton == 0
                ? "긴 버튼을 한 번 누르면 AI 대화가 시작돼요."
                : "빨간 버튼을 한 번 누르면 사진을 찍고, 두 번 누르면 동영상 촬영을 시작해요."],
                typing: true,
                emphasizedPhrases: selectedButton == 0
                    ? ["긴 버튼", "한 번", "AI 대화"]
                    : ["빨간 버튼", "한 번", "사진", "두 번", "동영상 촬영"])
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
                .id(selectedButton)
                .padding(.top, 34)
            Text("촬영·녹음 전에 주변 사람에게 알리고 동의를 구하세요.")
                .font(.caption).foregroundStyle(.white.opacity(0.5))
                .padding(.top, 20)
        }
    }

    private func buttonMarker(_ index: Int) -> some View {
        let glow = index == 0 ? Color.white : Color.red
        return Button {
            EntryHaptics.typing()
            withAnimation(.easeInOut(duration: 0.22)) { selectedButton = index }
        } label: {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [glow.opacity(0.95), glow.opacity(0.45), .clear],
                                         center: .center, startRadius: 2, endRadius: 38))
                    .frame(width: index == 0 ? 76 : 54, height: index == 0 ? 64 : 54)
                    .blur(radius: 5)
                    .scaleEffect(reduceMotion ? 1 : (pulse ? 1.12 : 0.9))
                Capsule()
                    .stroke(glow, lineWidth: 2)
                    .frame(width: index == 0 ? 40 : 19, height: index == 0 ? 18 : 19)
                    .shadow(color: glow, radius: 9)
                    .scaleEffect(reduceMotion ? 1 : (pulse ? 1.08 : 0.96))
            }
            .frame(width: 64, height: 64)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(index == 0 ? "긴 버튼, AI 대화" : "빨간 버튼, 사진과 동영상")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) { pulse = true }
        }
    }

    private func buttonLabel(_ title: String, index: Int) -> some View {
        Button {
            EntryHaptics.typing()
            withAnimation(.easeInOut(duration: 0.22)) { selectedButton = index }
        } label: {
            Text(title).font(.headline)
                .foregroundStyle(selectedButton == index
                    ? (index == 1 ? Color.red : Color.white)
                    : .white.opacity(0.5))
                .padding(.vertical, 9)
                .overlay(alignment: .bottom) {
                    if selectedButton == index {
                        Rectangle().fill(index == 1 ? Color.red : Color.white).frame(height: 2)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}
