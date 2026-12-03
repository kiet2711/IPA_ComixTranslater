import SwiftUI

struct BookmarksView: View {
    @Bindable var settings: AppSettingsStore
    let onOpenSite: (SitePreset) -> Void

    var body: some View {
        let theme = settings.appTheme
        NavigationStack {
            ZStack {
                theme.backgroundGradient.ignoresSafeArea()
                List {
                    if !settings.recentHistory.isEmpty {
                        Section("Truy cập gần đây") {
                            ForEach(settings.recentHistory) { site in
                                siteRow(site)
                            }
                        }
                        .listRowBackground(theme.cardBackground)
                    }

                    Section("Trang gợi ý") {
                        ForEach(kSampleSites) { site in
                            siteRow(site)
                        }
                    }
                    .listRowBackground(theme.cardBackground)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Dấu trang")
        }
    }

    private func siteRow(_ site: SitePreset) -> some View {
        Button {
            onOpenSite(site)
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(site.accentColor.opacity(0.2))
                    .frame(width: 40, height: 40)
                    .overlay {
                        Text(String(site.name.prefix(1)).uppercased())
                            .font(.headline.bold())
                            .foregroundStyle(site.accentColor)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text(site.chapterTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(site.url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
                Text(site.sourceLang)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(site.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(site.accentColor)
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }
}

#Preview("Dấu trang") {
    BookmarksView(settings: .shared, onOpenSite: { _ in })
        .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
}
