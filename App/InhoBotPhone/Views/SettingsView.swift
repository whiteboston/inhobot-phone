import InhoBotCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Shown as a page under More rather than a sheet: no own stack, no Close.
    var embedded = false

    @State private var mode: AppSettings.Mode = .mock
    @State private var gatewayURL = ""
    @State private var pairingToken = ""
    @State private var pairingMessage: String?
    @State private var urlError: String?
    @State private var confirmingReset = false
    @State private var showBoardSignIn = false
    @AppStorage(AppSettings.LockAfter.storageKey) private var lockAfter = AppSettings.LockAfter.defaultValue.rawValue

    var body: some View {
        if embedded {
            form
        } else {
            NavigationStack { form }
        }
    }

    private var form: some View {
            Form {
                Section {
                    Picker("Ask for Face ID", selection: $lockAfter) {
                        ForEach(AppSettings.LockAfter.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } header: {
                    Text("Security")
                }

                Section {
                    Picker("Mode", selection: $mode) {
                        ForEach(AppSettings.Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(mode == .mock
                         ? "Mock mode runs a pretend Gateway inside the app. Nothing is sent anywhere."
                         : "Live mode connects to the Gateway over Tailscale. Needs Phase 0 (Tailscale + Serve) first.")
                }

                if mode == .live {
                    Section("Gateway") {
                        TextField("wss://your-mac.your-tailnet.ts.net", text: $gatewayURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        if let urlError {
                            Text(urlError).font(.footnote).foregroundStyle(.red)
                        }
                    }

                    Section {
                        LabeledContent("Device ID") {
                            Text(app.deviceId.map { String($0.prefix(16)) + "…" } ?? "created on first connect")
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                        LabeledContent("Paired", value: app.hasStoredDeviceToken ? "Yes (device token in Keychain)" : "No")
                        SecureField("Gateway token (one time, for pairing)", text: $pairingToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save token and pair") {
                            Task {
                                do {
                                    try await app.savePairingToken(pairingToken)
                                    pairingToken = ""
                                    pairingMessage = "Saved to the Keychain. Approve the request on the Mac, then tap Try again."
                                } catch {
                                    pairingMessage = "Could not save: \(error.localizedDescription)"
                                }
                            }
                        }
                        .disabled(pairingToken.isEmpty || app.settings.mode != .live)
                        Button("Forget device token", role: .destructive) {
                            Task { await app.forgetDeviceToken() }
                        }
                        .disabled(!app.hasStoredDeviceToken)
                        Button("Reset this iPhone's Gateway identity", role: .destructive) {
                            confirmingReset = true
                        }
                        .disabled(app.settings.mode != .live)
                        .alert(
                            "Reset Gateway identity?",
                            isPresented: $confirmingReset
                        ) {
                            Button("Reset and pair again", role: .destructive) {
                                Task {
                                    do {
                                        try await app.resetPairing()
                                        pairingMessage = "New device key created. Approve the new device on the Mac (and remove the old one)."
                                    } catch {
                                        pairingMessage = "Reset failed: \(error.localizedDescription)"
                                    }
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Deletes this iPhone's device key, device token and any saved pairing token. Use it if the Keychain item is unreadable or the Gateway no longer knows this device.")
                        }
                        if let pairingMessage {
                            Text(pairingMessage).font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Pairing")
                    } footer: {
                        Text("Only needed once. The token is stored in the Keychain behind Face ID (or the passcode) and deleted as soon as the Gateway issues this iPhone its own device token. Apply the Live mode first, then save the token. Not needed if the Gateway accepts Tailscale identity.")
                    }
                }

                BoardSettingsSection(showSignIn: $showBoardSignIn)

                NotificationSettingsSection()

                Section("About") {
                    LabeledContent("App", value: app.appVersion)
                    LabeledContent("Tested with", value: "OpenClaw \(GatewayProtocol.pinnedOpenClawVersion)")
                    LabeledContent("Protocol", value: "v\(GatewayProtocol.version)")
                    LabeledContent("Scopes", value: OperatorScope.phase1.joined(separator: ", "))
                }
            }
            // On the Form, not inside a Section: a Section passes modifiers to
            // each of its rows, and several copies of one sheet close it at once.
            .sheet(isPresented: $showBoardSignIn) { BoardSignInView() }
            .task { if app.digest.signIn == .unknown { await app.digest.refreshSignIn() } }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply() }
                        .disabled(!hasChanges)
                }
            }
            .onAppear {
                mode = app.settings.mode
                gatewayURL = app.settings.gatewayURL
            }
    }

    private var hasChanges: Bool {
        mode != app.settings.mode || gatewayURL != app.settings.gatewayURL
    }

    private func apply() {
        if mode == .live {
            do {
                _ = try GatewayEndpoint(string: gatewayURL)
                urlError = nil
            } catch {
                urlError = "Use a wss:// address (Tailscale Serve). Plain ws:// is only allowed for localhost."
                return
            }
        }
        var updated = app.settings
        updated.mode = mode
        updated.gatewayURL = gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await app.applySettings(updated) }
    }
}

/// Ops board sign-in status (Digest and Feed read the board).
private struct BoardSettingsSection: View {
    @Environment(AppModel.self) private var app
    @Binding var showSignIn: Bool

    var body: some View {
        let digest = app.digest
        Section {
            switch digest.signIn {
            case .sample:
                Text("Mock mode shows sample board data.").foregroundStyle(.secondary)
            case .signedIn(let until):
                LabeledContent("Signed in", value: "until \(until.formatted(date: .abbreviated, time: .omitted))")
                Button("Sign out", role: .destructive) {
                    Task {
                        await digest.signOut()
                        app.drop.reset()   // the list and downloaded files belong to that sign-in
                    }
                }
            case .signedOut, .unknown:
                LabeledContent("Status", value: "Not signed in")
                Button("Sign in") { showSignIn = true }
                    .disabled(digest.boardAddress == nil)
            }
            if let address = digest.boardAddress {
                LabeledContent("Address") {
                    Text(address).font(.footnote).textSelection(.enabled)
                }
            }
        } header: {
            Text("Ops board")
        }
    }
}

/// The number on the app icon, and push alerts from the Mac: finished agent replies in these chats, and new emails and
/// DMs waiting on them.
private struct NotificationSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var push = app.push
        Section {
            switch app.unread.notificationStatus {
            case .authorized, .provisional, .ephemeral:
                Toggle("Agent replies", isOn: $push.alertChats).tint(.blue)
                Toggle("New emails and DMs", isOn: $push.alertEmails).tint(.blue)
                pushStatus
            case .denied:
                LabeledContent("Notifications", value: "Off in iPhone Settings")
                Button("Open iPhone Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            case .notDetermined:
                Button("Turn on notifications") {
                    Task { await app.preparePush() }
                }
            @unknown default:
                EmptyView()
            }
        } header: {
            Text("Notifications")
        }
        .task { await app.unread.refreshNotificationStatus() }
    }

    @ViewBuilder private var pushStatus: some View {
        if let error = app.push.tokenError {
            Text("This iPhone couldn't get a push address from Apple: \(error)")
                .font(.footnote).foregroundStyle(.red)
        } else if app.push.token == nil {
            LabeledContent("Alerts", value: "Getting ready…")
        } else {
            switch app.push.registration {
            case .idle, .working:
                LabeledContent("Alerts", value: "Telling the Mac…")
            case .needsBoard:
                Text("Sign in to the Ops board above so the Mac knows where to send alerts.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.red)
                Button("Try again") { Task { await app.syncPush() } }
            case .registered(let sending, let why):
                if app.push.kinds.isEmpty {
                    LabeledContent("Alerts", value: "Off")
                } else if sending {
                    LabeledContent("Alerts", value: "On")
                    Button(testing ? "Sending…" : "Send a test alert") {
                        testing = true
                        Task {
                            testResult = await app.sendTestPush()
                            testing = false
                        }
                    }
                    .disabled(testing)
                } else {
                    LabeledContent("Alerts", value: "Waiting on the Mac")
                    Text(why ?? "The Mac can't send alerts yet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if let testResult {
            Text(testResult).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
