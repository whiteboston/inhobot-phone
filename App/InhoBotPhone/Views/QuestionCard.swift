import InhoBotCore
import SwiftUI

/// A question an agent is waiting on (`ask_user`). One single-choice
/// question answers with one tap; several questions or multi-select collect
/// choices first. Skip declines the whole prompt; the agent moves on.
struct QuestionCard: View {
    @Environment(AppModel.self) private var app
    let question: AgentQuestion
    let agentName: String

    @State private var chosen: [String: Set<String>] = [:]
    @State private var other: [String: String] = [:]
    @State private var showOther: Set<String> = []
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
                Text("\(agentName) is asking").font(.subheadline.weight(.semibold))
                Spacer()
                if let expires = question.expiresAt {
                    Text("waits \(expires, style: .relative)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if let message = question.message, !message.isEmpty {
                Text(MessageBubble.render(message)).font(.subheadline)
            }
            if question.needsAnotherClient {
                Text("This one needs a secret or file: answer it in the Control UI on your Mac, or skip it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(question.questions) { item in
                    itemView(item)
                }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button("Skip", role: .cancel) {
                    Task { await run { await app.questions.skip(question, using: app.service) } }
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                Spacer()
                if busy {
                    ProgressView()
                } else if !question.answersWithOneTap && !question.needsAnotherClient {
                    Button("Send answers") {
                        Task { await submit() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isComplete)
                }
            }
            .font(.subheadline)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.orange.opacity(0.5)))
    }

    @ViewBuilder
    private func itemView(_ item: AgentQuestion.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.header.uppercased())
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.15), in: Capsule())
                if item.multiSelect == true {
                    Text("Pick any").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(item.question).font(.body.weight(.semibold))
            ForEach(item.options, id: \.self) { option in
                optionButton(option, in: item)
            }
            if item.isOther == true {
                if showOther.contains(item.id) {
                    HStack {
                        TextField("Your answer", text: Binding(get: { other[item.id] ?? "" }, set: { other[item.id] = $0 }), axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.roundedBorder)
                        if question.answersWithOneTap {
                            Button("Send") {
                                let text = (other[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                Task { await answer([item.id: [text]]) }
                            }
                            .disabled((other[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                        }
                    }
                } else {
                    Button("Other…") { showOther.insert(item.id) }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private func optionButton(_ option: AgentQuestion.Option, in item: AgentQuestion.Item) -> some View {
        let selected = chosen[item.id]?.contains(option.answerValue) ?? false
        return Button {
            if question.answersWithOneTap {
                Task { await answer([item.id: [option.answerValue]]) }
            } else if item.multiSelect == true {
                var set = chosen[item.id] ?? []
                if selected { set.remove(option.answerValue) } else { set.insert(option.answerValue) }
                chosen[item.id] = set
            } else {
                chosen[item.id] = [option.answerValue]
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.body.weight(option.recommended == true ? .semibold : .regular))
                    if let description = option.description, !description.isEmpty {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if option.recommended == true {
                    Text("Recommended").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
                if !question.answersWithOneTap {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(option.recommended == true || selected ? Color.accentColor.opacity(0.6) : Color.clear))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(option.recommended == true ? "\(option.label), recommended" : option.label)
    }

    /// Every question has a choice or typed answer.
    private var isComplete: Bool {
        question.questions.allSatisfy { !(collected[$0.id] ?? []).isEmpty }
    }

    private var collected: [String: [String]] {
        var answers: [String: [String]] = [:]
        for item in question.questions {
            var values = Array(chosen[item.id] ?? [])
            let typed = (other[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if showOther.contains(item.id), !typed.isEmpty {
                values = item.multiSelect == true ? values + [typed] : [typed]
            }
            answers[item.id] = values
        }
        return answers
    }

    private func submit() async {
        await answer(collected)
    }

    private func answer(_ answers: [String: [String]]) async {
        await run { await app.questions.answer(question, with: answers, using: app.service) }
    }

    private func run(_ work: () async -> String?) async {
        busy = true
        failure = await work()
        busy = false
    }
}
