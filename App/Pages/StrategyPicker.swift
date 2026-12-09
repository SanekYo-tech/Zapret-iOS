import SwiftUI

/// The Overview strategy menu's choices: the built-in strategies, then the
/// person's own, like ZapretMac's "Built-in" and "Yours".
struct StrategyPicker: View {
    @Binding var selection: StrategySelection
    let custom: [CustomStrategy]

    var body: some View {
        Picker("Strategy", selection: $selection) {
            Section("Built-in") {
                ForEach(Preset.all) { preset in
                    Label(preset.name, systemImage: preset.symbol).tag(StrategySelection.preset(preset.id))
                }
            }
            if !custom.isEmpty {
                Section("Yours") {
                    ForEach(custom) { strategy in
                        Label(strategy.name, systemImage: "person.crop.circle").tag(strategy.selection)
                    }
                }
            }
        }
    }
}

/// The same choices as a sheet, for a custom strategy row on Overview, where
/// there is no preset detail to open.
struct StrategyPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: StrategySelection = .default

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StrategyPicker(selection: $draft, custom: model.customStrategies)
                        .pickerStyle(.inline)
                        .labelsHidden()
                }
            }
            .navigationTitle("Strategy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        model.choose(draft)
                        dismiss()
                    }
                }
            }
            .onAppear { draft = model.selection }
        }
    }
}
