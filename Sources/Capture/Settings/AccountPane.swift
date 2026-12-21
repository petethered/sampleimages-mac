import AppKit
import CaptureCore
import SwiftUI

struct AccountPane: View {
    let model: AppModel
    @State private var email = ""
    @State private var password = ""
    @State private var deviceName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space14) {
            if let account = model.account {
                AccountHeader(email: account.email.isEmpty ? "Signed in (offline)" : account.email,
                              status: status(account), statusColor: account.verified ? DesignTokens.ok : DesignTokens.busy,
                              initial: account.email.first.map { String($0).uppercased() })
                SettingsGrid {
                    SettingsRow(label: "This Mac") { Text(model.deviceName) }
                    SettingsRow(label: "Live updates") {
                        Hint(model.liveUpdatesOn
                             ? "On: captures from your other devices appear in the menu as they're made."
                             : "Off: they'll appear when SampleImages next connects.")
                    }
                    SettingsRow(label: "") {
                        Button("Sign out") { model.signOut() }
                        Hint("Removes this Mac's sign-in from the Keychain. To remove it from your account too, sign it out on the web under Settings → Devices.")
                    }
                }
            } else {
                AccountHeader(email: "Not signed in", status: "Sign in to upload your captures and get their links.",
                              statusColor: .secondary, initial: nil)
                SettingsGrid {
                    SettingsRow(label: "Email") {
                        TextField("", text: $email, prompt: Text("you@example.com")).textContentType(.username)
                    }
                    SettingsRow(label: "Password") {
                        SecureField("", text: $password).textContentType(.password)
                    }
                    SettingsRow(label: "This Mac") {
                        TextField("", text: $deviceName)
                        Hint("How this Mac appears in your devices on the web.")
                    }
                    SettingsRow(label: "") {
                        if let error = model.signInError {
                            Text(error).foregroundStyle(DesignTokens.problem).font(DesignTokens.meta)
                        }
                        Button(model.signingIn ? "Signing in…" : "Sign in") {
                            Task {
                                await model.signIn(email: email, password: password, deviceName: deviceName)
                                if model.account != nil { password = "" }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.signingIn || email.isEmpty || password.isEmpty)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .onAppear { if deviceName.isEmpty { deviceName = model.deviceName } }
    }

    private func status(_ account: AppModel.Account) -> String {
        let email = account.verified ? "Verified" : "Not verified yet: check your inbox"
        return model.liveUpdatesOn ? "\(email) · live updates on" : email
    }
}

/// The account at a glance: an initial in the accent colour and the account's state.
struct AccountHeader: View {
    let email: String
    let status: String
    let statusColor: Color
    let initial: String?

    var body: some View {
        HStack(spacing: DesignTokens.space14) {
            ZStack {
                Circle().fill(initial == nil ? AnyShapeStyle(DesignTokens.control) : AnyShapeStyle(DesignTokens.accent))
                if let initial {
                    Text(initial).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 18)).foregroundStyle(.secondary)
                }
            }
            .frame(width: DesignTokens.avatar, height: DesignTokens.avatar)
            VStack(alignment: .leading, spacing: 3) {
                Text(email).font(DesignTokens.settingsHeader).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    if initial != nil { Circle().fill(statusColor).frame(width: 6, height: 6) }
                    Text(status).font(DesignTokens.meta).foregroundStyle(statusColor)
                }
            }
        }
        .padding(.leading, DesignTokens.settingsLabelWidth - DesignTokens.avatar)
        .padding(.bottom, DesignTokens.space4)
    }
}
