import NovaVoiceCore
import SwiftUI
import UIKit

/// Shown when the keyboard's mic opens the app. iOS keyboards can't use the microphone, so the app
/// turns it on here, and the speaker swipes back to their chat, where the keyboard is listening.
struct HandoffView: View {
    @Environment(VoiceSession.self) private var session
    @State private var slides = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            NovaMark(size: 96)
            Text(title).font(.title.bold()).multilineTextAlignment(.center)
            Text(detail)
                .font(.title3)
                .foregroundStyle(Brand.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if session.lastFailure != nil {
                if MicrophoneAccess.isDenied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Try again") { Task { await session.beginHandoff(retrying: true) } }
                        .buttonStyle(.borderedProminent)
                }
            } else if !session.isOpen {
                ProgressView()
            }
            Spacer()

            Button("Stay in LahLah Voice") { session.isHandingOff = false }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Brand.muted)

            if session.isOpen, session.lastFailure == nil { swipeHint }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.sand)
    }

    private var title: String {
        if session.lastFailure != nil { return "The microphone didn't start" }
        return session.isOpen ? "Microphone is on" : "Getting ready…"
    }

    private var detail: String {
        if let failure = session.lastFailure { return failure }
        return session.isOpen
            ? "Swipe right along the bottom edge to go back. The keyboard starts listening, so just talk."
            : "This takes a moment the first time."
    }

    private var swipeHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.point.up.left.fill")
            Image(systemName: "arrow.right")
        }
        .font(.title2)
        .foregroundStyle(Brand.ember)
        .offset(x: slides ? 70 : -70)
        .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false), value: slides)
        .onAppear { slides = true }
        .accessibilityHidden(true)
    }
}
