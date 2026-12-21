import SwiftUI
import UIKit
import FirebaseAuth
import FirebaseCore
import GoogleSignIn
import AuthenticationServices
import TanosiCore

@MainActor final class FirstUseGateModel: ObservableObject {
    @Published private(set) var completed: Bool?
    @Published private(set) var authenticated = false
    @Published private(set) var activeUserID: String?
    @Published private(set) var authenticationResolved = false
    @Published private(set) var busy = false
    @Published private(set) var authenticationFailed = false
    @Published private(set) var authenticationError: String?
    @Published private(set) var cloudDecisionMade: Bool
    /// "apple" or "google": the sign-in method used last on this device, shown on the login screen.
    @Published private(set) var lastSignInProvider: String?
    /// Set when the signed-in account's cloud state could not be read; the gate shows a retry screen.
    @Published private(set) var accountStateError: String?
    private static let lastSignInProviderKey = AccountLifecycle.lastSignInProviderKey
    private static let installMarkerKey = "tanosi.install-marker.v1"
    /// True only for a new install or a reinstall, never for an update of an existing install.
    private let freshInstall: Bool
    /// The method of the sign-in now in progress.
    private var signingInWith: String?
    private static let guideDecisionKey = AccountStateBackup.guideDecisionKey
    private let defaults: UserDefaults
    private var authHandle: AuthStateDidChangeListenerHandle?
    private var appleNonce: String?

