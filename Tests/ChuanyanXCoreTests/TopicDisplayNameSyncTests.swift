import XCTest
@testable import ChuanyanXCore

/// 可编程的 topics API mock：GET 返回显示名，PATCH 记录请求体与令牌。
private final class TopicsMockProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _getStatus: Int = 200
    nonisolated(unsafe) private static var _topicsJSON: String = "{}"
    nonisolated(unsafe) private static var _patches: [(path: String, body: String, token: String?)] = []

    static func configure(getStatus: Int = 200, topicsJSON: String = "{}") {
        lock.lock()
        _getStatus = getStatus; _topicsJSON = topicsJSON; _patches = []
        lock.unlock()
    }
    static var patches: [(path: String, body: String, token: String?)] {
        lock.lock(); defer { lock.unlock() }; return _patches
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? ""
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
        TopicsMockProtocol.lock.lock()
        TopicsMockProtocol._patches.append((
            path: path,
            body: String(data: bodyData, encoding: .utf8) ?? "",
            token: request.value(forHTTPHeaderField: "Authorization")
        ))
        let status = TopicsMockProtocol._getStatus
        let body = TopicsMockProtocol._topicsJSON
        TopicsMockProtocol.lock.unlock()

        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = (method == "GET" ? Data(body.utf8) : Data())
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func topicsSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TopicsMockProtocol.self]
    return URLSession(configuration: config)
}

@MainActor
final class TopicDisplayNameSyncTests: XCTestCase {

    func testFetchParsesServerDisplayNames() async {
        TopicsMockProtocol.configure(topicsJSON: #"{"data":{"topics":[{"name":"alpha","display_name":"告警"},{"name":"beta","display_name":""}]}}"#)
        let result = await TopicDisplayNameSync.fetchDisplayNames(
            serverURL: "https://srv.test", token: "tk_admin", session: topicsSession())
        guard case .success(let names) = result else {
            return XCTFail("拉取应成功，实际 \(result)")
        }
        XCTAssertEqual(names, ["alpha": "告警"])
    }

    func testFetchReportsUnauthorized() async {
        TopicsMockProtocol.configure(getStatus: 403)
        let result = await TopicDisplayNameSync.fetchDisplayNames(
            serverURL: "https://srv.test", token: "tk_bad", session: topicsSession())
        XCTAssertEqual(result, .failure(.unauthorized))
    }

    func testUpdateSendsDisplayNameAndBearerToken() async {
        TopicsMockProtocol.configure()
        let result = await TopicDisplayNameSync.updateDisplayName(
            serverURL: "https://srv.test", token: "tk_admin",
            topicName: "alpha", displayName: "新告警", session: topicsSession())
        XCTAssertEqual(result, .synced)
        let patches = TopicsMockProtocol.patches
        XCTAssertEqual(patches.count, 1)
        XCTAssertEqual(patches[0].path, "/api/v1/topics/alpha")
        XCTAssertEqual(patches[0].token, "Bearer tk_admin")
        XCTAssertTrue(patches[0].body.contains("新告警"))
    }

    func testUpdateClearsDisplayNameWithEmptyString() async {
        TopicsMockProtocol.configure()
        _ = await TopicDisplayNameSync.updateDisplayName(
            serverURL: "https://srv.test", token: "tk_admin",
            topicName: "alpha", displayName: nil, session: topicsSession())
        XCTAssertTrue(TopicsMockProtocol.patches[0].body.contains(#""display_name":"""#))
    }
}
