import Foundation

enum GmailAPIError: LocalizedError {
    case invalidURL
    case http(status: Int, body: String)
    case decoding(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Gmail request URL could not be created."
        case .http(let status, let body): "Gmail returned HTTP \(status): \(body)"
        case .decoding(let error): "Could not decode Gmail data: \(error.localizedDescription)"
        }
    }

    var isExpiredHistory: Bool {
        if case .http(let status, _) = self { return status == 404 }
        return false
    }

    var isNotFound: Bool {
        if case .http(let status, _) = self { return status == 404 }
        return false
    }
}

struct GmailAccountSession: Sendable {
    let accountKey: String
    let authStateKey: String

    @MainActor
    init(account: MailAccount) {
        self.accountKey = account.accountKey
        self.authStateKey = account.authStateKey
    }
}

struct GmailProfile: Decodable {
    let emailAddress: String
    let historyId: String
}

struct GmailLabelDTO: Codable, Identifiable {
    let id: String
    let name: String
    let type: String?
    let messagesUnread: Int?
}

struct GmailThreadListResponse: Decodable {
    let threads: [GmailThreadReference]?
    let nextPageToken: String?
}

struct GmailThreadReference: Decodable, Identifiable {
    let id: String
    let historyId: String?
    let snippet: String?
}

struct GmailThreadDTO: Decodable {
    let id: String
    let historyId: String?
    let snippet: String?
    let messages: [GmailMessageDTO]
}

struct GmailMessageDTO: Decodable, Identifiable {
    let id: String
    let threadId: String
    let labelIds: [String]?
    let snippet: String?
    let internalDate: String?
    let payload: GmailPayload?
}

struct GmailPayload: Decodable {
    let partId: String?
    let mimeType: String?
    let filename: String?
    let headers: [GmailHeader]?
    let body: GmailPartBody?
    let parts: [GmailPayload]?
}

struct GmailHeader: Decodable {
    let name: String
    let value: String
}

struct GmailPartBody: Decodable {
    let attachmentId: String?
    let size: Int?
    let data: String?
}

struct GmailHistoryResponse: Decodable {
    let history: [GmailHistoryRecord]?
    let historyId: String?
    let nextPageToken: String?
}

struct GmailHistoryRecord: Decodable {
    let id: String
    let messagesAdded: [GmailHistoryMessageAdded]?
    let messagesDeleted: [GmailHistoryMessageDeleted]?
    let labelsAdded: [GmailHistoryLabelChange]?
    let labelsRemoved: [GmailHistoryLabelChange]?
}

struct GmailHistoryMessageAdded: Decodable {
    let message: GmailMessageReference
}

struct GmailHistoryMessageDeleted: Decodable {
    let message: GmailMessageReference
}

struct GmailHistoryLabelChange: Decodable {
    let message: GmailMessageReference
    let labelIds: [String]?
}

struct GmailMessageReference: Decodable {
    let id: String
    let threadId: String
    let labelIds: [String]?
}

struct GmailFilterDTO: Codable, Identifiable {
    let id: String?
    let criteria: GmailFilterCriteria
    let action: GmailFilterAction
}

struct GmailFilterCriteria: Codable {
    var from: String?
    var to: String?
    var subject: String?
    var query: String?
    var negatedQuery: String?
    var hasAttachment: Bool?
    var size: Int?
    var sizeComparison: String?
}

struct GmailFilterAction: Codable {
    var addLabelIds: [String]?
    var removeLabelIds: [String]?
}

struct GmailFilterListResponse: Decodable {
    let filter: [GmailFilterDTO]?
}

struct GmailDraftResponse: Decodable {
    let id: String
    let message: GmailDraftMessage?
}

struct GmailDraftMessage: Decodable {
    let id: String?
    let threadId: String?
}

