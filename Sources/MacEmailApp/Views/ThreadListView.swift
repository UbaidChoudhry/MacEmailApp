import SwiftData
import SwiftUI

struct ThreadListView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext

    let threads: [MailThread]
    let account: MailAccount?

    var body: some View {
        @Bindable var model = appModel
        List(selection: $model.selectedThreadKey) {
            Section {
                Toggle("Unread only", isOn: $model.onlyUnread)
                    .toggleStyle(.checkbox)
            }
            ForEach(threads, id: \.key) { thread in
                ClickAndDragRow(threadKey: thread.key) {
                    appModel.selectedThreadKey = thread.key
                } content: {
                    ThreadRow(thread: thread)
                }
                    .tag(thread.key)
                    .contextMenu {
                        if let account {
                            Button(thread.hasUnread ? "Mark Read" : "Mark Unread") {
                                Task {
                                    await appModel.perform(thread.hasUnread ? .markRead : .markUnread, thread: thread, account: account, context: modelContext)
                                }
                            }
                            Button("Archive") {
                                Task { await appModel.perform(.archive, thread: thread, account: account, context: modelContext) }
                            }
                            Button("Move to Trash", role: .destructive) {
                                Task { await appModel.perform(.trash, thread: thread, account: account, context: modelContext) }
                            }
                        }
                    }
            }
        }
        .onChange(of: appModel.selectedThreadKey) { _, selectedKey in
            guard let selectedKey,
                  let account,
                  let thread = threads.first(where: { $0.key == selectedKey })
            else { return }
            Task { await appModel.open(thread, account: account, context: modelContext) }
        }
        .navigationTitle(mailboxTitle)
        .overlay {
            if threads.isEmpty && appModel.isRefreshing {
                ContentUnavailableView {
                    Label("Loading conversations", systemImage: "arrow.triangle.2.circlepath")
                } description: {
                    Text("Syncing your Gmail account…")
                } actions: {
                    ProgressView()
                        .controlSize(.small)
                }
            } else if threads.isEmpty {
                ContentUnavailableView(
                    "No conversations",
                    systemImage: "tray",
                    description: Text(appModel.searchText.isEmpty ? "This mailbox is empty." : "No conversations match your search.")
                )
            }
        }
    }

    private var mailboxTitle: String {
        switch appModel.selectedMailboxID {
        case MailboxRole.focused.rawValue:
            "Focused"
        case MailboxRole.allMail.rawValue:
            "All Mail"
        default:
            "Mail"
        }
    }
}

private struct ThreadRow: View {
    let thread: MailThread

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(thread.hasUnread ? Color.accentColor : .clear)
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(thread.senderName)
                        .fontWeight(thread.hasUnread ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer()
                    Text(thread.latestDate, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    if thread.isStarred { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    Text(thread.subject)
                        .fontWeight(thread.hasUnread ? .semibold : .regular)
                        .lineLimit(1)
                }
                Text(thread.snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
    }
}
