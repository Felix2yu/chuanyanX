import XCTest
@testable import ChuanyanXCore

/// Records every request an API call made and answers with a canned status/body, so the
/// batching, chunking and /v1/topics behavior can be pinned without a server.
final class RecordingURLProtocol: URLProtocol {
    struct Call: Equatable {
        let method: String
        let path: String
        /// Full URL including the query, so `after`/`since` cursors can be asserted.
        let url: String
        /// Request body as text; empty for GET/DELETE. The v1 batch action is asserted on it.
        let body: String
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _calls: [Call] = []
    nonisolated(unsafe) private static var _status = 200
    nonisolated(unsafe) private static var _body = "{}"
    /// Per-path overrides, so a probe-then-fallback sequence can answer each leg differently.
    nonisolated(unsafe) private static var _routes: [String: Route] = [:]

    struct Route {
        let status: Int
        let body: String

        init(_ status: Int, _ body: String) {
            self.status = status
            self.body = body
        }
    }

    static var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }
    static var paths: [String] { calls.map(\.path) }
    static var getPaths: [String] { calls.filter { $0.method == "GET" }.map(\.path) }
    static var deletePaths: [String] { calls.filter { $0.method == "DELETE" }.map(\.path) }
    static var postPaths: [String] { calls.filter { $0.method == "POST" }.map(\.path) }
    static var urls: [String] { calls.map(\.url) }
    static var bodies: [String] { calls.map(\.body) }

    static func reset(status: Int = 200, body: String = "{}") {
        lock.lock(); _calls = []; _status = status; _body = body; _routes = [:]; lock.unlock()
    }

    /// Fresh session with the recorder installed; also clears the recorded calls.
    static func session(
        status: Int = 200,
        body: String = "{}",
        routes: [String: Route] = [:]
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingURLProtocol.self]
        lock.lock()
        _calls = []
        _status = status
        _body = body
        _routes = routes
        lock.unlock()
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let payload = Self.drainBodyStream(request.httpBodyStream)
        Self.lock.lock()
        Self._calls.append(
            Call(
                method: request.httpMethod ?? "GET",
                path: path,
                url: request.url?.absoluteString ?? "",
                body: payload
            )
        )
        let route = Self._routes[path]
        let status = route?.status ?? Self._status
        let body = route?.body ?? Self._body
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(
            self, didLoad: body.data(using: .utf8) ?? Data()
        )
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands a body to a URLProtocol as a stream, never as `httpBody`.
    private static func drainBodyStream(_ stream: InputStream?) -> String {
        guard let stream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(contentsOf: buffer[0..<read])
        }
        return String(decoding: data, as: UTF8.self)
    }
}

@MainActor
final class MessageActionServiceTests: XCTestCase {

    private func target(_ id: String, sequence: String? = nil) -> (sequenceID: String?, messageID: String) {
        (sequence, id)
    }

    // MARK: - Batched mark-read

