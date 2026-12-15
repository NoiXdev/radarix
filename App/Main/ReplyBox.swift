import RadarixKit
import SwiftUI

/// A Markdown comment, and closing or reopening, for one item with the account that owns its
/// repository. Hidden when no account owns it. Everything is disabled, with a progress indicator,
/// while a write for the item runs. The text is the item's draft in `AppModel`: a failed write keeps
/// it and shows why below, and it is there again when the item is selected again.
struct ReplyBox: View {
    let key: ItemKey
    /// Called after a write went through, so the activity can load again.
    let onWrote: () -> Void

    @Environment(AppModel.self) private var model
    @State private var errorMessage: String?
    /// Set from the click until this view's write returns. `writingKeys` holds the key only once
    /// the request starts, and also covers a write started elsewhere.
    @State private var isWriting = false
    /// False once the view is gone; a late failure then goes to the app-wide alert.
    @State private var isPresent = false

    private var controller: RadarixController { model.controller }

    private var item: Item? { controller.repos[key.repo]?.records[key.number]?.item }

    private var text: String { model.replyDrafts[key] }

    private var draft: Binding<String> {
        Binding(get: { model.replyDrafts[key] }, set: { model.replyDrafts[key] = $0 })
    }

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        content
            .onAppear { isPresent = true }
            .onDisappear { isPresent = false }
    }

    @ViewBuilder private var content: some View {
        if controller.isAssignedToOwner(key) != nil, let item {
            let isBusy = isWriting || controller.writingKeys.contains(key)
            VStack(alignment: .leading, spacing: 8) {
                editor
                HStack(spacing: 8) {
                    stateButton(item)
                    Spacer()
                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button("Comment") {
                        let body = text
                        write { try await controller.postComment(body, on: key) } onSuccess: {
                            model.replyDrafts.removeSent(body, for: key)
                        }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isBlank)
                }
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(isBusy)
        }
    }

    /// Three to eight lines high, growing with the text, then scrolling.
    private var editor: some View {
        // A hidden copy of the text sizes the editor, over three empty lines that set the minimum.
        // The space keeps a trailing newline's line.
        ZStack(alignment: .topLeading) {
            Text(verbatim: " ").lineLimit(3, reservesSpace: true)
            Text(verbatim: text + " ").lineLimit(8)
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hidden()
        .overlay {
            TextEditor(text: draft)
                .scrollContentBackground(.hidden)
        }
        .font(.body)
        .padding(4)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    @ViewBuilder private func stateButton(_ item: Item) -> some View {
        switch item.status {
        case .open:
            if item.kind == .issue {
                Menu("Close") {
                    Button("Close as completed") { setState(.close(.completed)) }
                    Button("Close as not planned") { setState(.close(.notPlanned)) }
                }
                .fixedSize()
            } else {
                Button("Close") { setState(.close(nil)) }
            }
        case .closed:
            Button("Reopen") { setState(.reopen) }
        case .merged:
            EmptyView()
        }
    }

    private func setState(_ change: StateChange) {
        write { try await controller.setState(change, of: key) } onSuccess: {}
    }

    /// Runs one write. Success, including a write whose item could not be read back, reports to
    /// `onWrote`; a failure leaves the draft as it is, also when the selection changed meanwhile.
    private func write(
        _ send: @escaping @MainActor () async throws -> Void, onSuccess: @escaping @MainActor () -> Void
    ) {
        // The controller drops a write while another runs for the item and returns as if it went
        // through, which would clear the text of a comment never sent.
        guard !isWriting, !controller.writingKeys.contains(key) else { return }
        isWriting = true
        errorMessage = nil
        Task {
            defer { isWriting = false }
            do {
                try await send()
                onSuccess()
                onWrote()
            } catch {
                if isPresent {
                    errorMessage = AppModel.message(for: error)
                } else {
                    model.reportAssignFailure(error, key: key)
                }
            }
        }
    }
}

#Preview("Reply box") {
    ReplyBox(key: PreviewSamples.entries[1].id, onWrote: {})
        .padding()
        .frame(width: 380)
}
