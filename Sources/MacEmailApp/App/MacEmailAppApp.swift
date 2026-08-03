import AppKit
import SwiftData
import SwiftUI

@main
struct MacEmailApp: App {
    @State private var appModel = AppModel()

    private let modelContainer: ModelContainer = {
        let schema = Schema([
            MailAccount.self,
            MailLabel.self,
            MailThread.self,
            MailMessage.self,
            AttachmentMetadata.self,
            DraftRecord.self,
            RuleRecord.self,
            TrustedSender.self,
            NotificationDeduplication.self
        ])
        let configuration = ModelConfiguration("MacEmailApp")
        return try! ModelContainer(for: schema, configurations: configuration)
    }()

    var body: some Scene {
        WindowGroup {
            AppShell()
                .environment(appModel)
                .background(WindowResizeEnforcer())
        }
        .modelContainer(modelContainer)
        .defaultSize(width: 1_260, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Message") {
                    NotificationCenter.default.post(name: .macEmailAppCompose, object: nil)
                }
                .keyboardShortcut("n")
            }
        }
    }
}

private struct WindowResizeEnforcer: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeEnforcingView {
        ResizeEnforcingView()
    }

    func updateNSView(_ nsView: ResizeEnforcingView, context: Context) {}
}

private final class ResizeEnforcingView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.styleMask.insert(.resizable)
        window?.minSize = NSSize(width: 820, height: 540)
    }
}

extension Notification.Name {
    static let macEmailAppCompose = Notification.Name("MacEmailApp.Compose")
}
