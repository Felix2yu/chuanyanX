import SwiftUI
import ChuanyanXCore

/// Contents of the About window scene, replacing the hand-built AppKit panel.
struct AboutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("传言")
                .font(.system(size: 18, weight: .bold))

            Text(LF("版本 %@", AppConstants.effectiveVersion))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            bodyContent
                .padding(.top, 10)

            Spacer(minLength: 0)

            Text(L("基于 MIT 许可证开源"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        // Tall enough for the subtitle, the author block and a two-to-three line credit that
        // names the upstream author, the ntfyx author and the author of the wire format the
        // protocol's v1 is compatible with.
        .frame(width: 380, height: 240)
        .textSelection(.enabled)
        // The scene's own `Window(_:)` title is fixed when the app launches, so this view-level
        // title is what lets 设置 → 界面语言 repaint the title bar immediately.
        .navigationTitle(L("关于传言"))
    }

    /// Paragraphs are separate `Text` values on purpose: one markdown-parsed string runs the
    /// blank lines together, because SwiftUI does not render the paragraph runs that
    /// `AttributedString(markdown:)` stores instead of literal newlines.
    private var bodyContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(inline(L("基于传言协议的原生 macOS 客户端")))

            VStack(alignment: .leading, spacing: 1) {
                Text(inline(LF("作者：%@", "[Felix2yu](https://github.com/Felix2yu)")))
                Text(inline("[chuanyanX on GitHub](https://github.com/Felix2yu/chuanyanX)"))
            }

            Text(
                inline(
                    LF(
                        "致谢：%@（上游项目原作者）、%@（ntfyx 作者）、%@（ntfy 作者；传言协议 v1 线格式与其一致）",
                        "[Laurent FRANCOISE](https://laurentftech.github.io)",
                        "[Felix2yu](https://github.com/Felix2yu)",
                        "[Philipp C. Heckel](https://github.com/binwiederhier)"
                    )
                )
            )
        }
        .font(.system(size: 12))
    }

    /// Inline-only parsing keeps links and drops the paragraph intent that `Text` ignores.
    private func inline(_ markdown: String) -> AttributedString {
        (try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(markdown)
    }
}
