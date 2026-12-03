import SwiftUI

@available(macOS 13.0, *)
@MainActor
private final class RemoteControlPrefs: ObservableObject {
    private var isActive = true

    @Published var enabled: Bool {
        didSet {
            guard isActive else { return }
            UserDefaults.standard.set(enabled, forKey: RemoteControlBootstrap.enabledKey)
            RemoteControlBootstrap.shared.applyEnabledChange(enabled)
        }
    }

    deinit { isActive = false }

    @Published var httpEnabled: Bool {
        didSet { storeHTTP(httpEnabled, forKey: RemoteControlBootstrap.httpEnabledKey) }
    }

    @Published var allowLAN: Bool {
        didSet { storeHTTP(allowLAN, forKey: RemoteControlBootstrap.httpAllowLANKey) }
    }

    @Published var tokenlessLocalhost: Bool {
        didSet { storeHTTP(tokenlessLocalhost, forKey: RemoteControlBootstrap.httpTokenlessLocalhostKey) }
    }

    @Published var port: Int {
        didSet { storeHTTP(port, forKey: RemoteControlBootstrap.httpPortKey) }
    }

    private func storeHTTP(_ value: Any, forKey key: String) {
        guard isActive else { return }
        UserDefaults.standard.set(value, forKey: key)
        RemoteControlBootstrap.shared.applyHTTPSettingsChange()
    }

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: RemoteControlBootstrap.enabledKey)
        httpEnabled = defaults.bool(forKey: RemoteControlBootstrap.httpEnabledKey)
        allowLAN = defaults.bool(forKey: RemoteControlBootstrap.httpAllowLANKey)
        tokenlessLocalhost = defaults.bool(forKey: RemoteControlBootstrap.httpTokenlessLocalhostKey)
        port = RemoteControlBootstrap.httpPort
    }
}

@available(macOS 13.0, *)
struct RemoteControlPaneAvailableView: View {
    @StateObject private var prefs = RemoteControlPrefs()
    @ObservedObject private var status = RemoteControlBootstrap.shared.statusModel

    var body: some View {
        Form {
            Section {
                Toggle(NSLocalizedString("Allow remote control via MCP", comment: "Remote Control preference"), isOn: $prefs.enabled)
            } footer: {
                Text(NSLocalizedString("Lets MCP clients like Claude control playback and the playlist. Add the command below to your MCP client (stdio); it only connects to Cog on this Mac and works only while this is enabled.", comment: "Remote Control preference"))
                    .foregroundColor(.secondary)
            }

            Section {
                if status.isRunning, let command = status.clientCommand {
                    HStack {
                        Text(NSLocalizedString("MCP client command", comment: "Remote Control preference"))
                        Text(command)
                            .textSelection(.enabled)
                            .font(.system(.body, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help(NSLocalizedString("Copy command", comment: "Remote Control preference"))
                    }
                } else if prefs.enabled {
                    Text(NSLocalizedString("Server not running.", comment: "Remote Control preference"))
                        .foregroundColor(.secondary)
                }

                if let error = status.lastError {
                    Text(error)
                        .foregroundColor(.red)
                }
            }

            httpSection
        }
        .formStyle(.grouped)
        .onAppear { RemoteControlBootstrap.shared.loadHTTPTokenForDisplay() }
    }

    // MARK: - HTTP API

    @State private var portText = ""
    @State private var showsToken = false
    @State private var confirmsRegenerate = false

    private static let portRange = 1024 ... 65535

    @ViewBuilder private var httpSection: some View {
        Section {
            Toggle(NSLocalizedString("Allow remote control via HTTP", comment: "Remote Control preference"), isOn: $prefs.httpEnabled)
            LabeledContent(NSLocalizedString("Port", comment: "Remote Control preference")) {
                TextField("", text: $portText)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .onSubmit(applyPort)
                    .onAppear { portText = String(prefs.port) }
            }
            Toggle(NSLocalizedString("Allow connections from other devices", comment: "Remote Control preference"), isOn: $prefs.allowLAN)
            Toggle(NSLocalizedString("Allow this Mac without a token", comment: "Remote Control preference"), isOn: $prefs.tokenlessLocalhost)
        } header: {
            Text(NSLocalizedString("HTTP API", comment: "Remote Control preference"))
        } footer: {
            Text(NSLocalizedString("Lets scripts and apps control Cog over HTTP. Other devices always need the token; anything on the network can reach the port, so share the token only with what you trust.", comment: "Remote Control preference"))
                .foregroundColor(.secondary)
        }

        Section {
            LabeledContent(NSLocalizedString("Token", comment: "Remote Control preference")) {
                HStack {
                    Text(showsToken ? status.httpToken : String(repeating: "•", count: 16))
                        .textSelection(.enabled)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        showsToken.toggle()
                    } label: {
                        Image(systemName: showsToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showsToken ? NSLocalizedString("Hide token", comment: "Remote Control preference") : NSLocalizedString("Show token", comment: "Remote Control preference"))
                    copyButton(status.httpToken, help: NSLocalizedString("Copy token", comment: "Remote Control preference"))
                    Button(NSLocalizedString("Regenerate…", comment: "Remote Control preference")) {
                        confirmsRegenerate = true
                    }
                }
            }
            .confirmationDialog(NSLocalizedString("Regenerate the token?", comment: "Remote Control preference"), isPresented: $confirmsRegenerate) {
                Button(NSLocalizedString("Regenerate", comment: "Remote Control preference"), role: .destructive) {
                    RemoteControlBootstrap.shared.regenerateHTTPToken()
                }
            } message: {
                Text(NSLocalizedString("Apps using the current token will need the new one.", comment: "Remote Control preference"))
            }

            if status.isHTTPRunning {
                ForEach(status.httpBaseURLs, id: \.self) { url in
                    LabeledContent(url == status.httpBaseURLs.first ? NSLocalizedString("Address", comment: "Remote Control preference") : "") {
                        HStack {
                            Text(url)
                                .textSelection(.enabled)
                                .font(.system(.body, design: .monospaced))
                            copyButton(url, help: NSLocalizedString("Copy address", comment: "Remote Control preference"))
                        }
                    }
                }
                if let base = status.httpBaseURLs.first, let docs = URL(string: base + "/v1/docs") {
                    LabeledContent(NSLocalizedString("API reference", comment: "Remote Control preference")) {
                        Link(docs.absoluteString, destination: docs)
                            .font(.system(.body, design: .monospaced))
                    }
                }
            } else if prefs.httpEnabled, status.httpError == nil {
                Text(NSLocalizedString("Server not running.", comment: "Remote Control preference"))
                    .foregroundColor(.secondary)
            }

            if let error = status.httpError {
                Text(error)
                    .foregroundColor(.red)
            }
        }
        .disabled(!prefs.httpEnabled)
    }

    private func applyPort() {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)), Self.portRange.contains(port) else {
            portText = String(prefs.port)
            NSSound.beep()
            return
        }
        if port != prefs.port {
            prefs.port = port
        }
    }

    private func copyButton(_ string: String, help: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(string, forType: .string)
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
