import SwiftUI

/// One built-in strategy in full: what it changes, what iOS cannot reproduce,
/// its flags, and the actions that were previously hidden in a context menu.
struct StrategyDetailPage: View {
    @Environment(AppModel.self) private var model
    let preset: Preset

    @State private var showFinder = false
    @State private var draft: StrategyDraft?

    private var isActive: Bool { model.selection == .preset(preset.id) }

    private var useTitle: LocalizedStringKey { isActive ? "In use" : "Use this strategy" }
    private var useSymbol: String { isActive ? "checkmark.circle.fill" : "checkmark.circle" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                header
                whatItDoes
                infoCard("What changed on iOS") {
                    Text(preset.compatibilityText)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if preset.originFile != nil || preset.originalCommand != nil { sourceCard }
                flags
                udpCard
                actions
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.xxl)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(preset.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showFinder) { FinderSheet() }
        .sheet(item: $draft) { StrategyEditor(draft: $0) }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: Space.lg) {
            Image(systemName: preset.symbol)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Palette.onAccent)
                .frame(width: 88, height: 88)
                .background(Palette.heroFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
                .accessibilityHidden(true)
            VStack(spacing: Space.sm) {
                Text(preset.name)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                HStack(spacing: Space.sm) {
                    FamilyBadge(text: preset.family.badge)
                    if isActive {
                        Label("In use", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.accentText)
                    }
                }
                Text(preset.blurb)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if !preset.techniques.isEmpty {
                    FlowLayout(spacing: 8) {
                        ForEach(preset.techniques, id: \.self) { technique in
                            TechniqueChip(title: technique.title, symbol: technique.symbol)
                        }
                    }
                    .padding(.top, Space.xs)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Body

    private var whatItDoes: some View {
        infoCard("What it does") {
            if preset.techniques.isEmpty {
                Text(preset.blurb)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: Space.md) {
                    ForEach(preset.techniques, id: \.self) { technique in
                        HStack(alignment: .top, spacing: Space.md) {
                            Image(systemName: technique.symbol)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Palette.accentText)
                                .frame(width: 22)
                            Text(technique.explanation)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private var sourceCard: some View {
        infoCard("Source") {
            VStack(alignment: .leading, spacing: Space.md) {
                if let file = preset.originFile {
                    LabeledContent("Original file") {
                        Text(file)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    }
                }
                if let command = preset.originalCommand {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Original command")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(command)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var flags: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Text("Flags")
                .font(.headline)
            FlagsBlock(title: "General list", flags: preset.commandLine)
            if preset.hasGoogleVariant {
                FlagsBlock(title: "YouTube and Google list", flags: preset.googleCommandLine ?? "")
                Text("YouTube and Google use the second profile; every other site uses the general flags.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var udpBadges: [UDPBadge] {
        guard model.udpMode == .fake else { return [] }
        var badges: [UDPBadge] = []
        if preset.udp.quicFake {
            badges.append(UDPBadge(title: String(localized: "QUIC fake"), symbol: "bolt.horizontal.circle"))
        }
        if preset.udp.discordVoice && model.discordVoice {
            badges.append(UDPBadge(title: String(localized: "Discord voice"), symbol: "waveform"))
        }
        if model.gameFilter {
            badges.append(UDPBadge(title: String(localized: "Game filter"), symbol: "gamecontroller"))
        }
        if preset.udp.quicPadding || model.quicPadding {
            badges.append(UDPBadge(title: String(localized: "QUIC padding"), symbol: "rectangle.dashed"))
        }
        return badges
    }

    private var udpCard: some View {
        infoCard("UDP") {
            VStack(alignment: .leading, spacing: Space.md) {
                Text(model.udpMode.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.udpMode == .fake, !udpBadges.isEmpty {
                    FlowLayout(spacing: 8) {
                        ForEach(udpBadges) { badge in
                            TechniqueChip(title: badge.title, symbol: badge.symbol)
                        }
                    }
                    Text("Handled by the built-in relay; the real UDP packet still arrives.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if model.udpMode == .fake {
                    Text("This profile has no UDP fakes; UDP still passes through.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Fakes are used only in Fake + pass through mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actions: some View {
        VStack(spacing: Space.sm) {
            Button {
                model.choose(.preset(preset.id))
            } label: {
                Label(useTitle, systemImage: useSymbol)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isActive)
            .sensoryFeedback(.selection, trigger: model.selection)

            Button {
                showFinder = true
            } label: {
                Label("Try in Find a Strategy", systemImage: "wand.and.sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                draft = .new(from: preset.options, name: String(localized: "\(preset.name) Copy"))
            } label: {
                Label("Duplicate and Edit", systemImage: "plus.square.on.square")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                model.copyFlags(preset.commandLine)
            } label: {
                Label("Copy Flags", systemImage: "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private func infoCard<Content: View>(_ title: LocalizedStringKey,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.lg)
        .card()
    }
}

// MARK: - Custom strategies

/// A strategy the person made: its flags, and the same actions in one place.
/// The existing editor is reused for Edit and Duplicate.
struct CustomStrategyDetailPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let strategyID: UUID
    let onDelete: @MainActor (CustomStrategy) -> Void

    @State private var draft: StrategyDraft?
    @State private var confirmDelete = false

    private var strategy: CustomStrategy? {
        model.customStrategies.first { $0.id == strategyID }
    }

    private var isActive: Bool {
        guard let strategy else { return false }
        return model.selection == strategy.selection
    }

    private var useTitle: LocalizedStringKey { isActive ? "In use" : "Use this strategy" }
    private var useSymbol: String { isActive ? "checkmark.circle.fill" : "checkmark.circle" }

    var body: some View {
        Group {
            if let strategy {
                content(strategy)
            } else {
                ContentUnavailableView("Strategy not found",
                                       systemImage: "questionmark.folder",
                                       description: Text("It may have been deleted."))
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(strategy?.name ?? String(localized: "Strategy"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $draft) { StrategyEditor(draft: $0) }
        .confirmationDialog("Delete this strategy?",
                            isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let strategy else { return }
                onDelete(strategy)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It is removed from this iPhone. You can undo it on the Strategies page.")
        }
    }

    private func content(_ strategy: CustomStrategy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                header(strategy)
                FlagsBlock(title: "tpws flags", flags: strategy.commandLine)
                actions(strategy)
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.xxl)
            .frame(maxWidth: .infinity)
        }
    }

    private func header(_ strategy: CustomStrategy) -> some View {
        VStack(spacing: Space.lg) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Palette.onAccent)
                .frame(width: 88, height: 88)
                .background(Palette.heroFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
                .accessibilityHidden(true)
            VStack(spacing: Space.sm) {
                Text(strategy.name)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                HStack(spacing: Space.sm) {
                    FamilyBadge(text: String(localized: "Yours"))
                    if isActive {
                        Label("In use", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.accentText)
                    }
                }
                Text(strategy.options.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func actions(_ strategy: CustomStrategy) -> some View {
        VStack(spacing: Space.sm) {
            Button {
                model.choose(strategy.selection)
            } label: {
                Label(useTitle, systemImage: useSymbol)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isActive)
            .sensoryFeedback(.selection, trigger: model.selection)

            Button {
                draft = .edit(strategy)
            } label: {
                Label("Edit", systemImage: "pencil")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                draft = .new(from: strategy.options, name: String(localized: "\(strategy.name) Copy"))
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }
}

// MARK: - Technique descriptions

private struct UDPBadge: Identifiable {
    let title: String
    let symbol: String

    var id: String { title }
}

extension Preset.Technique {
    /// A short, human explanation for the detail screen. The catalog's titles
    /// are enough on a card; this says what the technique actually does.
    var explanation: String {
        switch self {
        case .split:
            String(localized: "Cuts the first packet so the filter cannot read the whole site name in one piece.")
        case .disorder:
            String(localized: "Sends the pieces out of order; the server puts them together again.")
        case .oob:
            String(localized: "Adds an urgent byte that the server drops and the filter keeps.")
        case .tlsRecord:
            String(localized: "Cuts the TLS hello into two records, so the site name crosses a record boundary.")
        case .hostTricks:
            String(localized: "Changes how the HTTP Host header is written.")
        case .padding:
            String(localized: "Adds filler before the Host header, so the filter gives up before the name.")
        case .quicFake:
            String(localized: "Sends a fake QUIC packet before real UDP/443 traffic.")
        case .discordVoice:
            String(localized: "Sends a fake packet before Discord voice data.")
        case .gameFilter:
            String(localized: "Adds fake packets to game UDP.")
        }
    }
}
