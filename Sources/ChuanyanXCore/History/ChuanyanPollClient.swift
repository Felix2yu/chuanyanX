import Foundation

/// 传言 v1 的历史同步：`GET /api/v1/hub/topics/{topic}/messages?after=<seq>&limit=N`
/// —— 按服务端序号升序、`seq > after`、单页上限 1000。
///
/// 游标是服务端序号（不是 ntfy 的时间戳/消息 id），用 `seq:<n>` 的字符串存进既有的
/// synced-info 列，因此不必改库结构；老游标（消息 id、`all`、时间戳）一律从 0 开始，
/// 本地按消息 id 幂等去重，不会产生重复行。
enum ChuanyanPollClient {

    /// 单页条数：服务端上限 1000，取一半留出重放余量。
    static let defaultPageLimit = 500

    struct Page: Decodable {
        struct Payload: Decodable {
            let messages: [HubMessageView]
            let next: Int64?
        }

        let data: Payload
    }

    static func poll(
        serverURL: String,
        topic: String,
        since: String,
        authToken: String?,
        session: URLSession = .shared,
        pageLimit: Int = defaultPageLimit,
        onEvents: @escaping @Sendable ([NtfyMessage]) async throws -> Void
    ) async throws -> NtfyPollClient.PollResult {
        var cursor = startSeq(from: since)
        var result = NtfyPollClient.PollResult()

        while true {
            let pageCursor = cursor
            let page = try await fetchPage(
                serverURL: serverURL, topic: topic, after: pageCursor,
                limit: pageLimit, authToken: authToken, session: session
            )
            guard !page.isEmpty else { break }

            var messages: [NtfyMessage] = []
            messages.reserveCapacity(page.count)
            for view in page {
                let message = view.asMessage(fallbackTopic: topic)
                messages.append(message)
                result.messageCount += 1
                if message.time >= (result.newestEvent?.time ?? .min) {
                    result.newestEvent = message
                }
                if let seq = message.seq {
                    cursor = max(cursor, seq)
                }
            }
            for chunk in messages.chunked(into: NtfyPollClient.eventBatchSize) {
                try await onEvents(chunk)
            }

            // 服务端没给序号时游标无法前进，再查一页只会拿到同一批行。
            if cursor == pageCursor { break }
            if page.count < pageLimit { break }
        }

        if result.messageCount > 0 {
            result.nextCursor = "seq:\(cursor)"
        }
        return result
    }

    private static func fetchPage(
        serverURL: String,
        topic: String,
        after: Int64,
        limit: Int,
        authToken: String?,
        session: URLSession
    ) async throws -> [HubMessageView] {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encoded = topic.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? topic
        guard var components = URLComponents(string: base + "/api/v1/hub/topics/\(encoded)/messages") else {
            throw NtfyPollClient.PollError.network(URLError(.badURL))
        }
        components.queryItems = [
            URLQueryItem(name: "after", value: String(after)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components.url else {
            throw NtfyPollClient.PollError.network(URLError(.badURL))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw NtfyPollClient.PollError.network(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw NtfyPollClient.PollError.network(URLError(.badServerResponse))
        }
        guard http.statusCode == 200 else {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                .map { HTTPRetryAfter.delay(forHeaderValue: $0) }
            throw NtfyPollClient.PollError.http(status: http.statusCode, retryAfter: retryAfter)
        }

        do {
            return try JSONDecoder().decode(Page.self, from: data).data.messages
        } catch {
            Log.error("传言历史同步：无法解析消息页（\(topic)）：\(error)")
            throw NtfyPollClient.PollError.network(URLError(.cannotParseResponse))
        }
    }

    /// `all`/旧消息 id/时间戳都从 0 开始重放；只有 `seq:<n>` 是本协议的续传游标。
    private static func startSeq(from since: String) -> Int64 {
        guard since.hasPrefix("seq:") else { return 0 }
        return Int64(since.dropFirst(4)) ?? 0
    }
}

extension Array {
    /// 按大小切块，交给批量落库的接口。
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
