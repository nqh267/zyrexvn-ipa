import SwiftUI

@main
struct ZyrexApp: App {
    @StateObject private var exploits = ExploitService()
    @StateObject private var patchStore = PatchProjectStore()
    @StateObject private var containers = ContainerStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(exploits)
                .environmentObject(patchStore)
                .environmentObject(containers)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var exploits: ExploitService
    @EnvironmentObject private var patchStore: PatchProjectStore
    @EnvironmentObject private var containers: ContainerStore

    @AppStorage("feature.cleaner") private var cleanerEnabled = false
    @AppStorage("feature.wallpapers") private var wallpapersEnabled = false
    @AppStorage("developer.mode") private var developerMode = false

    @State private var selection: AppSection = .home

    private var tabs: [AppSection] {
        var result: [AppSection] = [.home, .explore, .patches]
        if developerMode { result.append(.files) }
        if wallpapersEnabled { result.append(.wallpapers) }
        if cleanerEnabled { result.append(.cleaner) }
        result.append(.settings)
        return result
    }

    var body: some View {
        TabView(selection: $selection) {
            DashboardView()
                .tabItem { Label(L("tab.home"), systemImage: AppSection.home.symbol) }
                .tag(AppSection.home)

            ExploreView()
                .tabItem { Label(L("tab.explore"), systemImage: AppSection.explore.symbol) }
                .tag(AppSection.explore)

            PatchProjectsView()
                .tabItem { Label(L("tab.patches"), systemImage: AppSection.patches.symbol) }
                .tag(AppSection.patches)

            if developerMode {
                FileBrowserView()
                    .tabItem { Label(L("tab.files"), systemImage: AppSection.files.symbol) }
                    .tag(AppSection.files)
            }

            if wallpapersEnabled {
                WallpaperView()
                    .tabItem { Label(L("tab.wallpapers"), systemImage: AppSection.wallpapers.symbol) }
                    .tag(AppSection.wallpapers)
            }

            if cleanerEnabled {
                CleanerView()
                    .tabItem { Label(L("tab.cleaner"), systemImage: AppSection.cleaner.symbol) }
                    .tag(AppSection.cleaner)
            }

            SettingsView()
                .tabItem { Label(L("tab.settings"), systemImage: AppSection.settings.symbol) }
                .tag(AppSection.settings)
        }
        .accentColor(.accentColor)
        .onAppear {
            patchStore.load()
            containers.scan()
        }
    }
}
