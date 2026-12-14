import Foundation

/// 一个服务器订阅的两种线协议。
///
/// 传言 v1 的订阅/历史在 `/api/v1/hub/...`（SSE + JSON），并且按主题分连接；
/// 老 ntfy 兼容服务器用 `/{topics}/json`（NDJSON）。客户端两条都实现，按服务器
/// 实际能力选择，配置里不必让用户手写协议类型。
enum ServerFlavor: String, Sendable, Equatable {
    /// 传言 v1：`GET /api/v1/hub/topics/{topic}/events` 等。
    case chuanyanV1
    /// ntfy 线格式（含传言的 ntfy 兼容层）：`GET /{topics}/json`。
    case ntfy
}

/// 每个服务器属于哪种线协议。
///
/// 判据是管理 API `GET /api/v1/auth/me` 的形状：200 且带 `data.authenticated`
/// 说明是传言；401/403 带 `error.code` 信封也说明是传言（只是令牌不对）。
/// 其他情况（404、HTML、别的 JSON 形状）按 ntfy 处理，保持老服务器零改动。
enum ServerFlavorProbe {

    /// 判定结果按服务器地址缓存：这问的是"这台服务器是什么"，与令牌无关。
    private actor Cache {
        private var flavors: [String: ServerFlavor] = [:]
        private var failedAt: [String: Date] = [:]

        func flavor(for key: String) -> ServerFlavor? { flavors[key] }
        func remember(_ flavor: ServerFlavor, for key: String) {
            flavors[key] = flavor
            failedAt[key] = nil
        }

        func markFailed(_ key: String, at date: Date) { failedAt[key] = date }

        /// 冷却窗口内不再重探，免得每条消息动作都先卡一次超时。
        func isCoolingDown(_ key: String, now: Date, window: TimeInterval) -> Bool {
            guard let failed = failedAt[key] else { return false }
            return now.timeIntervalSince(failed) < window
        }
    }

    private static let cache = Cache()

    /// 探测失败后按 ntfy 处理的冷却窗口。离线路由每条消息动作都等 10 秒是没法接受的，
    /// 但也不能永久写死：服务器恢复后要能自己重新判定。
    static let failureCooldown: TimeInterval = 60

    /// 一次探测的总时长上限。`timeoutIntervalForRequest` 只管到“已经连上之后”的静默，
    /// DNS 解析卡住时它不生效——这里只是问一句“是不是传言”，不该拖住整条连接流程。
    static let probeTimeout: TimeInterval = 6

    /// 已判定过的结果；nil 表示还没问过（或上次是网络失败）。
    static func cachedFlavor(serverURL: String) async -> ServerFlavor? {
        await cache.flavor(for: normalize(serverURL))
    }

    /// 记住一次外部判定（例如传输层已经连上并确认过协议）。
    static func remember(_ flavor: ServerFlavor, for serverURL: String) async {
        await cache.remember(flavor, for: normalize(serverURL))
    }

    /// 缓存优先；没缓存时问一次服务器。网络失败不写判定，但会进入冷却窗口。
    static func flavor(
        serverURL: String,
        token: String?,
        session: URLSession = .shared
    ) async -> ServerFlavor {
        if let cached = await cachedFlavor(serverURL: serverURL) { return cached }

        let key = normalize(serverURL)
        if await cache.isCoolingDown(key, now: Date(), window: failureCooldown) {
            // 刚问过且没问出来：先按 ntfy 处理，别让每条动作再等一次超时。
            return .ntfy
        }
        guard let detected = await detect(serverURL: serverURL, token: token, session: session) else {
            // 连不上就按 ntfy 处理：老服务器保持原路径，传言服务器连不上时两条路都不通。
            await cache.markFailed(key, at: Date())
            return .ntfy
        }
        await cache.remember(detected, for: serverURL)
        return detected
    }

    /// 真正发一次探测；nil 表示"问不出来"（网络失败），调用方不要缓存。
    static func detect(
        serverURL: String,
        token: String?,
        session: URLSession = .shared,
        timeout: TimeInterval = probeTimeout
    ) async -> ServerFlavor? {
        guard let base = normalize(serverURL).nilIfEmpty,
              let url = URL(string: "\(base)/api/v1/auth/me") else {
            return .ntfy
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        }

        guard let answer = await firstResponse(for: request, session: session, timeout: timeout),
              let http = answer.response as? HTTPURLResponse else {
            return nil
        }
        let data = answer.data
        let payload = try? JSONSerialization.jsonObject(with: data)

        switch http.statusCode {
        case 200:
            guard let envelope = payload as? [String: Any],
                  let body = envelope["data"] as? [String: Any],
                  body["authenticated"] as? Bool == true,
                  body["permissions"] is [String] else {
                return .ntfy
            }
            return .chuanyanV1
        case 401, 403:
            return isChuanyanError(payload) ? .chuanyanV1 : .ntfy
        default:
            return .ntfy
        }
    }

    /// 探测请求带整体超时：谁先回来算谁（`nil` = 超时或失败）。
    private static func firstResponse(
        for request: URLRequest,
        session: URLSession,
        timeout: TimeInterval
    ) async -> (data: Data, response: URLResponse)? {
        await withTaskGroup(of: (Data, URLResponse)?.self) { group in
            group.addTask { try? await session.data(for: request) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 传入的 `https://host/` 与 `https://host` 必须判成同一台服务器。
    private static func normalize(_ serverURL: String) -> String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// 传言 `writeError` 的 `{"error":{"code":…,"message":…}}` 信封。
    private static func isChuanyanError(_ payload: Any?) -> Bool {
        guard let envelope = payload as? [String: Any],
              let error = envelope["error"] as? [String: Any],
              let code = error["code"] as? String,
              let message = error["message"] as? String, !message.isEmpty else {
            return false
        }
        return ["unauthorized", "forbidden", "not_supported"].contains(code)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
