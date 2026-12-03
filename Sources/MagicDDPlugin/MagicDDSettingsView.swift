import SwiftUI
import GnoixPluginKit

// MARK: - Settings view
//
// Filename template and request timeout are plain `context.preferences`
// values. The timeout is stored as a STRING under `mori_request_timeout`
// (5–180 seconds, default 30) because the bundle's `localStorage` shim
// backs that key with string values. The scraper-update section reads the
// shared `MoriCore` owned by the module — it never creates its own engine.

struct MagicDDSettingsView: View {
    let context: GnoixModuleContext
    let core: MoriCore
    @StateObject private var language = LanguageRefresh()

    @State private var filenameTemplate = MagicDDViewModel.defaultFilenameTemplate
    @State private var requestTimeout = 30
    @State private var bundleVersion = ""
    @State private var bundleSourceText = ""
    @State private var lastCheck: Date?
    @State private var isCheckingUpdate = false
    @State private var updateMessage: String?

    private static let filenameTemplateKey = "com.gnoix.plugin.magicdd.filenameTemplate"
    private static let requestTimeoutKey = "mori_request_timeout"

    var body: some View {
        List {
            Section(L.string("settings.filenameTemplate")) {
                TextField(MagicDDViewModel.defaultFilenameTemplate, text: $filenameTemplate)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: filenameTemplate) { newValue in
                        context.preferences.set(newValue, forKey: Self.filenameTemplateKey)
                    }
                Text(L.string("settings.filenameTemplateHint"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(L.string("settings.requestTimeout")) {
                Stepper(
                    "\(L.string("settings.requestTimeout")): \(requestTimeout) \(L.string("settings.seconds"))",
                    value: $requestTimeout,
                    in: 5...180,
                    step: 5
                )
                .onChange(of: requestTimeout) { newValue in
                    // Stored as a string: the localStorage shim reads it
                    // back as `mori_request_timeout` (see BUILD_SPEC.md).
                    context.preferences.set(String(newValue), forKey: Self.requestTimeoutKey)
                }
            }

            Section(L.string("settings.scraperUpdate")) {
                HStack {
                    Text(L.string("settings.bundleVersion"))
                    Spacer()
                    Text(bundleVersion)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(L.string("settings.bundleSource"))
                    Spacer()
                    Text(bundleSourceText)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(L.string("settings.lastCheck"))
                    Spacer()
                    if let lastCheck {
                        Text(lastCheck.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L.string("settings.lastCheckNever"))
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task { await checkForUpdate() }
                } label: {
                    if isCheckingUpdate {
                        ProgressView(L.string("settings.checkingUpdate"))
                    } else {
                        Text(L.string("settings.checkUpdate"))
                    }
                }
                .disabled(isCheckingUpdate)
                if let updateMessage {
                    Text(updateMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section(L.string("settings.about")) {
                HStack {
                    Text(L.string("settings.version"))
                    Spacer()
                    Text(MagicDDModule.descriptor.version)
                        .foregroundStyle(.secondary)
                }
                Text(L.string("settings.aboutText"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(L.string("settings.title"))
        .onAppear {
            if let saved = context.preferences.string(forKey: Self.filenameTemplateKey),
               !saved.isEmpty {
                filenameTemplate = saved
            }
            if let saved = context.preferences.string(forKey: Self.requestTimeoutKey),
               let value = Int(saved), (5...180).contains(value) {
                requestTimeout = value
            } else {
                let value = context.preferences.integer(forKey: Self.requestTimeoutKey)
                if (5...180).contains(value) { requestTimeout = value }
            }
            refreshBundleState()
        }
        // Re-render when the host language changes (see Localization.swift).
        .id(language.tick)
    }

    private func refreshBundleState() {
        bundleVersion = core.bundleVersion
        switch core.bundleSource {
        case .bundled:
            bundleSourceText = L.string("settings.bundleSource.bundled")
        case .cached(let version):
            bundleSourceText = "\(L.string("settings.bundleSource.cached")) \(version)"
        case .updated(let version):
            bundleSourceText = "\(L.string("settings.bundleSource.updated")) \(version)"
        }
        lastCheck = core.lastUpdateCheck
    }

    private func checkForUpdate() async {
        isCheckingUpdate = true
        updateMessage = nil
        defer { isCheckingUpdate = false }
        switch await core.checkForBundleUpdate() {
        case .upToDate:
            updateMessage = L.string("settings.updateUpToDate")
        case .updated(let version):
            updateMessage = "\(L.string("settings.updateUpdated")) \(version)"
        case .failed(let reason):
            updateMessage = "\(L.string("settings.updateFailed")): \(reason)"
        }
        refreshBundleState()
    }
}
