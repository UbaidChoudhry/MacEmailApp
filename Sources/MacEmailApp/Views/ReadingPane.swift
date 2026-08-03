import AppKit
import SwiftData
import SwiftUI

struct ReadingPane: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MailMessage.date) private var messages: [MailMessage]

    let thread: MailThread?
    let account: MailAccount?

    var body: some View {
        if let thread, let account {
            threadView(thread: thread, account: account)
        } else {
            ContentUnavailableView("Select a conversation", systemImage: "envelope.open")
        }
    }

    @ViewBuilder
    private func threadView(thread: MailThread, account: MailAccount) -> some View {
        let threadMessages = messages.filter { $0.threadKey == thread.key }.sorted { $0.date < $1.date }
        VStack(alignment: .leading, spacing: 0) {
            threadHeader(thread: thread, account: account)

            if !appModel.shouldLoadRemoteImages(for: thread, account: account, context: modelContext) {
                privacyBanner(thread: thread, account: account)
            }

            GeometryReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(threadMessages.enumerated()), id: \.element.key) { index, message in
                            messageView(
                                message,
                                thread: thread,
                                account: account,
                                // The newest message owns the unused reading-pane space.
                                // This avoids a blank area above the reply controls while
                                // keeping longer messages independently scrollable.
                                minimumBodyHeight: index == threadMessages.count - 1
                                    ? max(230, proxy.size.height - 92)
                                    : 230
                            )
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button { NotificationCenter.default.post(name: .macEmailAppCompose, object: nil) } label: {
                        Label("Reply", systemImage: "arrowshape.turn.up.left")
                    }
                    Button { NotificationCenter.default.post(name: .macEmailAppCompose, object: nil) } label: {
                        Label("Forward", systemImage: "arrowshape.turn.up.right")
                    }
                    Spacer()
                }
                .padding()
            }
            .background(.regularMaterial)
        }
    }

    private func threadHeader(thread: MailThread, account: MailAccount) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading) {
                Text(thread.subject).font(.title2)
                Text("\(thread.messageCount) message\(thread.messageCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Archive") { Task { await appModel.perform(.archive, thread: thread, account: account, context: modelContext) } }
                Button(thread.hasUnread ? "Mark Read" : "Mark Unread") {
                    Task { await appModel.perform(thread.hasUnread ? .markRead : .markUnread, thread: thread, account: account, context: modelContext) }
                }
                Button(thread.isStarred ? "Unstar" : "Star") {
                    Task { await appModel.perform(thread.isStarred ? .unstar : .star, thread: thread, account: account, context: modelContext) }
                }
                Divider()
                Button("Move to Trash", role: .destructive) { Task { await appModel.perform(.trash, thread: thread, account: account, context: modelContext) } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
        }
        .padding()
    }

    private func privacyBanner(thread: MailThread, account: MailAccount) -> some View {
        HStack {
            Image(systemName: "shield.checkered")
            Text("Remote images are blocked to protect your privacy.")
            Spacer()
            Button("Load Images") { appModel.toggleRemoteImages(for: thread) }
            Button("Always Allow") { appModel.trustRemoteImages(for: thread, account: account, context: modelContext) }
        }
        .font(.caption)
        .padding(10)
        .background(.yellow.opacity(0.16))
    }

    @ViewBuilder
    private func messageView(
        _ message: MailMessage,
        thread: MailThread,
        account: MailAccount,
        minimumBodyHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text(message.sender).fontWeight(.medium)
                    Text("to \(message.recipients.isEmpty ? account.email : message.recipients)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(message.date, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if message.isBodyCached {
                SecureMessageWebView(
                    html: message.bodyHTML,
                    plainText: message.bodyPlainText,
                    loadRemoteImages: appModel.shouldLoadRemoteImages(for: thread, account: account, context: modelContext),
                    onExternalLink: BrowserLinkOpener.openAndActivate
                )
                .frame(minHeight: minimumBodyHeight)
            } else {
                Text(message.sender)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
    }
}

@MainActor
private enum BrowserLinkOpener {
    static func openAndActivate(_ url: URL) {
        let workspace = NSWorkspace.shared
        guard let browserURL = workspace.urlForApplication(toOpen: url) else {
            workspace.open(url)
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        workspace.open([url], withApplicationAt: browserURL, configuration: configuration) { application, _ in
            guard let application else { return }
            let processIdentifier = application.processIdentifier
            Task { @MainActor in
                foreground(processIdentifier: processIdentifier)
                // A browser can report that it accepted the URL just before its
                // tab is made active. Repeat after that turn so MacEmailApp
                // cannot remain in front of the opened page.
                try? await Task.sleep(for: .milliseconds(200))
                foreground(processIdentifier: processIdentifier)
            }
        }
    }

    private static func foreground(processIdentifier: pid_t) {
        NSRunningApplication(processIdentifier: processIdentifier)?
            .activate(options: [.activateAllWindows])
    }
}
