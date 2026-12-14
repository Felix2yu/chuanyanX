import Foundation

/// 传言 v1 的实时订阅：每个主题一条 SSE 连接
/// （`GET /api/v1/hub/topics/{topic}/events`）。
///
/// 与 `NtfyClient` 的差别只有线路：v1 的中枢端点按主题分连接，续传游标是服务端
/// 自增序号（`since`），而不是 ntfy 的时间戳/消息 id。回报给协调层的事件形状保持
/// 一致（connected / disconnected / message / actionEvent / catchUpBatch / failure），
/// 所以路由、落库、通知这些下游逻辑完全不用分叉。
actor ChuanyanHubClient: ServerClient {
    nonisolated let serverURL: String
    nonisolated let topics: [String]
    nonisolated private let fetchMissed: Bool
    nonisolated private let baseReconnectDelay: TimeInterval

    nonisolated let events: AsyncStream<NtfyClientEvent>
    private nonisolated let continuation: AsyncStream<NtfyClientEvent>.Continuation

    private let session: URLSession
    private var authToken: String?
    private var streams: [String: Task<Void, Never>] = [:]
    private var openTopics: Set<String> = []
    private var reconnectAttempts: [String: Int] = [:]
    private var didDisconnect = false

    /// 连接建立时的墙钟秒：比它旧的回放属于补收，走批量路径；更新的算实时消息。
    private var catchUpCutoff = 0
    private var catchUpBatch: [NtfyMessage] = []
    private var catchUpFlushTask: Task<Void, Never>?

    /// 一次补收交出的上限，与 `NtfyClient` 保持一致。
    static let maxCatchUpBatchSize = 500
    /// 补收帧之间的静默窗口：攒够一批或网段落空后再交给协调层。
    static let catchUpSettleNanoseconds: UInt64 = 300_000_000

    init(
        serverURL: String,
        topics: [String],
        authToken: String? = nil,
        fetchMissed: Bool = false,
        baseReconnectDelay: TimeInterval = 2.0,
        urlSessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.serverURL = serverURL
        self.topics = topics
        self.authToken = authToken
        self.fetchMissed = fetchMissed
        self.baseReconnectDelay = baseReconnectDelay

        var eventContinuation: AsyncStream<NtfyClientEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { eventContinuation = $0 }
        self.continuation = eventContinuation

        let config = urlSessionConfiguration ?? URLSessionConfiguration.default
        // 每条订阅都是长连接：请求超时只约束"两个数据包之间的静默"，服务端每 30s
        // 发一次 keepalive，所以 120s 足够；资源超时必须放开。
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = .infinity
        // 一个主题一条连接：HTTP/1.1 下默认的每主机 6 连接会卡住后面的主题，
        // HTTP/2 下这个上限不生效，取足够大值对两种都是安全的一侧。
        config.httpMaximumConnectionsPerHost = max(6, topics.count + 2)
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Commands

    func connect() {
        guard !didDisconnect else { return }
        catchUpCutoff = Int(Date().timeIntervalSince1970)
        for topic in topics where streams[topic] == nil {
            let topic = topic
            streams[topic] = Task { [weak self] in
                await self?.runStream(topic)
            }
        }
    }

    func disconnect() async {
        guard !didDisconnect else { return }
        didDisconnect = true
        catchUpFlushTask?.cancel()
        catchUpFlushTask = nil
        flushCatchUpBatch()
        for task in streams.values { task.cancel() }
        streams.removeAll()
        openTopics.removeAll()
        continuation.finish()
        session.invalidateAndCancel()
    }

    func updateAuthToken(_ token: String?) {
        guard token != authToken else { return }
        authToken = token
        // 令牌换了：现有连接用的是旧令牌，全部重开。
        for task in streams.values { task.cancel() }
        streams.removeAll()
    }

    // MARK: - One topic's SSE stream

    private func runStream(_ topic: String) async {
        while !didDisconnect && !Task.isCancelled {
            let cursor = fetchMissed ? (lastSeq(for: topic) ?? 0) : nil
            guard let url = eventsURL(topic: topic, since: cursor) else {
                publishFailure(NtfyClientError.invalidURL(serverURL))
                return
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            if let authToken {
                request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw HubError.notHTTP
                }
                guard http.statusCode == 200 else {
                    throw HubError.status(
                        http.statusCode,
                        retryAfter: http.value(forHTTPHeaderField: "Retry-After")
                    )
                }
                await ServerFlavorProbe.remember(.chuanyanV1, for: serverURL)
                reconnectAttempts[topic] = 0
                markOpen(topic)
                try await consume(bytes: bytes, topic: topic)
            } catch {
                if didDisconnect || Task.isCancelled { break }
                Log.error("传言订阅中断（\(topic)@\(serverURL)）：\(error.localizedDescription)")
            }

            if didDisconnect || Task.isCancelled { break }
            markClosed(topic)
            let delay = nextReconnectDelay(for: topic)
            Log.info("传言订阅将在 \(String(format: "%.1f", delay)) 秒后重连（\(topic)）")
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    /// SSE 帧解析：`event:` / `data:` / `id:` 累积到空行为一帧；`:` 开头是 keepalive。
    ///
    /// 这里不用 `AsyncBytes.lines`：它会**丢掉空行**（实测 `a\n\nb\n` 只交出 `a`、`b`），
    /// 而空行正是 SSE 的帧边界，丢了就永远切不出帧。改成按字节自己切行并保留空行；
    /// UTF-8 的多字节序列不会含 0x0A，所以按字节切再整行解码是安全的。
    private func consume(bytes: URLSession.AsyncBytes, topic: String) async throws {
        var eventName = ""
        var dataLines: [String] = []
        var pending: [UInt8] = []

        for try await byte in bytes {
            if Task.isCancelled { throw CancellationError() }
            guard byte == 0x0A else {
                pending.append(byte)
                continue
            }
            handleLine(
                decodeLine(&pending), eventName: &eventName, dataLines: &dataLines, topic: topic
            )
        }
        // 流被服务端正常关闭时，最后一行不满一帧的内容也要交出去。
        if !pending.isEmpty {
            handleLine(
                decodeLine(&pending), eventName: &eventName, dataLines: &dataLines, topic: topic
            )
        }
        flushCatchUpBatch()
    }

    /// 取走已缓冲的字节并解成一行（顺带去掉 CRLF 的 `\r`）。
    private func decodeLine(_ pending: inout [UInt8]) -> String {
        var line = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        if line.hasSuffix("\r") { line.removeLast() }
        return line
    }

    private func handleLine(
        _ line: String, eventName: inout String, dataLines: inout [String], topic: String
    ) {
        if line.isEmpty {
            handleFrame(event: eventName, data: dataLines.joined(separator: "\n"), topic: topic)
            eventName = ""
            dataLines.removeAll(keepingCapacity: true)
            return
        }
        if line.hasPrefix(":") { return }
        if line.hasPrefix("event:") {
            eventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
        }
    }

    private func handleFrame(event: String, data: String, topic: String) {
        guard !data.isEmpty else { return }
        // `open` 是握手帧，只有协议版本；其余未知事件直接忽略。
        guard event.isEmpty || event == "message" else { return }

        guard let encoded = data.data(using: .utf8),
              let view = try? JSONDecoder().decode(HubMessageView.self, from: encoded) else {
            Log.error("传言订阅：无法解析事件帧（\(topic)）")
            return
        }

        let message = view.asMessage(fallbackTopic: topic)
        if let seq = message.seq {
            rememberSeq(seq, for: topic)
        }
        guard message.event == "message" || message.isActionEvent else { return }

        if fetchMissed && message.time <= catchUpCutoff {
            appendCatchUp(message)
            return
        }
        flushCatchUpBatch()
        continuation.yield(message.isActionEvent ? .actionEvent(message) : .message(message))
    }

    // MARK: - Status

    private func markOpen(_ topic: String) {
        let wasEmpty = openTopics.isEmpty
        openTopics.insert(topic)
        if wasEmpty {
            Log.info("传言订阅已建立：\(serverURL)（\(topics.count) 个主题）")
            continuation.yield(.connected)
        }
    }

    private func markClosed(_ topic: String) {
        openTopics.remove(topic)
        if openTopics.isEmpty {
            continuation.yield(.disconnected)
        }
    }

    private func publishFailure(_ error: Error) {
        Log.error("传言订阅失败：\(error.localizedDescription)")
        continuation.yield(.failure(error as NSError))
        continuation.yield(.disconnected)
    }

    // MARK: - Catch-up batching

    private func appendCatchUp(_ message: NtfyMessage) {
        catchUpBatch.append(message)
        if catchUpBatch.count >= Self.maxCatchUpBatchSize {
            flushCatchUpBatch()
            return
        }
        // 回放可能是几千条也可能是三条：既不能一条一交，也不能一直攒着。
        catchUpFlushTask?.cancel()
        catchUpFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: ChuanyanHubClient.catchUpSettleNanoseconds)
            guard !Task.isCancelled else { return }
            await self?.flushCatchUpBatch()
        }
    }

    private func flushCatchUpBatch() {
        catchUpFlushTask?.cancel()
        catchUpFlushTask = nil
        guard !catchUpBatch.isEmpty else { return }
        let batch = catchUpBatch
        catchUpBatch.removeAll(keepingCapacity: true)
        continuation.yield(.catchUpBatch(batch))
    }

    // MARK: - Cursor / URL

    /// 续传游标只对这台服务器上的这个主题有效，并与 fetch_missed 的分组绑定。
    private func seqKey(_ topic: String) -> String {
        "chuanyanSeq-\(serverURL)-\(topic)-\(fetchMissed ? 1 : 0)"
    }

    private func lastSeq(for topic: String) -> Int64? {
        guard let number = UserDefaults.standard.object(forKey: seqKey(topic)) as? NSNumber else {
            return nil
        }
        return number.int64Value
    }

    private func rememberSeq(_ seq: Int64, for topic: String) {
        UserDefaults.standard.set(NSNumber(value: seq), forKey: seqKey(topic))
    }

    private func eventsURL(topic: String, since: Int64?) -> URL? {
        guard var components = URLComponents(string: serverURL) else { return nil }
        let encoded = topic.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? topic
        components.path = "/api/v1/hub/topics/\(encoded)/events"
        if let since {
            components.queryItems = [URLQueryItem(name: "since", value: String(since))]
        }
        guard let url = components.url, url.scheme != nil, url.host != nil else { return nil }
        return url
    }

    private func nextReconnectDelay(for topic: String) -> TimeInterval {
        let attempt = reconnectAttempts[topic] ?? 0
        reconnectAttempts[topic] = attempt + 1
        let base = min(baseReconnectDelay * pow(2.0, Double(attempt)), 300)
        return base + base * Double.random(in: -0.1...0.1)
    }
}

/// `GET /api/v1/hub/topics/{topic}/events` 的事件载荷。
/// 字段与 ntfy 线格式基本重合（传言刻意保留），因此可以直接复用到既有管线。
struct HubMessageView: Decodable {
    let id: String
    let seq: Int64?
    /// `/messages` 列表用的是 `cursor`（同一台服务器上的序号），SSE 帧用 `seq`。
    let cursor: Int64?
    let sequenceID: String?
    let time: Int
    let topic: String?
    let event: String?
    let title: String?
    let message: String?
    let priority: Int?
    let tags: [String]?
    let click: String?
    let icon: String?
    let actions: [NtfyMessage.NtfyAction]?
    let attachment: NtfyMessage.NtfyAttachment?
    let contentType: String?
    /// 服务端权威状态：补收时用它对齐本地已读，控制事件不会在历史里重放。
    let read: Bool?
    let pinned: Bool?
    let archived: Bool?
    let state: String?

    enum CodingKeys: String, CodingKey {
        case id, seq, cursor, time, topic, event, title, message, priority, tags, click, icon
        case actions, attachment, read, pinned, archived, state
        case sequenceID = "sequence_id"
        case contentType = "content_type"
    }

    func asMessage(fallbackTopic: String) -> NtfyMessage {
        NtfyMessage(
            id: id,
            time: time,
            event: event ?? "message",
            topic: topic ?? fallbackTopic,
            message: message,
            title: title,
            priority: priority,
            tags: tags,
            click: click,
            actions: actions,
            attachment: attachment,
            contentType: contentType,
            sequenceId: sequenceID,
            seq: seq ?? cursor,
            read: read,
            pinned: pinned,
            archived: archived,
            state: state
        )
    }
}

/// 传输层自己产生的失败；HTTP 拒绝带状态码，方便日志分辨 401 / 501。
enum HubError: Error, LocalizedError {
    case notHTTP
    case status(Int, retryAfter: String?)

    var errorDescription: String? {
        switch self {
        case .notHTTP:
            return L10n.text("服务器没有返回 HTTP 响应")
        case .status(let code, let retryAfter):
            if let retryAfter {
                return L10n.format("服务器返回 %1$d（稍后重试：%@）", code, retryAfter)
            }
            return L10n.format("服务器返回 %d", code)
        }
    }
}
