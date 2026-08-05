import Foundation
import SwiftData

struct NewInboxMessage: Hashable {
    let accountKey: String
    let threadID: String
    let messageID: String
    let sender: String
    let subject: String
}

@MainActor
final class SyncCoordinator: ObservableObject {
    @Published private(set) var syncStatus: [String: String] = [:]

    private let gmail: GmailAPI

    init(gmail: GmailAPI) {
        self.gmail = gmail
    }

    func syncAll(accounts: [MailAccount], context: ModelContext, rules: RuleEngine) async -> [NewInboxMessage] {
        var notifications: [NewInboxMessage] = []
        for account in accounts where account.isActive {
            do {
                notifications += try await sync(account: account, context: context, rules: rules)
            } catch {
                syncStatus[account.accountKey] = error.localizedDescription
            }
        }
        return notifications
    }

    func sync(account: MailAccount, context: ModelContext, rules: RuleEngine) async throws -> [NewInboxMessage] {
        syncStatus[account.accountKey] = "Syncing…"
        defer { syncStatus[account.accountKey] = nil }

        let notifications: [NewInboxMessage]
        if let historyID = account.lastHistoryID, hasInitialMetadata(for: account, context: context) {
            do {
                notifications = try await partialSync(account: account, historyID: historyID, context: context, rules: rules)
            } catch let error as GmailAPIError where error.isExpiredHistory {
                try await fullSync(account: account, context: context)
                notifications = []
            }
        } else {
            try await fullSync(account: account, context: context)
            notifications = []
        }
        account.lastSyncAt = .now
        try context.save()
        return notifications
    }

    func loadFullThread(_ thread: MailThread, account: MailAccount, context: ModelContext) async throws {
        let remoteThread = try await gmail.thread(for: GmailAccountSession(account: account), id: thread.gmailThreadID, format: "full")
        upsert(thread: remoteThread, account: account, context: context)
        thread.lastOpenedAt = .now
        try context.save()
    }

    func search(account: MailAccount, query: String, context: ModelContext) async throws -> Set<String> {
        let session = GmailAccountSession(account: account)
        var pageToken: String?
        var keys = Set<String>()
        repeat {
            let page = try await gmail.listThreads(for: session, query: query, pageToken: pageToken)
            for reference in page.threads ?? [] {
                let remote = try await gmail.thread(for: session, id: reference.id)
                let thread = upsert(thread: remote, account: account, context: context)
                keys.insert(thread.key)
            }
            pageToken = page.nextPageToken
        } while pageToken != nil
        try context.save()
        return keys
    }

    private func fullSync(account: MailAccount, context: ModelContext) async throws {
        let session = GmailAccountSession(account: account)
        let profile = try await gmail.profile(for: session)
        try await refreshLabels(for: account, context: context)

        var pageToken: String?
        repeat {
            let page = try await gmail.listThreads(for: session, query: "newer_than:30d", pageToken: pageToken)
            for reference in page.threads ?? [] {
                let thread = try await gmail.thread(for: session, id: reference.id)
                upsert(thread: thread, account: account, context: context)
            }
            pageToken = page.nextPageToken
        } while pageToken != nil

        account.lastHistoryID = profile.historyId
        evictExpiredCache(for: account.accountKey, context: context)
        try context.save()
    }

    private func partialSync(
        account: MailAccount,
        historyID: String,
        context: ModelContext,
        rules: RuleEngine
    ) async throws -> [NewInboxMessage] {
        let session = GmailAccountSession(account: account)
        var pageToken: String?
        var latestHistoryID = historyID
        var newMessages: [NewInboxMessage] = []
        var changedThreadIDs = Set<String>()
        var newMessageByThreadID: [String: GmailMessageReference] = [:]

        repeat {
            let page = try await gmail.history(for: session, startingAt: historyID, pageToken: pageToken)
            latestHistoryID = page.historyId ?? latestHistoryID
            for record in page.history ?? [] {
                for addition in record.messagesAdded ?? [] {
                    let message = addition.message
                    changedThreadIDs.insert(message.threadId)
                    newMessageByThreadID[message.threadId] = newMessageByThreadID[message.threadId] ?? message
                }
                for change in record.labelsAdded ?? [] {
                    changedThreadIDs.insert(change.message.threadId)
                }
                for change in record.labelsRemoved ?? [] {
                    changedThreadIDs.insert(change.message.threadId)
                }
                for deletion in record.messagesDeleted ?? [] {
                    changedThreadIDs.insert(deletion.message.threadId)
                }
            }
            pageToken = page.nextPageToken
        } while pageToken != nil

        for threadID in changedThreadIDs {
            do {
                var remoteThread = try await gmail.thread(for: session, id: threadID)
                let receivedMessage = newMessageByThreadID[threadID]
                if receivedMessage != nil, requiresFullContent(account: account, rules: rules, context: context) {
                    remoteThread = try await gmail.thread(for: session, id: threadID, format: "full")
                }
                let snapshot = upsert(thread: remoteThread, account: account, context: context)

                guard let receivedMessage,
                      snapshot.labelIDs.contains(MailboxRole.inbox.rawValue),
                      snapshot.hasUnread
                else { continue }

                let ruleResult = try await rules.applyIncomingRules(
                    account: account,
                    thread: snapshot,
                    messageID: receivedMessage.id,
                    context: context
                )
                if ruleResult.shouldNotify {
                    newMessages.append(
                        NewInboxMessage(
                            accountKey: account.accountKey,
                            threadID: snapshot.gmailThreadID,
                            messageID: receivedMessage.id,
                            sender: snapshot.senderName,
                            subject: snapshot.subject
                        )
                    )
                }
            } catch let error as GmailAPIError where error.isNotFound {
                removeCachedThread(id: threadID, accountKey: account.accountKey, context: context)
            }
        }

        account.lastHistoryID = latestHistoryID
        try await refreshLabels(for: account, context: context)
        evictExpiredCache(for: account.accountKey, context: context)
        return newMessages
    }

