import Foundation
import Darwin
import SwiftUI

// MARK: - MobileGestalt plist access

/// Reads and writes the MobileGestalt cache plist that the Gestalt editor
/// edits.  Only the `CacheData → CacheExtra` dictionary is ever touched and a
/// pristine backup of the plist is stored next to our app support directory
/// before the first write.
enum MobileGestaltStore {
    static let plistPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"
    static let legacyPlistPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"

    static var plistURL: URL { URL(fileURLWithPath: plistPath) }

    static var backupURL: URL {
        appSupportDirectory().appendingPathComponent("MobileGestalt.backup.plist")
    }

    static func readRoot() -> [String: Any]? {
        guard let data = try? Data(contentsOf: plistURL),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return root
    }

    static func isWritable() -> Bool {
        FileManager.default.isWritableFile(atPath: plistPath)
    }

    static func currentValue(for key: String) -> Any? {
        guard let root = readRoot(),
              let cacheData = root["CacheData"] as? [String: Any],
              let extra = cacheData["CacheExtra"] as? [String: Any] else { return nil }
        return extra[key]
    }

    /// Applies `capabilities` (only those flagged enabled by the caller) to the
    /// CacheExtra dictionary and writes the plist back atomically.  Returns the
    /// number of bytes written.
    @discardableResult
    static func apply(enabled: [(key: String, valueType: String, enabledValue: String)]) throws -> Int {
        guard var root = readRoot(),
              var cacheData = root["CacheData"] as? [String: Any],
              var extra = cacheData["CacheExtra"] as? [String: Any] else {
            throw NSError(domain: "Gestalt", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("gestalt.empty_warning")])
        }
        let fm = FileManager.default
        if !fm.fileExists(atPath: backupURL.path) {
            try fm.copyItem(at: plistURL, to: backupURL)
        }
        for item in enabled {
            switch item.valueType {
            case "bool":
                extra[item.key] = (item.enabledValue as NSString).boolValue
            case "int":
                extra[item.key] = Int(item.enabledValue) ?? 0
            default:
                extra[item.key] = item.enabledValue
            }
        }
        cacheData["CacheExtra"] = extra
        root["CacheData"] = cacheData
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try data.write(to: plistURL, options: .atomic)
        return data.count
    }

    /// Restores the untouched backup plist (if one exists).
    @discardableResult
    static func restoreOriginal() throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupURL.path) else { return false }
        if fm.fileExists(atPath: plistURL.path) { try fm.removeItem(at: plistURL) }
        try fm.copyItem(at: backupURL, to: plistURL)
        return true
    }

    // MARK: Capability catalog

    static func loadCatalog() -> [GestaltCapability] {
        let candidates = [
            Bundle.main.url(forResource: "gestalt_capabilities", withExtension: "json"),
            Bundle.main.url(forResource: "gestalt_capabilities", withExtension: "json", subdirectory: "Resources")
        ].compactMap { $0 }
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let doc = try? JSONDecoder().decode(GestaltCapabilityDocument.self, from: data) {
                return doc.capabilities
            }
        }
        return fallbackCatalog
    }

    /// Built-in catalog mirroring the capabilities shipped with the app.
    static let fallbackCatalog: [GestaltCapability] = [
        GestaltCapability(key: "DeviceSupportsAppleIntelligence", name: "Apple Intelligence",
                          category: "eligibility", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsBootChime", name: "Boot Chime",
                          category: "system", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsAlwaysOnDisplay", name: "Always On Display",
                          category: "display", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsCrashDetection", name: "Crash Detection",
                          category: "hardware", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsActionButton", name: "Action Button",
                          category: "hardware", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsCameraCaptureButton", name: "Camera Button",
                          category: "hardware", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsStageManager", name: "Stage Manager",
                          category: "display", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsApplePencil", name: "Apple Pencil",
                          category: "hardware", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsChargingLimit", name: "Charge Limit",
                          category: "hardware", valueType: "bool", enabledValue: "true"),
        GestaltCapability(key: "DeviceSupportsSIMLock", name: "Disable Region Lock",
                          category: "system", valueType: "bool", enabledValue: "false"),
        GestaltCapability(key: "DeviceSubtype", name: "Device Subtype",
                          category: "hardware", valueType: "int", enabledValue: "1"),
        GestaltCapability(key: "UserDeviceName", name: "Custom Device Name",
                          category: "system", valueType: "string", enabledValue: "iPhone")
    ]
}

// MARK: - Gestalt editor view

struct GestaltEditorView: View {
    @EnvironmentObject private var exploits: ExploitService

