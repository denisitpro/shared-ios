import Foundation
import Testing
@testable import RegionalEndpoints

private struct BodyResponse: HostResponse {
    let statusCode: Int
    let body: Data?
    let contentType: String?
    var isHealthProbe = false

    init(_ statusCode: Int, _ body: String?, contentType: String? = nil, health: Bool = false) {
        self.statusCode = statusCode
        self.body = body.map { Data($0.utf8) }
        self.contentType = contentType
        self.isHealthProbe = health
    }

    func value(forHTTPHeaderField field: String) -> String? {
        field.caseInsensitiveCompare("Content-Type") == .orderedSame ? contentType : nil
    }
}

/// sender-api's shapes: `{"error":{"code":...}}`, health `{"status":"ok","version":...}`.
private let senderAPI = BackendRecognizer.errorEnvelope(healthKeys: ["status", "version"])
private let policy = FailoverPolicy.standard(recognizer: senderAPI)

private let ownError = #"{"error":{"code":"not_found","message":"nope"}}"#
private let healthy = #"{"status":"ok","version":"0.2.7"}"#

struct StandardFailoverPolicyTests {
    // MARK: In-request answers

    @Test(arguments: [200, 201, 202])
    func unrecognisedSuccessBodiesAreDead(_ status: Int) {
        for body in ["<html>hi</html>", "plain text", "", nil] {
            #expect(policy.response(BodyResponse(status, body)) == .dead, "\(status) \(body ?? "nil")")
        }
    }

    @Test(arguments: [301, 302, 307, 308])
    func redirectsAreDead(_ status: Int) {
        #expect(policy.response(BodyResponse(status, nil)) == .dead)
    }

    @Test(arguments: [204, 304])
    func bodylessStatusesAreAlive(_ status: Int) {
        #expect(policy.response(BodyResponse(status, nil)) == .alive)
    }

