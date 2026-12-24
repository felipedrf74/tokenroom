import SwiftUI
import CloudKit

@main
struct TokenroomWatchApp: App {
    @State private var store = WatchStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TimelineView(PresentationSchedule(boundaries: store.cache?.presentationBoundaries ?? [])) { tick in
                WatchRootView(store: store, date: tick.date)
            }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in store.accountChanged() }
                .task {
                    store.becameActive()
                    await store.refresh(force: true)
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        store.becameActive()
                        Task { await store.refresh() }
                    case .background:
                        store.scheduleBackgroundRefresh()
                    default:
                        break
                    }
                }
        }
        .backgroundTask(.appRefresh(WatchStore.backgroundTaskID)) {
            await store.scheduleBackgroundRefresh()
            await store.refresh(force: true, background: true)
            await store.noteBackgroundRefresh(cutShort: Task.isCancelled)
        }
        .backgroundTask(.watchConnectivity) {
            await store.receiveBackgroundHandoff()
        }
    }
}
