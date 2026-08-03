import Foundation
import SwiftData

enum MailboxRole: String, Codable, CaseIterable, Identifiable {
    case focused = "FOCUSED"
    case allMail = "ALL"
    case inbox = "INBOX"
    case starred = "STARRED"
    case sent = "SENT"
    case drafts = "DRAFT"
    case trash = "TRASH"
    case spam = "SPAM"

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum FocusedInbox {
    static let excludedCategoryLabelIDs: Set<String> = [
        "CATEGORY_PROMOTIONS",
        "CATEGORY_SOCIAL",
        "CATEGORY_UPDATES"
    ]

    static func includes(labels: [String]) -> Bool {
        labels.contains(MailboxRole.inbox.rawValue)
            && excludedCategoryLabelIDs.isDisjoint(with: labels)
    }
}

enum RuleStorage: String, Codable, CaseIterable, Identifiable {
    case local
    case gmail

    var id: String { rawValue }
    var title: String { self == .local ? "Local Rules" : "Gmail Filters" }
}

enum RuleMatchMode: String, Codable, CaseIterable, Identifiable {
    case all
    case any

    var id: String { rawValue }
}

enum RuleConditionKind: String, Codable, CaseIterable, Identifiable {
    case sender, recipient, subject, body, hasAttachment, readState, size
    var id: String { rawValue }
}

enum RuleActionKind: String, Codable, CaseIterable, Identifiable {
    case applyLabel, moveToLabel, archive, star, markRead, markUnread, notify
    var id: String { rawValue }
}

struct LocalRuleCondition: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: RuleConditionKind
    var value: String
}

struct LocalRuleAction: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: RuleActionKind
    var labelID: String?
}

struct LocalRuleDefinition: Codable, Hashable {
    var matchMode: RuleMatchMode
    var conditions: [LocalRuleCondition]
    var actions: [LocalRuleAction]
    var stopProcessing: Bool
}

enum MailJSON {
    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, fallback: T) -> T {
        (try? JSONDecoder().decode(type, from: data)) ?? fallback
    }
}

@Model
final class MailAccount {
    @Attribute(.unique) var accountKey: String
    var email: String
    var displayName: String
    var authStateKey: String
    var lastHistoryID: String?
    var lastSyncAt: Date?
    var isActive: Bool
    var signature: String

    init(email: String, displayName: String, authStateKey: String = UUID().uuidString, isActive: Bool = true) {
        self.accountKey = email.lowercased()
        self.email = email
        self.displayName = displayName
        self.authStateKey = authStateKey
        self.isActive = isActive
        self.signature = ""
    }
}

@Model
final class MailLabel {
    @Attribute(.unique) var key: String
    var accountKey: String
    var gmailLabelID: String
    var name: String
    var unreadCount: Int
    var isSystem: Bool

    init(accountKey: String, gmailLabelID: String, name: String, unreadCount: Int = 0, isSystem: Bool = false) {
        self.key = "\(accountKey):\(gmailLabelID)"
        self.accountKey = accountKey
        self.gmailLabelID = gmailLabelID
        self.name = name
        self.unreadCount = unreadCount
        self.isSystem = isSystem
    }
}

@Model
final class MailThread {
    @Attribute(.unique) var key: String
    var accountKey: String
    var gmailThreadID: String
    var subject: String
    var senderName: String
    var senderEmail: String
    var recipients: String
    var snippet: String
    var cachedBodyText: String
    var latestDate: Date
    var labelIDsData: Data
    var hasUnread: Bool
    var isStarred: Bool
    var hasAttachment: Bool
    var sizeBytes: Int
    var messageCount: Int
    var lastOpenedAt: Date?

    init(accountKey: String, gmailThreadID: String, subject: String, senderName: String, senderEmail: String, recipients: String = "", snippet: String, cachedBodyText: String = "", latestDate: Date, labelIDs: [String], hasUnread: Bool, isStarred: Bool, hasAttachment: Bool = false, sizeBytes: Int = 0, messageCount: Int) {
        self.key = "\(accountKey):\(gmailThreadID)"
        self.accountKey = accountKey
        self.gmailThreadID = gmailThreadID
        self.subject = subject
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.recipients = recipients
        self.snippet = snippet
        self.cachedBodyText = cachedBodyText
        self.latestDate = latestDate
        self.labelIDsData = MailJSON.encode(labelIDs)
        self.hasUnread = hasUnread
        self.isStarred = isStarred
        self.hasAttachment = hasAttachment
        self.sizeBytes = sizeBytes
        self.messageCount = messageCount
    }