    @State private var capabilities: [GestaltCapability] = []
    @State private var selected: Set<String> = []
    @State private var isApplying = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?
    @State private var confirmReboot = false

    private var grouped: [(category: String, items: [GestaltCapability])] {
        let dict = Dictionary(grouping: capabilities, by: { $0.category })
        return dict.keys.sorted().map { ($0, dict[$0] ?? []) }
    }

    var body: some View {
        List {
            Section(header: Text(L("gestalt.access"))) {
                HStack {
                    Image(systemName: exploits.accessGranted ? "checkmark.shield.fill" : "xmark.shield")
                        .foregroundColor(exploits.accessGranted ? .green : .red)
                    Text(exploits.accessGranted ? L("gestalt.access_granted") : L("gestalt.access_denied"))
                    Spacer()
                    if !exploits.accessGranted {
                        Button(L("gestalt.grant_access")) {
                            Task { await exploits.runExploit() }
                        }
                        .font(.footnote)
                    }
                }
                Text(L("gestalt.access_footer"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if !exploits.accessGranted {
                Section {
                    Text(L("gestalt.grant_first"))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            ForEach(grouped, id: \.category) { group in
                Section(header: Text(sectionTitle(group.category))) {
                    ForEach(group.items) { item in
                        capabilityRow(item)
                    }
                }
            }

            Section(footer: Text(L("gestalt.recovery_warning"))) {
                Button {
                    applyChanges()
                } label: {
                    HStack {
                        Spacer()
                        if isApplying {
                            ProgressView()
                        } else {
                            Label(L("gestalt.apply_changes"), systemImage: "checkmark.circle.fill")
                        }
                        Spacer()
                    }
                }
                .disabled(isApplying || selected.isEmpty || !exploits.accessGranted)

                Button(role: .destructive) {
                    restoreOriginal()
                } label: {
                    Label(L("gestalt.revert_original"), systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }

                Button(role: .destructive) {
                    confirmReboot = true
                } label: {
                    Label(L("gestalt.reboot_device"), systemImage: "restart")
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("gestalt.title"))
        .onAppear(perform: load)
        .confirmationDialog(L("gestalt.reboot_device"), isPresented: $confirmReboot) {
            Button(L("common.reboot"), role: .destructive) { rebootDevice() }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .alert(alertTitle, isPresented: Binding(get: { alertMessage != nil },
                                                set: { if !$0 { alertMessage = nil } })) {
            Button(L("common.ok")) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func sectionTitle(_ category: String) -> String {
        let key = "gestalt.\(category)"
        let value = L(key)
        return value == key ? category.capitalized : value
    }

    @ViewBuilder
    private func capabilityRow(_ item: GestaltCapability) -> some View {
        let isOn = Binding<Bool>(
            get: { selected.contains(item.key) },
            set: { newValue in
                if newValue { selected.insert(item.key) } else { selected.remove(item.key) }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                    Text(item.key)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            if item.valueType != "bool" {
                Text("\(item.valueType): \(item.enabledValue)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func load() {
        capabilities = MobileGestaltStore.loadCatalog()
        _ = MobileGestaltStore.isWritable()
        exploits.probeAccess()
    }

    private func applyChanges() {
        guard exploits.probeAccess() else {
            alertTitle = L("gestalt.title")
            alertMessage = L("gestalt.grant_first")
            return
        }
        isApplying = true
        let payload = capabilities
            .filter { selected.contains($0.key) }
            .map { (key: $0.key, valueType: $0.valueType, enabledValue: $0.enabledValue) }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let bytes = try MobileGestaltStore.apply(enabled: payload)
                DispatchQueue.main.async {
                    isApplying = false
                    alertTitle = L("gestalt.applied_title")
                    alertMessage = L("gestalt.applied_message", bytes)
                    exploits.logs.log("gestalt applied \(bytes) bytes")
                }
            } catch {
                DispatchQueue.main.async {
                    isApplying = false
                    alertTitle = L("gestalt.title")
                    alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func restoreOriginal() {
        do {
            let restored = try MobileGestaltStore.restoreOriginal()
            alertTitle = L("gestalt.title")
            alertMessage = restored ? L("gestalt.restored_message") : L("gestalt.missing")
        } catch {
            alertTitle = L("gestalt.title")
            alertMessage = error.localizedDescription
        }
    }

    private func rebootDevice() {
        exploits.logs.log("reboot requested")
        if let pid = try? String(contentsOfFile: "/var/mobile/reboot.pid") { _ = pid }
        // Device reboot is performed through the exploit's privileged helper.
        dlopen(nil, RTLD_NOW).flatMap { dlsym($0, "reboot_device") }
    }
}