    @Test(arguments: [#"{"ok":true}"#, #"[1,2]"#, "null"])
    func jsonSuccessBodiesAreAlive(_ body: String) {
        #expect(policy.response(BodyResponse(200, body)) == .alive)
    }

    @Test func imagesAreAliveOnlyForTwoHundred() {
        #expect(policy.response(BodyResponse(200, "bytes", contentType: "image/png")) == .alive)
        #expect(policy.response(BodyResponse(200, "<html>block</html>", contentType: "text/html")) == .dead)
        #expect(policy.response(BodyResponse(502, "bytes", contentType: "image/png")) == .dead)
    }

    @Test func customContentTypeRecognizerUsesTheSameVerdictRules() {
        let jsonOnly = BackendRecognizer(isOwnAnswer: { $0.value(forHTTPHeaderField: "Content-Type") == "application/json" },
                                         isHealthy: { _ in false })
        #expect(FailoverPolicy.standardVerdict(for: BodyResponse(200, "<html/>", contentType: "text/html"), recognizer: jsonOnly) == .dead)
        #expect(FailoverPolicy.standardVerdict(for: BodyResponse(200, "{}", contentType: "application/json"), recognizer: jsonOnly) == .alive)
        #expect(FailoverPolicy.standardVerdict(for: BodyResponse(204, nil), recognizer: jsonOnly) == .alive)
        #expect(FailoverPolicy.standardVerdict(for: BodyResponse(200, "bytes", contentType: "image/png"), recognizer: jsonOnly) == .alive)
    }

    @Test(arguments: [400, 401, 403, 404, 409, 422, 429, 500, 502, 503, 504])
    func backendsOwnErrorIsAliveAtAnyStatus(_ status: Int) {
        #expect(policy.response(BodyResponse(status, ownError)) == .alive)
    }

    @Test(arguments: [400, 401, 403, 404, 429, 500, 501, 502, 503, 504, 520])
    func foreignErrorStatusIsDead(_ status: Int) {
        for body in [nil, "", "404 page not found", "<html>default backend</html>", #"{"message":"waf"}"#,
                     #"{"error":"plain"}"#, #"{"error":{"code":""}}"#] {
            #expect(policy.response(BodyResponse(status, body)) == .dead, "\(status) \(body ?? "nil")")
        }
    }

    // MARK: Health probe

    @Test func healthIsAliveOnlyOnTwoHundredWithTheBackendsShape() {
        #expect(policy.response(BodyResponse(200, healthy, health: true)) == .alive)
        let notHealthy: [(Int, String?)] = [
            (404, "404 page not found"), (503, "<html>down</html>"), (200, "<html>welcome to nginx</html>"),
            (200, nil), (200, #"{"hello":"world"}"#), (200, #"{"status":"degraded","version":"1"}"#),
            (200, #"{"status":"ok"}"#), (404, ownError), (500, healthy),
        ]
        for (status, body) in notHealthy {
            #expect(policy.response(BodyResponse(status, body, health: true)) == .dead, "\(status) \(body ?? "nil")")
        }
    }

    @Test func notixyHealthShapeWithItsOwnKeys() {
        let notixy = BackendRecognizer.errorEnvelope(healthKeys: ["status", "build"])
        let ok = BodyResponse(200, #"{"status":"ok","build":"abc","host":"n1"}"#, health: true)
        #expect(FailoverPolicy.standardVerdict(for: ok, recognizer: notixy) == .alive)
        let senderShape = BodyResponse(200, healthy, health: true)
        #expect(FailoverPolicy.standardVerdict(for: senderShape, recognizer: notixy) == .dead)
    }

    // MARK: Transport and settings

    @Test func transportErrorsUseUnreachable() {
        #expect(policy.error(URLError(.serverCertificateUntrusted)) == .dead)
        #expect(policy.error(URLError(.notConnectedToInternet)) == .inconclusive)
        #expect(policy.error(CancellationError()) == .inconclusive)
    }

    @Test func timeoutsAndQuarantineAreConfigurable() {
        let custom = FailoverPolicy.standard(recognizer: senderAPI, attemptTimeout: 4, lastAttemptTimeout: 30,
                                             quarantine: 86_400)
        #expect(custom.attemptTimeout == 4)
        #expect(custom.lastAttemptTimeout == 30)
        #expect(custom.quarantine == 86_400)
        #expect(policy.attemptTimeout == FailoverPolicy.defaultAttemptTimeout)
    }

    @Test func defaultConformanceHasNoBodyAndIsNoProbe() throws {
        let http = try #require(HTTPURLResponse(url: URL(string: "https://x.example")!, statusCode: 404,
                                                httpVersion: nil, headerFields: nil))
        let response: any HostResponse = http
        #expect(response.body == nil)
        #expect(!response.isHealthProbe)
        #expect(policy.response(http) == .dead, "a bare 404 without a body is not the backend")
    }

    // MARK: Selector scenarios

    /// The live case: the regional host fails TLS; the call is answered by the next host, no error reaches the app.
    @Test func certificateFailureOnFirstHostIsAnsweredByTheSecond() async throws {
        let selector = HostSelector<String>(policy: policy, candidates: { ["regional", "global", "reserve"] })
        let answer = try await selector.send { host, _ -> BodyResponse in
            if host == "regional" { throw URLError(.serverCertificateUntrusted) }
            return BodyResponse(200, #"{"ok":true}"#)
        }
        #expect(answer.statusCode == 200)
        #expect(await selector.active == "global")
        #expect(await selector.isQuarantined("regional"))
    }

    /// An undeployed host with a valid certificate: its ingress answers everything with a plain 404.
    @Test func plainHealth404OnFirstHostSelectsTheSecond() async throws {
        let selector = HostSelector<String>(policy: policy, candidates: { ["regional", "global"] })
        let answer = try await selector.send { host, _ -> BodyResponse in
            host == "regional" ? BodyResponse(404, "404 page not found", health: true) : BodyResponse(200, healthy, health: true)
        }
        #expect(answer.body == Data(healthy.utf8))
        #expect(await selector.active == "global")
    }

    @Test func backendsOwnFourOhFourDoesNotFailOver() async throws {
        let selector = HostSelector<String>(policy: policy, candidates: { ["regional", "global"] })
        let answer = try await selector.send { host, _ -> BodyResponse in
            host == "regional" ? BodyResponse(404, ownError) : BodyResponse(200, #"{"ok":true}"#)
        }
        #expect(answer.statusCode == 404)
        #expect(await selector.active == "regional")
    }

    @Test func everyHostQuarantinedIsWalkedAgain() async throws {
        let selector = HostSelector<String>(policy: policy, candidates: { ["regional", "global"] })
        _ = try? await selector.send { _, _ -> BodyResponse in throw URLError(.serverCertificateUntrusted) }
        #expect(await selector.isQuarantined("regional"))
        #expect(await selector.isQuarantined("global"))
        let answer = try await selector.send { host, _ -> BodyResponse in BodyResponse(200, #"{"ok":true}"#) }
        #expect(answer.statusCode == 200)
        #expect(await selector.active == "regional", "the safety net clears quarantine and starts from the top")
    }

    @Test func blockPageOnFirstHostSelectsAndQuarantinesSecondHost() async throws {
        let selector = HostSelector<String>(policy: policy, candidates: { ["regional", "global"] })
        let answer = try await selector.send { host, _ -> BodyResponse in
            host == "regional" ? BodyResponse(200, "<html>blocked</html>", contentType: "text/html") : BodyResponse(200, #"{"ok":true}"#)
        }
        #expect(answer.body == Data(#"{"ok":true}"#.utf8))
        #expect(await selector.isQuarantined("regional"))
        #expect(await selector.active == "global")
    }
}
