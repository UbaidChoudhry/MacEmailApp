import AppKit
import SwiftData
import SwiftUI

struct AppShell: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MailAccount.email) private var accounts: [MailAccount]
    @Query(sort: \MailThread.latestDate, order: .reverse) private var threads: [MailThread]

    @State private var composePresented = false
    @State private var rulesPresented = false

    var body: some View {
        Group {
            if accounts.isEmpty {
                SignInView()
            } else {
                mailbox
            }
        }
        .task(id: accounts.map(\.accountKey)) {
            appModel.start(accounts: accounts, context: modelContext)
        }
        .onReceive(NotificationCenter.default.publisher(for: .macEmailAppCompose)) { _ in
            composePresented = true
        }
        .sheet(isPresented: $composePresented) {
            if let account = selectedAccount {
                ComposeView(account: account)
                    .frame(minWidth: 650, minHeight: 510)
            }
        }
        .sheet(isPresented: $rulesPresented) {
            RulesView()
                .frame(minWidth: 820, minHeight: 560)
        }
        .alert("MacEmailApp", isPresented: Binding(
            get: { appModel.errorMessage != nil },
            set: { if !$0 { appModel.clearError() } }
        )) {
            Button("OK", role: .cancel) { appModel.clearError() }
        } message: {
            Text(appModel.errorMessage ?? "")
        }
    }

    private var mailbox: some View {
        NavigationSplitView {
            SidebarView(accounts: accounts, rulesPresented: $rulesPresented)
                .navigationSplitViewColumnWidth(min: 180, ideal: 235, max: 380)
        } content: {
            ThreadListView(threads: visibleThreads, account: selectedAccount)
                .navigationSplitViewColumnWidth(min: 260, ideal: 360, max: 560)
        } detail: {
            ReadingPane(thread: selectedThread, account: selectedAccount)
                .navigationSplitViewColumnWidth(min: 380, ideal: 665)
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: Bindable(appModel).searchText, prompt: "Search selected account")
        .onSubmit(of: .search) {
            if let account = selectedAccount {
                Task { await appModel.search(account: account, context: modelContext) }
            }
        }
        .onChange(of: appModel.searchText) {
            if appModel.searchText.isEmpty { appModel.remoteSearchThreadKeys = nil }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await appModel.refresh(accounts: accounts, context: modelContext) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh all accounts")
                Button {
                    composePresented = true
                } label: {
                    Label("Compose", systemImage: "square.and.pencil")
                }
            }
        }
    }

    private var selectedAccount: MailAccount? {
        accounts.first { $0.accountKey == appModel.selectedAccountKey } ?? accounts.first
    }

    private var selectedThread: MailThread? {
        threads.first { $0.key == appModel.selectedThreadKey }
    }

    private var visibleThreads: [MailThread] {
        guard let account = selectedAccount else { return [] }
        return threads.filter { thread in
            guard thread.accountKey == account.accountKey else { return false }
            let inMailbox: Bool
            if appModel.selectedMailboxID == MailboxRole.focused.rawValue {
                inMailbox = FocusedInbox.includes(labels: thread.labelIDs)
            } else if appModel.selectedMailboxID == MailboxRole.allMail.rawValue {
                inMailbox = !thread.labelIDs.contains(MailboxRole.trash.rawValue) && !thread.labelIDs.contains(MailboxRole.spam.rawValue)
            } else {
                inMailbox = thread.labelIDs.contains(appModel.selectedMailboxID)
            }
            let matchesUnread = !appModel.onlyUnread || thread.hasUnread
            let query = appModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty
                || thread.subject.localizedCaseInsensitiveContains(query)
                || thread.senderName.localizedCaseInsensitiveContains(query)
                || thread.snippet.localizedCaseInsensitiveContains(query)
            let matchesRemoteSearch = appModel.remoteSearchThreadKeys.map { $0.contains(thread.key) } ?? true
            return inMailbox && matchesUnread && matchesSearch && matchesRemoteSearch
        }
    }
}