    private func hasCompletedGuide(userID: String) -> Bool {
        defaults.bool(forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.guideDecisionKey, userID: userID))
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Decided before anything registers a device data owner below. An install that ran an
        // earlier version has an owner (set at its first sign-in) even without this marker.
        // The marker itself is written only after the first sign-in state was handled, so an
        // app closed before that still treats the next launch as the reinstall it is.
        freshInstall = defaults.object(forKey: Self.installMarkerKey) == nil
            && PhoneUserProfileStore.shared.registeredDeviceDataOwnerID == nil
        lastSignInProvider = defaults.string(forKey: Self.lastSignInProviderKey)
        cloudDecisionMade = FirebaseLibrarySync.hasConsentDecision(userID: Auth.auth().currentUser?.uid, defaults: defaults)
    }

    deinit {
        if let authHandle { Auth.auth().removeStateDidChangeListener(authHandle) }
    }

    func chooseCloudStorage(_ enabled: Bool) {
        FirebaseLibrarySync.recordConsent(enabled, defaults: defaults)
        cloudDecisionMade = true
        assert(FirebaseLibrarySync.hasConsentDecision(userID: Auth.auth().currentUser?.uid, defaults: defaults))
        AccountStateBackup.schedule()
    }

    func switchAccount() {
        do {
            try AccountLifecycle.signOut(sync: nil)
            // Cleared only once signed out: on failure the retry screen must stay.
            accountStateError = nil
            authenticationFailed = false
            authenticationError = nil
        } catch {
            authenticationFailed = true
            authenticationError = error.localizedDescription
        }
    }
    func load() async {
        guard completed == nil else { return }
        if authHandle == nil {
            authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
                Task { @MainActor [weak self] in
                    // A sign-in in progress resolves the account itself in completeSignIn.
                    guard let self, !self.busy else { return }
                    await self.resolve(user: user, interactive: false)
                }
            }
        }
    }

    /// Stores the method actually used to sign in. A session that only remains from an earlier
    /// install does not say which method was used, so it fills in a value only when none is stored.
    private func rememberProvider(of user: User, interactive: Bool) {
        var provider = interactive ? signingInWith : nil
        if provider == nil, lastSignInProvider == nil {
            let providers = user.providerData.map(\.providerID)
            provider = providers.contains("apple.com") ? "apple" : providers.contains("google.com") ? "google" : nil
        }
        guard let provider else { return }
        defaults.set(provider, forKey: Self.lastSignInProviderKey)
        lastSignInProvider = provider
    }

    func retryAccountState() async {
        accountStateError = nil
        await resolve(user: Auth.auth().currentUser, interactive: true)
    }

    /// The Firebase session lives in the Keychain and survives an app deletion, but the
    /// account state in UserDefaults does not. A reinstalled app therefore found a signed-in
    /// user with no name, guide or consent and showed those screens without a sign-in.
    /// A reinstall always starts at the sign-in screen (showing the last method used); after
    /// signing in, the account state is brought back from the cloud.
    private func resolve(user: User?, interactive: Bool) async {
        defer { defaults.set(true, forKey: Self.installMarkerKey) }
        guard let user, !user.isAnonymous else {
            // Reread: a withdrawal clears the last sign-in method.
            lastSignInProvider = defaults.string(forKey: Self.lastSignInProviderKey)
            completed = false
            PhoneUserProfileStore.shared.load(userID: nil)
            activeUserID = nil
            authenticated = false
            authenticationResolved = true
            return
        }
        let uid = user.uid
        rememberProvider(of: user, interactive: interactive)
        if !interactive && freshInstall && !AccountStateBackup.hasLocalState(uid: uid, defaults: defaults) {
            // A session left in the Keychain by a deleted install: sign in again.
            NSLog("[FirstUseGate] leftover session after reinstall; returning to sign-in")
            GIDSignIn.sharedInstance.signOut()
            do { try AccountLifecycle.signOut(sync: nil) }
            catch {
                completed = false
                authenticated = false
                authenticationResolved = true
            }
            return
        }
        if !AccountStateBackup.hasLocalState(uid: uid, defaults: defaults) {
            authenticationResolved = false
            let snapshot: AccountStateSnapshot?
            do { snapshot = try await AccountStateBackup.fetch(uid: uid) }
            catch {
                // Not the same as "no backup": going on as a new member would let a fresh
                // profile replace the account's real backup. Offer a retry instead.
                let failure = error as NSError
                NSLog("[FirstUseGate] account state fetch failed: %@ (%ld)", failure.domain, failure.code)
                guard Auth.auth().currentUser?.uid == uid else { return }
                completed = false
                accountStateError = "계정 정보를 불러오지 못했어요. 인터넷 연결을 확인하고 다시 시도해 주세요. 다른 기기에서 쓰던 계정이라면 그 기기와 이 기기 모두 iCloud 키체인이 켜져 있어야 해요."
                authenticationResolved = true
                return
            }
            guard Auth.auth().currentUser?.uid == uid else { return }
            if let snapshot {
                AccountStateBackup.apply(snapshot, uid: uid, defaults: defaults)
            }
        }
        accountStateError = nil
        PhoneUserProfileStore.shared.registerDeviceDataOwner(uid)
        cloudDecisionMade = FirebaseLibrarySync.hasConsentDecision(userID: uid, defaults: defaults)
        completed = hasCompletedGuide(userID: uid)
        PhoneUserProfileStore.shared.load(userID: uid)
        activeUserID = uid
        authenticated = true
        authenticationResolved = true
    }

    func finishGuide() async {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { return }
        defaults.set(true, forKey: PhoneUserProfileStore.shared.accountScopedKey(Self.guideDecisionKey, userID: user.uid))
        assert(hasCompletedGuide(userID: user.uid))
        completed = true
        AccountStateBackup.schedule()
    }

    func signInWithGoogle() async {
        guard !busy else { return }
        busy = true
        authenticationFailed = false
        authenticationError = nil
        defer { busy = false }
        do {
            guard let clientID = FirebaseApp.app()?.options.clientID,
                  let presenter = UIApplication.shared.connectedScenes
                    .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else {
                authenticationFailed = true
                return
            }
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
            signingInWith = "google"
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
            guard let idToken = result.user.idToken?.tokenString else {
                authenticationFailed = true
                return
            }
            let credential = GoogleAuthProvider.credential(withIDToken: idToken,
                accessToken: result.user.accessToken.tokenString)
            try await completeSignIn(with: credential)
        } catch {
            let failure = error as NSError
            // Google Sign-In reports user cancellation as code -5.
            authenticationFailed = failure.domain != kGIDSignInErrorDomain || failure.code != -5
            authenticationError = authenticationFailed ? error.localizedDescription : nil
        }
    }

    func prepareAppleSignIn(_ request: ASAuthorizationAppleIDRequest) {
        guard !busy else { return }
        EntryHaptics.tap()
        busy = true
        authenticationFailed = false
        authenticationError = nil
        appleNonce = nil
        do {
            let nonce = try AuthenticationNonce.make()
            request.requestedScopes = [.fullName, .email]
            request.nonce = AuthenticationNonce.sha256(nonce)
            appleNonce = nonce
        } catch {
            busy = false
            authenticationFailed = true
            authenticationError = error.localizedDescription
            return
        }
    }

    func signInWithApple(_ result: Result<ASAuthorization, Error>) async {
        guard busy, let nonce = appleNonce else { return }
        authenticationFailed = false
        authenticationError = nil
        defer { busy = false }
        appleNonce = nil
        do {
            let authorization = try result.get()
            guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = apple.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8) else {
                authenticationFailed = true
                return
            }
            signingInWith = "apple"
            let credential = OAuthProvider.appleCredential(
                withIDToken: idToken, rawNonce: nonce, fullName: apple.fullName)
            try await completeSignIn(with: credential)
            // Keep the Apple grant on the server so withdrawing never has to ask Apple again.
            if let code = apple.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) {
                Task { await AccountLifecycle.storeAppleSignIn(authorizationCode: code) }
            }
        } catch {
            if let error = error as? ASAuthorizationError, error.code == .canceled { return }
            authenticationFailed = true
            let failure = error as NSError
            authenticationError = AuthErrorCode(rawValue: failure.code) == .operationNotAllowed
                ? "Firebase Console에서 Apple 로그인을 켜 주세요. (Authentication → Sign-in method → Apple)"
                : error.localizedDescription
        }
    }

    private func completeSignIn(with credential: AuthCredential) async throws {
        if let user = Auth.auth().currentUser, user.isAnonymous {
            do { _ = try await user.link(with: credential) }
            catch {
                let failure = error as NSError
                guard AuthErrorCode(rawValue: failure.code) == .credentialAlreadyInUse else { throw error }
                // A failed link consumes the one-time Apple token; Firebase returns a credential that can still sign in.
                let retry = failure.userInfo[AuthErrorUserInfoUpdatedCredentialKey] as? AuthCredential ?? credential
                _ = try await Auth.auth().signIn(with: retry)
            }
        } else {
            _ = try await Auth.auth().signIn(with: credential)
        }
        await resolve(user: Auth.auth().currentUser, interactive: true)
    }
}

