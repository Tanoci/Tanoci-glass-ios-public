import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

@MainActor struct AccountWithdrawalView: View {
    let firebaseSync: FirebaseLibrarySync?
    let personalization: PhoneHermesPersonalization
    let onBack: () -> Void
    @FocusState private var confirmationFocused: Bool
    @State private var confirmation = ""
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Button {
                            confirmationFocused = false
                            onBack()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 20, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .background(TanosiTheme.surface, in: Circle())
                                .overlay(Circle().strokeBorder(TanosiTheme.outline))
                                .contentShape(Circle())
                    }
                        .accessibilityLabel("뒤로 가기")
                        .disabled(busy)
                        Spacer()
                        Text("회원 탈퇴").font(.headline)
                        Spacer()
                        Color.clear.frame(width: 44, height: 44)
                        }
                    Text("회원 탈퇴").font(.largeTitle.bold()).padding(.top, 48)
                    Text("탈퇴 시 아래 내용이 적용됩니다.").font(.headline).padding(.top, 16)
                    VStack(alignment: .leading, spacing: 14) {
                        Text("• 프로필과 기기·클라우드 기록이 삭제됩니다.")
                        Text("• 서버 개인화 기록과 TANOCI 계정이 삭제되고, 이 앱과의 Google·Apple 로그인 연결이 해제됩니다. Google·Apple 계정 자체는 유지됩니다.")
                        Text("• 삭제된 데이터는 복구할 수 없습니다.")
                            .foregroundStyle(TanosiTheme.danger)
                    }
                    .foregroundStyle(TanosiTheme.muted)
                    Divider().padding(.vertical, 8)
                    Text("확인하려면 아래에 ‘탈퇴하겠습니다.’를 입력해 주세요.")
                        .font(.subheadline).foregroundStyle(TanosiTheme.muted)
                    TextField("탈퇴하겠습니다.", text: $confirmation)
                        .focused($confirmationFocused)
                        .submitLabel(.done)
                        .onSubmit { confirmationFocused = false }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(14)
                        .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(TanosiTheme.outline))
                    if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(TanosiTheme.danger)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background {
                TanosiTheme.background.contentShape(Rectangle())
                    .onTapGesture { confirmationFocused = false }
            }
            Button {
                confirmationFocused = false
                busy = true
                errorText = nil
                performWithdrawal()
            } label: {
                Text("탈퇴하기").font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(confirmation == "탈퇴하겠습니다." && !busy ? TanosiTheme.danger : TanosiTheme.muted,
                            in: RoundedRectangle(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .disabled(confirmation != "탈퇴하겠습니다." || busy)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .overlay {
            if busy {
                ZStack {
                    TanosiTheme.background.ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView().tint(TanosiTheme.text).scaleEffect(1.25)
                        Text("회원 탈퇴 처리 중…").font(.headline)
                    }
                    .foregroundStyle(TanosiTheme.text)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("회원 탈퇴 처리 중")
            }
        }
        .background(TanosiTheme.background)
        .foregroundStyle(TanosiTheme.text)
        .preferredColorScheme(.light)
    }

    private func performWithdrawal() {
        Task {
            do {
                try await AccountLifecycle.withdraw(sync: firebaseSync, personalization: personalization)
                onBack()
            } catch {
                errorText = "탈퇴를 완료하지 못했어요. \(error.localizedDescription)"
                busy = false
            }
        }
    }
}
