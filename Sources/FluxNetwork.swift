import Foundation
import SwiftUI

// MARK: - Response model

struct FluxHTTPResponse {
    var data: Data
    var response: HTTPURLResponse
}

// MARK: - ETag cache

final class FluxETagResponseCache {
    static let shared = FluxETagResponseCache()
    private var entries: [String: (etag: String, data: Data)] = [:]
    private let lock = NSLock()

    func data(for url: URL) -> (etag: String, data: Data)? {
        lock.lock(); defer { lock.unlock() }
        return entries[url.absoluteString]
    }

    func store(data: Data, etag: String, for url: URL) {
        lock.lock(); defer { lock.unlock() }
        entries[url.absoluteString] = (etag, data)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll()
    }
}

// MARK: - Resilience (circuit breaker + failover)

final class FluxNetworkResilience {
    static let shared = FluxNetworkResilience()

    private let lock = NSLock()
    private var consecutiveFailures: [String: Int] = [:]
    private var circuitOpenUntil: [String: Date] = [:]
    private var halfOpenProbeInFlight: Set<String> = []
    private let failureThreshold = 3
    private let cooldownSeconds: TimeInterval = 20
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    func isCircuitOpen(for key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = circuitOpenUntil[key] else { return false }
        return until > Date()
    }

    func recordSuccess(for key: String) {
        lock.lock(); defer { lock.unlock() }
        consecutiveFailures[key] = 0
        circuitOpenUntil[key] = nil
        halfOpenProbeInFlight.remove(key)
    }

    func recordFailure(for key: String) {
        lock.lock(); defer { lock.unlock() }
        let count = (consecutiveFailures[key] ?? 0) + 1
        consecutiveFailures[key] = count
        if count >= failureThreshold {
            circuitOpenUntil[key] = Date().addingTimeInterval(cooldownSeconds)
        }
    }

    func shouldAllowAttempt(for key: String) -> (allowed: Bool, isHalfOpenProbe: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let until = circuitOpenUntil[key] {
            if until > Date() { return (false, false) }
            if halfOpenProbeInFlight.contains(key) { return (false, false) }
            halfOpenProbeInFlight.insert(key)
            return (true, true)
        }
        return (true, false)
    }

    func resetAllCircuits() {
        lock.lock(); defer { lock.unlock() }
        consecutiveFailures.removeAll()
        circuitOpenUntil.removeAll()
        halfOpenProbeInFlight.removeAll()
    }

    /// Tries each URL in order (with retries); an open circuit skips the host.
    func fetchWithFailover(urls: [URL],
                           headers: [String: String] = [:],
                           timeout: TimeInterval = 20,
                           maxRetriesPerURL: Int = 2) async throws -> FluxHTTPResponse {
        var lastError: Error = URLError(.cannotConnectToHost)
        for url in urls {
            let key = url.host ?? url.absoluteString
            let decision = shouldAllowAttempt(for: key)
            guard decision.allowed else { continue }
            for _ in 0..<max(1, maxRetriesPerURL) {
                var request = URLRequest(url: url)
                request.timeoutInterval = timeout
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                if let cached = FluxETagResponseCache.shared.data(for: url) {
                    request.setValue(cached.etag, forHTTPHeaderField: "If-None-Match")
                }
                do {
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse else { continue }
                    if http.statusCode == 304, let cached = FluxETagResponseCache.shared.data(for: url) {
                        recordSuccess(for: key)
                        return FluxHTTPResponse(data: cached.data, response: http)
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        lastError = URLError(.badServerResponse)
                        recordFailure(for: key)
                        continue
                    }
                    // Reject captive portals / HTML interstitials.
                    if let contentType = http.value(forHTTPHeaderField: "Content-Type"),
                       contentType.contains("text/html") {
                        lastError = URLError(.cannotParseResponse)
                        continue
                    }
                    if let etag = http.value(forHTTPHeaderField: "ETag") {
                        FluxETagResponseCache.shared.store(data: data, etag: etag, for: url)
                    }
                    recordSuccess(for: key)
                    return FluxHTTPResponse(data: data, response: http)
                } catch {
                    lastError = error
                    recordFailure(for: key)
                }
            }
        }
        throw lastError
    }
}

// MARK: - Online files fetcher

