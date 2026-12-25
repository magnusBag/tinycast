import Foundation
import Synchronization
import Testing

@testable import Tinycast

@Suite("T3 Code", .timeLimit(.minutes(1)))
struct T3CodeSuite {}

/// A T3 Code server of the test's own: it answers HTTP by path and hands out scripted sockets.
final class FakeT3Server: T3Transport {
    typealias Answer = @Sendable (URLRequest) throws -> (Data, Int)

    private struct State {
        var answers: [String: Answer] = [:]
        var requests: [URLRequest] = []
    }
    private let state = Mutex(State())
    private let opened = AsyncStream<FakeT3Socket>.makeStream()

    func answer(_ path: String, _ answer: @escaping Answer) {
        state.withLock { $0.answers[path] = answer }
    }

    func answer(_ path: String, status: Int = 200, _ body: [String: any Sendable] = [:]) {
        answer(path) { _ in (try JSONSerialization.data(withJSONObject: body), status) }
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func requests(to path: String) -> [URLRequest] { requests.filter { $0.url?.path() == path } }

    func response(to request: URLRequest) async throws -> (Data, Int) {
        let answer = state.withLock {
            $0.requests.append(request)
            return $0.answers[request.url?.path() ?? ""]
        }
        guard let answer else { throw URLError(.cannotConnectToHost) }
        return try answer(request)
    }

    func openSocket(_ request: URLRequest) throws -> any T3Socket {
        state.withLock { $0.requests.append(request) }
        let socket = FakeT3Socket()
        opened.continuation.yield(socket)
        return socket
    }

    func nextSocket(sourceLocation: SourceLocation = #_sourceLocation) async throws -> FakeT3Socket {
        var iterator = opened.stream.makeAsyncIterator()
        return try #require(await iterator.next(), sourceLocation: sourceLocation)
    }
}

final class FakeT3Socket: T3Socket {
    /// What the client wrote, read by the test in order.
    struct Sent: Decodable {
        struct Payload: Decodable {
            let type: String?
            let commandId: String?
            let messageId: String?
            let threadId: String?
            let requestId: String?
            let runId: String?
            let text: String?
            let afterSequence: Int?
        }
        let _tag: String
        let id: String?
        let tag: String?
        let payload: Payload?
        let requestId: String?
    }

    private let incoming = AsyncThrowingStream<String, any Error>.makeStream()
    private let outgoing = AsyncStream<String>.makeStream()
    private let refusedWith = Mutex<Int?>(nil)

    var refusal: Int? { refusedWith.withLock { $0 } }

    func send(_ text: String) async throws { outgoing.continuation.yield(text) }

    func receive() async throws -> String {
        var iterator = incoming.stream.makeAsyncIterator()
        guard let text = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return text
    }

    func close() {
        incoming.continuation.finish()
        outgoing.continuation.finish()
    }

    /// The line breaks without a word.
    func drop() { incoming.continuation.finish(throwing: URLError(.networkConnectionLost)) }

    func refuse(with status: Int) {
        refusedWith.withLock { $0 = status }
        drop()
    }

    func write(_ text: String) { incoming.continuation.yield(text) }