    private func refreshLabels(for account: MailAccount, context: ModelContext) async throws {
        let labels = try await gmail.labels(for: GmailAccountSession(account: account))
        upsert(labels: labels, accountKey: account.accountKey, context: context)
    }

    @discardableResult
    private func upsert(thread remote: GmailThreadDTO, account: MailAccount, context: ModelContext) -> MailThread {
        let first = remote.messages.first
        let headers = first?.payload?.headers ?? []
        let subject = header("Subject", in: headers) ?? "(No subject)"
        let from = header("From", in: headers) ?? "Unknown sender"
        let sender = MailAddress.parse(from)
        let recipients = header("To", in: headers) ?? ""
        let latestMessage = remote.messages.max { date(for: $0) < date(for: $1) } ?? first
        let labelIDs = latestMessage?.labelIds ?? []
        let key = "\(account.accountKey):\(remote.id)"
        let bodies = remote.messages.compactMap { MessageBodyExtractor.extract(from: $0.payload)?.plainText ?? MessageBodyExtractor.extract(from: $0.payload)?.html }
        let hasAttachment = remote.messages.contains { payloadHasAttachment($0.payload) }
        let sizeBytes = remote.messages.reduce(0) { $0 + payloadSize($1.payload) }
        let descriptor = FetchDescriptor<MailThread>(predicate: #Predicate { $0.key == key })
        let existing = (try? context.fetch(descriptor))?.first
        let thread = existing ?? MailThread(
            accountKey: account.accountKey,
            gmailThreadID: remote.id,
            subject: subject,
            senderName: sender.name,
            senderEmail: sender.email,
            recipients: recipients,
            snippet: remote.snippet ?? latestMessage?.snippet ?? "",
            cachedBodyText: bodies.joined(separator: "\n"),
            latestDate: date(for: latestMessage),
            labelIDs: labelIDs,
            hasUnread: labelIDs.contains("UNREAD"),
            isStarred: labelIDs.contains(MailboxRole.starred.rawValue),
            hasAttachment: hasAttachment,
            sizeBytes: sizeBytes,
            messageCount: remote.messages.count
        )
        if existing == nil { context.insert(thread) }
        thread.subject = subject
        thread.senderName = sender.name
        thread.senderEmail = sender.email
        thread.recipients = recipients
        thread.snippet = remote.snippet ?? latestMessage?.snippet ?? ""
        if !bodies.isEmpty { thread.cachedBodyText = bodies.joined(separator: "\n") }
        thread.latestDate = date(for: latestMessage)
        thread.labelIDs = labelIDs
        thread.hasUnread = labelIDs.contains("UNREAD")
        thread.isStarred = labelIDs.contains(MailboxRole.starred.rawValue)
        thread.hasAttachment = hasAttachment
        thread.sizeBytes = sizeBytes
        thread.messageCount = remote.messages.count

        for remoteMessage in remote.messages {
            upsert(message: remoteMessage, thread: thread, accountKey: account.accountKey, context: context)
        }
        return thread
    }

    private func upsert(labels: [GmailLabelDTO], accountKey: String, context: ModelContext) {
        for remote in labels {
            let key = "\(accountKey):\(remote.id)"
            let descriptor = FetchDescriptor<MailLabel>(predicate: #Predicate { $0.key == key })
            let label = (try? context.fetch(descriptor))?.first
                ?? MailLabel(
                    accountKey: accountKey,
                    gmailLabelID: remote.id,
                    name: remote.name,
                    unreadCount: remote.messagesUnread ?? 0,
                    isSystem: remote.type == "system"
                )
            if label.modelContext == nil { context.insert(label) }
            label.name = remote.name
            label.unreadCount = remote.messagesUnread ?? 0
            label.isSystem = remote.type == "system"
        }
    }

    private func upsert(message remote: GmailMessageDTO, thread: MailThread, accountKey: String, context: ModelContext) {
        let key = "\(accountKey):\(remote.id)"
        let descriptor = FetchDescriptor<MailMessage>(predicate: #Predicate { $0.key == key })
        let headers = remote.payload?.headers ?? []
        let message = (try? context.fetch(descriptor))?.first
            ?? MailMessage(
                accountKey: accountKey,
                gmailMessageID: remote.id,
                threadKey: thread.key,
                sender: header("From", in: headers) ?? thread.senderEmail,
                recipients: header("To", in: headers) ?? "",
                date: date(for: remote)
            )
        if message.modelContext == nil { context.insert(message) }
        message.sender = header("From", in: headers) ?? thread.senderEmail
        message.recipients = header("To", in: headers) ?? ""
        message.date = date(for: remote)
        if let body = MessageBodyExtractor.extract(from: remote.payload) {
            message.bodyHTML = body.html
            message.bodyPlainText = body.plainText
            message.isBodyCached = body.html != nil || body.plainText != nil
        }
    }

    private func evictExpiredCache(for accountKey: String, context: ModelContext) {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .distantPast
        let descriptor = FetchDescriptor<MailThread>(predicate: #Predicate {
            $0.accountKey == accountKey && $0.latestDate < cutoff && ($0.lastOpenedAt == nil || $0.lastOpenedAt! < cutoff)
        })
        for thread in (try? context.fetch(descriptor)) ?? [] {
            deleteCachedThread(thread, context: context)
        }
    }

    private func removeCachedThread(id: String, accountKey: String, context: ModelContext) {
        let key = "\(accountKey):\(id)"
        let descriptor = FetchDescriptor<MailThread>(predicate: #Predicate { $0.key == key })
        guard let thread = (try? context.fetch(descriptor))?.first else { return }
        deleteCachedThread(thread, context: context)
    }

    private func deleteCachedThread(_ thread: MailThread, context: ModelContext) {
        let threadKey = thread.key
        let messageDescriptor = FetchDescriptor<MailMessage>(predicate: #Predicate {
            $0.threadKey == threadKey
        })
        for message in (try? context.fetch(messageDescriptor)) ?? [] {
            let messageKey = message.key
            let attachmentDescriptor = FetchDescriptor<AttachmentMetadata>(predicate: #Predicate {
                $0.messageKey == messageKey
            })
            for attachment in (try? context.fetch(attachmentDescriptor)) ?? [] {
                context.delete(attachment)
            }
            context.delete(message)
        }
        context.delete(thread)
    }

    /// Labels are fetched as part of every full sync. Their absence means this
    /// account has never completed its initial mailbox download, including
    /// accounts created by the early history-marker bug.
    private func hasInitialMetadata(for account: MailAccount, context: ModelContext) -> Bool {
        let accountKey = account.accountKey
        let descriptor = FetchDescriptor<MailLabel>(predicate: #Predicate {
            $0.accountKey == accountKey
        })
        return !((try? context.fetch(descriptor)) ?? []).isEmpty
    }

