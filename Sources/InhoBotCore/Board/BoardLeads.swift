import Foundation

/// An open lead (`GET /api/leads`), shown at the top of Home until the owner taps Done. What the person wrote is outside
/// text.
public struct BoardLead: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let at: String
    public let title: String
    public let business: String
    public let name: String
    public let email: String
    public let phone: String
    public let wants: String
    public let message: String
    public let sponsor: Bool
    public let fromApp: Bool
    /// Why the spam check couldn't look at it, or "".
    public let flag: String
    /// The approved text message, ready to send, or "".
    public let text: String
    /// When our approved first email went out by itself, or "".
    public let emailedAt: String
    /// Where a looked-up number came from: "account", "listing", or nil when they gave it themselves.
    public let phoneFrom: String?
    /// `text` is a draft for them to change, not one of their approved texts.
    public let textDraft: Bool?

    enum CodingKeys: String, CodingKey {
        case id, at, title, business, name, email, phone, wants, message, sponsor, flag, text
        case fromApp = "from_app"
        case emailedAt = "emailed_at"
        case phoneFrom = "phone_from"
        case textDraft = "text_draft"
    }

    public init(id: String, at: String, title: String, business: String = "", name: String = "", email: String = "", phone: String = "",
                wants: String = "", message: String = "", sponsor: Bool = false, fromApp: Bool = false, flag: String = "", text: String = "",
                emailedAt: String = "", phoneFrom: String? = nil, textDraft: Bool? = nil) {
        self.id = id; self.at = at; self.title = title; self.business = business; self.name = name; self.email = email
        self.phone = phone; self.wants = wants; self.message = message; self.sponsor = sponsor; self.fromApp = fromApp
        self.flag = flag; self.text = text; self.emailedAt = emailedAt
        self.phoneFrom = phoneFrom; self.textDraft = textDraft
    }

    public var date: Date? { BoardFeedRules.time(at) }
    public var emailedDate: Date? { emailedAt.isEmpty ? nil : BoardFeedRules.time(emailedAt) }

    /// Said under the buttons when the number wasn't typed on the form.
    public var phoneNote: String? {
        switch phoneFrom {
        case "account": "The number is from the NBTX account with this email."
        case "listing": "The number is from their NBTX listing. It may be a business line that can't get texts."
        default: nil
        }
    }

    private var digits: String { phone.filter { $0.isNumber || $0 == "+" } }
    /// Only a number a phone can dial (7 digits or more).
    public var callURL: URL? { digits.count >= 7 ? URL(string: "tel:" + digits) : nil }
    /// Messages, with the approved text filled in when there is one; the owner still taps send.
    public var textURL: URL? {
        guard digits.count >= 7 else { return nil }
        return URL(string: "sms:" + digits + (text.isEmpty ? "" : "&body=" + Self.encoded(text)))
    }
    /// Mail, addressed and with a subject; the words are theirs.
    public var emailURL: URL? {
        guard email.contains("@") else { return nil }
        let subject = sponsor ? "Your sponsor request on NBTX Guide" : "Your request on NBTX Guide"
        return URL(string: "mailto:" + Self.encoded(email, extra: "@") + "?subject=" + Self.encoded(subject))
    }

    private static func encoded(_ value: String, extra: String = "") -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~" + extra))) ?? ""
    }

    public static let sample = [
        BoardLead(id: "0123456789abcdef01234567", at: "2026-12-21T15:00:00.000Z", title: "Sample Toy Shop wants a sponsor spot",
                  business: "Sample Toy Shop", name: "Pat Lee", email: "pat@toyshop.example", phone: "(555) 555-0101", wants: "a sponsor spot",
                  message: "I'd like to sponsor the spot on the Businesses list.", sponsor: true, fromApp: true,
                  text: "Hi Pat, it's Jamie from NBTX Guide. I just emailed you about the sponsor spot.", phoneFrom: "listing", textDraft: true),
        BoardLead(id: "0123456789abcdef01234568", at: "2026-12-21T14:00:00.000Z", title: "Sample Roofing wants the Google Review System",
                  business: "Sample Roofing", name: "Sam Lee", email: "sam@roofing.example", phone: "(555) 555-0142",
                  wants: "the Google Review System", text: "Hi Sam, it's Jamie from NBTX Guide.", emailedAt: "2026-12-21T14:01:00+00:00"),
    ]
}

struct BoardLeads: Codable { let leads: [BoardLead] }
