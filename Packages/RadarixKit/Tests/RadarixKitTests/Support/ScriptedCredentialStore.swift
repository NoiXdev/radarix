import Foundation
@testable import RadarixKit

/// An in-memory store whose loads, saves and deletes can be scripted to fail.
final class ScriptedCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private let base = InMemoryCredentialStore()
    private var failures: [AccountID: [Error]] = [:]
    private var loads: [AccountID: Int] = [:]
    private var saveFailures: [Error] = []
    private var deleteFailures: [Error] = []

    /// The next `times` loads of `account` throw `error`.
    func failLoads(for account: AccountID, with error: Error, times: Int) {
        lock.lock(); defer { lock.unlock() }
        failures[account] = Array(repeating: error, count: times)
    }

    /// The next `times` saves throw `error` and store nothing.
    func failSaves(with error: Error, times: Int) {
        lock.lock(); defer { lock.unlock() }
        saveFailures = Array(repeating: error, count: times)
    }

    /// The next `times` deletes, `deleteAll` included, throw `error` and delete nothing.
    func failDeletes(with error: Error, times: Int) {
        lock.lock(); defer { lock.unlock() }
        deleteFailures = Array(repeating: error, count: times)
    }

    /// How many loads of `account` ran, failed ones included.
    func loadCount(for account: AccountID) -> Int {
        lock.lock(); defer { lock.unlock() }
        return loads[account, default: 0]
    }

    func load(for account: AccountID) throws -> Credential? {
        lock.lock()
        loads[account, default: 0] += 1
        let error = failures[account]?.isEmpty == false ? failures[account]?.removeFirst() : nil
        lock.unlock()
        if let error { throw error }
        return try base.load(for: account)
    }

    func save(_ credential: Credential, for account: AccountID) throws {
        if let error = next(\.saveFailures) { throw error }
        try base.save(credential, for: account)
    }

    func delete(for account: AccountID) throws {
        if let error = next(\.deleteFailures) { throw error }
        try base.delete(for: account)
    }

    func deleteAll() throws {
        if let error = next(\.deleteFailures) { throw error }
        try base.deleteAll()
    }

    private func next(_ queue: ReferenceWritableKeyPath<ScriptedCredentialStore, [Error]>) -> Error? {
        lock.lock(); defer { lock.unlock() }
        return self[keyPath: queue].isEmpty ? nil : self[keyPath: queue].removeFirst()
    }
}
