import AppKit
import RetextCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: General

struct GeneralPane: View {
    @ObservedObject private var state = AppState.shared
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var confirmReset = false
    @State private var pendingImport: RetextSettings?
    @State private var backupError: String?
    @State private var relaunching = false

    var body: some View {
        Form {
            PageDescription(.general)
            Section {
                IconRow(symbol: "power", tint: .green, title: "Open at Login",
                        subtitle: loginStatus == .requiresApproval ? "Waiting for approval in System Settings → General → Login Items." : nil) {
                    Toggle("Open at Login", isOn: Binding(get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                                                          set: { setOpenAtLogin($0) }))
                }
                IconRow(symbol: "menubar.rectangle", tint: .blue, title: "Show in Menu Bar") {
                    Toggle("Show in Menu Bar", isOn: $state.settings.showMenuBarIcon)
                }
                .help("When off, shortcuts still work; open Retext from Spotlight to get back here.")
            } header: {
                SectionTitle("Startup")
            }
            Section {
                ShortcutField()
            } footer: {
                Text(state.settings.barShortcut == .controlOptionSpace
                     ? "macOS may use ⌃⌥Space to switch input sources; turn that off in Keyboard Shortcuts."
                     : "If the bar doesn't open, another app may be using this shortcut.")
                    .foregroundStyle(.secondary)
            }
            Section {
                IconRow(symbol: "eye", tint: .orange, title: "Preview Before Replacing") {
                    Toggle("Preview Before Replacing", isOn: $state.settings.previewBeforeReplace)
                }
                .help("Text that can't be edited is copied either way.")
                PreviewSample()
            }
            Section {
                IconRow(symbol: "externaldrive.fill", tint: .teal, title: "Back Up Settings",
                        subtitle: "Your API key and history aren't included.") {
                    Button("Export…", action: export)
                    Button("Import…", action: chooseImport)
                }
            }
            Section {
                IconRow(symbol: "bolt.horizontal.fill", tint: .purple, title: "Improve Electron App Support",
                        subtitle: "Makes ⌥1…⌥9 work right away in Electron apps such as Slack and VS Code.") {
                    Toggle("Improve Electron App Support", isOn: $state.settings.electronSupport)
                }
            } header: {
                SectionTitle("Advanced")
            }
            Section {
                IconRow(symbol: "arrow.clockwise", tint: .gray, title: "Relaunch Retext",
                        subtitle: "Checks for updates, then quits and opens Retext again.") {
                    if relaunching { ProgressView().controlSize(.small) }
                    Button("Relaunch") {
                        relaunching = true
                        Task {
                            // The answer is remembered, so the relaunched Retext shows a found update in its menu.
                            _ = await UpdateChecker.checkNow()
                            if !AppRelaunch.start() { relaunching = false }
                        }
                    }
                    .disabled(relaunching)
                }
            }
            Section {
                IconRow(symbol: "arrow.counterclockwise", tint: .red, title: "Reset All Settings") {
                    Button("Reset…", role: .destructive) { confirmReset = true }
                        .foregroundStyle(.red)
                        .accessibilityLabel("Reset All Settings")
                        // Here, not on the Form, so only this dialog is critical.
                        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmReset) {
                            Button("Reset All Settings", role: .destructive) { replaceSettings(with: RetextSettings()) }
                            // Cancel is the default button, so Return never resets.
                            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                        } message: {
                            Text("History and usage are kept. Export your settings first to keep a copy.")
                        }
                        .dialogSeverity(.critical)
                }
            }
        }
        // `general reset` shows the Reset row behind its dialog.
        .defaultScrollAnchor(SettingsView.demoExtra == "reset" ? .bottom : nil)
        // Every toggle sits in an IconRow, which shows its title.
        .toggleStyle(.switch)
        .labelsHidden()
        .onAppear {
            loginStatus = SMAppService.mainApp.status
            if SettingsView.demoExtra == "reset" { confirmReset = true }
        }
        .confirmationDialog("Replace all settings with the imported ones?",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } })) {
            Button("Replace Settings", role: .destructive) {
                // The Claude Code and Codex paths belong to this Mac, not to the exported file.
                if var pendingImport {
                    pendingImport.claudePath = state.settings.claudePath
                    pendingImport.codexPath = state.settings.codexPath
                    // The API key is saved for the current server: an imported file must not point it at another server.
                    pendingImport.custom.baseURL = state.settings.custom.baseURL
                    replaceSettings(with: pendingImport)
                }
                pendingImport = nil
            }
        } message: {
            Text("History, usage and this Mac's Claude Code path, Codex path and API server are kept.")
        }
        .alert(backupError ?? "", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {}
    }

    /// Keeps `onboarded`, so Onboarding doesn't come back after an import or reset, and `historyRetention`,
    /// which goes with the history that is kept too.
    private func replaceSettings(with new: RetextSettings) {
        var new = new
        new.onboarded = state.settings.onboarded
        new.historyRetention = state.settings.historyRetention
        state.settings = new
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Retext Settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try state.settings.encoded().write(to: url, options: .atomic) } catch {
            backupError = "Couldn't export the settings: \(error.localizedDescription)"
        }
    }

    /// Decodes first, so a file that isn't Retext settings is rejected before anything is asked or replaced.
    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { pendingImport = try RetextSettings.imported(from: Data(contentsOf: url)) } catch {
            backupError = "\(url.lastPathComponent) isn't a Retext settings file."
        }
    }

    /// Registers or unregisters the login item, then shows what the system reports.
    private func setOpenAtLogin(_ on: Bool) {
        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        loginStatus = SMAppService.mainApp.status
    }
}

/// "Preview before replacing" shown with the real bar on sample text; decorative, the row above describes it.
private struct PreviewSample: View {
    @StateObject private var model: PopupModel = {
        let model = PopupModel()
        model.phase = .preview(TextDiff.words(old: "Thanks for you're message, I will sent the files tomorow.",
                                              new: "Thanks for your message, I will send the files tomorrow."))
        return model
    }()

    var body: some View {
        PopupView(model: model, pick: { _ in }, choose: { _ in })
            .fixedSize()
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Quits Retext and opens it again once this process is gone (the single-instance lock is free then).
@MainActor
enum AppRelaunch {
    /// Started at willTerminate, when quitting really happens (a sheet can defer it): a detached shell waits up to 10 s
    /// for this process to exit, then opens the same app bundle. The pid and path are arguments, never part of the script.
    /// false when Retext doesn't run from an app bundle (a `swift build` binary), which `open` would show in Finder.
    static func start() -> Bool {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return false }
        let pid = String(getpid())
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", """
                i=0
                while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt 100 ]; do /bin/sleep 0.1; i=$((i + 1)); done
                /bin/kill -0 "$1" 2>/dev/null || /usr/bin/open "$2"
                """, "retext-relaunch", pid, bundle.path]
            try? shell.run()
        }
        NSApp.terminate(nil)
        return true
    }
}
