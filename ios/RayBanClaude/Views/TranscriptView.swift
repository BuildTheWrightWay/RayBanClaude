import SwiftUI

struct TranscriptView: View {
    let messages: [TranscriptMessage]
    let fileRequest: @MainActor (String) -> URLRequest?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 14) {
                    ForEach(messages) { message in
                        MessageBubble(message: message, fileRequest: fileRequest).id(message.id)
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, AppMetrics.screenPadding)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) { _, lastId in
                guard let lastId else { return }
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(lastId, anchor: .bottom) }
            }
        }
    }
}

struct MessageBubble: View {
    let message: TranscriptMessage
    let fileRequest: @MainActor (String) -> URLRequest?

    var body: some View {
        switch message.role {
        case .system:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
        case .user, .assistant:
            bubble
        }
    }

    private var isUser: Bool { message.role == .user }

    /// Your words in a bubble on the right, Claude's answer as plain text on the left
    private var bubble: some View {
        HStack(spacing: 0) {
            if isUser { Spacer(minLength: 48) }
            VStack(alignment: .leading, spacing: 8) {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(isUser ? Color.white : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ForEach(message.attachments) { attachment in
                    AttachmentView(attachment: attachment, request: fileRequest(attachment.path))
                }
                if !message.toolCalls.isEmpty {
                    Label(message.toolCalls.prefix(2).joined(separator: ", ")
                          + (message.toolCalls.count > 2 ? " +\(message.toolCalls.count - 2)" : ""),
                          systemImage: "wrench.and.screwdriver")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, isUser ? 16 : 0)
            .padding(.vertical, isUser ? 11 : 0)
            .background {
                if isUser {
                    RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous).fill(Color.appAccent)
                }
            }
            .opacity(isUser && !message.delivered ? 0.6 : 1)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(isUser ? "You" : "Claude"): \(message.text)\(isUser && !message.delivered ? ", sending" : "")")
            if !isUser { Spacer(minLength: 24) }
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
                    .frame(maxWidth: 260, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.fieldRadius, style: .continuous))
            } else {
                Label(attachment.name, systemImage: attachment.isImage ? "photo" : "paperclip")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
