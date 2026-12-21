import SwiftUI
import TanosiCore

@MainActor struct UserProfileView: View {
    let profile: UserProfile?
    let onSave: (UserProfile) -> Bool
    var onSwitchAccount: (() -> Void)?
    var onFinished: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var nameFocused: Bool
    @State private var page = 0
    @State private var name: String
    @State private var selected: Set<String>
    @State private var saveFailed = false
    @State private var selectionLimitReached = false
    @State private var centerVisible = false
    @State private var centerText = ""
    @State private var sequenceTask: Task<Void, Never>?

    private static let categories: [(String, [(String, String)])] = [
        ("금융 · 시사", [
            ("주식", "chart.line.uptrend.xyaxis"), ("경제", "chart.bar")
        ]),
        ("스포츠 · 운동", [
            ("스포츠", "sportscourt"), ("축구", "soccerball"),
            ("야구", "baseball"), ("골프", "figure.golf"),
            ("러닝", "figure.run"), ("헬스", "dumbbell"),
            ("등산", "mountain.2"), ("낚시", "fish")
        ]),
        ("취미 · 기술", [
            ("자동차", "car"), ("IT·기기", "desktopcomputer"),
            ("음악", "music.note"), ("영화", "film"),
            ("사진", "camera"), ("게임", "gamecontroller"),
            ("독서", "book")
        ]),
        ("일상 · 여행", [
            ("여행", "airplane"), ("맛집", "fork.knife"),
            ("카페", "cup.and.saucer")
        ])
    ]
    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    private var previousInterests: [(String, String)] {
        (profile?.interests ?? [])
            .filter { old in !Self.categories.contains(where: { group in group.1.contains(where: { $0.0 == old }) }) }
            .map { ($0, "star") }
    }

    private var canProceed: Bool {
        page == 0 ? UserProfile.isValidName(name) : UserProfile(name: name, interests: selected) != nil
    }

