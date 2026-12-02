import Foundation
import Network
import Synchronization

/// An HTTP server on the loopback interface that gives every request the same answer.
final class LocalServer: Sendable {
    private let listener: NWListener
    private let received = Mutex<[String]>([])
    private let answer: Data

    /// The requests so far, head and body.
    var requests: [String] { received.withLock { $0 } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    /// `answer` is the whole response, status line included.
    init(answer: String) async throws {
        self.answer = Data(answer.utf8)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, Data())
        }
        let listener = listener
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume()
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            let buffer = buffer + (data ?? Data())
            if Self.isWhole(buffer) {
                self.received.withLock { $0.append(String(decoding: buffer, as: UTF8.self)) }
                connection.send(content: self.answer, completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer)
            }
        }
    }

    private static func isWhole(_ request: Data) -> Bool {
        guard let end = request.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let head = String(decoding: request[..<end.lowerBound], as: UTF8.self).lowercased()
        let length = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        return request.count - request.distance(from: request.startIndex, to: end.upperBound) >= length
    }
}
