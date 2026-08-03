import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Environment(AppModel.self) private var appModel
    @Query(sort: \MailLabel.name) private var labels: [MailLabel]
    @Query private var threads: [MailThread]
    @Environment(\.modelContext) private var modelContext

    let accounts: [MailAccount]
    @Binding var rulesPresented: Bool
    @State private var creatingLabel = false
    @State private var newLabelName = ""
    @State private var dropTargetLabelKey: String?

    var body: some View {
        List(selection: Bindable(appModel).selectedMailboxID) {
            Section {
                Picker("Account", selection: Bindable(appModel).selectedAccountKey) {
                    ForEach(accounts, id: \.accountKey) { account in
                        Text(account.email).tag(Optional(account.accountKey))
                    }
                }
                .pickerStyle(.menu)
            }

            Section("Favorites") {
                mailboxRow("Focused", id: MailboxRole.focused.rawValue, symbol: "tray", count: unreadFocusedCount)
                mailboxRow("All Mail", id: MailboxRole.allMail.rawValue, symbol: "tray.full", count: unreadAllMailCount)
                mailboxRow("Starred", id: MailboxRole.starred.rawValue, symbol: "star")
                mailboxRow("Sent", id: MailboxRole.sent.rawValue, symbol: "paperplane")
                mailboxRow("Drafts", id: MailboxRole.drafts.rawValue, symbol: "doc")
            }

            Section {
                ForEach(customLabels, id: \.key) { label in
                    customLabelRow(label)
                }
            } header: {
                HStack {
                    Text("Labels")
                    Spacer()
                    Button {
                        creatingLabel = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New label")
                }
            }
        }
        .listStyle(.sidebar)
        .alert("New Label", isPresented: $creatingLabel) {
            TextField("Label name", text: $newLabelName)
            Button("Create") {
                guard let account = accounts.first(where: { $0.accountKey == appModel.selectedAccountKey }) else { return }
                Task {
                    await appModel.createLabel(named: newLabelName, account: account, context: modelContext)
                    newLabelName = ""
                }
            }
            Button("Cancel", role: .cancel) { newLabelName = "" }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    rulesPresented = true
                } label: {
                    Label("Rules", systemImage: "line.3.horizontal.decrease.circle")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button { } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
            }
            .padding(10)
        }
    }

    private func mailboxRow(_ title: String, id: String, symbol: String, count: Int? = nil) -> some View {
        sidebarRow(title: title, symbol: symbol, unreadCount: count)
            .tag(id)
    }

    private func customLabelRow(_ label: MailLabel) -> some View {
        sidebarRow(title: label.name, symbol: "tag", unreadCount: label.unreadCount)
        .contentShape(Rectangle())
        .tag(label.gmailLabelID)
        .padding(.vertical, 2)
        .background(dropTargetLabelKey == label.key ? Color.accentColor.opacity(0.20) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .onDrop(
            of: [UTType.plainText],
            isTargeted: Binding(
                get: { dropTargetLabelKey == label.key },
                set: { isTargeted in dropTargetLabelKey = isTargeted ? label.key : nil }
            )
        ) { providers in
            guard let provider = providers.first else { return false }
            let labelID = label.gmailLabelID
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let value = object as? NSString else { return }
                let threadKey = value as String
                Task { @MainActor in
                    await appModel.applyLabel(labelID, toThreadKey: threadKey, context: modelContext)
                }
            }
            return true
        }
    }

    private func sidebarRow(title: String, symbol: String, unreadCount: Int?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 16)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let unreadCount {
                Text("\(unreadCount)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var customLabels: [MailLabel] {
        labels.filter { $0.accountKey == appModel.selectedAccountKey && !$0.isSystem }
    }

    private var unreadFocusedCount: Int {
        threads.filter {
            $0.accountKey == appModel.selectedAccountKey
                && $0.hasUnread
                && FocusedInbox.includes(labels: $0.labelIDs)
        }.count
    }

    private var unreadAllMailCount: Int {
        threads.filter {
            $0.accountKey == appModel.selectedAccountKey
                && $0.hasUnread
                && !$0.labelIDs.contains(MailboxRole.trash.rawValue)
                && !$0.labelIDs.contains(MailboxRole.spam.rawValue)
        }.count
    }
}
