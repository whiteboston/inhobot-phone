import Foundation

// Agent questions (`ask_user`). Field names follow `QuestionRecordSchema`,
// `QuestionResolveParamsSchema` and `QuestionResolvedEventSchema` in OpenClaw
// 2026.12.11. Records are decoded leniently: only what the card needs.
//
// Scope: `question.*` needs `operator.questions`, or `operator.sessions.write`
// (which `operator.write` grants) for ordinary questions from runs in the
// caller's own sessions: the app's chats (docs/gateway/operator-scopes.md).

/// One `ask_user` prompt: one to three questions the agent waits on.
public struct AgentQuestion: Codable, Sendable, Equatable, Identifiable {
    public struct Option: Codable, Sendable, Equatable, Hashable {
        public var label: String
        public var description: String?
        public var recommended: Bool?
        /// What the answer carries when set; otherwise the label.
        public var value: String?

        public init(label: String, description: String? = nil, recommended: Bool? = nil, value: String? = nil) {
            self.label = label
            self.description = description
            self.recommended = recommended
            self.value = value
        }

        public var answerValue: String { value ?? label }
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        /// A short chip label (up to 12 characters).
        public var header: String
        public var question: String
        public var options: [Option]
        /// A free-text "Other" answer is allowed.
        public var isOther: Bool?
        public var multiSelect: Bool?
        /// Secret prompts are never answered from the phone.
        public var isSecret: Bool?

        public init(id: String, header: String, question: String, options: [Option], isOther: Bool? = nil,
                    multiSelect: Bool? = nil, isSecret: Bool? = nil) {
            self.id = id
            self.header = header
            self.question = question
            self.options = options
            self.isOther = isOther
            self.multiSelect = multiSelect
            self.isSecret = isSecret
        }
    }

    public var id: String
    /// Optional context shown above the questions.
    public var message: String?
    public var questions: [Item]
    public var agentId: String?
    public var sessionKey: String?
    public var runId: String?
    public var createdAtMs: Int64?
    public var expiresAtMs: Int64?
    /// pending, answered, cancelled or expired.
    public var status: String?

    public init(id: String, message: String? = nil, questions: [Item], agentId: String? = nil, sessionKey: String? = nil,
                runId: String? = nil, createdAtMs: Int64? = nil, expiresAtMs: Int64? = nil, status: String? = "pending") {
        self.id = id
        self.message = message
        self.questions = questions
        self.agentId = agentId
        self.sessionKey = sessionKey
        self.runId = runId
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
        self.status = status
    }

    public var isPending: Bool { status == nil || status == "pending" }

    public var expiresAt: Date? { expiresAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } }

    /// Something only a person at a full client can do (a secret): the phone
    /// offers Skip only.
    public var needsAnotherClient: Bool { questions.contains { $0.isSecret == true } }

    /// One tap answers it: a single single-choice question.
    public var answersWithOneTap: Bool {
        questions.count == 1 && questions[0].multiSelect != true && !needsAnotherClient
    }
}

public struct QuestionListResult: Codable, Sendable, Equatable {
    public var questions: [AgentQuestion]
}

/// `question.resolve` with answers: question id → chosen values (or free text).
public struct QuestionAnswerParams: Codable, Sendable, Equatable {
    public struct Answers: Codable, Sendable, Equatable {
        public var answers: [String: [String]]
    }

    public var id: String
    public var answers: Answers
    public var resolvedBy: String?

    public init(id: String, answers: [String: [String]], resolvedBy: String? = nil) {
        self.id = id
        self.answers = Answers(answers: answers)
        self.resolvedBy = resolvedBy
    }
}

/// `question.resolve` that skips (declines) the whole prompt.
public struct QuestionCancelParams: Codable, Sendable, Equatable {
    public var id: String
    public var cancel: Bool
    public var resolvedBy: String?

    public init(id: String, resolvedBy: String? = nil) {
        self.id = id
        self.cancel = true
        self.resolvedBy = resolvedBy
    }
}

/// `question.resolved`: answered, cancelled or expired.
public struct QuestionResolvedEvent: Codable, Sendable, Equatable {
    public var id: String
    public var status: String
    public var answers: QuestionAnswerParams.Answers?
}

/// What the chat service forwards from the Gateway's question events.
public enum QuestionEvent: Sendable, Equatable {
    case requested(AgentQuestion)
    case resolved(QuestionResolvedEvent)
}
