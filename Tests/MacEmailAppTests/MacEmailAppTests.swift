import XCTest
@testable import MacEmailApp

final class MacEmailAppTests: XCTestCase {
    func testBase64URLRoundTrip() throws {
        let original = Data("hello+/=_gmail".utf8)
        let encoded = Base64URL.encode(original)

        XCTAssertFalse(encoded.contains("+"))
        XCTAssertFalse(encoded.contains("/"))
        XCTAssertFalse(encoded.contains("="))
        XCTAssertEqual(try Base64URL.decode(encoded), original)
    }

    func testMIMEBuilderRemovesInjectedHeaders() throws {
        let message = ComposeMessage(
            to: "person@example.com\r\nBcc: hidden@example.com",
            cc: "",
            bcc: "",
            subject: "Hello\r\nBcc: hidden@example.com",
            body: "Body",
            attachments: []
        )

        let raw = try MIMEBuilder.rawMessage(message, from: "me@example.com", signature: "")

        XCTAssertTrue(raw.contains("To: person@example.comBcc: hidden@example.com"))
        XCTAssertFalse(raw.contains("\r\nBcc: hidden@example.com"))
        XCTAssertTrue(raw.contains("Subject: HelloBcc: hidden@example.com"))
    }

    func testMessageRendererBlocksActiveContentAndRemoteImagesByDefault() {
        let document = MessageRenderer.document(
            html: #"<script>alert(1)</script><iframe src="https://evil.test"></iframe><img src="https://tracker.test/pixel">"#,
            plainText: nil,
            loadRemoteImages: false
        )

        XCTAssertFalse(document.localizedCaseInsensitiveContains("<script"))
        XCTAssertFalse(document.localizedCaseInsensitiveContains("<iframe"))
        XCTAssertTrue(document.contains("img-src data:"))
        XCTAssertTrue(document.contains("connect-src 'none'"))
    }

    func testMessageRendererAllowsOnlySafeExternalLinkSchemes() {
        XCTAssertNotNil(MessageRenderer.externalURL(from: URL(string: "https://example.com")))
        XCTAssertNotNil(MessageRenderer.externalURL(from: URL(string: "http://example.com")))
        XCTAssertNotNil(MessageRenderer.externalURL(from: URL(string: "mailto:person@example.com")))
        XCTAssertNil(MessageRenderer.externalURL(from: URL(string: "data:text/html,unsafe")))
        XCTAssertNil(MessageRenderer.externalURL(from: URL(string: "file:///etc/passwd")))
        XCTAssertNil(MessageRenderer.externalURL(from: URL(string: "javascript:alert(1)")))
    }

    func testMessageRendererLoadsOnlyHTTPSRemoteImages() {
        let document = MessageRenderer.document(
            html: #"<img src="https://images.example/pixel"><img src="http://cleartext.example/pixel">"#,
            plainText: nil,
            loadRemoteImages: true
        )

        XCTAssertTrue(document.contains("img-src data: https:"))
        XCTAssertFalse(document.contains("https: http:"))
    }

    func testRuleDefinitionsRoundTrip() {
        let rule = LocalRuleDefinition(
            matchMode: .all,
            conditions: [.init(kind: .sender, value: "maya@example.com")],
            actions: [.init(kind: .archive, labelID: nil)],
            stopProcessing: true
        )

        let data = MailJSON.encode(rule)
        let decoded = MailJSON.decode(
            LocalRuleDefinition.self,
            from: data,
            fallback: .init(matchMode: .any, conditions: [], actions: [], stopProcessing: false)
        )

        XCTAssertEqual(decoded, rule)
    }

    func testMailAddressParserHandlesDisplayName() {
        let address = MailAddress.parse("Maya Chen <maya@example.com>")

        XCTAssertEqual(address.name, "Maya Chen")
        XCTAssertEqual(address.email, "maya@example.com")
    }

    func testFocusedInboxExcludesGmailCategoryMail() {
        XCTAssertTrue(FocusedInbox.includes(labels: ["INBOX", "UNREAD"]))
        XCTAssertFalse(FocusedInbox.includes(labels: ["INBOX", "CATEGORY_PROMOTIONS"]))
        XCTAssertFalse(FocusedInbox.includes(labels: ["INBOX", "CATEGORY_SOCIAL"]))
        XCTAssertFalse(FocusedInbox.includes(labels: ["INBOX", "CATEGORY_UPDATES"]))
        XCTAssertFalse(FocusedInbox.includes(labels: ["CATEGORY_PERSONAL"]))
    }

    func testGmailHistoryDecodesLabelChanges() throws {
        let json = """
        {
          "history": [{
            "id": "42",
            "labelsAdded": [{
              "message": { "id": "message-1", "threadId": "thread-1" },
              "labelIds": ["SPAM"]
            }],
            "labelsRemoved": [{
              "message": { "id": "message-1", "threadId": "thread-1" },
              "labelIds": ["INBOX"]
            }]
          }],
          "historyId": "43"
        }
        """

        let history = try JSONDecoder().decode(GmailHistoryResponse.self, from: Data(json.utf8))
        XCTAssertEqual(history.history?.first?.labelsAdded?.first?.message.threadId, "thread-1")
        XCTAssertEqual(history.history?.first?.labelsAdded?.first?.labelIds, ["SPAM"])
        XCTAssertEqual(history.history?.first?.labelsRemoved?.first?.labelIds, ["INBOX"])
    }
}