@MainActor
final class OnlineFileFetcher: ObservableObject {
    @Published var items: [OnlineFileItem] = []
    @Published var isLoading = false
    @Published var lastError: String?

    static let baseURL = URL(string: "https://soniciosvip.site")!
    static let catalogEndpoints = [
        URL(string: "https://soniciosvip.site/api/patches_list.php")!,
        URL(string: "https://cdn.soniciosvip.site/api/patches_list.php")!
    ]

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        lastError = nil
        do {
            let result = try await FluxNetworkResilience.shared.fetchWithFailover(
                urls: Self.catalogEndpoints, headers: ["X-Zyrex-Client": "3105-rebuild"])
            let decoded = try decoder.decode(RemoteAppCatalog.self, from: result.data)
            items = decoded.items
        } catch {
            lastError = L("repository.error.source_unavailable")
        }
    }

    /// Downloads a file with a simple resumable download (Range requests) and
    /// verifies size / SHA-256 before returning the local URL.
    func download(url: URL, expectedSHA256: String?, expectedSize: Int?, progress: ((Double) -> Void)? = nil) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(url.lastPathComponent)
        var existingBytes: Int64 = 0
        if let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
           let size = attrs[.size] as? NSNumber {
            existingBytes = size.int64Value
        }
        var request = URLRequest(url: url)
        if existingBytes > 0 {
            request.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
        }
        let (tempURL, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }

        let fm = FileManager.default
        if http.statusCode == 206, existingBytes > 0 {
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }
            try handle.seekToEnd()
            let chunk = try Data(contentsOf: tempURL)
            try handle.write(contentsOf: chunk)
        } else if (200..<300).contains(http.statusCode) {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: tempURL, to: destination)
        } else {
            throw URLError(.badServerResponse)
        }

        progress?(1.0)
        let data = try Data(contentsOf: destination)
        if let expectedSize = expectedSize, data.count != expectedSize {
            try? fm.removeItem(at: destination)
            throw NSError(domain: "Repository", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("repository.error.checksum")])
        }
        if let expectedSHA256 = expectedSHA256?.lowercased(),
           Hashing.sha256Hex(data) != expectedSHA256 {
            try? fm.removeItem(at: destination)
            throw NSError(domain: "Repository", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: L("repository.error.checksum")])
        }
        return destination
    }
}

// MARK: - Repository store

@MainActor
final class RepositoryStore: ObservableObject {
    @Published var sources: [RepositorySource] = [] {
        didSet { persist() }
    }
    @Published var packagesBySource: [UUID: [RepositoryPackage]] = [:]
    @Published var isRefreshing = false
    @Published var lastError: String?

    private let key = "fluxcore.repositories.v1"

    init() { load() }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RepositorySource].self, from: data) else { return }
        sources = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func addSource(urlString: String) throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "https", let host = url.host,
              !host.isEmpty, host != "localhost", !host.hasPrefix("127."),
              !host.hasPrefix("10."), !host.hasPrefix("192.168."),
              url.user == nil, url.password == nil else {
            throw NSError(domain: "Repository", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: L("repository.error.insecure_url")])
        }
        guard !sources.contains(where: { $0.url == url }) else {
            throw NSError(domain: "Repository", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: L("repository.error.source_exists")])
        }
        sources.append(RepositorySource(url: url))
    }

    func removeSource(_ source: RepositorySource) {
        sources.removeAll { $0.id == source.id }
        packagesBySource.removeValue(forKey: source.id)
    }

    func refreshAll() async {
        isRefreshing = true
        defer { isRefreshing = false }
        for index in sources.indices where sources[index].isEnabled {
            await refreshSource(sources[index])
            sources[index].lastRefreshed = Date()
        }
    }

    func refreshSource(_ source: RepositorySource) async {
        lastError = nil
        do {
            let response = try await FluxNetworkResilience.shared.fetchWithFailover(urls: [source.url])
            let manifest = try JSONDecoder().decode(RepositoryManifest.self, from: response.data)
            guard manifest.schemaVersion <= 1 else {
                lastError = L("repository.error.unsupported_schema")
                return
            }
            packagesBySource[source.id] = manifest.packages
        } catch {
            lastError = L("repository.error.source_unavailable")
        }
    }

    func allPackages() -> [RepositoryPackage] {
        packagesBySource.values.flatMap { $0 }
    }

    static func isCompatible(_ package: RepositoryPackage, osVersion: String) -> Bool {
        if package.minOS == nil && package.maxOS == nil { return false }
        let current = VersionCompare.components(osVersion)
        if let minOS = package.minOS, VersionCompare.compare(current, VersionCompare.components(minOS)) < 0 {
            return false
        }
        if let maxOS = package.maxOS, VersionCompare.compare(current, VersionCompare.components(maxOS)) > 0 {
            return false
        }
        return true
    }
}

