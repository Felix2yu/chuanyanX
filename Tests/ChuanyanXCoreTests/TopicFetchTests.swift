import XCTest
@testable import ChuanyanXCore

/// 可编程的主题列表 mock：`GET /api/v1/topics` 返回预设 JSON，其余请求一律 200 并记录，
/// 用来验证「获取主题…」的拉取与「勾选后加入订阅」两条路径。
private final class TopicListMockProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _topicsJSON = "{}"
    nonisolated(unsafe) private static var _requests: [(method: String, path: String, body: String)] = []

    static func configure(topicsJSON: String) {
        lock.lock()
        _topicsJSON = topicsJSON
        _requests = []
        lock.unlock()
    }

    static var requests: [(method: String, path: String, body: String)] {
        lock.lock(); defer { lock.unlock() }; return _requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var bodyData = request.httpBody ?? Data()
        if bodyData.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bodyData.append(contentsOf: buffer[0..<count])
            }
            stream.close()
        }

        TopicListMockProtocol.lock.lock()
        let json = TopicListMockProtocol._topicsJSON
        TopicListMockProtocol._requests.append((
            method: request.httpMethod ?? "",
            path: request.url?.path ?? "",
            body: String(data: bodyData, encoding: .utf8) ?? ""
        ))
        TopicListMockProtocol.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let isTopicList = request.httpMethod == "GET" && request.url?.path == "/api/v1/topics"
        client?.urlProtocol(self, didLoad: isTopicList ? Data(json.utf8) : Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func topicListSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TopicListMockProtocol.self]
    return URLSession(configuration: config)
}

@MainActor
final class TopicFetchTests: XCTestCase {

    private func tempPath(_ name: String) -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("chuanan-topicfetch-\(name)-\(UUID().uuidString)")
            .path
    }

    private func waitUntil(timeoutSeconds: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition not met before timeout")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: - 解析

    func testFetchTopicsKeepsIdsWithoutNotes() async {
        TopicListMockProtocol.configure(topicsJSON: #"""
        {"data":{"topics":[{"name":"alpha","display_name":"告警"},{"name":"beta"},{"name":"gamma","display_name":"  "}]}}
        """#)
        let result = await TopicDisplayNameSync.fetchTopics(
            serverURL: "https://srv.test", token: "tk_admin", session: topicListSession())
        guard case .success(let topics) = result else {
            return XCTFail("拉取应成功，实际 \(result)")
        }
        XCTAssertEqual(topics.map(\.name), ["alpha", "beta", "gamma"])
        XCTAssertEqual(topics.map(\.displayName), ["告警", nil, nil])
    }

    // MARK: - 视图模型

    func testNewServerStartsWithNoTopicsSoNothingIsForced() {
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.addServer()
        XCTAssertTrue(vm.servers[0].topics.isEmpty, "新增服务器不该预先塞一行空主题")
    }

    func testSavingServerWithoutTopicsPointsAtThePicker() {
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.addServer()
        vm.servers[0].url = "https://a.example.com"

        vm.save(to: tempPath("dst"))

        XCTAssertNotNil(vm.saveError)
        XCTAssertTrue(vm.saveError?.contains("获取主题") == true, "错误提示应指向获取主题：\(vm.saveError ?? "")")
    }

    func testFetchThenPickAddsOnlyMissingTopicsWithServerNotes() async throws {
        TopicListMockProtocol.configure(topicsJSON: #"""
        {"data":{"topics":[{"name":"alpha","display_name":"告警"},{"name":"beta","display_name":""}]}}
        """#)
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = topicListSession()
        vm.addServer()
        vm.servers[0].url = "https://srv.test"
        vm.servers[0].token = "tk_admin"
        let server = vm.servers[0]

        vm.fetchTopics(for: server)
        try await waitUntil {
            if case .loaded = vm.topicFetchStates[server.id] { return true }
            return false
        }

        vm.addTopics(named: ["alpha", "beta", "ghost"], to: server.id)
        XCTAssertEqual(vm.servers[0].topics.map(\.name), ["alpha", "beta"])
        XCTAssertEqual(vm.servers[0].topics.map(\.displayName), ["告警", nil])

        // 再勾一次不会产生重复行
        vm.addTopics(named: ["alpha"], to: server.id)
        XCTAssertEqual(vm.servers[0].topics.map(\.name), ["alpha", "beta"])
        let gets = TopicListMockProtocol.requests.filter { $0.path == "/api/v1/topics" }
        XCTAssertEqual(gets.count, 1)
    }

    func testPickedTopicsAreNotPatchedBackToTheServer() async throws {
        TopicListMockProtocol.configure(topicsJSON: #"""
        {"data":{"topics":[{"name":"alpha","display_name":"告警"}]}}
        """#)
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: dst) }

        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = topicListSession()
        vm.addServer()
        vm.servers[0].url = "https://srv.test"
        vm.servers[0].token = "tk_admin"
        let server = vm.servers[0]

        vm.fetchTopics(for: server)
        try await waitUntil {
            if case .loaded = vm.topicFetchStates[server.id] { return true }
            return false
        }
        vm.addTopics(named: ["alpha"], to: server.id)

        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")
        // 保存后写回显示名的协程若把刚拉到的主题也 PATCH 回去，这里会看到请求。
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(
            TopicListMockProtocol.requests.allSatisfy { $0.method != "PATCH" },
            "刚拉到的显示名不该被写回服务器：\(TopicListMockProtocol.requests)")
    }

    func testFetchWithoutTokenExplainsInsteadOfSilentlyDoingNothing() async {
        TopicListMockProtocol.configure(topicsJSON: "{}")
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = topicListSession()
        vm.addServer()
        vm.servers[0].url = "https://srv.test"
        let server = vm.servers[0]

        vm.fetchTopics(for: server)

        guard case .failed(let reason)? = vm.topicFetchStates[server.id] else {
            return XCTFail("没有令牌时应给出提示，实际 \(String(describing: vm.topicFetchStates[server.id]))")
        }
        XCTAssertTrue(reason.contains("令牌"), reason)
        XCTAssertTrue(TopicListMockProtocol.requests.isEmpty, "没有令牌就不该发请求")
    }
}
