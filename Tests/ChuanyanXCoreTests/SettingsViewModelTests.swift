import XCTest
@testable import ChuanyanXCore

// MARK: - Mock URLProtocol for connectivity probes

/// Answers probes with programmable per-path statuses and bodies, and records
/// every request, so identity checks and publish results can be asserted
/// without a server.
private final class ProbeMockProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _statuses: [String: Int] = [:]
    nonisolated(unsafe) private static var _bodies: [String: String] = [:]
    nonisolated(unsafe) private static var _requests: [URLRequest] = []
    nonisolated(unsafe) private static var _payloads: [String] = []

    static func configure(_ statuses: [String: Int], bodies: [String: String] = [:]) {
        lock.lock()
        _statuses = statuses
        _bodies = bodies
        _requests = []
        _payloads = []
        lock.unlock()
    }
    static var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    /// Request bodies in the order they were sent; URLSession hands them over as
    /// a stream, so `httpBody` alone stays nil inside a URLProtocol.
    static var payloads: [String] { lock.lock(); defer { lock.unlock() }; return _payloads }
    static func status(for path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return _statuses[path] ?? 200
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let payload = Self.drainBodyStream(request.httpBodyStream)
        ProbeMockProtocol.lock.lock()
        ProbeMockProtocol._requests.append(request)
        ProbeMockProtocol._payloads.append(payload)
        let status = ProbeMockProtocol._statuses[path] ?? 200
        let body = ProbeMockProtocol._bodies[path]
        ProbeMockProtocol.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body.map { Data($0.utf8) } ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func drainBodyStream(_ stream: InputStream?) -> String {
        guard let stream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return String(decoding: data, as: UTF8.self)
    }

    override func stopLoading() {}
}

private func probeSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ProbeMockProtocol.self]
    return URLSession(configuration: config)
}

/// The settings save flow must not drop hand-written server-level security
/// options (allowed_schemes / allowed_domains) from the config file.
@MainActor
final class SettingsViewModelTests: XCTestCase {

