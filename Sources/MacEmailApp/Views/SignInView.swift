import AppKit
import SwiftData
import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            VStack(spacing: 7) {
                Text("Your Gmail, without the clutter")
                    .font(.title2)
                Text("Connect a Google account to read, organize, search, and send mail from this Mac.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            setupStatus
            Button {
                guard let window = NSApplication.shared.keyWindow else {
                    appModel.errorMessage = "Open a MacEmailApp window before signing in."
                    return
                }
                Task { await appModel.connect(presentingWindow: window, context: modelContext) }
            } label: {
                Label(appModel.authStore.isAuthorizing ? "Opening Google…" : "Sign in with Google", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.borderedProminent)
            .disabled(appModel.authStore.isAuthorizing)
            Link("Open setup guide", destination: URL(string: "https://developers.google.com/identity/protocols/oauth2/native-app")!)
                .font(.caption)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var setupStatus: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusRow(
                OAuthConfiguration.load() == nil ? "Google OAuth client is missing locally" : "Google OAuth client configured locally",
                complete: OAuthConfiguration.load() != nil
            )
            statusRow("Gmail connection", complete: false)
        }
        .padding()
        .frame(maxWidth: 420, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func statusRow(_ text: String, complete: Bool) -> some View {
        Label(text, systemImage: complete ? "checkmark.circle.fill" : "exclamationmark.circle")
            .foregroundStyle(complete ? .green : .secondary)
    }
}