    /// One request per message meant a 500-unread topic cost 500 round trips; the fork
    /// accepts a comma-separated id list, so a topic now takes a handful of requests.
    func testMarkAllReadBatchesIDsIntoOneRequest() async {
        let session = RecordingURLProtocol.session()

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: (0..<3).map { target("msg\($0)") },
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, 3)
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/alpha/msg0,msg1,msg2/read"])
    }

    func testMarkAllReadChunksAtTheServerLimit() async {
        let session = RecordingURLProtocol.session()
        let count = MessageActionService.sequenceIDsPerRequest + 10

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: (0..<count).map { target("msg\($0)") },
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, count)
        let paths = RecordingURLProtocol.getPaths
        XCTAssertEqual(paths.count, 2)
        let chunks = paths.map { $0.trimmingPrefix("/alpha/").dropLast("/read".count) }
        XCTAssertEqual(chunks[0].split(separator: ",").count, MessageActionService.sequenceIDsPerRequest)
        XCTAssertEqual(chunks[1].split(separator: ",").count, 10)
        XCTAssertTrue(chunks[1].hasPrefix("msg\(MessageActionService.sequenceIDsPerRequest),"))
    }

    func testMarkAllReadPrefersSequenceIDAndDeduplicates() async {
        let session = RecordingURLProtocol.session()

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: [
                target("id1", sequence: "seq-1"),
                target("id2", sequence: "seq-1"),   // same target through another row
                target("id3"),
            ],
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, 2)
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/alpha/seq-1,id3/read"])
    }

    /// The server rejects the whole list if one id is outside its charset, so an odd id is
    /// dropped instead of poisoning the batch.
    func testMarkAllReadDropsIDsTheServerCannotAccept() async {
        let session = RecordingURLProtocol.session()

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: [target("fine1"), target("bad id"), target("", sequence: ""), target("中文")],
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, 1)
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/alpha/fine1/read"])
    }

    func testMarkAllReadStopsAtFirstRejectedChunk() async {
        let session = RecordingURLProtocol.session(status: 403)
        let count = MessageActionService.sequenceIDsPerRequest + 5

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: (0..<count).map { target("msg\($0)") },
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, 0)
        XCTAssertEqual(RecordingURLProtocol.calls.count, 1)  // no point pushing on
    }

    func testMarkReadOnServerStillAcceptsAlreadyGoneTargets() async {
        let session = RecordingURLProtocol.session(status: 404)

        let ok = await MessageActionService.markReadOnServer(
            serverURL: "https://s.example", topic: "alpha",
            sequenceID: nil, messageID: "msg1",
            authToken: "tok", session: session
        )

        XCTAssertTrue(ok)
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/alpha/msg1/read"])
    }

    // MARK: - Server-side clear (delete has no batch route)

    func testDeleteAllOnServerSendsOneRequestPerTarget() async {
        let session = RecordingURLProtocol.session()

        let synced = await MessageActionService.deleteAllOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: [target("id1", sequence: "seq-1"), target("id2")],
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, 2)
        XCTAssertEqual(RecordingURLProtocol.deletePaths, ["/alpha/seq-1", "/alpha/id2"])
    }

    func testDeleteAllOnServerStopsAtFirstRejection() async {
        let session = RecordingURLProtocol.session(status: 403)

        let synced = await MessageActionService.deleteAllOnServer(
            serverURL: "https://s.example", topic: "alpha",
            targets: (0..<5).map { target("msg\($0)") },
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, 0)
        XCTAssertEqual(RecordingURLProtocol.calls.count, 1)
    }

    // MARK: - 传言 v1 动作端点（已读、删除）

    private static let chuanyanMe =
        #"{"data":{"authenticated":true,"is_admin":true,"name":"管理员","permissions":["publish","subscribe"],"topic_patterns":["*"]}}"#

    /// 一台会被判成传言的服务器，外加动作路由。地址带随机后缀，
    /// 免得 `ServerFlavorProbe` 的进程级缓存把上一次的判定带进这个用例。
    private func chuanyanSession(
        actions: [String: RecordingURLProtocol.Route] = [:]
    ) -> (session: URLSession, server: String) {
        let server = "https://chuanyan-\(UUID().uuidString.lowercased()).example"
        var routes = actions
        routes["/api/v1/auth/me"] = .init(200, Self.chuanyanMe)
        return (RecordingURLProtocol.session(routes: routes), server)
    }

    private func firstBatchBody() -> [String: Any]? {
        guard let call = RecordingURLProtocol.calls.first(
            where: { $0.path == "/api/v1/messages/batch" }
        ) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(call.body.utf8)) as? [String: Any]
    }

    func testMarkAllReadGoesThroughTheChuanyanBatchEndpoint() async {
        let (session, server) = chuanyanSession()

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: server, topic: "alpha",
            targets: [target("id1", sequence: "seq-1"), target("id2"), target("bad id")],
            authToken: "tok", session: session
        )

        XCTAssertEqual(synced, 2, "形状不合法的 id 不该进批量请求")
        XCTAssertEqual(RecordingURLProtocol.postPaths, ["/api/v1/messages/batch"])
        // 唯一的 GET 是协议探测；ntfy 的 /{topic}/{ids}/read 一次都不该发。
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/api/v1/auth/me"])
        let body = firstBatchBody()
        XCTAssertEqual(body?["action"] as? String, "read")
        XCTAssertEqual(body?["ids"] as? [String], ["id1", "id2"], "传言只认消息 id，不是 sequence id")
    }

    func testMarkAllReadChunksAtTheChuanyanBatchLimit() async {
        let (session, server) = chuanyanSession()
        let count = MessageActionService.chuanyanBatchLimit + 3

        let synced = await MessageActionService.markAllReadOnServer(
            serverURL: server, topic: "alpha",
            targets: (0..<count).map { target("msg\($0)") },
            authToken: nil, session: session
        )

        XCTAssertEqual(synced, count)
        XCTAssertEqual(RecordingURLProtocol.postPaths.count, 2)
        let ids = (firstBatchBody()?["ids"] as? [String]) ?? []
        XCTAssertEqual(ids.count, MessageActionService.chuanyanBatchLimit)
    }

    /// 令牌没投递权限时，服务端连一条都不会标：这些 id 必须原样留在重试队列里。
    func testChuanyanRejectionKeepsTheReadMarksQueued() async {
        let (session, server) = chuanyanSession(actions: [
            "/api/v1/messages/batch": .init(
                403, #"{"error":{"code":"forbidden","message":"没有权限"}}"#
            ),
        ])

        let outcome = await MessageActionService.markReadTargetsOnServer(
            serverURL: server, topic: "alpha",
            targets: [target("id1"), target("id2")],
            authToken: nil, session: session
        )

        XCTAssertEqual(outcome.synced, 0)
        XCTAssertEqual(outcome.unsent, ["id1", "id2"])
        XCTAssertEqual(outcome.stop, .rejected(status: 403))
    }

    func testDeleteOnServerUsesTheChuanyanMessageRoute() async {
        let (session, server) = chuanyanSession()

        let ok = await MessageActionService.deleteOnServer(
            serverURL: server, topic: "alpha",
            sequenceID: "seq-1", messageID: "id1",
            authToken: "tok", session: session
        )

        XCTAssertTrue(ok)
        XCTAssertEqual(RecordingURLProtocol.deletePaths, ["/api/v1/messages/id1"])
    }

    func testDeleteOnServerAcceptsAnAlreadyGoneChuanyanMessage() async {
        let (session, server) = chuanyanSession(actions: [
            "/api/v1/messages/id1": .init(404, #"{"error":{"code":"not_found","message":"消息不存在"}}"#),
        ])

        let ok = await MessageActionService.deleteOnServer(
            serverURL: server, topic: "alpha",
            sequenceID: nil, messageID: "id1",
            authToken: nil, session: session
        )

        XCTAssertTrue(ok)
    }

    /// 重试队列里存的是哪种 id，取决于这台服务器认哪种：传说是消息 id，ntfy 优先 sequence id。
    func testActionTargetIDFollowsTheProtocol() async {
        let (chuanyan, server) = chuanyanSession()
        let v1ID = await MessageActionService.actionTargetID(
            serverURL: server, sequenceID: "seq-1", messageID: "id1",
            authToken: nil, session: chuanyan
        )
        XCTAssertEqual(v1ID, "id1")

        let ntfy = RecordingURLProtocol.session(
            status: 404, body: #"{"code":40401,"error":"not found"}"#
        )
        let ntfyID = await MessageActionService.actionTargetID(
            serverURL: "https://ntfy-\(UUID().uuidString.lowercased()).example",
            sequenceID: "seq-1", messageID: "id1", authToken: nil, session: ntfy
        )
        XCTAssertEqual(ntfyID, "seq-1")
    }

    // MARK: - Topic lifecycle

    func testFetchServerTopicsDecodesTheTopicList() async throws {
        let session = RecordingURLProtocol.session(body: #"{"topics":["alerts","releases"]}"#)

        let topics = try await MessageActionService.fetchServerTopics(
            serverURL: "https://s.example", authToken: "tok", session: session
        )

        XCTAssertEqual(topics, ["alerts", "releases"])
        // The 传言 probe comes first; this server answered the ntfy shape, so it fell back.
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/api/v1/topics", "/v1/topics"])
    }

    // MARK: - 传言 v1 topic list

    func testFetchServerTopicsUsesChuanyanAdminAPI() async throws {
        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/topics": .init(
                200,
                #"{"data":{"topics":[{"name":"Release","display_name":"发布"},{"name":"WebMonitor"}]}}"#
            ),
        ])

        let topics = try await MessageActionService.fetchServerTopics(
            serverURL: "https://chuanyan.example", authToken: "tk_admin", session: session
        )

        XCTAssertEqual(topics, ["Release", "WebMonitor"])
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/api/v1/topics"])
    }

    func testFetchServerTopicsSurfacesTokenRejectionInsteadOfParseError() async {
        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/topics": .init(
                401,
                #"{"error":{"code":"unauthorized","message":"需要有效的令牌或登录会话"}}"#
            ),
        ])

        do {
            _ = try await MessageActionService.fetchServerTopics(
                serverURL: "https://chuanyan.example", authToken: "tk_bad", session: session
            )
            XCTFail("expected the rejected listing to throw")
        } catch let error as TopicActionError {
            XCTAssertEqual(error, .httpStatus(401))
        } catch {
            XCTFail("expected a TopicActionError, got \(error)")
        }
        // A 传言 server that rejected the token must not be re-probed on the ntfy route.
        XCTAssertEqual(RecordingURLProtocol.getPaths, ["/api/v1/topics"])
    }

    func testRetireTopicUsesChuanyanAdminAPI() async throws {
        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/topics/Release": .init(200, #"{"data":{"deleted":true,"messages":4}}"#),
        ])

        let deleted = try await MessageActionService.retireTopic(
            serverURL: "https://chuanyan.example", topic: "Release",
            authToken: "tk_admin", session: session
        )

        XCTAssertEqual(deleted, 4)
        XCTAssertEqual(RecordingURLProtocol.deletePaths, ["/api/v1/topics/Release"])
    }

    func testRetireTopicTreatsAnAlreadyGoneTopicAsDone() async throws {
        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/topics/Ghost": .init(
                404, #"{"error":{"code":"not_found","message":"主题不存在"}}"#
            ),
        ])

        let deleted = try await MessageActionService.retireTopic(
            serverURL: "https://chuanyan.example", topic: "Ghost",
            authToken: "tk_admin", session: session
        )

        XCTAssertEqual(deleted, 0)
    }

    func testFetchServerTopicsReportsRejection() async {
        let session = RecordingURLProtocol.session(status: 403)

        do {
            _ = try await MessageActionService.fetchServerTopics(
                serverURL: "https://s.example", authToken: nil, session: session
            )
            XCTFail("expected the rejected listing to throw")
        } catch let error as TopicActionError {
            XCTAssertEqual(error, .httpStatus(403))
        } catch {
            XCTFail("expected a TopicActionError, got \(error)")
        }
    }

    func testRetireTopicCallsTheServerRouteAndReportsPurgeCount() async throws {
        let session = RecordingURLProtocol.session(body: #"{"topic":"alpha","deleted_messages":7}"#)

        let deleted = try await MessageActionService.retireTopic(
            serverURL: "https://s.example", topic: "alpha",
            authToken: "tok", session: session
        )

        XCTAssertEqual(deleted, 7)
        // 传言 probe first (its own body is not the envelope), then the ntfy fork route.
        XCTAssertEqual(RecordingURLProtocol.deletePaths, ["/api/v1/topics/alpha", "/v1/topics/alpha"])
    }
}