enum VersionCompare {
    static func components(_ string: String) -> [Int] {
        string.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func compare(_ a: [Int], _ b: [Int]) -> Int {
        let count = max(a.count, b.count)
        for i in 0..<count {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x < y { return -1 }
            if x > y { return 1 }
        }
        return 0
    }
}

// MARK: - Marketplace UI

struct RepositoryMarketplaceView: View {
    @EnvironmentObject private var store: PatchProjectStore
    @StateObject private var repo = RepositoryStore()
    @State private var searchText = ""
    @State private var showAddSource = false
    @State private var newSourceURL = ""
    @State private var busyPackage: String?
    @State private var alertMessage: String?

    private var filteredPackages: [RepositoryPackage] {
        let all = repo.allPackages()
        guard !searchText.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.author.localizedCaseInsensitiveContains(searchText)
                || $0.targetBundles.contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(repo.sources) { source in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(source.url.host ?? source.url.absoluteString).font(.headline)
                            Text(source.lastRefreshed.map { RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date()) }
                                 ?? L("repository.not_refreshed"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { source.isEnabled },
                            set: { value in
                                if let idx = repo.sources.firstIndex(where: { $0.id == source.id }) {
                                    repo.sources[idx].isEnabled = value
                                }
                            })).labelsHidden()
                    }
                    .swipeActions {
                        Button(role: .destructive) { repo.removeSource(source) } label: {
                            Label(L("repository.remove_source"), systemImage: "trash")
                        }
                    }
                }
                Button {
                    showAddSource = true
                } label: {
                    Label(L("repository.add_source"), systemImage: "plus")
                }
            } header: {
                Text(L("repository.sources"))
            } footer: {
                Text(L("repository.sources_footer"))
            }

            Section {
                if repo.isRefreshing {
                    HStack { ProgressView(); Text(L("repository.refreshing")) }
                }
                if let error = repo.lastError { Text(error).foregroundStyle(.red) }
                if filteredPackages.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("repository.no_packages_title")).font(.headline)
                        Text(L("repository.no_sources_message")).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(filteredPackages) { package in
                        RepositoryPackageRow(package: package, busy: busyPackage == package.id) {
                            Task { await install(package) }
                        }
                    }
                }
            } header: {
                Text(L("repository.all_packages"))
            }
        }
        .searchable(text: $searchText, prompt: Text(L("repository.search_prompt")))
        .navigationTitle(L("tab.explore"))
        .toolbar {
            Button {
                Task { await repo.refreshAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
        }
        .alert(L("repository.add_source"), isPresented: $showAddSource) {
            TextField("https://…/manifest.json", text: $newSourceURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("common.cancel"), role: .cancel) { newSourceURL = "" }
            Button(L("repository.add")) {
                do {
                    try repo.addSource(urlString: newSourceURL)
                    newSourceURL = ""
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        }
        .alert("ZyrexVN", isPresented: Binding(get: { alertMessage != nil },
                                               set: { if !$0 { alertMessage = nil } })) {
            Button(L("common.ok")) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func install(_ package: RepositoryPackage) async {
        busyPackage = package.id
        defer { busyPackage = nil }
        do {
            let fetcher = OnlineFileFetcher()
            let local = try await fetcher.download(url: package.downloadURL,
                                                   expectedSHA256: package.sha256,
                                                   expectedSize: package.size)
            _ = try store.importPackage(from: local, password: nil)
        } catch {
            alertMessage = error.localizedDescription
        }
    }
}

private struct RepositoryPackageRow: View {
    let package: RepositoryPackage
    let busy: Bool
    let onInstall: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(package.name).font(.headline)
                Text("\(package.author) · \(package.version)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(package.description).font(.caption).lineLimit(2)
                Text(L("repository.targets_count", package.targetBundles.count))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if busy {
                ProgressView()
            } else {
                Button(L("repository.install_package"), action: onInstall)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }
}
