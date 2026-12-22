import SwiftUI

// MARK: - Cleaner service

@MainActor
final class CleanerService: ObservableObject {
    @Published var records: [CleanerAppRecord] = []
    @Published var isScanning = false
    @Published var isCleaning = false
    @Published var lastError: String?

    private let fm = FileManager.default

    /// Scans every installed app's data container for `Library/Caches` and `tmp`.
    func scan() {
        isScanning = true
        defer { isScanning = false }
        let containers = ContainerLocator.allContainers()
        var result: [CleanerAppRecord] = []
        for container in containers {
            let caches = container.containerURL.appendingPathComponent("Library/Caches", isDirectory: true)
            let tmp = container.containerURL.appendingPathComponent("tmp", isDirectory: true)
            let cachesBytes = fm.fileExists(atPath: caches.path) ? FileSizeFormat.directorySize(caches) : 0
            let tmpBytes = fm.fileExists(atPath: tmp.path) ? FileSizeFormat.directorySize(tmp) : 0
            guard cachesBytes > 0 || tmpBytes > 0 else { continue }
            let info = ContainerLocator.appContainerInfo(bundleIdentifier: container.bundleIdentifier,
                                                         containerURL: container.containerURL)
            result.append(CleanerAppRecord(bundleIdentifier: container.bundleIdentifier,
                                           displayName: info.displayName,
                                           cachesBytes: cachesBytes,
                                           tmpBytes: tmpBytes,
                                           cachesURL: cachesBytes > 0 ? caches : nil,
                                           tmpURL: tmpBytes > 0 ? tmp : nil))
        }
        records = result.sorted { $0.totalBytes > $1.totalBytes }
    }

    /// Deletes the contents of Caches and tmp for the given bundles.  Documents,
    /// preferences and Keychain are never touched.
    @discardableResult
    func clean(bundleIdentifiers: Set<String>) -> (freed: Int64, files: Int, failed: Int) {
        isCleaning = true
        defer { isCleaning = false }
        var freed: Int64 = 0
        var files = 0
        var failed = 0

        for record in records where bundleIdentifiers.contains(record.bundleIdentifier) {
            for directory in [record.cachesURL, record.tmpURL].compactMap({ $0 }) {
                guard let children = try? fm.contentsOfDirectory(at: directory,
                                                                 includingPropertiesForKeys: nil) else { continue }
                for child in children {
                    let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let size = isDir ? FileSizeFormat.directorySize(child) : FileSizeFormat.fileSize(child)
                    do {
                        try fm.removeItem(at: child)
                        freed += size
                        files += 1
                    } catch {
                        failed += 1
                    }
                }
            }
        }
        scan()
        return (freed, files, failed)
    }
}

private extension FileSizeFormat {
    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

// MARK: - Cleaner view

struct CleanerView: View {
    @EnvironmentObject private var exploits: ExploitService
    @StateObject private var service = CleanerService()
    @State private var searchText = ""
    @State private var selected: Set<String> = []
    @State private var confirmClean = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?

    private var filtered: [CleanerAppRecord] {
        guard !searchText.isEmpty else { return service.records }
        return service.records.filter {
            $0.displayName.localizedCaseInsensitiveContains(searchText)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var selectedRecords: [CleanerAppRecord] {
        service.records.filter { selected.contains($0.bundleIdentifier) }
    }

    private var selectedBytes: Int64 {
        selectedRecords.reduce(0) { $0 + $1.totalBytes }
    }

    var body: some View {
        NavigationView {
            List {
                Section(header: Text(L("cleaner.title")),
                        footer: Text(L("cleaner.scope_footer"))) {
                    HStack {
                        Text(L("cleaner.available"))
                        Spacer()
                        Text(FileSizeFormat.string(selectedBytes))
                            .font(.headline)
                            .foregroundColor(.accentColor)
                    }
                }

                if service.isScanning {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(L("cleaner.scanning")).font(.footnote)
                        }
                    }
                } else if filtered.isEmpty {
                    Section {
                        VStack(spacing: 6) {
                            Text(L("cleaner.empty_title")).font(.headline)
                            Text(L("cleaner.empty_message"))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                } else {
                    Section(header: Text(L("cleaner.apps_with_cache", filtered.count)),
                            footer: Text(L("cleaner.apps_footer"))) {
                        ForEach(filtered) { record in
                            Button {
                                toggle(record)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected.contains(record.bundleIdentifier)
                                          ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(record.displayName).font(.subheadline).lineLimit(1)
                                        Text(record.bundleIdentifier)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(FileSizeFormat.string(record.totalBytes))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !selected.isEmpty {
                    Section {
                        Button {
                            confirmClean = true
                        } label: {
                            HStack {
                                Spacer()
                                if service.isCleaning {
                                    ProgressView()
                                } else {
                                    Text(L("cleaner.clean_button", FileSizeFormat.string(selectedBytes)))
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(service.isCleaning)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: Text(L("cleaner.search")))
            .navigationTitle(L("cleaner.title"))
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(L("cleaner.select_all_results")) {
                        if selected.count == filtered.count {
                            selected.removeAll()
                        } else {
                            selected = Set(filtered.map { $0.bundleIdentifier })
                        }
                    }
                    .font(.footnote)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { service.scan() } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .onAppear {
                exploits.probeAccess()
                service.scan()
            }
            .confirmationDialog(L("cleaner.confirm_title"), isPresented: $confirmClean, titleVisibility: .visible) {
                Button(L("cleaner.confirm_action"), role: .destructive) { performClean() }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(L("cleaner.confirm_message", selectedRecords.count,
                       FileSizeFormat.string(selectedBytes)))
            }
            .alert(alertTitle, isPresented: Binding(get: { alertMessage != nil },
                                                    set: { if !$0 { alertMessage = nil } })) {
                Button(L("common.ok")) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private func toggle(_ record: CleanerAppRecord) {
        if selected.contains(record.bundleIdentifier) {
            selected.remove(record.bundleIdentifier)
        } else {
            selected.insert(record.bundleIdentifier)
        }
    }

    private func performClean() {
        let outcome = service.clean(bundleIdentifiers: selected)
        selected.removeAll()
        alertTitle = L("cleaner.result_title")
        alertMessage = L("cleaner.result_message", FileSizeFormat.string(outcome.freed),
                         outcome.files, outcome.failed)
    }
}
