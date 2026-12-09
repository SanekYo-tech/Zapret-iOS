import SwiftUI
import UIKit

/// Translates a zapret/winws command line into the part of it tpws can run on
/// iOS. Nothing is saved until the person reads the notes and presses a button.
struct StrategyImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var name = ""
    @State private var result: StrategyImport.Result?
    @State private var issues: [StrategyCheck.Issue] = []
    @State private var successTick = 0
    @FocusState private var editing: Bool

    private let example = "--dpi-desync=fake,multisplit --dpi-desync-split-pos=1,midsld"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    editor
                } header: {
                    Text("zapret command")
                } footer: {
                    Text("Paste a line from a general .bat file, a winws command, or tpws flags. Zapret keeps what iOS can run and lists what it cannot.")
                }

                Section {
                    Button(action: translate) {
                        Label("Translate", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(action: paste) {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    Button(action: insertExample) {
                        Label("Insert Example", systemImage: "text.badge.plus")
                    }
                }

                if !issues.isEmpty {
                    Section {
                        ForEach(issues) { issue in
                            Label(issue.message, systemImage: "xmark.octagon.fill")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("Problems")
                    }
                }

                if let result {
                    Section {
                        FlagsBlock(title: "Translated flags",
                                   flags: result.arguments.joined(separator: " "))
                        ForEach(result.notes, id: \.self) { note in
                            Label(note, systemImage: "info.circle")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Result")
                    }

                    Section {
                        TextField("Name", text: $name, prompt: Text("Imported Strategy"))
                            .textInputAutocapitalization(.sentences)
                    } footer: {
                        Text("This strategy is saved on this iPhone and selected. You can edit it later on the Strategies page.")
                    }

                    Section {
                        Button {
                            save(select: true)
                        } label: {
                            Label("Use now", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            save(select: false)
                        } label: {
                            Label("Save as my strategy", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Import from zapret")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .sensoryFeedback(.success, trigger: successTick)
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Paste a winws command line or tpws flags here.")
                        .font(.callout.monospaced())
                        .foregroundStyle(.tertiary)
                    Text(example)
                        .font(.caption.monospaced())
                        .foregroundStyle(.quaternary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.top, 8)
                .padding(.leading, 5)
                .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(.callout.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .frame(minHeight: 140)
                .focused($editing)
                .accessibilityLabel("zapret command")
        }
        .padding(.vertical, Space.xs)
    }

    // MARK: - Actions

    private func translate() {
        editing = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            result = nil
            issues = []
            return
        }
        guard let parsed = StrategyImport.parse(trimmed) else {
            result = nil
            let words = CommandLineWords.split(trimmed)
            let rawIssues = words.contains(where: { $0.hasPrefix("--") }) ? StrategyCheck.issues(words) : []
            issues = rawIssues.isEmpty
                ? [StrategyCheck.Issue(message: String(localized: "This line could not be translated. Check that it is a winws or tpws command line."))]
                : rawIssues
            return
        }
        let problems = StrategyCheck.issues(parsed.arguments)
        guard problems.isEmpty else {
            result = nil
            issues = problems
            return
        }
        result = parsed
        issues = []
        successTick += 1
    }

    private func save(select: Bool) {
        guard let result else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? String(localized: "Imported Strategy") : trimmed
        let options = StrategyOptions(arguments: result.arguments)
        let draft = StrategyDraft.new(from: options, name: finalName)
        if select {
            model.save(draft)
        } else {
            // Keep the current strategy; the imported one waits in "Yours".
            model.customStrategies.append(CustomStrategy(name: draft.name,
                                                         commandLine: draft.options.commandLine))
        }
        dismiss()
    }

    private func paste() {
        guard let pasted = UIPasteboard.general.string,
              !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = pasted
        result = nil
        issues = []
        editing = true
    }

    private func insertExample() {
        text = example
        result = nil
        issues = []
        editing = true
    }
}
