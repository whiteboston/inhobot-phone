import InhoBotCore
import SwiftUI

/// Open leads, above everything else on Home. One line each; a tap opens the lead. Gone when there are none.
struct LeadsCard: View {
    @Environment(AppModel.self) private var app
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    var body: some View {
        let leads = app.leads.open
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge.fill")
                Text(leads.count == 1 ? "1 lead waiting" : "\(leads.count) leads waiting")
                Spacer()
            }
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.red)
            ForEach(leads) { lead in
                Button { app.router.openLead = lead } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lead.title).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                            if let date = lead.date {
                                Text(date, format: .relative(presentation: .named)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if lead.id != leads.last?.id { Divider().padding(.leading, 16) }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.red, lineWidth: 1.5))
    }
}

/// One lead: who, what they want, their words, and Call, Text, Email and Done.
struct LeadView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let lead: BoardLead
    @State private var confirmDone = false
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(lead.title).font(.title3.weight(.semibold))
                        if let date = lead.date {
                            Text(date.formatted(date: .abbreviated, time: .shortened) + (lead.fromApp ? " · from the NBTX app" : ""))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    if !lead.message.isEmpty { Text(lead.message).textSelection(.enabled) }
                }
                Section {
                    if let url = lead.callURL { action("Call", lead.phone, "phone.fill", url) }
                    if let url = lead.textURL { action("Text", lead.text.isEmpty ? lead.phone : lead.textDraft == true ? "A draft is filled in, change it or send it" : "Your approved text is filled in", "message.fill", url) }
                    if let url = lead.emailURL { action("Email", lead.email, "envelope.fill", url) }
                } header: {
                    Text(lead.name.isEmpty ? "Answer" : "Answer \(lead.name)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let note = lead.phoneNote { Text(note) }
                        if let sent = lead.emailedDate {
                            Text("Your approved first email went out \(sent.formatted(date: .abbreviated, time: .shortened)).")
                        }
                        if !lead.flag.isEmpty { Text("The spam check couldn't look at this one, so read it with care.") }
                    }
                }
                Section {
                    Button { confirmDone = true } label: {
                        HStack {
                            Label("Done", systemImage: "checkmark.circle.fill")
                            if saving { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(saving)
                } footer: {
                    Text(failure ?? "Takes it off Home and stops the reminders. Nothing is sent.").foregroundStyle(failure == nil ? Color.secondary : Color.red)
                }
            }
            .navigationTitle("Lead")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } } }
            .alert("Done with this lead?", isPresented: $confirmDone) {
                Button("Done") { Task { await finish() } }
                Button("Not yet", role: .cancel) {}
            } message: {
                Text("It leaves Home and the reminders stop. Nothing is sent.")
            }
        }
    }

    private func action(_ title: String, _ detail: String, _ symbol: String, _ url: URL) -> some View {
        Button { openURL(url) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.white).frame(width: 32, height: 32).background(Color.blue, in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private func finish() async {
        saving = true
        failure = await app.leads.done(lead, app: app)
        saving = false
        if failure == nil { dismiss() }
    }
}
