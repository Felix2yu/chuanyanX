import XCTest
@testable import ChuanyanXCore

// MARK: - SSE transport mock

/// 按脚本逐块吐出 SSE 帧，让帧解析、补收判定与重连游标都能在没有服务器的情况下断言。
///
/// 注意：`URLProtocol` 没法模拟“连接一直开着、数据增量到达”的长连接。
/// 实测（探针：`didLoad` 若干块但不调 `didFinishLoading`）时
/// `URLSession.bytes(for:)` 连响应头都不会返回，直接以 -999 cancelled 结束，
/// 所以这里投递完就正常收尾。流结束恰好也覆盖了客户端的收尾与重连分支。
final class SSEStreamURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _chunks: [String] = []
    nonisolated(unsafe) private static var _status = 200
    nonisolated(unsafe) private static var _requestedURLs: [String] = []
    nonisolated(unsafe) private static var _authorization: [String?] = []

    static func configure(status: Int = 200, chunks: [String]) {
        lock.lock()
        _status = status
        _chunks = chunks
        _requestedURLs = []
        _authorization = []
        lock.unlock()
    }

    static var requestedURLs: [String] {
        lock.lock(); defer { lock.unlock() }
        return _requestedURLs
    }

    static var authorizationHeaders: [String?] {
        lock.lock(); defer { lock.unlock() }
        return _authorization
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        SSEStreamURLProtocol.lock.lock()
        SSEStreamURLProtocol._requestedURLs.append(request.url?.absoluteString ?? "")
        SSEStreamURLProtocol._authorization.append(
            request.value(forHTTPHeaderField: "Authorization")
        )
        let status = SSEStreamURLProtocol._status
        let chunks = SSEStreamURLProtocol._chunks
        SSEStreamURLProtocol.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream; charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        guard status == 200 else {
            client?.urlProtocol(self, didLoad: Data("rejected\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        for chunk in chunks {
            client?.urlProtocol(self, didLoad: Data(chunk.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func sseSession() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [SSEStreamURLProtocol.self]
    return config
}

/// 收集事件直到条件满足；超时只让测试失败，不会挂住整个套件。
private func collectEvents(
    from client: ChuanyanHubClient,
    until predicate: @escaping @Sendable (NtfyClientEvent) -> Bool,
    timeout: TimeInterval = 5
) async -> [NtfyClientEvent] {
    let task = Task { () -> [NtfyClientEvent] in
        var seen: [NtfyClientEvent] = []
        for await event in client.events {
            seen.append(event)
            if predicate(event) { return seen }
        }
        return seen
    }
    let timeoutTask = Task {
        try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
        task.cancel()
    }
    let result = await task.value
    timeoutTask.cancel()
    return result
}

final class ChuanyanHubClientTests: XCTestCase {

    private func freshServer() -> String {
        "https://hub-\(UUID().uuidString.lowercased()).example"
    }

    private func frame(_ payload: String) -> String {
        "event: message\ndata: \(payload)\n\n"
    }

    func testStreamsLiveMessageFromSSEFrames() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let server = freshServer()
        SSEStreamURLProtocol.configure(chunks: [
            "event: open\ndata: {\"protocol\":1}\n\n",
            ": keepalive\n\n",
            "id: m1\nevent: message\ndata: {\"id\":\"m1\",\"seq\":7,\"time\":\(now),\"topic\":\"alerts\",\"event\":\"message\",\"title\":\"构建失败\",\"message\":\"第 42 次\",\"priority\":3,\"tags\":[\"x\"]}\n\n",
        ])

        let client = ChuanyanHubClient(
            serverURL: server, topics: ["alerts"], authToken: "tk_hub", fetchMissed: false,
            urlSessionConfiguration: sseSession()
        )
        await client.connect()

        let events = await collectEvents(from: client) {
            if case .message = $0 { return true }
            return false
        }
        await client.disconnect()

        let message = try XCTUnwrap(events.compactMap { event -> NtfyMessage? in
            if case .message(let message) = event { return message }
            return nil
        }.first)
        XCTAssertEqual(message.id, "m1")
        XCTAssertEqual(message.topic, "alerts")
        XCTAssertEqual(message.title, "构建失败")
        XCTAssertEqual(message.seq, 7)
        XCTAssertTrue(events.contains { if case .connected = $0 { return true } else { return false } })

        let url = try XCTUnwrap(SSEStreamURLProtocol.requestedURLs.first)
        XCTAssertTrue(url.hasSuffix("/api/v1/hub/topics/alerts/events"), url)
        XCTAssertEqual(SSEStreamURLProtocol.authorizationHeaders.first, "Bearer tk_hub")
    }

    /// 状态事件各自带语义：`message_unread` 与 `message_update` 都要作为动作事件交给上层，
    /// 不能当成新消息插入；补收帧里的 `read` 字段也要解出来。
    func testStateEventsAndAuthorityReadField() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let server = freshServer()
        SSEStreamURLProtocol.configure(chunks: [
            "event: open\ndata: {\"protocol\":1}\n\n",
            "id: m1\nevent: message\ndata: {\"id\":\"m1\",\"seq\":3,\"time\":\(now),\"topic\":\"alerts\",\"event\":\"message\",\"message\":\"x\",\"read\":true}\n\n",
            "event: message\ndata: {\"id\":\"e1\",\"time\":\(now),\"topic\":\"alerts\",\"event\":\"message_unread\",\"sequence_id\":\"m1\"}\n\n",
            "event: message\ndata: {\"id\":\"e2\",\"time\":\(now),\"topic\":\"alerts\",\"event\":\"message_update\",\"state\":\"pinned\",\"sequence_id\":\"m1\"}\n\n",
        ])

        let client = ChuanyanHubClient(
            serverURL: server, topics: ["alerts"], authToken: "tk_hub", fetchMissed: false,
            urlSessionConfiguration: sseSession()
        )
        await client.connect()

        let events = await collectEvents(from: client) { event in
            if case .actionEvent(let message) = event { return message.event == NtfyMessage.updateEvent }
            return false
        }
        await client.disconnect()

        let messages = events.compactMap { event -> NtfyMessage? in
            if case .message(let message) = event { return message }
            return nil
        }
        XCTAssertEqual(messages.count, 1, "状态事件不能当成新消息")
        XCTAssertEqual(messages.first?.read, true, "服务端说读就是读")

        let actions = events.compactMap { event -> NtfyMessage? in
            if case .actionEvent(let message) = event { return message }
            return nil
        }
        XCTAssertEqual(actions.map { $0.event }, [NtfyMessage.unreadEvent, NtfyMessage.updateEvent])
        XCTAssertEqual(actions.last?.state, "pinned")
        XCTAssertEqual(actions.first?.sequenceId, "m1")
    }

    func testReplayedMessageGoesThroughCatchUpBatch() async throws {
        let longAgo = Int(Date().timeIntervalSince1970) - 3_600
        let server = freshServer()
        SSEStreamURLProtocol.configure(chunks: [
            "event: open\ndata: {\"protocol\":1}\n\n",
            frame(#"{"id":"old1","seq":3,"time":\#(longAgo),"topic":"alerts","message":"补收"}"#),
        ])

        let client = ChuanyanHubClient(
            serverURL: server, topics: ["alerts"], fetchMissed: true,
            urlSessionConfiguration: sseSession()
        )
        await client.connect()

        let events = await collectEvents(from: client) {
            if case .catchUpBatch = $0 { return true }
            return false
        }
        await client.disconnect()

        let batch = try XCTUnwrap(events.compactMap { event -> [NtfyMessage]? in
            if case .catchUpBatch(let batch) = event { return batch }
            return nil
        }.first)
        XCTAssertEqual(batch.map(\.id), ["old1"])
        // 首次连接带 fetch_missed 时从最早开始回放。
        XCTAssertEqual(SSEStreamURLProtocol.requestedURLs.first?.hasSuffix("since=0"), true)
    }

    func testReconnectResumesFromStoredSequence() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let server = freshServer()
        SSEStreamURLProtocol.configure(chunks: [
            frame(#"{"id":"m1","seq":42,"time":\#(now),"topic":"alerts","message":"hi"}"#),
        ])

        let first = ChuanyanHubClient(
            serverURL: server, topics: ["alerts"], fetchMissed: true,
            urlSessionConfiguration: sseSession()
        )
        await first.connect()
        // fetch_missed 下这条消息会走批量补收，两种形状都算“已经处理过”。
        _ = await collectEvents(from: first) {
            switch $0 {
            case .message, .catchUpBatch: return true
            default: return false
            }
        }
        await first.disconnect()

        SSEStreamURLProtocol.configure(status: 200, chunks: [])
        let second = ChuanyanHubClient(
            serverURL: server, topics: ["alerts"], fetchMissed: true,
            urlSessionConfiguration: sseSession()
        )
        await second.connect()
        try? await Task.sleep(nanoseconds: 200_000_000)
        await second.disconnect()

        let resumed = try XCTUnwrap(SSEStreamURLProtocol.requestedURLs.first)
        XCTAssertTrue(resumed.hasSuffix("since=42"), resumed)
    }

    func testRejectedSubscriptionReportsDisconnected() async throws {
        SSEStreamURLProtocol.configure(status: 501, chunks: [])
        let client = ChuanyanHubClient(
            serverURL: freshServer(), topics: ["alerts"], fetchMissed: false,
            urlSessionConfiguration: sseSession()
        )
        await client.connect()

        let events = await collectEvents(from: client) {
            if case .disconnected = $0 { return true }
            return false
        }
        await client.disconnect()

        XCTAssertTrue(events.contains { if case .disconnected = $0 { return true } else { return false } })
        XCTAssertFalse(events.contains { if case .connected = $0 { return true } else { return false } })
    }
}

// MARK: - Protocol detection

/// A server that cannot be reached at all, so the probe gives up and the cache has to
/// decide what happens next.
final class FailingProbeProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _count = 0

    static var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    static func reset() { lock.lock(); _count = 0; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        FailingProbeProtocol.lock.lock()
        FailingProbeProtocol._count += 1
        FailingProbeProtocol.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }

    override func stopLoading() {}
}

final class ServerFlavorProbeTests: XCTestCase {

    private static let meEnvelope = #"{"data":{"authenticated":true,"is_admin":true,"name":"管理员","permissions":["publish","subscribe"],"topic_patterns":["*"]}}"#
    private static let unauthorizedEnvelope = #"{"error":{"code":"unauthorized","message":"需要有效的令牌或登录会话"}}"#

    private func session(status: Int, body: String) -> URLSession {
        RecordingURLProtocol.session(status: status, body: body)
    }

    func testDetectsChuanyanFromIdentityEnvelope() async {
        let flavor = await ServerFlavorProbe.detect(
            serverURL: "https://v1-\(UUID().uuidString).example", token: "tk",
            session: session(status: 200, body: Self.meEnvelope)
        )
        XCTAssertEqual(flavor, .chuanyanV1)
    }

    func testDetectsChuanyanFromItsOwnUnauthorizedEnvelope() async {
        let flavor = await ServerFlavorProbe.detect(
            serverURL: "https://v1-\(UUID().uuidString).example", token: "tk_bad",
            session: session(status: 401, body: Self.unauthorizedEnvelope)
        )
        XCTAssertEqual(flavor, .chuanyanV1)
    }

    func testTreatsForeignJSONAsNtfy() async {
        let flavor = await ServerFlavorProbe.detect(
            serverURL: "https://ntfy-\(UUID().uuidString).example", token: nil,
            session: session(status: 200, body: #"{"topics":["alerts"]}"#)
        )
        XCTAssertEqual(flavor, .ntfy)
    }

    func testTreatsMissingAPIPathAsNtfy() async {
        let flavor = await ServerFlavorProbe.detect(
            serverURL: "https://legacy-\(UUID().uuidString).example", token: nil,
            session: session(status: 404, body: #"{"code":40401,"error":"not found"}"#)
        )
        XCTAssertEqual(flavor, .ntfy)
    }

    func testChuanyanFlavorServedFromCache() async {
        let server = "https://cached-\(UUID().uuidString).example"
        await ServerFlavorProbe.remember(.chuanyanV1, for: server)
        let cached = await ServerFlavorProbe.cachedFlavor(serverURL: server)
        XCTAssertEqual(cached, .chuanyanV1)
    }

    /// 离线时每条消息动作都会问一次协议：探不出来就得进冷却，否则每条都要等一次超时。
    /// DNS 卡住时 `timeoutIntervalForRequest` 不生效：探测必须自己有上限，否则
    /// 整条连接流程会卡在“问一句是不是传言”上，连失败日志都打不出来。
    func testProbeGivesUpOnItsOwnDeadline() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HoldingURLProtocol.self]
        let session = URLSession(configuration: config)

        let started = Date()
        let flavor = await ServerFlavorProbe.detect(
            serverURL: "https://unresponsive-\(UUID().uuidString.lowercased()).example",
            token: nil, session: session, timeout: 0.2
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertNil(flavor, "问不出来就是 nil，调用方按 ntfy 兜底")
        XCTAssertLessThan(elapsed, 2, "不该等满 URLSession 的请求超时")
    }

    func testAFailedProbeIsNotRetriedInsideTheCooldown() async {
        FailingProbeProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingProbeProtocol.self]
        let session = URLSession(configuration: config)
        let server = "https://offline-\(UUID().uuidString.lowercased()).example"

        let first = await ServerFlavorProbe.flavor(serverURL: server, token: nil, session: session)
        let second = await ServerFlavorProbe.flavor(serverURL: server, token: nil, session: session)

        XCTAssertEqual(first, .ntfy)
        XCTAssertEqual(second, .ntfy)
        XCTAssertEqual(FailingProbeProtocol.count, 1, "冷却窗口内不该再探一次")
    }
}

// MARK: - v1 history paging

/// `onEvents` runs on the poll client's own concurrency domain, so the batches a test
/// asserts on need a synchronized box rather than a captured `var`.
private final class BatchCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[NtfyMessage]] = []

    func add(_ batch: [NtfyMessage]) {
        lock.lock(); stored.append(batch); lock.unlock()
    }

    var batches: [[NtfyMessage]] {
        lock.lock(); defer { lock.unlock() }; return stored
    }
}

final class ChuanyanPollClientTests: XCTestCase {

    private func row(id: String, seq: Int64, time: Int) -> String {
        #"{"id":"\#(id)","cursor":\#(seq),"time":\#(time),"topic":"alerts","title":"t","message":"m"}"#
    }

    func testPagesThroughMessagesAndReportsSequenceCursor() async throws {
        let body = #"{"data":{"messages":["# + row(id: "m1", seq: 1, time: 1_700_000_001)
            + "," + row(id: "m2", seq: 2, time: 1_700_000_002) + #"],"next":2}}"#

        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/hub/topics/alerts/messages": .init(200, body),
        ])

        let batches = BatchCollector()
        let result = try await ChuanyanPollClient.poll(
            serverURL: "https://chuanyan.example", topic: "alerts", since: "all",
            authToken: "tk", session: session, pageLimit: 5,
            onEvents: { batches.add($0) }
        )

        XCTAssertEqual(result.messageCount, 2)
        XCTAssertEqual(result.nextCursor, "seq:2")
        XCTAssertEqual(result.newestEvent?.id, "m2")
        XCTAssertEqual(batches.batches.flatMap { $0 }.map(\.id), ["m1", "m2"])

        let request = try XCTUnwrap(RecordingURLProtocol.urls.first)
        XCTAssertTrue(request.contains("/api/v1/hub/topics/alerts/messages"), request)
        XCTAssertTrue(request.contains("after=0"), request)
    }

    func testSequencedCursorBecomesTheAfterParameter() async throws {
        let body = #"{"data":{"messages":[],"next":0}}"#
        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/hub/topics/alerts/messages": .init(200, body),
        ])

        let result = try await ChuanyanPollClient.poll(
            serverURL: "https://chuanyan.example", topic: "alerts", since: "seq:17",
            authToken: nil, session: session, pageLimit: 5,
            onEvents: { _ in }
        )

        XCTAssertEqual(result.messageCount, 0)
        XCTAssertNil(result.nextCursor, "no rows means the cursor must not move")
        let request = try XCTUnwrap(RecordingURLProtocol.urls.first)
        XCTAssertTrue(request.contains("after=17"), request)
    }

    func testLegacyCursorStartsFromZero() async throws {
        let body = #"{"data":{"messages":["# + row(id: "m1", seq: 9, time: 1_700_000_009) + #"],"next":9}}"#
        let session = RecordingURLProtocol.session(routes: [
            "/api/v1/hub/topics/alerts/messages": .init(200, body),
        ])

        let result = try await ChuanyanPollClient.poll(
            serverURL: "https://chuanyan.example", topic: "alerts", since: "abc123",
            authToken: nil, session: session, pageLimit: 500,
            onEvents: { _ in }
        )

        XCTAssertEqual(result.nextCursor, "seq:9")
    }
}