@MainActor struct FirstUseGate<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @StateObject private var model = FirstUseGateModel()
    @ObservedObject private var userProfile = PhoneUserProfileStore.shared
    @State private var finishingProfile = false
    @StateObject private var permissions = AppPermissionCenter()
    /// Decided when the entry steps reach it, again for each signed-in account. Permissions belong to the
    /// device, so an existing account sees it only when something is left to ask; an account in sign-up
    /// (new, or joined again after withdrawing) always sees it.
    @State private var permissionStep: PermissionPromptPolicy.Presentation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if model.completed == nil || !model.authenticationResolved {
                EntryScreen(isCharged: true)
            } else if let error = model.accountStateError {
                FirstEntryPermissionView(
                    title: "계정 정보를 불러오지 못했어요",
                    message: error,
                    primaryTitle: "다시 시도",
                    onSwitchAccount: model.switchAccount,
                    primaryAction: { Task { await model.retryAccountState() } }
                )
            } else if !model.authenticated {
                FirstLoginView(model: model)
                    .transition(.opacity)
            } else if userProfile.profile == nil || finishingProfile {
                UserProfileView(onSwitchAccount: model.switchAccount, onFinished: {
                    finishingProfile = false
                }) { draft in
                    finishingProfile = true
                    let saved = userProfile.save(draft)
                    if !saved { finishingProfile = false }
                    return saved
                }
            } else if !model.cloudDecisionMade {
                CloudStorageConsentView(onSwitchAccount: model.switchAccount) {
                    model.chooseCloudStorage(true)
                }
            } else if permissionStep == nil {
                // Replaces the former calendar-only step. Existing users reach it right before the app.
                EntryScreen(isCharged: true)
                    .task {
                        // The guide is not finished yet: this account is signing up.
                        let presentation = await permissions.evaluate(firstEntry: model.completed == false)
                        if presentation != .skip { permissions.markShown() }
                        permissionStep = presentation
                    }
            } else if permissionStep != .skip {
                PermissionOverviewView(
                    center: permissions,
                    onFinish: { permissionStep = .skip },
                    onClose: {
                        permissions.markDismissed()
                        permissionStep = .skip
                    }
                )
                .transition(.opacity)
            } else if model.completed == false {
                // The usage guide comes only after sign-in and sign-up are finished.
                FirstUseGuideView(busy: model.busy, authenticationFailed: model.authenticationFailed) {
                    Task { await model.finishGuide() }
                }
            } else if model.completed == true && model.authenticated {
                content().id(model.activeUserID)
            } else {
                EntryScreen(isCharged: true)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: model.authenticated)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: finishingProfile)
        // A withdrawal or account switch in the same launch: decide again for the next account.
        .onChange(of: model.activeUserID) { _, _ in permissionStep = nil }
        .task { await model.load() }
    }
}
