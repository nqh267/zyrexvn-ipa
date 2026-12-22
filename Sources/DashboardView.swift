import SwiftUI

// MARK: - Dashboard (Home)

struct DashboardView: View {
    @EnvironmentObject private var exploits: ExploitService
    @EnvironmentObject private var containers: ContainerStore
    @AppStorage("feature.cleaner") private var cleanerEnabled = false
    @AppStorage("feature.wallpapers") private var wallpapersEnabled = false
    @State private var isRequesting = false

    var body: some View {
        NavigationView {
            List {
                Section(header: Text(L("common.device"))) {
                    infoRow(L("dashboard.device_name"), ExploitService.deviceName)
                    infoRow(L("dashboard.hardware_model"), ExploitService.hardwareModel)
                    infoRow(L("settings.ios_version"), ExploitService.iosVersion)
                    infoRow(L("settings.compatibility"),
                            ExploitService.isSupportedBuild ? L("settings.supported") : L("settings.unsupported"))
                }

                Section(header: Text(L("dashboard.exploit_access")),
                        footer: Text(L("dashboard.access_footer"))) {
                    HStack {
                        Image(systemName: exploits.accessGranted ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                            .foregroundColor(exploits.accessGranted ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(accessTitle)
                            Text(exploits.accessNote)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if exploits.state == .requesting {
                            ProgressView()
                        } else {
                            Button(L("dashboard.run_exploit")) {
                                runExploit()
                            }
                            .buttonStyle(.borderedProminent)
                            .font(.footnote)
                            .disabled(!ExploitService.isSupportedBuild)
                        }
                    }
                    infoRow(L("dashboard.kernel_status"), kernelStatusText)
                }

                if !ExploitService.isSupportedBuild {
                    Section {
                        Text(L("dashboard.unsupported_message", ExploitService.iosVersion))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text(L("dashboard.features")),
                        footer: Text(L("dashboard.features_footer"))) {
                    Toggle(L("tab.cleaner"), isOn: $cleanerEnabled)
                    Toggle(L("tab.wallpapers"), isOn: $wallpapersEnabled)
                }

                Section {
                    NavigationLink(destination: GestaltEditorView()) {
                        HStack {
                            Image(systemName: "slider.horizontal.3")
                            Text(L("dashboard.open_editor"))
                            Spacer()
                        }
                    }
                    .disabled(!exploits.accessGranted)

                    NavigationLink(destination: FileBrowserView()) {
                        HStack {
                            Image(systemName: "folder")
                            Text(L("dashboard.open_browser"))
                            Spacer()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("ZyrexVN")
            .onAppear {
                exploits.probeAccess()
                if exploits.autoRun && exploits.state == .idle && ExploitService.isSupportedBuild {
                    runExploit()
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var accessTitle: String {
        if exploits.accessGranted { return L("dashboard.ready_to_edit") }
        if case .failed = exploits.state { return L("dashboard.request_failed") }
        return L("dashboard.access_not_requested")
    }

    private var kernelStatusText: String {
        switch exploits.state {
        case .idle: return L("dashboard.kernel_inactive")
        case .requesting: return L("dashboard.kernel_running")
        case .ready: return L("dashboard.kernel_active")
        case .failed(let reason): return reason
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundColor(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func runExploit() {
        Task {
            await exploits.runExploit()
            containers.scan()
        }
    }
}

// MARK: - Explore (Repository + online files)

struct ExploreView: View {
    @State private var segment = 0
    @StateObject private var online = OnlineFileFetcher()

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
                    Text(L("tab.sources")).tag(0)
                    Text(L("tab.new")).tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 6)

                if segment == 0 {
                    RepositoryMarketplaceView()
                } else {
                    onlineFilesList
                }
            }
            .navigationTitle(L("tab.explore"))
            .task {
                if online.items.isEmpty { await online.refresh() }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var onlineFilesList: some View {
        List {
            if online.isLoading {
                HStack { ProgressView(); Text(L("browser.loading")).font(.footnote) }
            } else if let error = online.lastError, online.items.isEmpty {
                VStack(spacing: 6) {
                    Text(error).font(.footnote).foregroundColor(.secondary)
                    Button(L("browser.retry")) { Task { await online.refresh() } }
                }
            }
            ForEach(online.items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.subheadline)
                    Text(item.url.absoluteString)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await online.refresh() }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var exploits: ExploitService
    @AppStorage("developer.mode") private var developerMode = false
    @State private var showLogs = false

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "5.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("ZyrexVN")) {
                    infoRow(L("settings.current_version"), appVersion)
                    infoRow(L("settings.ios_version"), ExploitService.iosVersion)
                    infoRow(L("settings.exploit_status"),
                            exploits.accessGranted ? L("settings.supported") : L("settings.unsupported"))
                }

                Section(header: Text(L("settings.compatibility")),
                        footer: Text(L("settings.supported_versions_footer"))) {
                    Text(L("settings.supported_range_summary")).font(.footnote)
                    infoRow(L("common.device"), ExploitService.hardwareModel)
                }

                Section(header: Text(L("settings.language"))) {
                    LocalePicker()
                }

                Section(header: Text(L("settings.developer_mode")),
                        footer: Text(L("settings.developer_mode_footer"))) {
                    Toggle(L("settings.developer_mode"), isOn: $developerMode)
                }

                Section(header: Text(L("settings.support"))) {
                    Button {
                        showLogs = true
                    } label: {
                        Label(L("logs.title"), systemImage: "doc.text.magnifyingglass")
                    }
                    NavigationLink(destination: AttributionView()) {
                        Label(L("attribution.title"), systemImage: "info.circle")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("settings.title"))
            .sheet(isPresented: $showLogs) { LogsView() }
        }
        .navigationViewStyle(.stack)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundColor(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

struct LocalePicker: View {
    private let locales = ["vi", "en", "zh-Hans"]

    var body: some View {
        ForEach(locales, id: \.self) { code in
            Button {
                UserDefaults.standard.set([code], forKey: "AppleLanguages")
            } label: {
                HStack {
                    Text(localeName(code))
                    Spacer()
                    if Locale.preferredLanguages.first?.hasPrefix(code) == true {
                        Image(systemName: "checkmark").foregroundColor(.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func localeName(_ code: String) -> String {
        switch code {
        case "vi": return "Tiếng Việt"
        case "en": return "English"
        default: return "简体中文"
        }
    }
}

struct LogsView: View {
    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject private var exploits: ExploitService

    var body: some View {
        NavigationView {
            List {
                if exploits.logs.entries.isEmpty {
                    VStack(spacing: 6) {
                        Text(L("logs.empty_title")).font(.headline)
                        Text(L("logs.empty_message"))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
                ForEach(exploits.logs.entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.message).font(.footnote)
                        Text(entry.date, style: .time)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("logs.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.close")) { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(L("logs.clear")) { exploits.logs.clear() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct AttributionView: View {
    @State private var links: [DeveloperInfoLink] = [
        DeveloperInfoLink(title: "GitHub", url: URL(string: "https://github.com")!)
    ]

    var body: some View {
        List {
            Section(header: Text(L("attribution.subtitle"))) {
                Text(L("attribution.title")).font(.headline)
            }
            Section(header: Text(L("settings.credits"))) {
                ForEach(links) { link in
                    Link(destination: link.url) {
                        HStack {
                            Text(link.title)
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("attribution.title"))
    }
}