actor GmailAPI {
    private let session: URLSession
    private let authStore: AuthStore
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(authStore: AuthStore, session: URLSession? = nil) {
        self.authStore = authStore
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            self.session = URLSession(configuration: configuration)
        }
    }

    func profile(for account: GmailAccountSession) async throws -> GmailProfile {
        try await request(account: account, path: "profile")
    }

    func labels(for account: GmailAccountSession) async throws -> [GmailLabelDTO] {
        struct Response: Decodable { let labels: [GmailLabelDTO]? }
        let response: Response = try await request(account: account, path: "labels")
        // Gmail's list endpoint omits messagesUnread. Fetch the detail for
        // labels displayed in the sidebar so their unread totals are accurate.
        var detailedLabels: [GmailLabelDTO] = []
        for summary in response.labels ?? [] {
            if summary.id == "INBOX" || summary.type == "user" {
                detailedLabels.append(try await label(for: account, id: summary.id))
            } else {
                detailedLabels.append(summary)
            }
        }
        return detailedLabels
    }

    func label(for account: GmailAccountSession, id: String) async throws -> GmailLabelDTO {
        try await request(account: account, path: "labels/\(id)")
    }

    func createLabel(for account: GmailAccountSession, name: String) async throws -> GmailLabelDTO {
        struct Body: Encodable { let name: String }
        return try await request(account: account, path: "labels", method: "POST", body: AnyEncodable(Body(name: name)))
    }

    func renameLabel(for account: GmailAccountSession, id: String, name: String) async throws -> GmailLabelDTO {
        struct Body: Encodable { let name: String }
        return try await request(account: account, path: "labels/\(id)", method: "PUT", body: AnyEncodable(Body(name: name)))
    }

    func deleteLabel(for account: GmailAccountSession, id: String) async throws {
        try await requestWithoutResponse(account: account, path: "labels/\(id)", method: "DELETE")
    }

    func listThreads(
        for account: GmailAccountSession,
        query: String? = nil,
        labelIDs: [String] = [],
        pageToken: String? = nil,
        maxResults: Int = 100
    ) async throws -> GmailThreadListResponse {
        var parameters = [
            URLQueryItem(name: "maxResults", value: String(min(maxResults, 500)))
        ]
        if let query, !query.isEmpty { parameters.append(.init(name: "q", value: query)) }
        if let pageToken { parameters.append(.init(name: "pageToken", value: pageToken)) }
        parameters += labelIDs.map { URLQueryItem(name: "labelIds", value: $0) }
        return try await request(account: account, path: "threads", query: parameters)
    }

    func thread(for account: GmailAccountSession, id: String, format: String = "metadata") async throws -> GmailThreadDTO {
        try await request(account: account, path: "threads/\(id)", query: [.init(name: "format", value: format)])
    }

    func history(for account: GmailAccountSession, startingAt historyID: String, pageToken: String? = nil) async throws -> GmailHistoryResponse {
        var parameters = [URLQueryItem(name: "startHistoryId", value: historyID)]
        if let pageToken { parameters.append(.init(name: "pageToken", value: pageToken)) }
        return try await request(account: account, path: "history", query: parameters)
    }

    func modifyThread(for account: GmailAccountSession, id: String, addLabelIDs: [String] = [], removeLabelIDs: [String] = []) async throws -> GmailThreadDTO {
        struct Body: Encodable {
            let addLabelIds: [String]
            let removeLabelIds: [String]
        }
        return try await request(
            account: account,
            path: "threads/\(id)/modify",
            method: "POST",
            body: AnyEncodable(Body(addLabelIds: addLabelIDs, removeLabelIds: removeLabelIDs))
        )
    }

    func trashThread(for account: GmailAccountSession, id: String) async throws {
        let _: GmailThreadDTO = try await request(account: account, path: "threads/\(id)/trash", method: "POST")
    }

    func untrashThread(for account: GmailAccountSession, id: String) async throws {
        let _: GmailThreadDTO = try await request(account: account, path: "threads/\(id)/untrash", method: "POST")
    }

    func attachmentData(for account: GmailAccountSession, messageID: String, attachmentID: String) async throws -> Data {
        struct Response: Decodable { let data: String }
        let response: Response = try await request(account: account, path: "messages/\(messageID)/attachments/\(attachmentID)")
        return try Base64URL.decode(response.data)
    }

    func listFilters(for account: GmailAccountSession) async throws -> [GmailFilterDTO] {
        let response: GmailFilterListResponse = try await request(account: account, path: "settings/filters")
        return response.filter ?? []
    }

    func createFilter(for account: GmailAccountSession, criteria: GmailFilterCriteria, action: GmailFilterAction) async throws -> GmailFilterDTO {
        try await request(account: account, path: "settings/filters", method: "POST", body: AnyEncodable(GmailFilterDTO(id: nil, criteria: criteria, action: action)))
    }

    func deleteFilter(for account: GmailAccountSession, id: String) async throws {
        try await requestWithoutResponse(account: account, path: "settings/filters/\(id)", method: "DELETE")
    }

    func saveDraft(for account: GmailAccountSession, draftID: String?, rawMessage: String) async throws -> GmailDraftResponse {
        struct Body: Encodable { let message: Message; struct Message: Encodable { let raw: String } }
        let body = Body(message: .init(raw: rawMessage))
        if let draftID {
            return try await request(account: account, path: "drafts/\(draftID)", method: "PUT", body: AnyEncodable(body))
        }
        return try await request(account: account, path: "drafts", method: "POST", body: AnyEncodable(body))
    }

    func sendRawMessage(for account: GmailAccountSession, rawMessage: String) async throws {
        struct Body: Encodable { let raw: String }
        try await requestWithoutResponse(account: account, path: "messages/send", method: "POST", body: AnyEncodable(Body(raw: rawMessage)))
    }

    private func request<Response: Decodable>(
        account: GmailAccountSession,
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: AnyEncodable? = nil
    ) async throws -> Response {
        let data = try await performRequest(account: account, path: path, method: method, query: query, body: body)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw GmailAPIError.decoding(error)
        }
    }

    private func requestWithoutResponse(
        account: GmailAccountSession,
        path: String,
        method: String,
        query: [URLQueryItem] = [],
        body: AnyEncodable? = nil
    ) async throws {
        _ = try await performRequest(account: account, path: path, method: method, query: query, body: body)
    }

    private func performRequest(
        account: GmailAccountSession,
        path: String,
        method: String,
        query: [URLQueryItem],
        body: AnyEncodable?
    ) async throws -> Data {
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw GmailAPIError.invalidURL }

        let token = try await authStore.accessToken(for: account.authStateKey)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(body)
        }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GmailAPIError.http(status: -1, body: "No HTTP response")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "No error body"
            throw GmailAPIError.http(status: httpResponse.statusCode, body: body)
        }
        return data
    }
}

private struct AnyEncodable: Encodable {
    private let encodeValue: (Encoder) throws -> Void
    init(_ value: some Encodable) {
        encodeValue = value.encode
    }
    func encode(to encoder: Encoder) throws {
        try encodeValue(encoder)
    }
}

enum Base64URL {
    static func decode(_ value: String) throws -> Data {
        var normalized = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        normalized += String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        guard let data = Data(base64Encoded: normalized) else {
            throw GmailAPIError.decoding(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid Base64URL payload.")))
        }
        return data
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
