import InhoBotCore
import SwiftUI

/// Under anything in error on the Digest: what Tech is doing about it. Tech picks errors up by itself within minutes, so the
/// "Send to Tech" button shows only until then; "Sent to Tech" opens Tech's chat.
struct SendToTechButton: View {
    @Environment(AppModel.self) private var app
    let sent: Bool
    var tech: TechNote? = nil
    let send: () async -> String?
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let tech {
                TechLine(tech: tech)
            } else if sending {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Sending to Tech…").font(.caption)
                }
                .foregroundStyle(.secondary)
            } else if sent {
                Button {
                    if let tech = app.agents.first(where: { $0.agentId == AppModel.techAgentId && $0.available }) { app.router.openChat(tech) }
                } label: {
                    Label("Sent to Tech", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.green)
                .accessibilityHint("Opens Tech's chat")
            } else {
                Button {
                    Task {
                        sending = true
                        failure = await send()
                        sending = false
                    }
                } label: {
                    Label("Send to Tech", systemImage: "wrench.and.screwdriver").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.blue)
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
        }
        .padding(.top, 2)
    }
}

/// Tech's line under an error.
struct TechLine: View {
    let tech: TechNote

    var body: some View {
        Label(tech.line, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tech.needsHer ? Color.orange : tech.status == "fixed" ? Color.green : Color.blue)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var symbol: String {
        switch tech.status {
        case "fixed": "checkmark.circle.fill"
        case "waiting": "clock"
        case "needs_owner": "hand.raised.fill"
        default: "wrench.and.screwdriver.fill"
        }
    }
}

/// Swipe a decision card, either way, to open its agent's chat with the card attached, ready for their note. A swipe on
/// a post's pictures still turns the pictures. No swipe for an agent without a chat.
struct SwipeToAsk: ViewModifier {
    @Environment(AppModel.self) private var app
    let card: CardReference

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: true) { ask }
            .swipeActions(edge: .leading, allowsFullSwipe: true) { ask }
    }

    @ViewBuilder
    private var ask: some View {
        if let chat = app.agents.first(where: { $0.agentId == card.agent && $0.available }) {
            Button {
                app.chatModel(for: chat).startNote(about: card)
                app.router.openChat(chat)
            } label: {
                Label("Ask \(card.agentName)", systemImage: "bubble.left.and.text.bubble.right")
            }
            .tint(.blue)
        }
    }
}
