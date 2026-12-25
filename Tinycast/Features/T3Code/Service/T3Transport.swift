import Foundation

/// The network as this feature sees it, so a test can stand in for the server.
protocol T3Transport: Sendable {
    func response(to request: URLRequest) async throws -> (Data, Int)
    func openSocket(_ request: URLRequest) throws -> any T3Socket
}

protocol T3Socket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
    /// The HTTP status of a refused handshake.
    var refusal: Int? { get }
}

struct T3NetworkTransport: T3Transport {
    /// A thread's snapshot is one frame, and long threads outgrow the default of 1 MiB.
    private static let largestFrame = 64 << 20

    /// One per process: a session with a delegate is never released unless it is invalidated.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration, delegate: T3RedirectGuard(), delegateQueue: nil)
    }()

    func response(to request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await Self.session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func openSocket(_ request: URLRequest) throws -> any T3Socket {
        let task = Self.session.webSocketTask(with: request)
        task.maximumMessageSize = Self.largestFrame
        task.resume()
        return T3NetworkSocket(task: task)
    }
}

/// A redirect would hand the pairing code or a message to an address the user never entered.
private final class T3RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

private struct T3NetworkSocket: T3Socket {
    let task: URLSessionWebSocketTask

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return "{}"
        }
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }

    var refusal: Int? {
        guard let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 else { return nil }
        return status
    }
}
