import AppKit
import Foundation
import SwiftData

enum ThreadAction {
    case archive, trash, markRead, markUnread, star, unstar, spam, unspam
}

@MainActor
@Observable
final class AppModel {
    let authStore: AuthStore
    let gmail: GmailAPI
    let syncCoordinator: SyncCoordinator
    let ruleEngine: RuleEngine
    let draftService: DraftService
    let notificationService: NotificationService

    var selectedAccountKey: String?
    var selectedMailboxID = MailboxRole.focused.rawValue
    var selectedThreadKey: String?
    var searchText = ""
    var remoteSearchThreadKeys: Set<String>?
    var onlyUnread = false
    var imageLoadingThreadKeys = Set<String>()
    var errorMessage: String?
    var isRefreshing = false

    private var pollTask: Task<Void, Never>?

    init() {
        let authStore = AuthStore()
        self.authStore = authStore
        self.gmail = GmailAPI(authStore: authStore)
        self.syncCoordinator = SyncCoordinator(gmail: gmail)
        self.ruleEngine = RuleEngine(gmail: gmail)
        self.draftService = DraftService(gmail: gmail)
        self.notificationService = NotificationService()
    }

    func start(accounts: [MailAccount], context: ModelContext) {
        guard !accounts.isEmpty else { return }
        if selectedAccountKey == nil {
            Task { [weak self] in
                await Task.yield()
                guard let self, self.selectedAccountKey == nil else { return }
                self.selectedAccountKey = accounts.first?.accountKey
                self.start(accounts: accounts, context: context)
            }
            return
        }
        notificationService.onOpenThread = { [weak self] accountKey, threadID in
            self?.selectedAccountKey = accountKey
            self?.selectedMailboxID = MailboxRole.focused.rawValue
            self?.selectedThreadKey = "\(accountKey):\(threadID)"
        }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let currentAccounts = (try? context.fetch(FetchDescriptor<MailAccount>())) ?? accounts
                await self.refresh(accounts: currentAccounts, context: context)
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    func connect(presentingWindow: NSWindow, context: ModelContext) async {
        var pendingAuthStateKey: String?
        do {
            let authorization = try await authStore.authorize(presentingWindow: presentingWindow)
            pendingAuthStateKey = authorization.authStateKey
            let provisional = MailAccount(email: "pending@local", displayName: "", authStateKey: authorization.authStateKey)
            let profile = try await gmail.profile(for: GmailAccountSession(account: provisional))
            let profileAccountKey = profile.emailAddress.lowercased()
            let descriptor = FetchDescriptor<MailAccount>(predicate: #Predicate { $0.accountKey == profileAccountKey })
            if (try context.fetch(descriptor).first) != nil {
                try authStore.disconnect(authStateKey: authorization.authStateKey)
                pendingAuthStateKey = nil
                errorMessage = "That Gmail account is already connected."
                return
            }
            let account = MailAccount(email: profile.emailAddress, displayName: profile.emailAddress)
            account.authStateKey = authorization.authStateKey
            context.insert(account)
            try context.save()
            pendingAuthStateKey = nil
            selectedAccountKey = account.accountKey
            await notificationService.requestAuthorizationIfNeeded()
            await refresh(accounts: [account], context: context)
            start(accounts: [account], context: context)
        } catch {
            if let pendingAuthStateKey {
                try? authStore.disconnect(authStateKey: pendingAuthStateKey)
            }
            errorMessage = error.localizedDescription
        }
    }

    func refresh(accounts: [MailAccount], context: ModelContext) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let notices = await syncCoordinator.syncAll(accounts: accounts, context: context, rules: ruleEngine)
        if let failedAccount = accounts.first(where: { syncCoordinator.syncStatus[$0.accountKey] != nil }),
           let detail = syncCoordinator.syncStatus[failedAccount.accountKey] {
            errorMessage = "Could not sync \(failedAccount.email): \(detail)"
        }
        await notificationService.post(notices, context: context)
        let unread = unreadInboxCount(context: context)
        notificationService.updateBadge(unreadCount: unread)
    }

    func open(_ thread: MailThread, account: MailAccount, context: ModelContext) async {
        selectedThreadKey = thread.key
        if thread.hasUnread {
            await perform(.markRead, thread: thread, account: account, context: context)
        }
        do {
            try await syncCoordinator.loadFullThread(thread, account: account, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func search(account: MailAccount, context: ModelContext) async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            remoteSearchThreadKeys = nil
            return
        }
        do {
            remoteSearchThreadKeys = try await syncCoordinator.search(account: account, query: query, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func perform(_ action: ThreadAction, thread: MailThread, account: MailAccount, context: ModelContext) async {
        do {
            let session = GmailAccountSession(account: account)
            switch action {
            case .archive:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, removeLabelIDs: [MailboxRole.inbox.rawValue])
                thread.labelIDs.removeAll { $0 == MailboxRole.inbox.rawValue }
            case .trash:
                try await gmail.trashThread(for: session, id: thread.gmailThreadID)
                thread.labelIDs = [MailboxRole.trash.rawValue]
            case .markRead:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, removeLabelIDs: ["UNREAD"])
                thread.labelIDs.removeAll { $0 == "UNREAD" }
                thread.hasUnread = false
            case .markUnread:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, addLabelIDs: ["UNREAD"])
                if !thread.labelIDs.contains("UNREAD") { thread.labelIDs.append("UNREAD") }
                thread.hasUnread = true
            case .star:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, addLabelIDs: [MailboxRole.starred.rawValue])
                if !thread.labelIDs.contains(MailboxRole.starred.rawValue) { thread.labelIDs.append(MailboxRole.starred.rawValue) }
                thread.isStarred = true
            case .unstar:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, removeLabelIDs: [MailboxRole.starred.rawValue])
                thread.labelIDs.removeAll { $0 == MailboxRole.starred.rawValue }
                thread.isStarred = false
            case .spam:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, addLabelIDs: [MailboxRole.spam.rawValue], removeLabelIDs: [MailboxRole.inbox.rawValue])
                thread.labelIDs = [MailboxRole.spam.rawValue]
            case .unspam:
                _ = try await gmail.modifyThread(for: session, id: thread.gmailThreadID, addLabelIDs: [MailboxRole.inbox.rawValue], removeLabelIDs: [MailboxRole.spam.rawValue])
                thread.labelIDs = [MailboxRole.inbox.rawValue]
            }
            try context.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleRemoteImages(for thread: MailThread) {
        if imageLoadingThreadKeys.contains(thread.key) {
            imageLoadingThreadKeys.remove(thread.key)
        } else {
            imageLoadingThreadKeys.insert(thread.key)
        }
    }

    func shouldLoadRemoteImages(for thread: MailThread, account: MailAccount, context: ModelContext) -> Bool {
        if imageLoadingThreadKeys.contains(thread.key) { return true }
        let sender = thread.senderEmail.lowercased()
        let key = "\(account.accountKey):\(sender)"
        let descriptor = FetchDescriptor<TrustedSender>(predicate: #Predicate { $0.key == key })
        return (try? context.fetch(descriptor).first) != nil
    }

    func trustRemoteImages(for thread: MailThread, account: MailAccount, context: ModelContext) {
        let sender = thread.senderEmail.lowercased()
        let key = "\(account.accountKey):\(sender)"
        let descriptor = FetchDescriptor<TrustedSender>(predicate: #Predicate { $0.key == key })
        if (try? context.fetch(descriptor).first) == nil {
            context.insert(TrustedSender(accountKey: account.accountKey, senderEmail: sender))
            try? context.save()
        }
        imageLoadingThreadKeys.insert(thread.key)
    }

    func createLabel(named name: String, account: MailAccount, context: ModelContext) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        do {
            let label = try await gmail.createLabel(for: GmailAccountSession(account: account), name: trimmedName)
            context.insert(
                MailLabel(
                    accountKey: account.accountKey,
                    gmailLabelID: label.id,
                    name: label.name,
                    unreadCount: label.messagesUnread ?? 0,
                    isSystem: false
                )
            )
            try context.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyLabel(_ gmailLabelID: String, toThreadKey threadKey: String, context: ModelContext) async {
        let key = threadKey
        let threadDescriptor = FetchDescriptor<MailThread>(predicate: #Predicate { $0.key == key })
        guard let thread = try? context.fetch(threadDescriptor).first else { return }
        guard !thread.labelIDs.contains(gmailLabelID) else { return }

        let accountKey = thread.accountKey
        let accountDescriptor = FetchDescriptor<MailAccount>(predicate: #Predicate { $0.accountKey == accountKey })
        guard let account = try? context.fetch(accountDescriptor).first else {
            errorMessage = "The account for this conversation is no longer connected."
            return
        }

        do {
            _ = try await gmail.modifyThread(
                for: GmailAccountSession(account: account),
                id: thread.gmailThreadID,
                addLabelIDs: [gmailLabelID]
            )
            thread.labelIDs.append(gmailLabelID)
            try context.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveGmailFilter(_ rule: RuleRecord, account: MailAccount, context: ModelContext) async {
        guard let payload = ruleEngine.gmailPayload(for: rule.definition) else {
            errorMessage = "This rule uses conditions or actions Gmail Filters do not support. Use a Local Rule instead."
            return
        }
        do {
            let session = GmailAccountSession(account: account)
            let replacement = try await gmail.createFilter(for: session, criteria: payload.0, action: payload.1)
            if let existingID = rule.remoteFilterID {
                try await gmail.deleteFilter(for: session, id: existingID)
            }
            rule.remoteFilterID = replacement.id
            try context.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func unreadInboxCount(context: ModelContext) -> Int {
        let descriptor = FetchDescriptor<MailThread>()
        return ((try? context.fetch(descriptor)) ?? []).filter {
            $0.hasUnread && $0.labelIDs.contains(MailboxRole.inbox.rawValue)
        }.count
    }
}
