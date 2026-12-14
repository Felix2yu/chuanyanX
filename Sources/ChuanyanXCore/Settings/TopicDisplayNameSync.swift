import Foundation

/// 主题显示名的服务器同步。服务器 `display_name` 是权威来源：进入设置页时拉取覆盖本地，
/// 保存本地修改后写回服务器。主题 id（name）是 URI 路径的一部分，只允许字母数字与 -_.，
/// 本文件只读写显示名，从不改动 id。
enum TopicDisplayNameSync {

    /// 单个主题的显示名：id 与可本地化的名字。
    struct TopicName: Equatable, Identifiable {
        let name: String
        let displayName: String?

        var id: String { name }
    }

    enum SyncResult: Error, Equatable {
        case synced
        case unauthorized
        case failed(status: Int)
        case unreachable
    }

    private static func baseURL(_ serverURL: String) -> String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// `GET /api/v1/topics` 拉取全部主题（需要管理员令牌），供设置页「获取主题」勾选订阅。
    /// 没有显示名的主题照常返回，`displayName` 为 nil 表示回退到 id。
    static func fetchTopics(
        serverURL: String,
        token: String,
        session: URLSession = .shared
    ) async -> Result<[TopicName], SyncResult> {
        let base = baseURL(serverURL)
        guard base.hasPrefix("http"), URL(string: "\(base)/api/v1/topics") != nil else {
            return .failure(.unreachable)
        }
        var request = URLRequest(url: URL(string: "\(base)/api/v1/topics")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .failure(.unreachable)
        }
        guard http.statusCode == 200 else {
            return .failure((http.statusCode == 401 || http.statusCode == 403)
                ? .unauthorized : .failed(status: http.statusCode))
        }
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = envelope["data"] as? [String: Any],
              let topics = payload["topics"] as? [[String: Any]] else {
            return .failure(.failed(status: http.statusCode))
        }
        var found: [TopicName] = []
        for topic in topics {
            guard let name = topic["name"] as? String else { continue }
            let raw = (topic["display_name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            found.append(TopicName(name: name, displayName: raw.isEmpty ? nil : raw))
        }
        return .success(found)
    }

    /// `GET /api/v1/topics` 拉取全部主题的显示名（需要管理员令牌）。
    /// 返回 `[主题 id: 显示名]`；显示名为空的主题不进字典，表示回退到 id。
    static func fetchDisplayNames(
        serverURL: String,
        token: String,
        session: URLSession = .shared
    ) async -> Result<[String: String], SyncResult> {
        switch await fetchTopics(serverURL: serverURL, token: token, session: session) {
        case .success(let topics):
            var names: [String: String] = [:]
            for topic in topics {
                guard let displayName = topic.displayName, !displayName.isEmpty else { continue }
                names[topic.name] = displayName
            }
            return .success(names)
        case .failure(let reason):
            return .failure(reason)
        }
    }

    /// `PATCH /api/v1/topics/{name}` 写回单个主题的显示名（需要管理员令牌）。
    /// 空字符串表示清空显示名、回退到 id，因此编码为 `""` 而非省略字段。
    @discardableResult
    static func updateDisplayName(
        serverURL: String,
        token: String,
        topicName: String,
        displayName: String?,
        session: URLSession = .shared
    ) async -> SyncResult {
        let base = baseURL(serverURL)
        let encodedName = topicName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? topicName
        guard let url = URL(string: "\(base)/api/v1/topics/\(encodedName)") else {
            return .unreachable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ["display_name": displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .unreachable
        }
        if http.statusCode == 401 || http.statusCode == 403 { return .unauthorized }
        if (200...299).contains(http.statusCode) { return .synced }
        return .failed(status: http.statusCode)
    }
}
