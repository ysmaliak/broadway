import Foundation
import Testing
import WebKit
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct SiteNotificationStoresTests {
    private final class Note: NSObject {
        @objc let origin: String
        @objc let title = "3 new messages"
        @objc let body = ""
        @objc let tag: String
        @objc let identifier = NSUUID()

        init(origin: String, tag: String) {
            self.origin = origin
            self.tag = tag
        }
    }

    @Test func aMissingAccountIsNeverReplacedByTheSharedStore() {
        let notifications = SiteNotifications.shared
        #expect(notifications.notificationStore("shared") === Store.websites)
        #expect(notifications.notificationStore("space-" + UUID().uuidString) == nil)
        #expect(notifications.notificationStore("store-" + UUID().uuidString) == nil)
    }

    @Test func aWorkerNotificationTagIsScopedToItsStore() throws {
        let origin = "https://chat.example"
        let key = SiteNotifications.key(origin)
        Store.settings.set(true, forKey: key)
        defer { Store.settings.removeObject(forKey: key) }
        let notifications = SiteNotifications.shared
        let before = notifications.stores.count
        let store = WKWebsiteDataStore.nonPersistent()
        let other = WKWebsiteDataStore.nonPersistent()

        for _ in 0..<3 { notifications.show(store, notification: Note(origin: origin, tag: "inbox")) }
        notifications.show(other, notification: Note(origin: origin, tag: "inbox"))

        #expect(notifications.stores.count == before + 2)
        #expect(notifications.stores.values.contains { $0 === store })
        #expect(notifications.stores.values.contains { $0 === other })
        let keys = notifications.stores.keys.filter { $0.contains("|\(origin)|inbox") }
        try #require(keys.count == 2)
        notifications.closed(["search.key": keys[0]])
        #expect(notifications.stores.count == before + 1)
        notifications.closed(["search.key": keys[1]])
        #expect(notifications.stores.count == before)
    }
}
