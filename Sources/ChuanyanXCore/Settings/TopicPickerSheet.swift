import SwiftUI

/// 「获取主题…」弹窗：用当前填写的地址与令牌读服务器上的主题列表，勾选后一次性加进订阅。
/// 服务器能列出主题，设置里就不该逼着用户手抄主题 id；手填入口仍然保留。
struct TopicPickerSheet: View {
    let viewModel: SettingsViewModel
    let server: EditableServer

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []

    private var state: SettingsViewModel.TopicFetchState? {
        viewModel.topicFetchStates[server.id]
    }

    private var existingNames: Set<String> {
        Set(server.topics.map(\.name))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 460, height: 420)
        .task {
            // 每次打开都重新读：地址或令牌可能刚改过，旧列表不该留在弹窗里。
            viewModel.fetchTopics(for: server)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L("获取主题"))
                .font(.headline)
            Text(server.url)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading, .none:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("正在从服务器读取主题…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let reason):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Button(L("重试")) { viewModel.fetchTopics(for: server) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loaded(let topics):
            if topics.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .foregroundStyle(.secondary)
                    Text(L("服务器上还没有主题"))
                    Text(L("可以直接点「添加主题」手动填写主题 id"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(topics) { topic in
                            row(topic)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func row(_ topic: TopicDisplayNameSync.TopicName) -> some View {
        let alreadyAdded = existingNames.contains(topic.name)
        let bound = Binding(
            get: { selection.contains(topic.name) },
            set: { isOn in
                if isOn { selection.insert(topic.name) } else { selection.remove(topic.name) }
            }
        )
        return Toggle(isOn: bound) {
            HStack(spacing: 6) {
                Text(topic.name)
                    .font(.system(.body, design: .monospaced))
                if let note = topic.displayName, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if alreadyAdded {
                    Text(L("已添加"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(alreadyAdded)
        .padding(.vertical, 2)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if case .loaded(let topics) = state {
                let selectable = topics.map(\.name).filter { !existingNames.contains($0) }
                Button(L("全选")) { selection = Set(selectable) }
                    .buttonStyle(.borderless)
                    .disabled(selectable.isEmpty)
            }
            Spacer()
            Button(L("取消")) { dismiss() }
                .keyboardShortcut(.escape, modifiers: [])
            Button(LF("添加 %d 个主题", selection.count)) {
                viewModel.addTopics(named: selection, to: server.id)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selection.isEmpty)
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
    }
}
