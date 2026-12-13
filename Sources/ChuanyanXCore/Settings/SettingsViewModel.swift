import Foundation
import Observation

struct EditableServer: Identifiable {
    let id: UUID
    var url: String
    var token: String
    var storeInKeychain: Bool
    var fetchMissed: Bool
    var topics: [EditableTopic]

    // Server-level click-URL security options (audit 3.3): mode + raw input are the
    // editing state, the YAML value is derived from them on save.
    var schemesMode: URLRestriction
    var schemesInput: String
    var domainsMode: URLRestriction
    var domainsInput: String

    var allowedSchemes: [String]? {
        switch schemesMode {
        case .off: return nil
        case .denyAll: return []
        case .custom: return parseRestrictionList(schemesInput)
        }
    }

    var allowedDomains: [String]? {
        switch domainsMode {
        case .off: return nil
        case .denyAll: return []
        case .custom: return parseRestrictionList(domainsInput)
        }
    }

    // Track original URL for Keychain cleanup on rename
    var originalUrl: String?

    init(id: UUID = UUID(), url: String = "", token: String = "", storeInKeychain: Bool = false, fetchMissed: Bool = false, topics: [EditableTopic] = [], allowedSchemes: [String]? = nil, allowedDomains: [String]? = nil, originalUrl: String? = nil) {
        self.id = id
        self.url = url
        self.token = token
        self.storeInKeychain = storeInKeychain
        self.fetchMissed = fetchMissed
        self.topics = topics
        self.schemesMode = URLRestriction(deriving: allowedSchemes)
        self.schemesInput = (allowedSchemes ?? []).joined(separator: ", ")
        self.domainsMode = URLRestriction(deriving: allowedDomains)
        self.domainsInput = (allowedDomains ?? []).joined(separator: ", ")
        self.originalUrl = originalUrl
    }
}

struct EditableTopic: Identifiable {
    let id: UUID
    var name: String
    var displayName: String?
    var fetchMissed: Bool?

    /// What the row and every other surface show: the note when it holds text, the id otherwise.
    var label: String {
        let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? name : trimmed
    }

    // Phase 2 fields (preserved during round-trip but not editable yet)
    var iconPath: String?
    var iconSymbol: String?
    var autoRunScript: String?
    var autoRunScriptArgs: [String]?
    var silent: Bool?
    var clickUrl: ClickUrlConfig?
    var actions: [NotificationAction]?

    init(id: UUID = UUID(), name: String = "", displayName: String? = nil, fetchMissed: Bool? = nil, iconPath: String? = nil, iconSymbol: String? = nil, autoRunScript: String? = nil, autoRunScriptArgs: [String]? = nil, silent: Bool? = nil, clickUrl: ClickUrlConfig? = nil, actions: [NotificationAction]? = nil) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.fetchMissed = fetchMissed
        self.iconPath = iconPath
        self.iconSymbol = iconSymbol
        self.autoRunScript = autoRunScript
        self.autoRunScriptArgs = autoRunScriptArgs
        self.silent = silent
        self.clickUrl = clickUrl
        self.actions = actions
    }
}

@MainActor
@Observable
final class SettingsViewModel {
    /// Live connection rows are read directly from the injected registry (audit B2); there
    /// is no 3-second copied snapshot anymore.
    let connections: ConnectionRegistry
    /// In-memory configuration source of truth (audit E3); saves go through it.
    let configStore: ConfigStore

    var servers: [EditableServer] = [] {
        didSet { hasUnsavedChanges = true }
    }
    var localServerPort: String = "" {
        didSet { hasUnsavedChanges = true }
    }
    var hasUnsavedChanges: Bool = false
    var saveError: String?

    /// 服务器显示名基线：key 为「服务器 URL\0主题 id」，值为拉到的显示名（nil 表示服务器也无显示名）。
    /// 保存时与当前编辑值对比，只对真正改动的主题写回服务器。
    private var displayNameBaseline: [String: String?] = [:]
    /// 从服务器拉取显示名失败时给用户一条非阻塞提示。
    var displayNameSyncError: String?

