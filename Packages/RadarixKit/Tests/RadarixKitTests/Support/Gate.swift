import Foundation
@testable import RadarixKit

/// Holds every caller of `pass()` until `open()`.
actor Gate {
    private var isOpen = false
    private var arrived = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        arrived = true
        watchers.forEach { $0.resume() }
        watchers = []
        guard !isOpen else { return }
        await withCheckedContinuation { held.append($0) }
    }

    /// Returns once a caller has reached the gate.
    func waitForArrival() async {
        guard !arrived else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }
}

/// Holds every request at the gate, then answers like `inner`. Fails like `URLSession` when the
/// calling task was cancelled meanwhile.
struct GatedTransport: HTTPTransport {
    let gate: Gate
    let inner: StubTransport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        await gate.pass()
        if Task.isCancelled { throw URLError(.cancelled) }
        return try await inner.send(request)
    }
}
