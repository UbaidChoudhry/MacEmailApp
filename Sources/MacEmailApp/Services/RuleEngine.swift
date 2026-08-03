import Foundation
import SwiftData

struct RuleApplicationResult {
    var shouldNotify = true
    var appliedRuleCount = 0
}

@MainActor
final class RuleEngine {
    private let gmail: GmailAPI

    init(gmail: GmailAPI) {
        self.gmail = gmail
    }

    func applyIncomingRules(
        account: MailAccount,
        thread: MailThread,
        messageID: String,
        context: ModelContext
    ) async throws -> RuleApplicationResult {
        let accountKey = account.accountKey
        let localStorage = RuleStorage.local.rawValue
        let descriptor = FetchDescriptor<RuleRecord>(
            predicate: #Predicate { $0.accountKey == accountKey && $0.storageRawValue == localStorage && $0.isEnabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        let records = try context.fetch(descriptor)
        guard !records.isEmpty else { return .init() }

        var result = RuleApplicationResult()
        var labelsToAdd = Set<String>()
        var labelsToRemove = Set<String>()
        for record in records {
            let definition = record.definition
            guard matches(definition, thread: thread) else { continue }
            result.appliedRuleCount += 1
            for action in definition.actions {
                switch action.kind {
                case .applyLabel:
                    if let labelID = action.labelID { labelsToAdd.insert(labelID) }
                case .moveToLabel:
                    if let labelID = action.labelID { labelsToAdd.insert(labelID) }
                    labelsToRemove.insert(MailboxRole.inbox.rawValue)
                case .archive:
                    labelsToRemove.insert(MailboxRole.inbox.rawValue)
                case .star:
                    labelsToAdd.insert(MailboxRole.starred.rawValue)
                case .markRead:
                    labelsToRemove.insert("UNREAD")
                case .markUnread:
                    labelsToAdd.insert("UNREAD")
                case .notify:
                    result.shouldNotify = true
                }
            }
            if definition.stopProcessing { break }
        }

        if !labelsToAdd.isEmpty || !labelsToRemove.isEmpty {
            let session = GmailAccountSession(account: account)
            _ = try await gmail.modifyThread(
                for: session,
                id: thread.gmailThreadID,
                addLabelIDs: labelsToAdd.sorted(),
                removeLabelIDs: labelsToRemove.sorted()
            )
            thread.labelIDs = Array(Set(thread.labelIDs).union(labelsToAdd).subtracting(labelsToRemove))
            thread.hasUnread = thread.labelIDs.contains("UNREAD")
            thread.isStarred = thread.labelIDs.contains(MailboxRole.starred.rawValue)
        }
        return result
    }

    func runNow(
        account: MailAccount,
        query: String?,
        context: ModelContext
    ) async throws -> Int {
        var pageToken: String?
        var applied = 0
        let session = GmailAccountSession(account: account)
        let needsFullContent = requiresFullContent(accountKey: account.accountKey, context: context)
        repeat {
            let page = try await gmail.listThreads(for: session, query: query, pageToken: pageToken)
            for reference in page.threads ?? [] {
                let key = "\(account.accountKey):\(reference.id)"
                var bodyText: String?
                if needsFullContent {
                    let remote = try await gmail.thread(for: session, id: reference.id, format: "full")
                    bodyText = remote.messages.compactMap {
                        MessageBodyExtractor.extract(from: $0.payload)?.plainText
                            ?? MessageBodyExtractor.extract(from: $0.payload)?.html
                    }.joined(separator: "\n")
                }
                let descriptor = FetchDescriptor<MailThread>(predicate: #Predicate { $0.key == key })
                guard let thread = try context.fetch(descriptor).first else { continue }
                if let bodyText { thread.cachedBodyText = bodyText }
                let result = try await applyIncomingRules(account: account, thread: thread, messageID: "", context: context)
                applied += result.appliedRuleCount
            }
            pageToken = page.nextPageToken
        } while pageToken != nil
        try context.save()
        return applied
    }

    func gmailPayload(for definition: LocalRuleDefinition) -> (GmailFilterCriteria, GmailFilterAction)? {
        guard definition.matchMode == .all else { return nil }
        var criteria = GmailFilterCriteria()
        for condition in definition.conditions {
            switch condition.kind {
            case .sender: criteria.from = condition.value
            case .recipient: criteria.to = condition.value
            case .subject: criteria.subject = condition.value
            case .hasAttachment: criteria.hasAttachment = condition.value == "true"
            case .size:
                criteria.size = Int(condition.value)
                criteria.sizeComparison = "larger"
            case .body, .readState:
                return nil
            }
        }
        var action = GmailFilterAction()
        for item in definition.actions {
            switch item.kind {
            case .applyLabel, .moveToLabel:
                if let labelID = item.labelID { action.addLabelIds = (action.addLabelIds ?? []) + [labelID] }
                if item.kind == .moveToLabel { action.removeLabelIds = (action.removeLabelIds ?? []) + [MailboxRole.inbox.rawValue] }
            case .archive:
                action.removeLabelIds = (action.removeLabelIds ?? []) + [MailboxRole.inbox.rawValue]
            case .star:
                action.addLabelIds = (action.addLabelIds ?? []) + [MailboxRole.starred.rawValue]
            case .markRead:
                action.removeLabelIds = (action.removeLabelIds ?? []) + ["UNREAD"]
            case .markUnread, .notify:
                return nil
            }
        }
        return (criteria, action)
    }

    func requiresFullContent(accountKey: String, context: ModelContext) -> Bool {
        let localStorage = RuleStorage.local.rawValue
        let descriptor = FetchDescriptor<RuleRecord>(
            predicate: #Predicate { $0.accountKey == accountKey && $0.storageRawValue == localStorage && $0.isEnabled }
        )
        return ((try? context.fetch(descriptor)) ?? []).contains {
            $0.definition.conditions.contains { $0.kind == .body }
        }
    }

    private func matches(_ definition: LocalRuleDefinition, thread: MailThread) -> Bool {
        let values = definition.conditions.map { condition in
            switch condition.kind {
            case .sender:
                return thread.senderName.localizedCaseInsensitiveContains(condition.value)
                    || thread.senderEmail.localizedCaseInsensitiveContains(condition.value)
            case .recipient:
                return thread.recipients.localizedCaseInsensitiveContains(condition.value)
            case .subject:
                return thread.subject.localizedCaseInsensitiveContains(condition.value)
            case .body:
                return (thread.cachedBodyText.isEmpty ? thread.snippet : thread.cachedBodyText)
                    .localizedCaseInsensitiveContains(condition.value)
            case .hasAttachment:
                return thread.hasAttachment == (condition.value == "true")
            case .readState:
                return condition.value == "unread" ? thread.hasUnread : !thread.hasUnread
            case .size:
                if let size = Int(condition.value) {
                    return thread.sizeBytes >= size
                }
                return false
            }
        }
        switch definition.matchMode {
        case .all: return values.allSatisfy { $0 }
        case .any: return values.contains(true)
        }
    }
}
