import Foundation
import SwiftData

struct ComposeAttachment: Identifiable {
    let id = UUID()
    let filename: String
    let mimeType: String
    let data: Data
}

struct ComposeMessage {
    var to: String
    var cc: String
    var bcc: String
    var subject: String
    var body: String
    var attachments: [ComposeAttachment]
}

enum DraftError: LocalizedError {
    case invalidRecipient

    var errorDescription: String? {
        "Add at least one valid recipient before sending."
    }
}

@MainActor
final class DraftService {
    private let gmail: GmailAPI

    init(gmail: GmailAPI) {
        self.gmail = gmail
    }

    func save(
        _ draft: DraftRecord,
        message: ComposeMessage,
        account: MailAccount,
        context: ModelContext
    ) async throws {
        let raw = try MIMEBuilder.rawMessage(message, from: account.email, signature: account.signature)
        let response = try await gmail.saveDraft(
            for: GmailAccountSession(account: account),
            draftID: draft.gmailDraftID,
            rawMessage: Base64URL.encode(Data(raw.utf8))
        )
        draft.gmailDraftID = response.id
        draft.recipients = message.to
        draft.cc = message.cc
        draft.bcc = message.bcc
        draft.subject = message.subject
        draft.body = message.body
        draft.updatedAt = .now
        draft.sendError = nil
        try context.save()
    }

    func send(
        _ draft: DraftRecord,
        message: ComposeMessage,
        account: MailAccount,
        context: ModelContext
    ) async throws {
        guard MIMEBuilder.hasRecipient(message.to) else { throw DraftError.invalidRecipient }
        do {
            let raw = try MIMEBuilder.rawMessage(message, from: account.email, signature: account.signature)
            try await gmail.sendRawMessage(
                for: GmailAccountSession(account: account),
                rawMessage: Base64URL.encode(Data(raw.utf8))
            )
            context.delete(draft)
            try context.save()
        } catch {
            draft.sendError = error.localizedDescription
            draft.updatedAt = .now
            try context.save()
            throw error
        }
    }
}

enum MIMEBuilder {
    static func hasRecipient(_ value: String) -> Bool {
        value.split(separator: ",").contains { $0.contains("@") }
    }

    static func rawMessage(_ message: ComposeMessage, from: String, signature: String) throws -> String {
        let boundary = "=_MacEmailApp_\(UUID().uuidString)"
        var output = [
            "From: \(header(from))",
            "To: \(header(message.to))",
            message.cc.isEmpty ? nil : "Cc: \(header(message.cc))",
            message.bcc.isEmpty ? nil : "Bcc: \(header(message.bcc))",
            "Subject: \(encodedHeader(message.subject))",
            "MIME-Version: 1.0",
            "Content-Type: multipart/mixed; boundary=\"\(boundary)\"",
            ""
        ].compactMap { $0 }.joined(separator: "\r\n")

        let body = signature.isEmpty ? message.body : "\(message.body)\n\n\(signature)"
        output += "\r\n--\(boundary)\r\n"
        output += "Content-Type: text/plain; charset=utf-8\r\n"
        output += "Content-Transfer-Encoding: base64\r\n\r\n"
        output += wrapped(Data(body.utf8).base64EncodedString()) + "\r\n"

        for attachment in message.attachments {
            let filename = header(attachment.filename)
            output += "--\(boundary)\r\n"
            output += "Content-Type: \(attachment.mimeType); name=\"\(filename)\"\r\n"
            output += "Content-Disposition: attachment; filename=\"\(filename)\"\r\n"
            output += "Content-Transfer-Encoding: base64\r\n\r\n"
            output += wrapped(attachment.data.base64EncodedString()) + "\r\n"
        }
        output += "--\(boundary)--\r\n"
        return output
    }

    private static func header(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    private static func encodedHeader(_ value: String) -> String {
        let clean = header(value)
        if clean.unicodeScalars.allSatisfy({ $0.value < 128 }) { return clean }
        return "=?UTF-8?B?\(Data(clean.utf8).base64EncodedString())?="
    }

    private static func wrapped(_ value: String) -> String {
        stride(from: 0, to: value.count, by: 76).map { start in
            let from = value.index(value.startIndex, offsetBy: start)
            let to = value.index(from, offsetBy: min(76, value.count - start), limitedBy: value.endIndex) ?? value.endIndex
            return String(value[from..<to])
        }.joined(separator: "\r\n")
    }
}