    var labelIDs: [String] {
        get { MailJSON.decode([String].self, from: labelIDsData, fallback: []) }
        set { labelIDsData = MailJSON.encode(newValue) }
    }
}

@Model
final class MailMessage {
    @Attribute(.unique) var key: String
    var accountKey: String
    var threadKey: String
    var gmailMessageID: String
    var sender: String
    var recipients: String
    var date: Date
    var bodyHTML: String?
    var bodyPlainText: String?
    var isBodyCached: Bool
    var lastOpenedAt: Date?

    init(accountKey: String, gmailMessageID: String, threadKey: String, sender: String, recipients: String, date: Date) {
        self.key = "\(accountKey):\(gmailMessageID)"
        self.accountKey = accountKey
        self.gmailMessageID = gmailMessageID
        self.threadKey = threadKey
        self.sender = sender
        self.recipients = recipients
        self.date = date
        self.isBodyCached = false
    }
}

@Model
final class AttachmentMetadata {
    @Attribute(.unique) var key: String
    var messageKey: String
    var filename: String
    var mimeType: String
    var size: Int
    var gmailAttachmentID: String?

    init(messageKey: String, filename: String, mimeType: String, size: Int, gmailAttachmentID: String?) {
        self.key = "\(messageKey):\(gmailAttachmentID ?? filename)"
        self.messageKey = messageKey
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.gmailAttachmentID = gmailAttachmentID
    }
}

@Model
final class DraftRecord {
    @Attribute(.unique) var key: String
    var accountKey: String
    var gmailDraftID: String?
    var recipients: String
    var cc: String
    var bcc: String
    var subject: String
    var body: String
    var updatedAt: Date
    var sendError: String?

    init(accountKey: String, gmailDraftID: String? = nil, recipients: String = "", cc: String = "", bcc: String = "", subject: String = "", body: String = "") {
        self.key = "\(accountKey):\(gmailDraftID ?? UUID().uuidString)"
        self.accountKey = accountKey
        self.gmailDraftID = gmailDraftID
        self.recipients = recipients
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.updatedAt = .now
    }
}

@Model
final class RuleRecord {
    @Attribute(.unique) var key: String
    var accountKey: String
    var remoteFilterID: String?
    var name: String
    var storageRawValue: String
    var sortOrder: Int
    var isEnabled: Bool
    var definitionData: Data

    init(accountKey: String, remoteFilterID: String? = nil, name: String, storage: RuleStorage, sortOrder: Int, isEnabled: Bool = true, definition: LocalRuleDefinition) {
        self.key = "\(accountKey):\(storage.rawValue):\(remoteFilterID ?? UUID().uuidString)"
        self.accountKey = accountKey
        self.remoteFilterID = remoteFilterID
        self.name = name
        self.storageRawValue = storage.rawValue
        self.sortOrder = sortOrder
        self.isEnabled = isEnabled
        self.definitionData = MailJSON.encode(definition)
    }

    var storage: RuleStorage { RuleStorage(rawValue: storageRawValue) ?? .local }
    var definition: LocalRuleDefinition {
        get { MailJSON.decode(LocalRuleDefinition.self, from: definitionData, fallback: .init(matchMode: .all, conditions: [], actions: [], stopProcessing: false)) }
        set { definitionData = MailJSON.encode(newValue) }
    }
}

@Model
final class TrustedSender {
    @Attribute(.unique) var key: String
    var accountKey: String
    var senderEmail: String

    init(accountKey: String, senderEmail: String) {
        self.accountKey = accountKey
        self.senderEmail = senderEmail.lowercased()
        self.key = "\(accountKey):\(senderEmail.lowercased())"
    }
}

@Model
final class NotificationDeduplication {
    @Attribute(.unique) var key: String
    var accountKey: String
    var gmailMessageID: String
    var notifiedAt: Date

    init(accountKey: String, gmailMessageID: String) {
        self.accountKey = accountKey
        self.gmailMessageID = gmailMessageID
        self.key = "\(accountKey):\(gmailMessageID)"
        self.notifiedAt = .now
    }
}