    private func header(_ name: String, in headers: [GmailHeader]) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func date(for message: GmailMessageDTO?) -> Date {
        guard let milliseconds = message?.internalDate.flatMap(Double.init) else { return .now }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    private func requiresFullContent(account: MailAccount, rules: RuleEngine, context: ModelContext) -> Bool {
        rules.requiresFullContent(accountKey: account.accountKey, context: context)
    }

    private func payloadHasAttachment(_ payload: GmailPayload?) -> Bool {
        guard let payload else { return false }
        if !(payload.filename ?? "").isEmpty, payload.body?.attachmentId != nil { return true }
        return (payload.parts ?? []).contains { payloadHasAttachment($0) }
    }

    private func payloadSize(_ payload: GmailPayload?) -> Int {
        guard let payload else { return 0 }
        return (payload.body?.size ?? 0) + (payload.parts ?? []).reduce(0) { $0 + payloadSize($1) }
    }
}

enum MailAddress {
    static func parse(_ raw: String) -> (name: String, email: String) {
        guard let start = raw.lastIndex(of: "<"), let end = raw.lastIndex(of: ">"), start < end else {
            return (raw, raw)
        }
        let name = raw[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
        let email = raw[raw.index(after: start)..<end]
        return (name.isEmpty ? String(email) : name, String(email))
    }
}
