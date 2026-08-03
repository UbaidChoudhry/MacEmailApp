import Foundation
import SwiftUI
import WebKit

struct ExtractedMessageBody {
    var html: String?
    var plainText: String?
}

enum MessageBodyExtractor {
    static func extract(from payload: GmailPayload?) -> ExtractedMessageBody? {
        guard let payload else { return nil }
        var html: String?
        var plainText: String?
        collect(payload, html: &html, plainText: &plainText)
        guard html != nil || plainText != nil else { return nil }
        return ExtractedMessageBody(html: html, plainText: plainText)
    }

    private static func collect(_ part: GmailPayload, html: inout String?, plainText: inout String?) {
        if let data = part.body?.data, let decoded = try? Base64URL.decode(data), let string = String(data: decoded, encoding: .utf8) {
            switch part.mimeType?.lowercased() {
            case "text/html":
                if html == nil { html = string }
            case "text/plain":
                if plainText == nil { plainText = string }
            default:
                break
            }
        }
        for child in part.parts ?? [] {
            collect(child, html: &html, plainText: &plainText)
        }
    }
}

enum MessageRenderer {
    static func document(html: String?, plainText: String?, loadRemoteImages: Bool) -> String {
        let messageMarkup: String
        if let html, !html.isEmpty {
            messageMarkup = sanitize(html)
        } else {
            messageMarkup = "<pre>\(escape(plainText ?? ""))</pre>"
        }
        let imageSources = loadRemoteImages ? "data: https:" : "data:"
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(imageSources); style-src 'unsafe-inline'; font-src 'none'; media-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'">
        <meta name="referrer" content="no-referrer">
        <style>
          :root { color-scheme: light dark; }
          body { margin: 0; color: light-dark(#1c1c1e, #f2f2f4); background: transparent; font: -apple-system-body; overflow-wrap: anywhere; }
          img { max-width: 100%; height: auto; }
          pre { white-space: pre-wrap; font: -apple-system-body; }
          a { color: #0869d7; }
        </style>
        </head>
        <body>\(messageMarkup)</body>
        </html>
        """
    }

    private static func sanitize(_ html: String) -> String {
        var safe = html
        let blockedTags = ["script", "iframe", "frame", "object", "embed", "form", "base", "meta", "link", "video", "audio"]
        for tag in blockedTags {
            safe = safe.replacingOccurrences(
                of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>|<\(tag)\\b[^>]*/?>",
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        safe = safe.replacingOccurrences(
            of: "\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return safe
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

struct SecureMessageWebView: NSViewRepresentable {
    let html: String?
    let plainText: String?
    let loadRemoteImages: Bool
    let onExternalLink: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onExternalLink: onExternalLink)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        webView.loadHTMLString(
            MessageRenderer.document(html: html, plainText: plainText, loadRemoteImages: loadRemoteImages),
            baseURL: nil
        )
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let onExternalLink: (URL) -> Void

        init(onExternalLink: @escaping (URL) -> Void) {
            self.onExternalLink = onExternalLink
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated else {
                let scheme = navigationAction.request.url?.scheme?.lowercased()
                decisionHandler(scheme == "about" ? .allow : .cancel)
                return
            }

            if let url = MessageRenderer.externalURL(from: navigationAction.request.url) {
                onExternalLink(url)
            }
            decisionHandler(.cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = MessageRenderer.externalURL(from: navigationAction.request.url) {
                onExternalLink(url)
            }
            return nil
        }
    }
}

extension MessageRenderer {
    static func externalURL(from url: URL?) -> URL? {
        guard let url,
              ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return url
    }
}
