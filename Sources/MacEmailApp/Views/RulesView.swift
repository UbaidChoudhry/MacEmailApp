import SwiftData
import SwiftUI

struct RulesView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \RuleRecord.sortOrder) private var allRules: [RuleRecord]
    @Query(sort: \MailAccount.email) private var accounts: [MailAccount]

    @State private var storage: RuleStorage = .local
    @State private var selectedRuleKey: String?
    @State private var runStatus = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedRuleKey) {
                ForEach(visibleRules, id: \.key) { rule in
                    VStack(alignment: .leading) {
                        Text(rule.name)
                        Text(ruleSummary(rule))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(rule.key)
                }
            }
            .toolbar {
                Button {
                    createRule()
                } label: {
                    Label("New Rule", systemImage: "plus")
                }
            }
        } detail: {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("Rule type", selection: $storage) {
                        ForEach(RuleStorage.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    Spacer()
                    Button("Done") { dismiss() }
                }

                if storage == .gmail {
                    Text("Gmail Filters run on Google’s servers, even when MacEmailApp is closed. They support only Gmail’s label-based conditions and actions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Local Rules run in order when MacEmailApp syncs. Later rules can change earlier results unless Stop Processing is enabled.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let rule = selectedRule {
                    RuleEditor(rule: rule, account: selectedAccount, runStatus: $runStatus)
                } else {
                    ContentUnavailableView("Select a rule", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            .padding()
        }
    }

    private var selectedAccount: MailAccount? {
        accounts.first { $0.accountKey == appModel.selectedAccountKey } ?? accounts.first
    }

    private var visibleRules: [RuleRecord] {
        allRules.filter { $0.accountKey == selectedAccount?.accountKey && $0.storage == storage }
    }

    private var selectedRule: RuleRecord? {
        visibleRules.first { $0.key == selectedRuleKey }
    }

    private func createRule() {
        guard let account = selectedAccount else { return }
        let definition = LocalRuleDefinition(
            matchMode: .all,
            conditions: [.init(kind: .sender, value: "")],
            actions: [.init(kind: .applyLabel, labelID: nil)],
            stopProcessing: false
        )
        let rule = RuleRecord(
            accountKey: account.accountKey,
            name: "Untitled Rule",
            storage: storage,
            sortOrder: visibleRules.count,
            definition: definition
        )
        modelContext.insert(rule)
        selectedRuleKey = rule.key
    }

    private func ruleSummary(_ rule: RuleRecord) -> String {
        let condition = rule.definition.conditions.first
        let action = rule.definition.actions.first
        return "\(condition?.kind.rawValue.capitalized ?? "Any mail") → \(action?.kind.rawValue ?? "no action")"
    }
}

private struct RuleEditor: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext

    @Bindable var rule: RuleRecord
    let account: MailAccount?
    @Binding var runStatus: String

    var body: some View {
        Form {
            TextField("Rule name", text: $rule.name)
            Picker("Match", selection: Binding(
                get: { rule.definition.matchMode },
                set: { value in update { definition in definition.matchMode = value } }
            )) {
                Text("All conditions").tag(RuleMatchMode.all)
                Text("Any condition").tag(RuleMatchMode.any)
            }

            Section("Conditions") {
                ForEach(Array(rule.definition.conditions.enumerated()), id: \.element.id) { index, condition in
                    HStack {
                        Picker("Field", selection: Binding(
                            get: { condition.kind },
                            set: { value in update { $0.conditions[index].kind = value } }
                        )) {
                            ForEach(RuleConditionKind.allCases) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        TextField("Value", text: Binding(
                            get: { condition.value },
                            set: { value in update { $0.conditions[index].value = value } }
                        ))
                        Button(role: .destructive) {
                            update { $0.conditions.remove(at: index) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                    }
                }
                Button("Add condition") {
                    update { $0.conditions.append(.init(kind: .subject, value: "")) }
                }
            }

            Section("Actions") {
                ForEach(Array(rule.definition.actions.enumerated()), id: \.element.id) { index, action in
                    Picker("Action", selection: Binding(
                        get: { action.kind },
                        set: { value in update { $0.actions[index].kind = value } }
                    )) {
                        ForEach(RuleActionKind.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
                Button("Add action") {
                    update { $0.actions.append(.init(kind: .notify, labelID: nil)) }
                }
            }

            Toggle("Stop processing later rules", isOn: Binding(
                get: { rule.definition.stopProcessing },
                set: { value in update { $0.stopProcessing = value } }
            ))

            HStack {
                Button("Run Now") {
                    guard let account else { return }
                    Task {
                        do {
                            let count = try await appModel.ruleEngine.runNow(account: account, query: nil, context: modelContext)
                            runStatus = "Applied \(count) rule actions"
                        } catch {
                            runStatus = error.localizedDescription
                        }
                    }
                }
                if rule.storage == .gmail, let account {
                    Button("Save Gmail Filter") {
                        Task { await appModel.saveGmailFilter(rule, account: account, context: modelContext) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                Text(runStatus).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func update(_ change: (inout LocalRuleDefinition) -> Void) {
        var definition = rule.definition
        change(&definition)
        rule.definition = definition
        try? modelContext.save()
    }
}
