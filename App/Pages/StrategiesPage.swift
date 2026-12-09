import SwiftUI

/// Every strategy as a card: the built-in ones grouped by family, the active
/// one on top, then "Yours". Tap a card to read about it; use the context menu
/// or the detail screen to switch.
struct StrategiesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft: StrategyDraft?
    @State private var deleted: DeletedStrategy?
    @State private var showFinder = false
    @State private var showImport = false
    @State private var query = ""
    @State private var filter: StrategyFilter = .all
    @AppStorage("favoriteStrategyIDs") private var favoriteIDsRaw = ""

    private let columns = [GridItem(.adaptive(minimum: 300), spacing: Space.lg, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                activeCard
                filterBar
                if groups.isEmpty && !showsYours {
                    emptyState
                } else {
                    ForEach(groups) { group in
                        familySection(group)
                    }
                    if showsYours { yoursSection }
                }
            }
            .padding(Space.margin)
            .padding(.bottom, deleted == nil ? 0 : 72)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchable(text: $query, prompt: Text("Search strategies"))
        .navigationTitle("Strategies")
        .settingsButton()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Find a Strategy", systemImage: "wand.and.sparkles") { showFinder = true }
                Button("Import from zapret", systemImage: "square.and.arrow.down") { showImport = true }
                Button("New Strategy", systemImage: "plus") { draft = .new() }
            }
        }
        .navigationDestination(for: Preset.self) { preset in
            StrategyDetailPage(preset: preset)
        }
        .navigationDestination(for: CustomStrategy.self) { strategy in
            CustomStrategyDetailPage(strategyID: strategy.id, onDelete: delete)
        }
        .sheet(item: $draft) { draft in
            StrategyEditor(draft: draft)
        }
        .sheet(isPresented: $showFinder) { FinderSheet() }
        .sheet(isPresented: $showImport) { StrategyImportSheet() }
        .overlay(alignment: .bottom) {
            if let deleted {
                UndoToast(name: deleted.strategy.name) { undo(deleted) }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.md)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: deleted)
        .task(id: deleted) {
            // The toast goes away by itself; shake to undo still works after.
            guard deleted != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { deleted = nil }
        }
    }

    // MARK: - Filters

    private var favorites: Set<String> {
        Set(favoriteIDsRaw.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPresets: [Preset] {
        let base = Preset.all.filter { preset in
            switch filter {
            case .all:
                return true
            case .zapret:
                return preset.family != .ios
            case .ios:
                return preset.family == .ios
            case .favorites:
                return favorites.contains(preset.id)
            }
        }
        guard !trimmedQuery.isEmpty else { return base }
        return base.filter { matches($0, query: trimmedQuery) }
    }

    private var groups: [FamilyGroup] {
        Preset.Family.allCases.compactMap { family in
            let presets = filteredPresets.filter { $0.family == family }
            return presets.isEmpty ? nil : FamilyGroup(family: family, presets: presets)
        }
    }

    private var matchingCustom: [CustomStrategy] {
        model.customStrategies.filter { strategy in
            trimmedQuery.isEmpty
                || strategy.name.localizedCaseInsensitiveContains(trimmedQuery)
                || strategy.commandLine.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var showsYours: Bool {
        filter == .all && (trimmedQuery.isEmpty || !matchingCustom.isEmpty)
    }

    private func matches(_ preset: Preset, query: String) -> Bool {
        preset.name.localizedCaseInsensitiveContains(query)
            || preset.blurb.localizedCaseInsensitiveContains(query)
            || (preset.originFile?.localizedCaseInsensitiveContains(query) ?? false)
            || preset.commandLine.localizedCaseInsensitiveContains(query)
            || (preset.googleCommandLine?.localizedCaseInsensitiveContains(query) ?? false)
            || preset.techniques.contains { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private func isFavorite(_ preset: Preset) -> Bool { favorites.contains(preset.id) }

    private func favoriteTitle(_ preset: Preset) -> LocalizedStringKey {
        isFavorite(preset) ? "Remove from Favorites" : "Add to Favorites"
    }

    private func toggleFavorite(_ preset: Preset) {
        var ids = favorites
        if ids.contains(preset.id) {
            ids.remove(preset.id)
        } else {
            ids.insert(preset.id)
        }
        favoriteIDsRaw = ids.sorted().joined(separator: ",")
    }

    // MARK: - Active strategy

    private var activeBadge: String {
        if case .preset(let id) = model.selection {
            return Preset.with(id: id)?.family.badge ?? Preset.all[0].family.badge
        }
        return String(localized: "Yours")
    }

    private var activeCard: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: Space.md) {
                Image(systemName: model.activeStrategy.symbol)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Palette.accentText)
                    .frame(width: 44, height: 44)
                    .background(Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Active strategy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(model.activeStrategy.name)
                        .font(.headline)
                        .lineLimit(1)
                    FamilyBadge(text: activeBadge)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: Space.sm) {
                Button {
                    showFinder = true
                } label: {
                    Label("Find a Strategy", systemImage: "wand.and.sparkles")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button {
                    model.choose(.default)
                } label: {
                    Text("Use Default")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .sensoryFeedback(.selection, trigger: model.selection)
                if let preset = model.activePreset {
                    NavigationLink(value: preset) {
                        Label("Details", systemImage: "info.circle")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.sm) {
                ForEach(StrategyFilter.allCases) { item in
                    Button {
                        filter = item
                    } label: {
                        HStack(spacing: 6) {
                            if let symbol = item.symbol {
                                Image(systemName: symbol)
                                    .font(.caption.weight(.semibold))
                            }
                            Text(item.title)
                            if item == .favorites, !favorites.isEmpty {
                                Text("\(favorites.count)")
                                    .monospacedDigit()
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(filter == item ? AnyShapeStyle(Palette.onAccent)
                                                        : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(filter == item
                                    ? AnyShapeStyle(Palette.accent)
                                    : AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)),
                                    in: Capsule())
                        .overlay(Capsule().strokeBorder(.separator.opacity(filter == item ? 0 : 0.5),
                                                        lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Sections

    private func familySection(_ group: FamilyGroup) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            sectionHeader(group.family.displayTitle, count: group.presets.count)
            LazyVGrid(columns: columns, spacing: Space.lg) {
                ForEach(group.presets) { preset in
                    presetCell(preset)
                }
            }
        }
    }

    private var yoursSection: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            sectionHeader("Yours", count: matchingCustom.count)
            LazyVGrid(columns: columns, spacing: Space.lg) {
                ForEach(matchingCustom) { strategy in
                    NavigationLink(value: strategy) {
                        CustomStrategyCard(strategy: strategy,
                                           isActive: model.selection == strategy.selection)
                    }
                    .buttonStyle(CardPressStyle())
                    .contextMenu {
                        Button("Use", systemImage: "checkmark.circle") { model.choose(strategy.selection) }
                        Button("Edit", systemImage: "pencil") { draft = .edit(strategy) }
                        Button("Copy Flags", systemImage: "doc.on.doc") { model.copyFlags(strategy.commandLine) }
                        Button("Duplicate", systemImage: "plus.square.on.square") {
                            draft = .new(from: strategy.options,
                                         name: String(localized: "\(strategy.name) Copy"))
                        }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(strategy) }
                    }
                }
                if trimmedQuery.isEmpty {
                    NewStrategyCard { draft = .new() }
                }
            }
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: Capsule())
            Spacer()
        }
    }

    private func presetCell(_ preset: Preset) -> some View {
        let active = model.selection == .preset(preset.id)
        return NavigationLink(value: preset) {
            PresetCard(preset: preset, isActive: active)
        }
        .buttonStyle(CardPressStyle())
        .overlay(alignment: .topTrailing) {
            Button {
                toggleFavorite(preset)
            } label: {
                Image(systemName: isFavorite(preset) ? "heart.fill" : "heart")
                    .font(.body.weight(.medium))
                    .foregroundStyle(isFavorite(preset) ? AnyShapeStyle(Palette.accent)
                                                        : AnyShapeStyle(.tertiary))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(Space.md)
            .accessibilityLabel(Text(favoriteTitle(preset)))
        }
        .contextMenu {
            Button("Use", systemImage: "checkmark.circle") { model.choose(.preset(preset.id)) }
            Button("Copy Flags", systemImage: "doc.on.doc") { model.copyFlags(preset.commandLine) }
            Button("Duplicate and Edit", systemImage: "plus.square.on.square") {
                draft = .new(from: preset.options, name: String(localized: "\(preset.name) Copy"))
            }
            Divider()
            Button {
                toggleFavorite(preset)
            } label: {
                Label(favoriteTitle(preset),
                      systemImage: isFavorite(preset) ? "heart.slash" : "heart")
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(emptyTitle, systemImage: "magnifyingglass")
        } description: {
            Text(emptyDescription)
        } actions: {
            if filter != .all || !trimmedQuery.isEmpty {
                Button("Show All") {
                    query = ""
                    filter = .all
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.section)
    }

    private var emptyTitle: LocalizedStringKey {
        filter == .favorites && trimmedQuery.isEmpty ? "No favorites yet" : "No strategies found"
    }

    private var emptyDescription: LocalizedStringKey {
        filter == .favorites && trimmedQuery.isEmpty
            ? "Tap the heart on a strategy to keep it here."
            : "Try another name, flags, or show all strategies."
    }

    // MARK: - Delete and undo

    /// Deletes and offers Undo, both in a toast and through shake to undo.
    private func delete(_ strategy: CustomStrategy) {
        guard let removed = model.delete(strategy) else { return }
        deleted = removed
        undoManager?.registerUndo(withTarget: model) { model in
            MainActor.assumeIsolated { model.restore(removed) }
        }
        undoManager?.setActionName(String(localized: "Delete Strategy"))
    }

    private func undo(_ removed: DeletedStrategy) {
        undoManager?.removeAllActions(withTarget: model)
        model.restore(removed)
        deleted = nil
    }
}

// MARK: - Filters

private enum StrategyFilter: String, CaseIterable, Identifiable {
    case all, zapret, ios, favorites

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .zapret: "zapret"
        case .ios: "iOS"
        case .favorites: "Favorites"
        }
    }

    var symbol: String? {
        switch self {
        case .all, .zapret, .ios: nil
        case .favorites: "heart.fill"
        }
    }
}

private struct FamilyGroup: Identifiable {
    let family: Preset.Family
    let presets: [Preset]

    var id: String { family.rawValue }
}

private extension Preset.Family {
    /// Section headers in the page's own words; the data model keeps its
    /// stable English names for files and comparisons.
    var displayTitle: LocalizedStringKey {
        switch self {
        case .classic: "Classic"
        case .alt: "ALT"
        case .experimental: "Experimental"
        case .fakeTLS: "Fake TLS"
        case .simpleFake: "Simple Fake"
        case .ios: "For iOS"
        }
    }
}

// MARK: - Cards

private struct PresetCard: View {
    let preset: Preset
    let isActive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .top, spacing: Space.md) {
                Image(systemName: preset.symbol)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(isActive ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(Palette.accentText))
                    .frame(width: 44, height: 44)
                    .background(isActive ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Palette.accent.opacity(0.12)),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                        .font(.headline)
                        .lineLimit(1)
                        .padding(.trailing, 44)
                    HStack(spacing: 6) {
                        FamilyBadge(text: preset.family.badge)
                        if isActive {
                            Label("In use", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Palette.accentText)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            Text(preset.blurb)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !preset.techniques.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(preset.techniques.prefix(4)), id: \.self) { technique in
                        TechniqueChip(title: technique.title, symbol: technique.symbol)
                    }
                    if preset.techniques.count > 4 {
                        TechniqueChip(title: "+\(preset.techniques.count - 4)", symbol: "ellipsis")
                    }
                }
            }
            Text(preset.commandLine.isEmpty ? String(localized: "no flags") : preset.commandLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.xs + 2)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .multilineTextAlignment(.leading)
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Palette.accent, lineWidth: isActive ? 2 : 0))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct CustomStrategyCard: View {
    let strategy: CustomStrategy
    let isActive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .top, spacing: Space.md) {
                Image(systemName: "person.crop.circle")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(isActive ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(Palette.accentText))
                    .frame(width: 44, height: 44)
                    .background(isActive ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Palette.accent.opacity(0.12)),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(strategy.name)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        FamilyBadge(text: String(localized: "Yours"))
                        if isActive {
                            Label("In use", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Palette.accentText)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            Text(strategy.options.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Text(strategy.commandLine.isEmpty ? String(localized: "no flags") : strategy.commandLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.xs + 2)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .multilineTextAlignment(.leading)
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Palette.accent, lineWidth: isActive ? 2 : 0))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The dashed card at the end of "Yours".
private struct NewStrategyCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Space.sm) {
                Image(systemName: "plus")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Palette.accentText)
                Text("New Strategy").font(.headline).foregroundStyle(.primary)
                Text("Pick tpws options in a form")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.separator, style: StrokeStyle(lineWidth: 2, dash: [8, 4])))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("New Strategy")
    }
}

/// "Deleted “Name”" with an Undo button, at the bottom of the page.
private struct UndoToast: View {
    let name: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: "trash").foregroundStyle(.secondary)
            Text("Deleted “\(name)”")
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: Space.sm)
            Button("Undo", action: undo)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Palette.accentText)
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .glassChip()
    }
}
