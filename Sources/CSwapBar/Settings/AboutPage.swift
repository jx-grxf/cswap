import SwiftUI

struct AboutPage: View {
    private static let repository = URL(string: "https://github.com/jx-grxf/cswap")!

    private static let links: [(title: String, symbol: String, url: URL)] = [
        ("GitHub", "chevron.left.forwardslash.chevron.right", repository),
        ("Release Notes", "sparkles.rectangle.stack", repository.appendingPathComponent("releases")),
        ("Report a Problem", "exclamationmark.bubble", repository.appendingPathComponent("issues")),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.xxl) {
                hero
                SwitchingDiagram()
                acknowledgements
                Text("CSwap is an independent project, not affiliated with or endorsed by Anthropic. Claude and Claude Code are trademarks of Anthropic, PBC.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, Theme.Space.xxl)
            .padding(.top, Theme.Space.l)
            .padding(.bottom, Theme.Space.xxl)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    private var hero: some View {
        VStack(spacing: Theme.Space.m) {
            AppIcon(size: 112)
                .shadow(color: .black.opacity(0.22), radius: 14, y: 7)
            VStack(spacing: 3) {
                Text("CSwap").font(.system(size: 30, weight: .semibold))
                Text("Version \(AppVersion.number)" + (AppVersion.build.map { " (\($0))" } ?? ""))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text("Runs several Claude Code accounts next to each other and shows what is left of each limit.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
            HStack(spacing: Theme.Space.s) {
                ForEach(Self.links, id: \.title) { link in
                    Link(destination: link.url) { Label(link.title, systemImage: link.symbol) }
                        .actionStyle()
                }
            }
            .padding(.top, 2)
        }
    }

    private var acknowledgements: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Credits").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                credit("Johannes Grof", "Design and code, MIT License", Self.repository.appendingPathComponent("blob/main/LICENSE"), "License")
                Divider()
                credit("Sparkle", "Installs the updates, MIT License", URL(string: "https://sparkle-project.org")!, "Website")
                Divider()
                credit("LiteLLM", "Price list behind the cost estimates, MIT License", URL(string: "https://github.com/BerriAI/litellm")!, "Website")
            }
            .padding(.horizontal, 14)
            .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func credit(_ name: String, _ role: String, _ url: URL, _ label: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(role).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Link(label, destination: url)
                .accessibilityLabel("\(name): \(label)")
        }
        .padding(.vertical, 9)
    }
}

/// How switching works: two folders with a login each on one shared base.
private struct SwitchingDiagram: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("How switching works").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                HStack(spacing: Theme.Space.m) {
                    folder("main", "~/.claude")
                    folder("work", "~/.cswap/work")
                }
                HStack(spacing: Theme.Space.m) {
                    ForEach(0..<2, id: \.self) { _ in
                        Rectangle().fill(Theme.trackFill).frame(width: 2, height: 16).frame(maxWidth: .infinity)
                    }
                }
                Label("Settings, skills, plugins, memory and transcripts", systemImage: "square.stack.3d.up")
                    .labelStyle(TightLabelStyle())
                    .font(.callout)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius, style: .continuous))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Two accounts, each with its own folder and login, share settings, skills, plugins, memory and transcripts.")

            VStack(alignment: .leading, spacing: 10) {
                point("key", "Every account has its own folder and logs in once. CSwap never copies, renews or changes a login.")
                point("terminal", "To switch, Claude Code starts in another folder. Sessions that already run keep their account.")
                point("arrow.left.arrow.right", "/swap and Move end a session and continue the same conversation with the other account.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func folder(_ name: String, _ path: String) -> some View {
        VStack(spacing: 6) {
            AccountAvatar(name: name, isActive: name == "work", size: 30)
            VStack(spacing: 1) {
                Text(name).fontWeight(.semibold)
                Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Label("Own login", systemImage: "key.fill")
                .labelStyle(TightLabelStyle())
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.m)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
