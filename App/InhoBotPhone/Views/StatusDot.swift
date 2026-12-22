import InhoBotCore
import SwiftUI

/// The app's connection at a glance: a small dot at the top right of every tab. Green is connected, yellow is
/// connecting, red needs them, gray is stopped. Tapping it shows the details and Try again.
struct StatusDot: View {
    @Environment(AppModel.self) private var app
    @State private var showDetails = false

    var body: some View {
        Button {
            showDetails = true
        } label: {
            Circle()
                .fill(ConnectionBanner.color(app))
                .frame(width: 10, height: 10)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Connection: \(ConnectionBanner.title(app))")
        .popover(isPresented: $showDetails) {
            ConnectionBanner()
                .padding(16)
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 360)
                .presentationCompactAdaptation(.popover)
        }
    }
}

extension View {
    /// Puts the connection dot at the top right of a tab's first page: a bare dot, no glass button behind it.
    @ViewBuilder func statusDot() -> some View {
        if #available(iOS 26, *) {
            toolbar {
                ToolbarItem(placement: .topBarTrailing) { StatusDot() }
                    .sharedBackgroundVisibility(.hidden)
            }
        } else {
            toolbar {
                ToolbarItem(placement: .topBarTrailing) { StatusDot() }
            }
        }
    }
}