    private static func baselineKey(serverURL: String, topicName: String) -> String {
        "\(serverURL)\u{0}\(topicName)"
    }

    // MARK: - Connectivity tests (against the edited, possibly unsaved values)

    enum ServerTestState: Equatable {
        case testing
        case reachable(version: String?)
        case tokenRejected
        case failed(reason: String)
    }

    enum TopicTestState: Equatable {
        case sending
        case success
        case failed(reason: String)
    }

    var serverTestStates: [UUID: ServerTestState] = [:]
    var topicTestStates: [UUID: TopicTestState] = [:]

    /// Test seam: session used by the connectivity probes.
    var probeSession: URLSession = .shared

    func testConnection(for server: EditableServer) {
        guard serverTestStates[server.id] != .testing else { return }
        serverTestStates[server.id] = .testing
        let url = server.url
        let token = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = server.topics.first?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { [weak self] in
            guard let self else { return }
            let outcome = await ConnectivityTest.testConnection(
                serverURL: url,
                token: token.isEmpty ? nil : token,
                topic: topic?.isEmpty == false ? topic : nil,
                session: self.probeSession
            )
            switch outcome {
            case .serverReachable(let version):
                self.serverTestStates[server.id] = .reachable(version: version)
            case .tokenRejected:
                self.serverTestStates[server.id] = .tokenRejected
            case .unreachable(let reason):
                self.serverTestStates[server.id] = .failed(reason: reason)
            default:
                self.serverTestStates[server.id] = .failed(reason: L("意外的探测结果"))
            }
        }
    }

    func sendTestNotification(in server: EditableServer, topic: EditableTopic) {
        guard topicTestStates[topic.id] != .sending else { return }
        topicTestStates[topic.id] = .sending
        let url = server.url
        let name = topic.name
        let token = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { [weak self] in
            guard let self else { return }
            let outcome = await ConnectivityTest.sendTestNotification(
                serverURL: url,
                topic: name,
                token: token.isEmpty ? nil : token,
                session: self.probeSession
            )
            switch outcome {
            case .published:
                self.topicTestStates[topic.id] = .success
            case .writeRejected(let status):
                let hint = (status == 401 || status == 403) ? L("（无写入权限或令牌错误）") : ""
                self.topicTestStates[topic.id] = .failed(reason: LF("HTTP %1$d%2$@", status, hint))
            case .unreachable(let reason):
                self.topicTestStates[topic.id] = .failed(reason: reason)
            default:
                self.topicTestStates[topic.id] = .failed(reason: L("意外的发送结果"))
            }
        }
    }

    init(connections: ConnectionRegistry = .shared, configStore: ConfigStore = .shared) {
        self.connections = connections
        self.configStore = configStore
    }

    func loadFromConfig() {
        let config = configStore.config

        if let port = config?.localServerPort {
            localServerPort = String(port)
        } else {
            localServerPort = ""
        }

        servers = (config?.servers ?? []).map { server in
            // Check if token is stored in Keychain
            let keychainToken = try? KeychainHelper.getToken(forServer: server.url)
            let hasKeychainToken = keychainToken != nil
            let tokenValue = keychainToken ?? server.token ?? ""

            return EditableServer(
                url: server.url,
                token: tokenValue,
                storeInKeychain: hasKeychainToken,
                fetchMissed: server.fetchMissed ?? false,
                topics: server.topics.map { topic in
                    EditableTopic(
                        name: topic.name,
                        displayName: topic.displayName,
                        fetchMissed: topic.fetchMissed,
                        iconPath: topic.iconPath,
                        iconSymbol: topic.iconSymbol,
                        autoRunScript: topic.autoRunScript,
                        autoRunScriptArgs: topic.autoRunScriptArgs,
                        silent: topic.silent,
                        clickUrl: topic.clickUrl,
                        actions: topic.actions
                    )
                },
                allowedSchemes: server.allowedSchemes,
                allowedDomains: server.allowedDomains,
                originalUrl: server.url
            )
        }

        hasUnsavedChanges = false
        saveError = nil
        pullDisplayNamesFromServers()
    }

