import Foundation
import Synchronization
import Testing
import RegionalEndpoints
@testable import RateHub

/// Scripted transport: per-host reply queues (the last reply repeats), every request recorded.
final class StubTransport: RateHubTransport {
    enum Reply: Sendable {
        case response(RateHubHTTPResponse)
        case failure(URLError.Code)
    }

    private struct State {
        var queues: [String: [Reply]]
        var requests: [RateHubHTTPRequest] = []
    }

    private let state: Mutex<State>

    init(_ queues: [String: [Reply]]) { state = Mutex(State(queues: queues)) }

    var requests: [RateHubHTTPRequest] { state.withLock { $0.requests } }
    var hosts: [String] { requests.compactMap { $0.url.host } }

    func send(_ request: RateHubHTTPRequest) async throws -> RateHubHTTPResponse {
        let reply: Reply? = state.withLock { state in
            state.requests.append(request)
            guard let host = request.url.host, var queue = state.queues[host], !queue.isEmpty else { return nil }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            state.queues[host] = queue
            return next
        }
        switch reply {
        case .response(let response): return response
        case .failure(let code): throw URLError(code)
        case nil: throw URLError(.cannotFindHost)
        }
    }

    /// The decoded JSON body of request `index`.
    func body(_ index: Int) throws -> [String: Any] {
        let data = try #require(requests[index].body)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

extension StubTransport.Reply {
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Self {
        .response(RateHubHTTPResponse(statusCode: status, headers: headers, body: Data(text.utf8)))
    }

    static func status(_ code: Int, retryAfter: Int? = nil) -> Self {
        .response(RateHubHTTPResponse(
            statusCode: code, headers: retryAfter.map { ["Retry-After": String($0)] } ?? [:], body: Data("{}".utf8)
        ))
    }
}

final class Sleeps: Sendable {
    private let log = Mutex<[Duration]>([])
    var values: [Duration] { log.withLock { $0 } }
    var sleeper: RateHubClient.Sleeper { { [self] duration in log.withLock { $0.append(duration) } } }
}

final class Events: Sendable {
    private let log = Mutex<[RateHubEvent]>([])
    var values: [RateHubEvent] { log.withLock { $0 } }
    var sink: @Sendable (RateHubEvent) -> Void { { [self] event in log.withLock { $0.append(event) } } }
}

struct Rig {
    let client: RateHubClient
    let transport: StubTransport
    let selector: HostSelector<URL>
    let sleeps: Sleeps
    let events: Events
}

func makeRig(
    hosts: [String] = ["a.example", "b.example"],
    _ queues: [String: [StubTransport.Reply]],
    policy: FailoverPolicy = .rateHub(),
    key: String = "test-key",
    retry: RateHubRetryPolicy = RateHubRetryPolicy()
) -> Rig {
    let urls = hosts.map { URL(string: "https://\($0)")! }
    let transport = StubTransport(queues)
    let selector = HostSelector<URL>(policy: policy, candidates: { urls })
    let sleeps = Sleeps()
    let events = Events()
    let client = RateHubClient(
        selector: selector, transport: transport, auth: .apiKey { key }, retry: retry,
        sleep: sleeps.sleeper, jitter: { 0 }, onEvent: events.sink
    )
    return Rig(client: client, transport: transport, selector: selector, sleeps: sleeps, events: events)
}

let okRates = """
{"rates":[{"uid":200000001,"symbol":"btc","type":"crypto","status":"ok","prices":{"usd":"64123.12346"},"as_of":"2026-09-26T10:00:00Z"}]}
"""
