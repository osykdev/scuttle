import AppKit
import ScuttleCore
import ServiceManagement
import SwiftUI

struct SettingsPaneContainer: View {
    let router: SettingsRouter
    let store: MonitorStore

    var body: some View {
        Group {
            switch router.selectedPane {
            case .general:
                GeneralSettingsPane(store: store)
            case .collectors:
                CollectorsSettingsPane(store: store)
            case .about:
                AboutSettingsPane()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - General Pane

private struct GeneralSettingsPane: View {
    @Bindable var store: MonitorStore
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var launchAtLoginNotice: String?

    var body: some View {
        Form {
            Section("Startup & Menu Bar") {
                Toggle("Launch Scuttle at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                            launchAtLoginNotice = nil
                        } catch {
                            launchAtLogin = (SMAppService.mainApp.status == .enabled)
                            launchAtLoginNotice = "Requires running the packaged Scuttle.app bundle."
                        }
                    }

                if let notice = launchAtLoginNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Menu Bar Display", selection: $store.settings.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            }

            Section {
                Picker("Active Refresh Interval", selection: $store.settings.refreshInterval) {
                    ForEach(RefreshInterval.allCases) { interval in
                        Text(interval.label).tag(interval)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("Hide Containers when offline", isOn: $store.settings.hideEmptySections)
            } header: {
                Text("Polling & Layout")
            } footer: {
                Text("When the popover is closed, Scuttle stops port, LLM, and container polling. Icon Only mode uses 0 background timers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .onAppear {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}

// MARK: - Collectors Pane

private struct CollectorsSettingsPane: View {
    @Bindable var store: MonitorStore

    @State private var ollamaInput: String = ""
    @State private var dockerSocketInput: String = ""
    @State private var ignoredPortsInput: String = ""
    @State private var ollamaValidationError: String?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Ollama Host URL")
                            .font(.body)
                        Spacer()
                        statusBadge(
                            isActive: store.snapshot.llmResult.ollamaAvailable,
                            activeLabel: "Connected",
                            inactiveLabel: "Not running"
                        )
                    }

                    HStack(spacing: 6) {
                        TextField("", text: $ollamaInput, prompt: Text("http://127.0.0.1:11434"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .font(.system(.body, design: .monospaced))
                            .onChange(of: ollamaInput) { _, newValue in
                                if let validURL = LoopbackURLValidator.validate(newValue) {
                                    ollamaValidationError = nil
                                    store.settings.ollamaHostURL = validURL.absoluteString
                                } else {
                                    ollamaValidationError = "Loopback hosts only (127.0.0.1, localhost, [::1])."
                                }
                            }

                        if ollamaInput != ScuttleSettings.defaultOllamaHostURL {
                            Button("Reset") {
                                ollamaInput = ScuttleSettings.defaultOllamaHostURL
                                store.settings.ollamaHostURL = ScuttleSettings.defaultOllamaHostURL
                                ollamaValidationError = nil
                            }
                            .controlSize(.small)
                        }
                    }

                    if let error = ollamaValidationError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text("Loopback-only so loaded VRAM maps 1:1 to this Mac's Unified Memory.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Local LLMs")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Docker Socket Path")
                            .font(.body)
                        Spacer()
                        statusBadge(
                            isActive: store.snapshot.containerResult.isAvailable,
                            activeLabel: store.snapshot.containerResult.runtime.rawValue,
                            inactiveLabel: "Not detected"
                        )
                    }

                    HStack(spacing: 6) {
                        TextField(
                            "",
                            text: $dockerSocketInput,
                            prompt: Text("Auto-detect (OrbStack, Docker Desktop, Colima)")
                        )
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                        .onChange(of: dockerSocketInput) { _, newValue in
                            store.settings.customDockerSocketPath = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        }

                        if !dockerSocketInput.isEmpty {
                            Button("Clear") {
                                dockerSocketInput = ""
                                store.settings.customDockerSocketPath = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    if let resolvedPath = store.snapshot.containerResult.socketPath {
                        Text(verbatim: "Active socket: \(resolvedPath)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Leave blank to auto-detect OrbStack, Docker Desktop, or Colima.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Containers")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Ignored Ports")
                            .font(.body)
                        Spacer()
                        if !store.settings.ignoredPorts.isEmpty {
                            Button("Clear All") {
                                ignoredPortsInput = ""
                                store.settings.ignoredPorts = []
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        }
                    }

                    TextField(
                        "",
                        text: $ignoredPortsInput,
                        prompt: Text("Comma-separated, e.g. 5353, 7000")
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: ignoredPortsInput) { _, newValue in
                        store.settings.ignoredPorts = ScuttleSettings.parseIgnoredPorts(newValue)
                    }

                    if !store.settings.ignoredPorts.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(store.settings.ignoredPorts, id: \.self) { port in
                                    HStack(spacing: 3) {
                                        Text(verbatim: ":\(port)")
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        Button {
                                            removeIgnoredPort(port)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 8.5, weight: .bold))
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color.primary.opacity(0.08))
                                    )
                                }
                            }
                        }
                    } else {
                        Text("Excluded from Active Ports. You can also right-click any port row to ignore it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Active Ports")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            ollamaInput = store.settings.ollamaHostURL
            dockerSocketInput = store.settings.customDockerSocketPath
            ignoredPortsInput = store.settings.ignoredPortsText
            ollamaValidationError = nil
        }
    }

    private func removeIgnoredPort(_ port: UInt16) {
        let updated = store.settings.ignoredPorts.filter { $0 != port }
        store.settings.ignoredPorts = updated
        ignoredPortsInput = store.settings.ignoredPortsText
    }

    private func statusBadge(isActive: Bool, activeLabel: String, inactiveLabel: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isActive ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 6, height: 6)
            Text(isActive ? activeLabel : inactiveLabel)
                .font(.caption)
                .foregroundStyle(isActive ? .primary : .secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }
}

// MARK: - About Pane

private struct AboutSettingsPane: View {
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    var body: some View {
        VStack(spacing: 14) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            }

            VStack(spacing: 4) {
                Text("Scuttle")
                    .font(.title2.weight(.semibold))
                Text(verbatim: "Version \(appVersion)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Text("Lightweight native macOS menu bar monitor for Unified Memory, local LLMs, active dev ports, and containers.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            HStack(spacing: 6) {
                techPill("Mach VM")
                techPill("libproc")
                techPill("POSIX AF_UNIX")
                techPill("0 Dependencies")
            }

            HStack(spacing: 10) {
                Button("GitHub Repository") {
                    if let url = URL(string: "https://github.com/osykdev/scuttle") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.regular)
            }
            .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func techPill(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
    }
}