    /// 服务器是显示名的权威来源：异步拉取各服务器主题显示名并覆盖本地备注。
    /// 仅在没有未保存编辑时覆盖，避免打断用户正在输入的内容。
    private func pullDisplayNamesFromServers() {
        let targets = servers.map { (url: $0.url, token: $0.token) }
        guard !targets.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            for target in targets {
                let token = target.token.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { continue }
                let result = await TopicDisplayNameSync.fetchDisplayNames(
                    serverURL: target.url, token: token, session: self.probeSession)
                self.applyServerDisplayNames(result, serverURL: target.url)
            }
        }
    }

    /// 把拉到的服务器显示名写入编辑态与基线；401/403 等错误只给出轻提示，不覆盖本地值。
    private func applyServerDisplayNames(
        _ result: Result<[String: String], TopicDisplayNameSync.SyncResult>,
        serverURL: String
    ) {
        switch result {
        case .success(let names):
            guard let serverIndex = servers.firstIndex(where: { $0.url == serverURL }) else { return }
            // 用户正在编辑该服务器时跳过覆盖，但基线仍以服务器为准。
            let shouldOverwrite = !hasUnsavedChanges
            for topicIndex in servers[serverIndex].topics.indices {
                let topic = servers[serverIndex].topics[topicIndex]
                let key = Self.baselineKey(serverURL: serverURL, topicName: topic.name)
                let serverName = names[topic.name]
                displayNameBaseline[key] = serverName
                if shouldOverwrite {
                    servers[serverIndex].topics[topicIndex].displayName = serverName
                }
            }
            if shouldOverwrite { hasUnsavedChanges = false }
        case .failure(let reason):
            switch reason {
            case .unauthorized:
                displayNameSyncError = L("服务器显示名同步失败：令牌需要管理员权限")
            case .unreachable, .failed:
                displayNameSyncError = L("服务器显示名同步失败：无法连接服务器")
            case .synced:
                break
            }
        }
    }

    func save(to path: String? = nil) {
        saveError = nil

        // Validation
        for server in servers {
            if server.url.trimmingCharacters(in: .whitespaces).isEmpty {
                saveError = L("服务器地址不能为空")
                return
            }
            for topic in server.topics {
                if topic.name.trimmingCharacters(in: .whitespaces).isEmpty {
                    saveError = L("主题名称不能为空")
                    return
                }
                // Menu bar rows and notification titles have to stay readable.
                let note = topic.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if note.count > 64 {
                    saveError = LF("主题 %1$@ 的备注最长 64 个字符", topic.name)
                    return
                }
            }
            // Check for duplicate topic names within a server
            let topicNames = server.topics.map { $0.name }
            if Set(topicNames).count != topicNames.count {
                saveError = LF("服务器 %@ 中存在重复的主题名称", server.url)
                return
            }
        }

        // Parse port
        let port: UInt16?
        if localServerPort.trimmingCharacters(in: .whitespaces).isEmpty {
            port = nil
        } else if let p = UInt16(localServerPort) {
            port = p
        } else {
            saveError = L("端口号无效")
            return
        }

        // Build AppConfig
        let serverConfigs = servers.map { server in
            let topicConfigs = server.topics.map { topic in
                let note = topic.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return TopicConfig(
                    name: topic.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    displayName: note.isEmpty ? nil : note,
                    iconPath: topic.iconPath,
                    iconSymbol: topic.iconSymbol,
                    autoRunScript: topic.autoRunScript,
                    autoRunScriptArgs: topic.autoRunScriptArgs,
                    silent: topic.silent,
                    clickUrl: topic.clickUrl,
                    actions: topic.actions,
                    fetchMissed: topic.fetchMissed
                )
            }

            // If storing in Keychain, don't write token to YAML
            let yamlToken: String? = server.storeInKeychain ? nil : (server.token.isEmpty ? nil : server.token)

            return ServerConfig(
                url: server.url.trimmingCharacters(in: .whitespacesAndNewlines),
                token: yamlToken,
                topics: topicConfigs,
                allowedSchemes: server.allowedSchemes,
                allowedDomains: server.allowedDomains,
                fetchMissed: server.fetchMissed ? true : nil
            )
        }

        let appConfig = AppConfig(servers: serverConfigs, localServerPort: port)

        // Reject invalid configs before touching the Keychain or the config file.
        do {
            try ConfigValidator.validate(appConfig)
        } catch {
            saveError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            return
        }

        // Handle Keychain operations
        for server in servers {
            let token = server.token.trimmingCharacters(in: .whitespaces)

            if server.storeInKeychain && !token.isEmpty {
                try? KeychainHelper.saveToken(token, forServer: server.url)

                // If URL changed, clean up old Keychain entry
                if let oldUrl = server.originalUrl, oldUrl != server.url {
                    try? KeychainHelper.deleteToken(forServer: oldUrl)
                }
            } else if !server.storeInKeychain {
                // Remove from Keychain if user unchecked the option
                if let oldUrl = server.originalUrl {
                    try? KeychainHelper.deleteToken(forServer: oldUrl)
                }
                try? KeychainHelper.deleteToken(forServer: server.url)
            }
        }

        // Write through the store: memory updates immediately, the file is rewritten
        // atomically, and the store's change callback reconciles the running service.
        do {
            try configStore.save(appConfig, to: path)
            hasUnsavedChanges = false

            // Update originalUrl for all servers after successful save
            for i in servers.indices {
                servers[i].originalUrl = servers[i].url
            }
            // Reset unsaved flag (the assignment above triggers didSet)
            hasUnsavedChanges = false

            // 服务器是显示名的权威来源：把本地改动写回。配置已落盘后才提交，
            // 避免本地保存失败时把显示名推到服务器。
            pushDisplayNameChanges()
        } catch {
            saveError = LF("保存失败：%@", error.localizedDescription)
        }
    }

    /// 对比当前编辑值与拉取时的基线，仅对改动的主题 PATCH 显示名。
    private struct DisplayNameChange {
        let serverURL: String
        let token: String
        let topicName: String
        let displayName: String?
        let baselineKey: String
    }

    private func pushDisplayNameChanges() {
        var changes: [DisplayNameChange] = []
        for server in servers {
            let token = server.token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            for topic in server.topics {
                let key = Self.baselineKey(serverURL: server.url, topicName: topic.name)
                let current = topic.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalized = current?.isEmpty == true ? nil : current
                if displayNameBaseline[key] != normalized {
                    changes.append(DisplayNameChange(
                        serverURL: server.url, token: token, topicName: topic.name,
                        displayName: normalized, baselineKey: key))
                }
            }
        }
        guard !changes.isEmpty else { return }
        let session = probeSession
        Task { [weak self] in
            for change in changes {
                let result = await TopicDisplayNameSync.updateDisplayName(
                    serverURL: change.serverURL, token: change.token,
                    topicName: change.topicName, displayName: change.displayName,
                    session: session)
                guard result == .synced else { continue }
                await MainActor.run {
                    self?.displayNameBaseline[change.baselineKey] = change.displayName
                }
            }
        }
    }

    func cancel() {
        loadFromConfig()
    }

    // MARK: - Server CRUD

    func addServer() {
        let server = EditableServer(
            url: "https://",
            topics: [EditableTopic(name: "")]
        )
        servers.append(server)
    }

    func removeServer(_ server: EditableServer) {
        servers.removeAll { $0.id == server.id }
    }

    // MARK: - Topic CRUD

    func addTopic(to serverID: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        servers[index].topics.append(EditableTopic(name: ""))
    }

    func removeTopic(_ topicID: UUID, from serverID: UUID) {
        guard let serverIndex = servers.firstIndex(where: { $0.id == serverID }) else { return }
        servers[serverIndex].topics.removeAll { $0.id == topicID }
    }

    // MARK: - Binding helpers

    func serverBinding(for id: UUID) -> EditableServer? {
        servers.first { $0.id == id }
    }
}