    init(profile: UserProfile? = nil, onSwitchAccount: (() -> Void)? = nil,
         onFinished: (() -> Void)? = nil, onSave: @escaping (UserProfile) -> Bool) {
        self.profile = profile
        self.onSwitchAccount = onSwitchAccount
        self.onFinished = onFinished
        self.onSave = onSave
        _name = State(initialValue: profile?.name ?? "")
        _selected = State(initialValue: Set(profile?.interests ?? []))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if centerVisible {
                Text(centerText)
                    .font(.system(size: 29, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                    .accessibilityLabel(centerText)
            } else {
                form.transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onDisappear { sequenceTask?.cancel() }
    }

    private var form: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        if page == 1 {
                            Button {
                                EntryHaptics.tap()
                                withAnimation(.easeInOut(duration: 0.3)) { page = 0 }
                            } label: {
                                Image(systemName: "chevron.left").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("이전")
                        } else if profile != nil {
                            Button {
                                EntryHaptics.tap()
                                dismiss()
                            } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("취소")
                        }
                        Spacer()
                        if let onSwitchAccount {
                            Button {
                                EntryHaptics.tap()
                                onSwitchAccount()
                            } label: {
                                Text("다른 계정").font(.subheadline.weight(.semibold))
                            }
                            .accessibilityIdentifier("switch-account")
                        }
                    }
                    .frame(height: 52)
                    .onTapGesture { nameFocused = false }
                    .overlay {
                        Text("TANOCI")
                            .font(.system(size: 18, weight: .black))
                            .tracking(2)
                            .allowsHitTesting(false)
                    }

                    HStack(spacing: 8) {
                        Capsule().fill(.white)
                        Capsule().fill(page == 1 ? .white : .white.opacity(0.25))
                    }
                    .frame(height: 3)
                    .padding(.top, 20)
                    .accessibilityLabel("2단계 중 \(page + 1)단계")

                    VStack(alignment: .leading, spacing: 14) {
                        AnimatedEntryPhrase(phrases: [
                            page == 0 ? "이름을 알려주세요" : "관심사를 선택해주세요"
                        ], typing: true)
                        .font(.system(size: 31, weight: .bold))
                        .frame(minHeight: 45, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        AnimatedEntryPhrase(phrases: [
                            page == 0
                                ? "앞으로 어떻게 불러드리면 될까요?"
                                : "관심 있는 주제를 골라주세요. 최대 8개까지 선택할 수 있어요."
                        ], typing: true, delayNanoseconds: 900_000_000)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 54)
                    .id(page)
                    .onTapGesture { nameFocused = false }

                    if page == 0 {
                        VStack(alignment: .leading, spacing: 14) {
                            TextField("이름을 입력해주세요", text: $name)
                                .font(.system(size: 23, weight: .medium))
                                .textContentType(.name)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused($nameFocused)
                                .onSubmit { nameFocused = false }
                                .tint(.white)
                                .accessibilityIdentifier("profile-name")
                            Rectangle()
                                .fill(nameFocused ? .white : .white.opacity(0.35))
                                .frame(height: nameFocused ? 2 : 1)
                            Text("최대 30자")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        .padding(.top, 72)
                    } else {
                        VStack(alignment: .leading, spacing: 28) {
                            ForEach(Self.categories.indices, id: \.self) { index in
                                interestCategory(Self.categories[index].0, items: Self.categories[index].1)
                            }
                            if !previousInterests.isEmpty {
                                interestCategory("기존 관심사", items: previousInterests)
                            }
                        }
                        .padding(.top, 38)
                        if selectionLimitReached {
                            Text("최대 8개까지 선택할 수 있어요.")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.7))
                                .padding(.top, 12)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 30)
                .background(Color.black.contentShape(Rectangle()).onTapGesture { nameFocused = false })
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.black.contentShape(Rectangle()).onTapGesture { nameFocused = false })
            footer
        }
    }

    private var footer: some View {
        VStack(spacing: 9) {
            if saveFailed {
                Text("프로필을 저장하지 못했어요. 다시 시도해 주세요.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button(action: advance) {
                Text(page == 0 ? "다음" : (profile == nil ? "시작하기" : "저장하기"))
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(canProceed ? .white : .white.opacity(0.4),
                                in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(!canProceed)
            .accessibilityIdentifier(page == 0 ? "profile-next" : "profile-save")
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .background(Color.black)
    }

    private func advance() {
        nameFocused = false
        EntryHaptics.tap()
        if page == 0 {
            guard UserProfile.isValidName(name) else { return }
            if reduceMotion { page = 1; return }
            beginSequence {
                await type("반갑습니다, \(name.trimmingCharacters(in: .whitespacesAndNewlines))님!")
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    centerVisible = false
                    page = 1
                }
            }
        } else if let draft = UserProfile(name: name, interests: selected) {
            if reduceMotion {
                saveFailed = !onSave(draft)
                if !saveFailed { complete() }
                return
            }
            beginSequence {
                await type("데이터를 저장 중입니다…")
                guard !Task.isCancelled else { return }
                let saved = onSave(draft)
                if !saved {
                    saveFailed = true
                    withAnimation { centerVisible = false }
                    return
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
                await erase()
                guard !Task.isCancelled else { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await type("TANOCI")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                complete()
            }
        }
    }

    private func beginSequence(_ action: @escaping @MainActor () async -> Void) {
        sequenceTask?.cancel()
        centerText = ""
        withAnimation(.easeInOut(duration: 0.25)) { centerVisible = true }
        sequenceTask = Task { await action() }
    }

    private func type(_ phrase: String) async {
        for character in phrase {
            guard !Task.isCancelled else { return }
            centerText.append(character)
            EntryHaptics.typing()
            try? await Task.sleep(nanoseconds: 75_000_000)
        }
    }

    private func erase() async {
        var characters = Array(centerText)
        while !characters.isEmpty {
            guard !Task.isCancelled else { return }
            characters.removeLast(min(2, characters.count))
            centerText = String(characters)
            EntryHaptics.typing()
            try? await Task.sleep(nanoseconds: 22_000_000)
        }
    }

    private func complete() {
        if let onFinished { onFinished() } else { dismiss() }
    }

    private func interestCategory(_ title: String, items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.62))
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(items.indices, id: \.self) { index in
                    interestButton(items[index].0, icon: items[index].1)
                }
            }
        }
    }

    private func interestButton(_ title: String, icon: String) -> some View {
        let isSelected = selected.contains(title)
        return Button {
            if isSelected {
                selected.remove(title)
                selectionLimitReached = false
            } else if selected.count < 8 {
                selected.insert(title)
                selectionLimitReached = false
            } else {
                selectionLimitReached = true
            }
            EntryHaptics.tap()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 20)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isSelected ? .black : .white)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(isSelected ? .white : .white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.white.opacity(isSelected ? 0 : 0.22), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
