// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import OSLog
import SwiftUI

struct SettingsView: View {
    @Environment(\.appContainer) private var container
    @State private var downloadsVM: DownloadsViewModel?

    var body: some View {
        Group {
            if let downloadsVM {
                form(downloadsVM: downloadsVM)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .cassetteContentWidth()
        .navigationTitle("Settings")
        #if os(iOS) && CASSETTE_HEALTHKIT
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    HealthRootView()
                } label: {
                    Label("健康数据", systemImage: "heart.fill")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        #endif
        .task {
            guard let container else { return }
            if downloadsVM == nil {
                downloadsVM = DownloadsViewModel(
                    modelContainer: container.modelContainer,
                    downloadService: container.downloadService,
                    serverState: container.serverState
                )
            }
            await downloadsVM?.loadData()
        }
    }

    private func form(downloadsVM: DownloadsViewModel) -> some View {
        Form {
            #if os(iOS) && CASSETTE_HEALTHKIT
            Section {
                NavigationLink {
                    HealthRootView()
                } label: {
                    Label {
                        Text("健康数据与同步")
                    } icon: {
                        SettingsIcon(systemImage: "heart.fill", color: .pink)
                    }
                }
            }
            #endif
            DownloadsSectionView(vm: downloadsVM)
            CacheSectionView()
            ReplayGainSettingsSection()
            CrossfadeSettingsSection()
            LyricsSettingsSection()
            serverSection()
            integrationsSection()
            aboutSection()
            supportSection()
        }
        .formStyle(.grouped)
        .refreshable {
            await downloadsVM.loadData()
        }
    }

    // MARK: - Sections

    private func serverSection() -> some View {
        Section("Server") {
            if let server = container?.serverState.activeServer,
               let serverService = container?.serverService {
                NavigationLink {
                    EditServerDestinationView(server: server, serverService: serverService)
                } label: {
                    Label {
                        Text("Server Configuration")
                    } icon: {
                        SettingsIcon(systemImage: "server.rack", color: Color.cassetteAccent)
                    }
                }
            } else {
                Text("No server configured.")
                    .foregroundStyle(.secondary)
            }
            // TODO(v1.x): multi-server management (add / remove / switch servers)
        }
    }

    private func integrationsSection() -> some View {
        Section("Integrations") {
            NavigationLink {
                ListenBrainzSettingsView()
            } label: {
                Label {
                    Text("ListenBrainz")
                } icon: {
                    SettingsIcon(systemImage: "link.circle", color: .indigo)
                }
            }
            NavigationLink {
                AudioMuseSettingsView()
            } label: {
                Label {
                    Text("AudioMuse")
                } icon: {
                    SettingsIcon(systemImage: "waveform.badge.magnifyingglass", color: .teal)
                }
            }
            NavigationLink {
                ExternalProvidersSettingsView()
            } label: {
                Label {
                    Text("Open Releases In")
                } icon: {
                    SettingsIcon(systemImage: "arrow.up.right.square", color: .orange)
                }
            }
        }
    }

    private func supportSection() -> some View {
        Section {
            VStack(spacing: 2) {
                Text("Cassette is free, forever.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                Button {
                    Logger.settings.debug("Ko-fi support button tapped")
                    ExternalLinkOpener.open(CassetteURLs.kofi)
                } label: {
                    Image("kofiButton")
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 140)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func aboutSection() -> some View {
        Section("About") {
            LabeledContent {
                Text("Cassette")
            } label: {
                Label {
                    Text("App")
                } icon: {
                    SettingsIcon(systemImage: "info.circle.fill", color: .blue)
                }
            }
            LabeledContent("Version") {
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            }
            LabeledContent("License") {
                Text("Mozilla Public License 2.0")
            }
            LabeledContent("SwiftSonic") {
                Text("MIT License — MathieuDubart")
            }
            LabeledContent("AudioStreaming") {
                Button("MIT License — dimitris-c") {
                    ExternalLinkOpener.open(CassetteURLs.audioStreaming)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
            Button("View on GitHub") {
                ExternalLinkOpener.open(CassetteURLs.cassette)
            }
            Link("Send Feedback / Report a Bug", destination: URL(string: "mailto:support@getcassette.app?subject=Feedback%20%2F%20Bug%20Report")!)
        }
    }
}

// MARK: - Shared icon component

struct SettingsIcon: View {
    let systemImage: String
    let color: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 14))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Cache section

struct CacheSectionView: View {
    @Environment(\.appContainer) private var container
    @State private var usedBytes: Int64 = 0
    @State private var trackCount: Int = 0
    @State private var isClearing: Bool = false

    private var cacheSettings: CacheSettings? { container?.cacheSettings }

    var body: some View {
        let maxTracks = cacheSettings?.maxTracks ?? 10

        return Section {
            LabeledContent {
                Text(usageDescription(maxTracks: maxTracks))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } label: {
                Label {
                    Text("Used")
                } icon: {
                    SettingsIcon(systemImage: "externaldrive.fill", color: .green)
                }
            }

            if let cacheSettings {
                Stepper(
                    value: Binding(
                        get: { cacheSettings.maxTracks },
                        set: { cacheSettings.maxTracks = max(1, min(10, $0)) }
                    ),
                    in: 1...10
                ) {
                    HStack {
                        Label {
                            Text("Max tracks")
                        } icon: {
                            SettingsIcon(systemImage: "tray.full.fill", color: Color.cassetteAccent)
                        }
                        Spacer()
                        Text("\(maxTracks)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .font(.body.weight(.medium))
                    }
                }
            }

            if let cacheSettings {
                Picker(selection: Binding<CacheFormat>(
                    get: { cacheSettings.cacheFormat },
                    set: { newValue in cacheSettings.cacheFormat = newValue }
                )) {
                    ForEach(CacheFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                } label: {
                    Label {
                        Text("Format")
                    } icon: {
                        SettingsIcon(systemImage: "waveform", color: .purple)
                    }
                }
                .pickerStyle(.menu)
            }

            if let cacheSettings {
                Toggle(isOn: Binding(
                    get: { cacheSettings.cacheOverCellular },
                    set: { cacheSettings.cacheOverCellular = $0 }
                )) {
                    Label {
                        Text("Use cellular data")
                    } icon: {
                        SettingsIcon(systemImage: "antenna.radiowaves.left.and.right", color: .blue)
                    }
                }
            }

            Button(role: .destructive) {
                Task { await clearCache() }
            } label: {
                if isClearing {
                    HStack(spacing: CassetteSpacing.s) {
                        ProgressView().scaleEffect(0.8)
                        Text("Clearing…")
                    }
                } else {
                    Label("Clear cache", systemImage: "trash.fill")
                }
            }
            .disabled(isClearing || (usedBytes == 0 && trackCount == 0))

        } header: {
            Text("Cache")
        } footer: {
            Text("Cached tracks let recently-played music load instantly without re-fetching from the server. Cache is automatic, sliding window — the oldest track is replaced when the limit is reached.")
        }
        .task {
            await refreshUsage()
        }
        .onChange(of: cacheSettings?.maxTracks) { _, newValue in
            guard let newValue else { return }
            Task {
                await container?.audioStreamCache.setMaxTracks(newValue)
                await refreshUsage()
            }
        }
    }

    // MARK: - Helpers

    private func usageDescription(maxTracks: Int) -> String {
        let bytesString = ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
        return "\(bytesString) · \(trackCount)/\(maxTracks) tracks"
    }

    private func refreshUsage() async {
        guard let container else { return }
        let bytes = await container.audioStreamCache.usedBytes
        let count = await container.audioStreamCache.trackCount
        usedBytes = bytes
        trackCount = count
    }

    private func clearCache() async {
        guard let container else { return }
        isClearing = true
        defer { isClearing = false }
        await container.audioStreamCache.clearAll()
        container.dominantColorExtractor.clearCache()
        await refreshUsage()
    }
}

// MARK: - Downloads section

struct DownloadsSectionView: View {
    @Environment(\.appContainer) private var container
    let vm: DownloadsViewModel
    @State private var showClearAllConfirmation = false

    private var cacheSettings: CacheSettings? { container?.cacheSettings }

    var body: some View {
        Section {
            LabeledContent {
                Text(vm.usedBytesFormatted)
                    .foregroundStyle(.secondary)
            } label: {
                Label {
                    Text("Used")
                } icon: {
                    SettingsIcon(systemImage: "arrow.down.circle.fill", color: .green)
                }
            }

            if let cacheSettings {
                Picker(selection: Binding<DownloadFormat>(
                    get: { cacheSettings.downloadFormat },
                    set: { newValue in cacheSettings.downloadFormat = newValue }
                )) {
                    ForEach(DownloadFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                } label: {
                    Label {
                        Text("Format")
                    } icon: {
                        SettingsIcon(systemImage: "waveform", color: .purple)
                    }
                }
                .pickerStyle(.menu)
            }

            if !vm.downloadedSongs.isEmpty {
                DisclosureGroup {
                    ForEach(vm.downloadedSongs) { song in
                        HStack(spacing: CassetteSpacing.m) {
                            CoverArtCard(id: song.coverArtId ?? song.songId, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                HStack(spacing: CassetteSpacing.xs) {
                                    Text(song.artist ?? "未知歌手")
                                        .lineLimit(1)
                                    Text("·")
                                    Text(ByteCountFormatter.string(fromByteCount: song.fileSize, countStyle: .file))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task { await vm.removeSong(song) }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("删除 \(song.title)")
                        }
                    }
                } label: {
                    Label {
                        Text("本地歌曲 (\(vm.downloadedSongs.count))")
                    } icon: {
                        SettingsIcon(systemImage: "music.note", color: Color.cassetteAccent)
                    }
                }
            } else {
                Text("暂无本地歌曲。")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            }

            Button(role: .destructive) {
                showClearAllConfirmation = true
            } label: {
                if vm.isClearingAll {
                    HStack(spacing: CassetteSpacing.s) {
                        ProgressView().scaleEffect(0.8)
                        Text("正在删除…")
                    }
                } else {
                    Label("删除全部本地歌曲", systemImage: "trash.fill")
                }
            }
            .disabled(vm.isClearingAll || vm.downloadedSongs.isEmpty)

        } header: {
            Text("Downloads")
        } footer: {
            Text("离线下载按歌曲保存。下载专辑只表示批量下载其中的歌曲，不会在本地创建专辑分组。")
        }
        .confirmationDialog(
            "删除全部本地歌曲？",
            isPresented: $showClearAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除全部", role: .destructive) {
                Task { await vm.clearAll() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除当前音乐库中的全部 \(vm.downloadedSongs.count) 首本地歌曲，不会删除服务器上的音乐。")
        }
    }
}