    private func tempPath(_ name: String) -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("svm-\(name)-\(UUID().uuidString).yml").path
    }

    func testSavePreservesAllowedSchemesAndDomains() throws {
        let src = tempPath("src")
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: src); try? FileManager.default.removeItem(atPath: dst) }

        let yaml = """
        servers:
          - url: https://ntfy.example.com
            allowed_schemes:
              - https
              - myapp
            allowed_domains:
              - "*.trusted.org"
              - example.com
            topics:
              - name: alerts
          - url: https://second.example.com
            allowed_domains: []
            topics:
              - name: public
        """
        try yaml.write(toFile: src, atomically: true, encoding: .utf8)
        let store = ConfigStore()
        try store.load(from: src)

        let vm = SettingsViewModel(configStore: store)
        vm.loadFromConfig()

        // Load maps server-level restrictions into the editable model.
        XCTAssertEqual(vm.servers.count, 2)
        XCTAssertEqual(vm.servers[0].allowedSchemes, ["https", "myapp"])
        XCTAssertEqual(vm.servers[0].allowedDomains, ["*.trusted.org", "example.com"])
        XCTAssertEqual(vm.servers[1].allowedDomains, [])
        XCTAssertNil(vm.servers[1].allowedSchemes)

        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")

        // Re-read the written file: both values and nil-vs-empty semantics survive the round-trip.
        try store.load(from: dst)
        let servers = store.config?.servers ?? []
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers[0].allowedSchemes, ["https", "myapp"])
        XCTAssertEqual(servers[0].allowedDomains, ["*.trusted.org", "example.com"])
        XCTAssertEqual(servers[1].allowedDomains, [])
        XCTAssertNil(servers[1].allowedSchemes)
    }

    func testSaveWithoutRestrictionsKeepsThemAbsent() throws {
        let src = tempPath("src")
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: src); try? FileManager.default.removeItem(atPath: dst) }

        let yaml = """
        servers:
          - url: https://ntfy.example.com
            topics:
              - name: alerts
        """
        try yaml.write(toFile: src, atomically: true, encoding: .utf8)
        let store = ConfigStore()
        try store.load(from: src)

        let vm = SettingsViewModel(configStore: store)
        vm.loadFromConfig()
        vm.servers[0].topics = [EditableTopic(name: "alerts"), EditableTopic(name: "deployments")]
        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")

        try store.load(from: dst)
        let server = store.config?.servers.first
        XCTAssertNil(server?.allowedSchemes)
        XCTAssertNil(server?.allowedDomains)
        XCTAssertEqual(server?.topics.map(\.name), ["alerts", "deployments"])
    }

    // MARK: - Validation (ConfigValidator wiring)

    func testSaveRejectsIncompleteServerURL() throws {
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: dst) }

        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.addServer()  // default "https://", no topic until the user adds one
        vm.addTopic(to: vm.servers[0].id)
        vm.servers[0].topics[0].name = "alerts"

        vm.save(to: dst)

        XCTAssertNotNil(vm.saveError, "an URL without host must not be savable")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dst),
            "invalid config must be rejected before the file is written"
        )
    }

    func testSaveRejectsNonHTTPScheme() throws {
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: dst) }

        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.addServer()
        vm.servers[0].url = "ftp://example.com"
        vm.addTopic(to: vm.servers[0].id)
        vm.servers[0].topics[0].name = "alerts"

        vm.save(to: dst)

        XCTAssertNotNil(vm.saveError, "non-http(s) server URLs must be rejected")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst))
    }

    func testSaveTrimsServerURLAndTopicNames() throws {
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: dst) }

        let store = ConfigStore()
        let vm = SettingsViewModel(configStore: store)
        vm.addServer()
        vm.servers[0].url = "  https://spaced.example.com  "
        vm.addTopic(to: vm.servers[0].id)
        vm.servers[0].topics[0].name = " alerts "

        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")

        try store.load(from: dst)
        let server = store.config?.servers.first
        XCTAssertEqual(server?.url, "https://spaced.example.com")
        XCTAssertEqual(server?.topics.first?.name, "alerts")
    }

    // MARK: - Display name (中文备注)

    func testDisplayNameRoundTripsThroughTheEditor() throws {
        let src = tempPath("src")
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: src); try? FileManager.default.removeItem(atPath: dst) }

        let yaml = """
        servers:
          - url: https://ntfy.example.com
            topics:
              - name: alerts
                display_name: 生产告警
        """
        try yaml.write(toFile: src, atomically: true, encoding: .utf8)
        let store = ConfigStore()
        try store.load(from: src)

        let vm = SettingsViewModel(configStore: store)
        vm.loadFromConfig()
        XCTAssertEqual(vm.servers[0].topics[0].displayName, "生产告警")
        XCTAssertEqual(vm.servers[0].topics[0].label, "生产告警")
        XCTAssertEqual(vm.servers[0].topics[0].name, "alerts")

        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")

        try store.load(from: dst)
        let topic = store.config?.servers.first?.topics.first
        XCTAssertEqual(topic?.name, "alerts")
        XCTAssertEqual(topic?.displayName, "生产告警")
    }

    func testDisplayNameIsTrimmedAndBlankBecomesAbsent() throws {
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: dst) }

        let store = ConfigStore()
        let vm = SettingsViewModel(configStore: store)
        vm.addServer()
        vm.servers[0].url = "https://a.example.com"
        vm.addTopic(to: vm.servers[0].id)
        vm.servers[0].topics[0].name = "alerts"
        vm.servers[0].topics[0].displayName = "  生产告警 "
        vm.addTopic(to: vm.servers[0].id)
        vm.servers[0].topics[1].name = "releases"
        vm.servers[0].topics[1].displayName = "   "

        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")

        try store.load(from: dst)
        let topics = store.config?.servers.first?.topics ?? []
        XCTAssertEqual(topics.map(\.displayName), ["生产告警", nil])
        XCTAssertEqual(topics.map(\.label), ["生产告警", "releases"])

        let text = try String(contentsOfFile: dst, encoding: .utf8)
        XCTAssertFalse(text.contains("display_name: \"\""), text)
    }

    func testSaveRejectsOverlongDisplayName() throws {
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: dst) }

        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.addServer()
        vm.servers[0].url = "https://a.example.com"
        vm.addTopic(to: vm.servers[0].id)
        vm.servers[0].topics[0].name = "alerts"
        vm.servers[0].topics[0].displayName = String(repeating: "警", count: 65)

        vm.save(to: dst)

        XCTAssertNotNil(vm.saveError, "an unreadable note must not be savable")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst))
    }

    // MARK: - Connectivity tests (audit 3.2)

    /// Real `GET /api/v1/auth/me` 200 body, captured from a running 传言 server.
    private static let meEnvelope = #"{"data":{"authenticated":true,"is_admin":true,"name":"管理员","permissions":["publish","subscribe"],"topic_patterns":["*"]}}"#
    /// Real `GET /api/v1/auth/me` 401 body (missing or invalid token).
    private static let unauthorizedEnvelope = #"{"error":{"code":"unauthorized","message":"需要有效的令牌或登录会话"}}"#
    /// The SPA fallback every unknown GET gets on a 传言 host: 200 HTML, no API.
    private static let spaHTML = "<!doctype html><html><head><title>传言 · 个人信号台</title></head><body></body></html>"

    private func makeServer(url: String = "https://probe.example", token: String = "", topicName: String = "alerts") -> EditableServer {
        EditableServer(url: url, token: token, topics: [EditableTopic(name: topicName)])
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

    func testTestConnectionReportsIdentityForAcceptedToken() async throws {
        ProbeMockProtocol.configure(
            ["/api/v1/auth/me": 200],
            bodies: ["/api/v1/auth/me": Self.meEnvelope]
        )
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_admin")

        vm.testConnection(for: server)
        XCTAssertEqual(vm.serverTestStates[server.id], .testing)

        try await waitUntil { vm.serverTestStates[server.id] == .verified(identity: "管理员", isAdmin: true) }

        let probe = ProbeMockProtocol.requests.first
        XCTAssertEqual(probe?.url?.path, "/api/v1/auth/me")
        XCTAssertEqual(probe?.value(forHTTPHeaderField: "Authorization"), "Bearer tk_admin")
    }

    func testTestConnectionRejectsPlainWebsiteInsteadOfReportingHealthy() async throws {
        // 传言's SPA fallback answers 200 HTML here; that must not count as 连接正常.
        ProbeMockProtocol.configure(["/api/v1/auth/me": 200], bodies: ["/api/v1/auth/me": Self.spaHTML])
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_admin")

        vm.testConnection(for: server)
        try await waitUntil {
            if case .notChuanyan = vm.serverTestStates[server.id] { return true }
            return false
        }
    }

    func testTestConnectionRejectsForeignErrorShape() async throws {
        ProbeMockProtocol.configure(
            ["/api/v1/auth/me": 401],
            bodies: ["/api/v1/auth/me": #"{"message":"Unauthorized"}"#]
        )
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_admin")

        vm.testConnection(for: server)
        try await waitUntil {
            if case .notChuanyan = vm.serverTestStates[server.id] { return true }
            return false
        }
    }

    func testTestConnectionReportsMissingAPI() async throws {
        ProbeMockProtocol.configure(["/api/v1/auth/me": 404], bodies: ["/api/v1/auth/me": "Not Found"])
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_admin")

        vm.testConnection(for: server)
        try await waitUntil {
            if case .notChuanyan(let reason) = vm.serverTestStates[server.id] {
                return reason.contains("404")
            }
            return false
        }
    }

    func testTestConnectionRejectsUnknownToken() async throws {
        ProbeMockProtocol.configure(
            ["/api/v1/auth/me": 401],
            bodies: ["/api/v1/auth/me": Self.unauthorizedEnvelope]
        )
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_bad")

        vm.testConnection(for: server)
        try await waitUntil { vm.serverTestStates[server.id] == .tokenRejected }

        let probe = ProbeMockProtocol.requests.first
        XCTAssertEqual(probe?.value(forHTTPHeaderField: "Authorization"), "Bearer tk_bad")
    }

    func testTestConnectionAsksForTokenOnChuanyanServer() async throws {
        ProbeMockProtocol.configure(
            ["/api/v1/auth/me": 401],
            bodies: ["/api/v1/auth/me": Self.unauthorizedEnvelope]
        )
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer()

        vm.testConnection(for: server)
        try await waitUntil { vm.serverTestStates[server.id] == .missingToken }

        XCTAssertNil(ProbeMockProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"))
    }

    func testTestConnectionFlagsTokenWithoutPublishPermission() async throws {
        let readOnly = #"{"data":{"authenticated":true,"is_admin":false,"name":"只读","permissions":["subscribe"],"topic_patterns":["*"]}}"#
        ProbeMockProtocol.configure(["/api/v1/auth/me": 200], bodies: ["/api/v1/auth/me": readOnly])
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_read")

        vm.testConnection(for: server)
        try await waitUntil { vm.serverTestStates[server.id] == .readOnlyToken }
    }

    func testSendTestNotificationPublishesWithToken() async throws {
        ProbeMockProtocol.configure(
            ["/": 200],
            bodies: ["/": #"{"id":"abc","ok":"true"}"#]
        )
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_write")
        let topic = server.topics[0]

        vm.sendTestNotification(in: server, topic: topic)
        try await waitUntil { vm.topicTestStates[topic.id] == .success }

        let post = ProbeMockProtocol.requests.first
        XCTAssertEqual(post?.httpMethod, "POST")
        XCTAssertEqual(post?.url?.path, "/")
        XCTAssertEqual(post?.value(forHTTPHeaderField: "Authorization"), "Bearer tk_write")
        XCTAssertEqual(post?.value(forHTTPHeaderField: "Content-Type"), "application/json")

        // 传言的 `POST /<topic>` 是附件入口（要 filename），纯文本必须走 JSON 入口。
        let sent = try XCTUnwrap(
            try? JSONSerialization.jsonObject(with: Data((ProbeMockProtocol.payloads.first ?? "").utf8))
                as? [String: String]
        )
        XCTAssertEqual(sent["topic"], "alerts")
        XCTAssertNotNil(sent["message"])
    }

    func testSendTestNotificationSurfacesServerDetail() async throws {
        ProbeMockProtocol.configure(
            ["/": 400],
            bodies: ["/": #"{"error":"invalid request: topic not allowed"}"#]
        )
        let vm = SettingsViewModel(configStore: ConfigStore())
        vm.probeSession = probeSession()
        let server = makeServer(token: "tk_limited")
        let topic = server.topics[0]

        vm.sendTestNotification(in: server, topic: topic)
        try await waitUntil {
            if case .failed(let reason) = vm.topicTestStates[topic.id] {
                return reason.contains("400") && reason.contains("topic not allowed")
            }
            return false
        }
    }

    // MARK: - Security option editing (audit 3.3)

    func testRestrictionModesLoadFromYAML() throws {
        let src = tempPath("src")
        defer { try? FileManager.default.removeItem(atPath: src) }

        let yaml = """
        servers:
          - url: https://ntfy.example.com
            allowed_schemes:
              - https
              - myapp
            allowed_domains:
              - "*.trusted.org"
            topics:
              - name: alerts
          - url: https://second.example.com
            allowed_domains: []
            topics:
              - name: public
        """
        try yaml.write(toFile: src, atomically: true, encoding: .utf8)
        let store = ConfigStore()
        try store.load(from: src)

        let vm = SettingsViewModel(configStore: store)
        vm.loadFromConfig()

        XCTAssertEqual(vm.servers[0].schemesMode, .custom)
        XCTAssertEqual(vm.servers[0].schemesInput, "https, myapp")
        XCTAssertEqual(vm.servers[0].domainsMode, .custom)
        XCTAssertEqual(vm.servers[0].domainsInput, "*.trusted.org")
        XCTAssertEqual(vm.servers[1].schemesMode, .off)
        XCTAssertEqual(vm.servers[1].domainsMode, .denyAll)
    }

    func testRestrictionEditingWritesBackAllThreeModes() throws {
        let src = tempPath("src")
        let dst = tempPath("dst")
        defer { try? FileManager.default.removeItem(atPath: src); try? FileManager.default.removeItem(atPath: dst) }

        let yaml = """
        servers:
          - url: https://ntfy.example.com
            allowed_schemes:
              - https
              - myapp
            allowed_domains:
              - "*.trusted.org"
            topics:
              - name: alerts
        """
        try yaml.write(toFile: src, atomically: true, encoding: .utf8)
        let store = ConfigStore()
        try store.load(from: src)

        let vm = SettingsViewModel(configStore: store)
        vm.loadFromConfig()

        vm.servers[0].schemesInput = "https, Custom"        // edit the custom list (case folds)
        vm.servers[0].domainsMode = .off                    // drop the domain whitelist
        vm.addServer()                                      // new server → custom empty domain list
        vm.servers[1].url = "https://second.example.com"
        vm.addTopic(to: vm.servers[1].id)
        vm.servers[1].topics[0].name = "public"
        vm.servers[1].domainsMode = .custom
        vm.servers[1].domainsInput = "  "

        vm.save(to: dst)
        XCTAssertNil(vm.saveError, "save failed: \(vm.saveError ?? "")")

        try store.load(from: dst)
        let servers = store.config?.servers ?? []
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers[0].allowedSchemes, ["https", "custom"])
        XCTAssertNil(servers[0].allowedDomains)
        XCTAssertEqual(servers[1].allowedDomains, [])   // custom + empty input = deny-all
        XCTAssertNil(servers[1].allowedSchemes)
    }
}
