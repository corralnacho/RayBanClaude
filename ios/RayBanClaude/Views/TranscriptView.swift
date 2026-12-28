import SwiftUI

/// The whole conversation, newest at the bottom
struct HistoryView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.transcript.isEmpty {
                    Text("Todavía no hay nada.").font(.system(size: 18)).foregroundStyle(Color.hudMuted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    messages
                }
            }
            .background(Color.hudBackground.ignoresSafeArea())
            .navigationTitle("Historial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Listo") { dismiss() }.fontWeight(.semibold) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Borrar", role: .destructive) { viewModel.resetConversation() }.disabled(viewModel.transcript.isEmpty)
                }
            }
        }
    }

    private var messages: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(viewModel.transcript) { message in
                    MessageBubble(message: message, fileRequest: viewModel.bridge.fileRequest).id(message.id)
                }
            }
            .padding(16)
        }
        .defaultScrollAnchor(.bottom)
    }
}

struct MessageBubble: View {
    let message: TranscriptMessage
    let fileRequest: @MainActor (String) -> URLRequest?

    var body: some View {
        switch message.role {
        case .system:
            Text(message.text)
                .font(.hudSmall(11))
                .foregroundStyle(Color.hudMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
        case .user, .assistant:
            bubble
        }
    }

    private var isUser: Bool { message.role == .user }

    private var bubble: some View {
        HStack {
            if isUser { Spacer(minLength: 50) }
            VStack(alignment: .leading, spacing: 6) {
                Text(message.text)
                    .font(.system(size: 17))
                    .foregroundStyle(isUser ? Color.hudBackground : Color.hudInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ForEach(message.attachments) { attachment in
                    AttachmentView(attachment: attachment, request: fileRequest(attachment.path))
                }
                if isUser && !message.delivered {
                    Label("Enviando", systemImage: "clock").font(.system(size: 13)).foregroundStyle(Color.hudBackground.opacity(0.85))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isUser ? Color.hudAccent : Color.hudSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if !isUser { Spacer(minLength: 50) }
        }
    }
}

/// Attachment from Claude: images are loaded with the token and displayed, otherwise just the name.
struct AttachmentView: View {
    let attachment: Attachment
    let request: URLRequest?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 200, maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius))
                    .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius).strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
            } else {
                Label(attachment.name, systemImage: attachment.isImage ? "photo" : "paperclip")
                    .font(.hudSmall(11))
                    .foregroundStyle(Color.hudInk.opacity(0.85))
            }
        }
        .task(id: attachment.path) {
            guard attachment.isImage, let request,
                  let result = try? await URLSession.shared.data(for: request),
                  (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return }
            image = UIImage(data: result.0)
        }
    }
}
