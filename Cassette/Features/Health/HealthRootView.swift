#if os(iOS)
import SwiftUI

/// Hosts the original G3 Health dashboard inside Cassette's Settings navigation.
@MainActor
struct HealthRootView: View {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingHistory = false
    @State private var showingSyncSettings = false

    var body: some View {
        DashboardView()
            .navigationTitle("健康数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showingHistory = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("历史健康记录")

                    Button {
                        showingSyncSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("健康设置与同步")
                }
            }
            .sheet(isPresented: $showingHistory) {
                HistoryView()
            }
            .sheet(isPresented: $showingSyncSettings) {
                HealthSyncSettingsView()
            }
            .environmentObject(model)
            .tint(Palette.mint)
            .task {
                model.setupBackgroundAtLaunch()
                await model.foregroundRefresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await model.foregroundRefresh() }
                } else {
                    HistorySyncModel.shared.pause()
                }
            }
    }
}
#endif
