import Foundation

/// Live probes for the Settings form, run against the *edited* (possibly
/// unsaved) server entry so a URL and token can be verified before saving.
///
/// 传言没有免鉴权的自述端点：SPA 回退会把任意 GET（含 `GET /json`）都答成
/// 200 HTML，因此"能拿到响应"并不能说明对方是传言。真实的判据是管理 API
/// `GET /api/v1/auth/me`：
/// - 令牌有效 → `{"data":{"authenticated":true,"is_admin":…,"permissions":[…],"topic_patterns":[…]}}`
/// - 令牌无效或缺少 → `{"error":{"code":"unauthorized","message":…}}`
/// - 不是传言 → 404/501 或别的 JSON/HTML 形状
/// 只有同时命中"接口形状 + 令牌被接受"才算测通。
enum ConnectivityTest {

    /// `GET /api/v1/auth/me` 返回的调用者身份。
    struct Identity: Equatable {
        var name: String
        var isAdmin: Bool
        var permissions: [String]
        var topicPatterns: [String]

        /// 令牌是否带投递权限；只有 subscribe 的令牌发不出消息。
        var canPublish: Bool { permissions.contains("publish") }

        init(name: String, isAdmin: Bool, permissions: [String], topicPatterns: [String]) {
            self.name = name
            self.isAdmin = isAdmin
            self.permissions = permissions
            self.topicPatterns = topicPatterns
        }

        /// 严格按传言 `handleMe` 的形状解析；形状不符说明对方不是传言。
        init?(payload: Any?) {
            guard let envelope = payload as? [String: Any],
                  let data = envelope["data"] as? [String: Any],
                  data["authenticated"] as? Bool == true,
                  let permissions = data["permissions"] as? [String],
                  let topicPatterns = data["topic_patterns"] as? [String] else {
                return nil
            }
            self.name = (data["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.isAdmin = data["is_admin"] as? Bool ?? false
            self.permissions = permissions
            self.topicPatterns = topicPatterns
        }
    }

    enum ServerCheck: Equatable {
        /// 地址确认是传言服务器，令牌也被接受。
        case verified(Identity)
        /// 地址确认是传言服务器，令牌被拒绝（错误或已撤销）。
        case tokenRejected
        /// 地址确认是传言服务器，但没填令牌——传言投递必须带令牌。
        case missingToken
        /// 地址不是传言服务器，或路径没指向它的根。
        case notChuanyan(reason: String)
        /// 连不上：网络、TLS、超时。
        case unreachable(reason: String)
    }

    enum PublishCheck: Equatable {
        case published
        case rejected(status: Int, detail: String?)
        case unreachable(reason: String)
    }

    /// 探测服务器与令牌：两条都要过才叫"连接正常"。
    static func checkServer(
        serverURL: String,
        token: String?,
        session: URLSession = .shared
    ) async -> ServerCheck {
        guard let base = normalizedBase(serverURL),
              let url = URL(string: "\(base)/api/v1/auth/me") else {
            return .unreachable(reason: L10n.text("地址无效（需 http/https）"))
        }
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .unreachable(reason: L10n.text("无法连接服务器"))
        }
        let payload = try? JSONSerialization.jsonObject(with: data)

        switch http.statusCode {
        case 200:
            guard let identity = Identity(payload: payload) else {
                return .notChuanyan(reason: L10n.text("返回的是网页或其他接口"))
            }
            return .verified(identity)
        case 401, 403:
            // 传言自己回的 401 带 `error.code`；别的服务多半是 HTML 或纯文本。
            guard isChuanyanError(payload) else {
                return .notChuanyan(reason: L10n.format("HTTP %d，且没有传言的错误格式", http.statusCode))
            }
            return trimmedToken.isEmpty ? .missingToken : .tokenRejected
        case 404, 405, 410, 501:
            return .notChuanyan(reason: L10n.format("该地址没有传言的接口（HTTP %d）", http.statusCode))
        default:
            return .notChuanyan(reason: L10n.format("HTTP %d", http.statusCode))
        }
    }

    /// Publishes one test message through 传言's JSON ingress (`POST /`) so the
    /// write permission, the topic scope and the whole banner pipeline can be
    /// checked end to end. 传言的 `POST /<topic>` 是附件上传入口（要求
    /// filename 参数），纯文本投递必须走 JSON。
    static func sendTestNotification(
        serverURL: String,
        topic: String,
        token: String?,
        session: URLSession = .shared
    ) async -> PublishCheck {
        guard let base = normalizedBase(serverURL),
              let url = URL(string: "\(base)/") else {
            return .unreachable(reason: L10n.text("地址无效"))
        }
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: String] = [
            "topic": trimmedTopic,
            "title": "测试消息",
            "message": "来自传言设置页的测试消息 \(formatter.string(from: Date()))",
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .unreachable(reason: L10n.text("无法连接服务器"))
        }
        guard (200...299).contains(http.statusCode) else {
            return .rejected(status: http.statusCode, detail: errorText(in: data))
        }
        return .published
    }

    // MARK: - Helpers

    /// 去掉尾部斜杠并校验 scheme，避免拼出 `https://host//api/...`。
    private static func normalizedBase(_ serverURL: String) -> String? {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard base.hasPrefix("http"), URL(string: base) != nil else { return nil }
        return base
    }

    /// 认出传言 `writeError` 的 `{"error":{"code":…,"message":…}}` 形状。
    private static func isChuanyanError(_ payload: Any?) -> Bool {
        guard let envelope = payload as? [String: Any],
              let error = envelope["error"] as? [String: Any],
              let code = error["code"] as? String,
              code == "unauthorized" || code == "forbidden" || code == "not_supported",
              let message = error["message"] as? String, !message.isEmpty else {
            return false
        }
        return true
    }

    /// 取服务端错误文案：管理 API 是 `error.message`，投递入口是 `error` 字符串。
    private static func errorText(in data: Data) -> String? {
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let nested = payload["error"] as? [String: Any], let message = nested["message"] as? String {
            return message
        }
        if let flat = payload["error"] as? String {
            return flat
        }
        return nil
    }
}