    func chunk(_ request: String = "1", _ values: String...) {
        write(#"{"_tag":"Chunk","requestId":"\#(request)","values":[\#(values.joined(separator: ","))]}"#)
    }

    func succeed(_ request: String) {
        write(#"{"_tag":"Exit","requestId":"\#(request)","exit":{"_tag":"Success","value":{"sequence":1}}}"#)
    }

    func fail(_ request: String, _ message: String) {
        write(
            #"{"_tag":"Exit","requestId":"\#(request)","exit":{"_tag":"Failure","cause":[{"_tag":"Fail","#
                + #""error":{"message":"\#(message)"}}]}}"#)
    }

    /// The next request, past the acknowledgements every chunk earns. Nil once the client closed.
    func nextRequest() async throws -> Sent? {
        var iterator = outgoing.stream.makeAsyncIterator()
        while let text = await iterator.next() {
            let sent = try JSONDecoder().decode(Sent.self, from: Data(text.utf8))
            if sent._tag == "Request" { return sent }
        }
        return nil
    }
}

/// Stream values as the server writes them, with made-up content.
enum T3Sample {
    static let thread = "thread-1"
    static let start = "2026-01-05T09:00:00.000Z"

    static func snapshot(
        _ sequence: Int = 10, messages: [String] = [], runs: [String] = [], requests: [String] = [],
        items: [String] = []
    ) -> String {
        """
        {"kind":"snapshot","snapshotSequence":\(sequence),"projection":{"thread":{"title":"Garden plan"},\
        "messages":[\(messages.joined(separator: ","))],"runs":[\(runs.joined(separator: ","))],\
        "runtimeRequests":[\(requests.joined(separator: ","))],\
        "turnItems":[\(items.joined(separator: ","))]}}
        """
    }

    static let synchronized = #"{"kind":"synchronized","sequence":10}"#

    static func event(_ sequence: Int, _ type: String, _ payload: String) -> String {
        #"{"kind":"event","sequence":\#(sequence),"event":{"type":"\#(type)","payload":\#(payload)}}"#
    }

    static func message(
        _ id: String, _ text: String, from role: String = "assistant", by author: String = "user",
        streaming: Bool = false, at minute: Int = 0, run: String? = nil
    ) -> String {
        """
        {"id":"\(id)","role":"\(role)","text":"\(text)","streaming":\(streaming),\
        "createdBy":"\(role == "user" ? author : "agent")",\
        "createdAt":"2026-01-05T09:\(minute < 10 ? "0" : "")\(minute):00.000Z",\
        "runId":\(run.map { "\"\($0)\"" } ?? "null")}
        """
    }

    static func delta(_ sequence: Int, _ id: String, offset: Int, _ chunk: String) -> String {
        """
        {"kind":"text-delta","sequence":\(sequence),"target":"message","id":"\(id)","offset":\(offset),\
        "chunk":"\(chunk)","occurredAt":"\(start)"}
        """
    }

    static func run(_ id: String, _ status: String, ordinal: Int = 1) -> String {
        #"{"id":"\#(id)","ordinal":\#(ordinal),"status":"\#(status)"}"#
    }

    static func request(
        _ id: String, kind: String = "user_input", status: String = "pending", capability: String = "live"
    ) -> String {
        """
        {"id":"\(id)","kind":"\(kind)","status":"\(status)",\
        "responseCapability":{"type":"\(capability)"},"createdAt":"\(start)"}
        """
    }

    static func question(request: String, id: String = "colour", several: Bool = false) -> String {
        """
        {"id":"item-\(request)","runId":"run-1","type":"user_input_request","requestId":"\(request)",\
        "questions":[{"id":"\(id)","header":"Colour","question":"Which colour?","multiSelect":\(several),\
        "options":[{"label":"Blue","description":""},{"label":"Green","description":"Like grass"}]}]}
        """
    }

    static func failure(run: String, _ message: String) -> String {
        """
        {"id":"item-\(run)","runId":"\(run)","type":"error","updatedAt":"2026-01-05T09:30:00.000Z",\
        "failure":{"message":"\(message)"}}
        """
    }

    /// Reads values back the way the socket does.
    static func items(_ values: String...) throws -> [T3StreamItem] {
        let frames = try T3Frame.decode(
            #"{"_tag":"Chunk","requestId":"1","values":[\#(values.joined(separator: ","))]}"#)
        guard case .items(_, let items)? = frames.first else { return [] }
        return items
    }

    static func change(_ value: String) throws -> (Int, T3StreamItem.Change) {
        guard case .change(let sequence, let change) = try #require(items(value).first) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return (sequence, change)
    }

    static func state(_ values: String...) throws -> T3ThreadState {
        var state = T3ThreadState()
        for value in values {
            for item in try items(value) {
                switch item {
                case .snapshot(let sequence, let projection):
                    state.replace(with: projection, sequence: sequence)
                case .change(let sequence, let change): _ = state.apply(change, sequence: sequence)
                case .synchronized, .unknown: break
                }
            }
        }
        return state
    }
}
