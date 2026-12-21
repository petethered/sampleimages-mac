import CaptureCore
import Foundation
import Observation

/// Signing in and out, and keeping the account's details current. Signing in starts live
/// updates; signing out (here, or a token revoked on the web) stops them.
@MainActor
@Observable
final class AccountSession {
    struct Account: Equatable {
        var email: String
        var verified: Bool
    }

    /// Nil when signed out.
    private(set) var account: Account? {
        didSet { engine.signedIn = account != nil }
    }
    private(set) var signInError: String?
    private(set) var signingIn = false

    @ObservationIgnored private let api: CaptureAPI
    @ObservationIgnored private let tokens: TokenStoring
    @ObservationIgnored private let queue: UploadQueue
    @ObservationIgnored private let engine: CaptureEngine
    @ObservationIgnored private let realtime: RealtimeRunner

    init(api: CaptureAPI, tokens: TokenStoring, queue: UploadQueue, engine: CaptureEngine, realtime: RealtimeRunner) {
        self.api = api
        self.tokens = tokens
        self.queue = queue
        self.engine = engine
        self.realtime = realtime
    }

    var hasToken: Bool { tokens.read() != nil }

    func signIn(email: String, password: String, deviceName: String) async {
        signingIn = true
        signInError = nil
        defer { signingIn = false }
        let email = email.trimmingCharacters(in: .whitespaces)
        do {
            let result = try await api.signIn(email: email, password: password, deviceName: deviceName)
            try tokens.write(result.token)
            account = Account(email: email, verified: result.emailVerified)
            await queue.resumeAfterSignIn()
            await loadAccount()
            realtime.start()
        } catch let error as APIError {
            signInError = Self.signInMessage(error)
        } catch {
            // The server already made a device for this sign-in; it shows under Devices on the web.
            signInError = "Couldn't save the sign-in to the Keychain. Try again; you can remove the extra device under Devices on sampleimages.com."
        }
    }

    func signOut() {
        tokens.delete()
        account = nil
        realtime.stop()
    }

    func loadAccount() async {
        do {
            let me = try await api.me()
            account = Account(email: me.email, verified: me.emailVerified)
            if me.emailVerified { await queue.kick() }
        } catch APIError.unauthorized {
            signOut()
        } catch {
            // Offline: keep whatever we knew; uploads retry on their own.
            if account == nil, tokens.read() != nil { account = Account(email: "", verified: true) }
        }
    }

    /// The upload queue changed a record: a 401 may mean the token was revoked, and an upload
    /// may mean the account was verified meanwhile.
    func afterRecordChange(_ record: CaptureRecord) async {
        await signOutIfTokenRevoked()
        if record.status == .uploaded { await refreshAccountIfStale() }
    }

    /// A 401 from the queue usually means the token was revoked (signed out on the web). It can
    /// also be a request that left before a fresh sign-in, so ask the server before deleting anything.
    private func signOutIfTokenRevoked() async {
        guard await queue.signedOut, tokens.read() != nil else { return }
        do {
            _ = try await api.me()
            await queue.resumeAfterSignIn()
        } catch APIError.unauthorized {
            signOut()
            engine.announce("Signed out. Sign in again to upload.")
        } catch {
            // Offline: leave it; the next kick or sign-in sorts it out.
        }
    }

    /// After an offline launch, or while waiting on verification, the account details are stale.
    func refreshAccountIfStale() async {
        guard let account, account.email.isEmpty || !account.verified else { return }
        await loadAccount()
    }

    static func signInMessage(_ error: APIError) -> String {
        switch error {
        case .invalidLogin: "That email and password don't match an account."
        case .rateLimited: "Too many sign-in attempts. Wait 15 minutes and try again."
        case .network: "Can't reach api.sampleimages.com. Check your connection."
        default: "Sign-in failed. Try again in a minute."
        }
    }
}
