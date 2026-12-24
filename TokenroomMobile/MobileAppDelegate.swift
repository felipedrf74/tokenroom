import CloudKit
import UIKit
import UserNotifications

@MainActor
final class MobileAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var accountObserver: RelayAccountObserver?
    private var retiredSessions: RetiredSessionPurge?
    let store: MobileStore
    let news = MobileNews()

    override convenience init() {
        self.init(store: MobileRuntime.sharedStore)
    }

    init(store: MobileStore, notificationCenter: NotificationCenter = .default) {
        self.store = store
        super.init()
        if notificationCenter !== NotificationCenter.default || store.drivesDeviceServices {
            for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
                notificationCenter.addObserver(self, selector: #selector(flushWidgetReloadsOnLifecycleChange), name: name, object: nil)
            }
        }
    }

    @objc private func flushWidgetReloadsOnLifecycleChange() {
        store.flushWidgetReloads()
    }

    func applicationWillTerminate(_ application: UIApplication) {
        store.flushWidgetReloads()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard store.drivesDeviceServices else { return true }
        retiredSessions = RetiredSessionPurge.system()
        retiredSessions?.start(protectedDataAvailable: application.isProtectedDataAvailable)
        accountObserver = RelayAccountObserver(name: .CKAccountChanged) { [weak store] in
            PhoneCacheAccess.invalidate(in: AppGroup.defaults)
            Task { @MainActor in
                guard let store else { return }
                store.accountChanged()
                await store.refresh(force: true, includeKeys: UIApplication.shared.applicationState != .background)
            }
        }
        UNUserNotificationCenter.current().delegate = self
        application.registerForRemoteNotifications()
        WatchLink.shared.refreshReadings = { @MainActor [weak store] in
            guard let store else { return nil }
            await store.refresh(force: true)
            return store.watchReadings
        }
        WatchLink.shared.activate()
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        let store = self.store
        guard store.allowsExternalEffects else { return .noData }
        let changed = await TimeLimit.run(25, otherwise: false) { await store.refreshForPush() }
        return changed ? .newData : .noData
    }

    func backgroundRefresh() async {
        let store = self.store
        let news = self.news
        await NewsLifecycle.backgroundRefresh(news: await news.load(), preferences: store.alertPreferences) {
            await store.backgroundRefresh()
        }
        news.rememberUnseen()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
