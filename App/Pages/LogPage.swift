import SwiftUI

/// tpws's live output, and the tunnel's own lines, like ZapretMac's Log page.
struct LogPage: View {
    @Environment(AppModel.self) private var model
    @State private var filter = ""
    @State private var errorsOnly = false
    @State private var source: Source = .tpws
    @State private var follow = true

    enum Source: Hashable { case tpws, tunnel }

    private var lines: [LogLine] {
        model.logLines.filter { line in
            (!errorsOnly || line.kind == .error)
                && (filter.isEmpty || line.text.localizedCaseInsensitiveContains(filter))
        }
    }

    private var tunnelLines: [String] {
        model.tunnelLog.filter { line in
            (!errorsOnly || line.localizedCaseInsensitiveContains("error")
                || line.localizedCaseInsensitiveContains("failed")
                || line.localizedCaseInsensitiveContains("cannot"))
                && (filter.isEmpty || line.localizedCaseInsensitiveContains(filter))
        }
    }

    private var visibleText: String {
        switch source {
        case .tpws: lines.map(\.text).joined(separator: "\n")
        case .tunnel: tunnelLines.joined(separator: "\n")
        }
    }

    var body: some View {
        Group {
            switch source {
            case .tpws:
                if lines.isEmpty {
                    ContentUnavailableView(model.isOn ? "Nothing yet" : "The bypass is off",
                                           systemImage: "text.alignleft",
                                           description: Text(model.isOn ? "tpws writes a line for every connection." : "Turn it on to see what tpws does."))
                } else {
                    ScrollViewReader { proxy in
                        List(lines) { line in
                            Text(line.text)
                                .font(.caption.monospaced())
                                .foregroundStyle(color(line.kind))
                                .textSelection(.enabled)
                                .listRowInsets(EdgeInsets(top: 6, leading: Space.lg, bottom: 6, trailing: Space.lg))
                                .id(line.id)
                        }
                        .listStyle(.plain)
                        .onChange(of: model.logLines.count) {
                            guard follow, let last = lines.last else { return }
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            case .tunnel:
                if tunnelLines.isEmpty {
                    ContentUnavailableView("Nothing yet", systemImage: "text.alignleft",
                                           description: Text("The tunnel writes a line when it starts, stops, or fails."))
                } else {
                    List(tunnelLines.indices, id: \.self) { i in
                        Text(tunnelLines[i])
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .listRowInsets(EdgeInsets(top: 6, leading: Space.lg, bottom: 6, trailing: Space.lg))
                    }
                    .listStyle(.plain)
                }
            }
        }
        .searchable(text: $filter, prompt: "Search the log")
        .navigationTitle("Log")
        .settingsButton()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Source", selection: $source) {
                    Text("tpws").tag(Source.tpws)
                    Text("Tunnel").tag(Source.tunnel)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Toggle("Follow New Lines", systemImage: "arrow.down.to.line", isOn: $follow)
                    Toggle("Errors Only", systemImage: "exclamationmark.triangle", isOn: $errorsOnly)
                    Button("Copy Command", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = (try? TunnelConfig.load())?.tpwsArguments.joined(separator: " ")
                    }
                    ShareLink(item: visibleText)
                    Button("Clear", systemImage: "trash", role: .destructive) {
                        if source == .tpws { model.clearLog() } else { model.clearTunnelLog() }
                    }
                }
            }
        }
        .onAppear { model.readLog() }
    }

    private func color(_ kind: LogLine.Kind) -> Color {
        switch kind {
        case .error: .red
        case .target: Palette.accentText
        case .connection: .primary
        case .info: .secondary
        }
    }
}
