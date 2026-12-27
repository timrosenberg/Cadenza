import Foundation
import Security
import Testing
@testable import Hydrophone

/// Runs against the real Keychain, only ever under a throwaway service name.
/// See docs/08-testing.md.
struct KeychainCredentialStoreTests {
    private static let realService = "app.hydrophone.credentials"
    private static let testPrefix = "app.hydrophone.tests.keychain."

    /// Reads the name only. No Keychain call is made.
    @Test func defaultServiceNameStillFindsTheSavedLogin() {
        #expect(KeychainCredentialStore().service == Self.realService)
    }

    /// The app hosts these tests. With the real store, every test run would
    /// sign in to the real server. No Keychain call is made here.
    @MainActor @Test func appHostingTestsNeverUsesTheSavedLogin() {
        #expect(AppModel.makeCredentialStore() is InMemoryCredentialStore)
    }

    @Test func savesReplacesAndClearsTheLogin() throws {
        let store = KeychainCredentialStore(service: Self.testPrefix + UUID().uuidString)
        // Stop here, before any Keychain call, unless the name is a throwaway.
        try #require(store.service != Self.realService)
        try #require(store.service.hasPrefix(Self.testPrefix))
        defer { deleteTestItem(service: store.service) }

        try store.clear()  // Nothing is saved yet, so this must not throw.

        let first = ServerCredentials(
            baseURL: try #require(URL(string: "https://first.example.com")),
            username: "fake-user", secret: "fake-password", authMethod: .tokenSalt)
        try store.save(first)
        #expect(store.load() == first)

        let second = ServerCredentials(
            baseURL: try #require(URL(string: "https://second.example.com/music")),
            username: "other-fake-user", secret: "fake-api-key", authMethod: .apiKey)
        try store.save(second)
        #expect(store.load() == second)

        try store.clear()
        #expect(store.load() == nil)
    }

    /// Deletes directly, so a broken `clear()` cannot leave an item behind.
    private func deleteTestItem(service: String) {
        let status = SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ] as CFDictionary)
        #expect(status == errSecSuccess || status == errSecItemNotFound)
    }
}
