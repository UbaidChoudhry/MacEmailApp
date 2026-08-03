import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let account: MailAccount

    @State private var to = ""
    @State private var cc = ""
    @State private var bcc = ""
    @State private var subject = ""
    @State private var bodyText = ""
    @State private var attachments: [ComposeAttachment] = []
    @State private var draft: DraftRecord?
    @State private var showingImporter = false
    @State private var saving = false
    @State private var status = ""
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Text("New Message").fontWeight(.semibold)
                Spacer()
                Button {
                    Task { await send() }
                } label: {
                    Text("Send")
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving)
            }
            .padding()
            .background(.bar)

            Form {
                TextField("To", text: $to)
                TextField("Cc", text: $cc)
                TextField("Bcc", text: $bcc)
                TextField("Subject", text: $subject)
                Divider()
                TextEditor(text: $bodyText)
                    .frame(minHeight: 200)

                if !attachments.isEmpty {
                    ForEach(attachments) { attachment in
                        HStack {
                            Image(systemName: "paperclip")
                            Text(attachment.filename)
                            Spacer()
                            Button(role: .destructive) {
                                attachments.removeAll { $0.id == attachment.id }
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button {
                    showingImporter = true
                } label: {
                    Label("Attach File", systemImage: "paperclip")
                }
                Spacer()
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .background(.bar)
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            for url in (try? result.get()) ?? [] {
                guard url.startAccessingSecurityScopedResource() else { continue }
                defer { url.stopAccessingSecurityScopedResource() }
                guard let data = try? Data(contentsOf: url) else { continue }
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                attachments.append(.init(filename: url.lastPathComponent, mimeType: type, data: data))
            }
        }
        .task {
            let draft = DraftRecord(accountKey: account.accountKey)
            modelContext.insert(draft)
            self.draft = draft
            try? modelContext.save()
        }
        .onChange(of: to) { scheduleSave() }
        .onChange(of: cc) { scheduleSave() }
        .onChange(of: bcc) { scheduleSave() }
        .onChange(of: subject) { scheduleSave() }
        .onChange(of: bodyText) { scheduleSave() }
    }

    private var message: ComposeMessage {
        .init(to: to, cc: cc, bcc: bcc, subject: subject, body: bodyText, attachments: attachments)
    }

    private func scheduleSave() {
        status = "Unsaved changes"
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard let draft, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await appModel.draftService.save(draft, message: message, account: account, context: modelContext)
            status = "Draft saved"
        } catch {
            status = "Saved locally · \(error.localizedDescription)"
        }
    }

    private func send() async {
        guard let draft else { return }
        saving = true
        defer { saving = false }
        do {
            try await appModel.draftService.send(draft, message: message, account: account, context: modelContext)
            dismiss()
        } catch {
            status = error.localizedDescription
        }
    }
}
