import SwiftUI

struct MainTabView: View {
    @Bindable var settings: AppSettingsStore
    @Bindable var ocrManager: MangaOcrModelManager
    @Bindable var webController: MangaWebViewController
    @Bindable var fullChapter: FullChapterTranslator

    @State private var selectedTab: Int = 0
    @State private var isBrowserImmersive: Bool = false

    private var shouldHideTabBar: Bool {
        selectedTab == 0 && isBrowserImmersive
    }

    var body: some View {
        tabContent
            .tint(Color(red: 0.51, green: 0.55, blue: 0.97))
            .task {
                guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
                Task.detached(priority: .utility) {
                    CoreMLModelHub.warmUpAllOnDevice()
                }
            }
    }

    private var tabContent: some View {
        TabView(selection: $selectedTab) {
            Tab("Trình duyệt", systemImage: "safari", value: 0) {
                BrowserView(
                    settings: settings,
                    webController: webController,
                    fullChapter: fullChapter,
                    isBrowserImmersive: $isBrowserImmersive,
                    onOpenBookmarks: { selectedTab = 1 },
                    onOpenSettings: {
                        settings.lockReaderBarsHidden = false
                        selectedTab = 2
                    }
                )
                .toolbarVisibility(shouldHideTabBar ? .hidden : .visible, for: .tabBar)
                .animation(.easeOut(duration: 0.2), value: shouldHideTabBar)
            }

            Tab("Dấu trang", systemImage: "bookmark", value: 1) {
                BookmarksView(
                    settings: settings,
                    onOpenSite: { site in
                        selectedTab = 0
                        webController.loadUrl(site.url)
                    }
                )
                .toolbarVisibility(.visible, for: .tabBar)
            }

            Tab("Cài đặt", systemImage: "slider.horizontal.3", value: 2) {
                SettingsView(
                    settings: settings,
                    ocrManager: ocrManager,
                    onConfigSynced: {
                        webController.syncConfigFromStore()
                    }
                )
                .toolbarVisibility(.visible, for: .tabBar)
            }
        }
    }
}

#Preview("Toàn bộ App") {
    MainTabView(
        settings: .shared,
        ocrManager: .shared,
        webController: MangaWebViewController(),
        fullChapter: FullChapterTranslator()
    )
    .preferredColorScheme(.dark)
}
