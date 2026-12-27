import NovaVoiceCore
import SwiftUI
import UIKit

/// Shown when the keyboard's mic has to open the app: to ask for the microphone the first time, or
/// because the keyboard can't record (Lockdown Mode). iOS has no way for an app to send people back
/// to where they were, so this points at the two ways iOS gives them.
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
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) { if isReady { backLinkHint } }
        .overlay(alignment: .bottom) { if isReady { swipeHint } }
        .background(Brand.sand)
    }

    private var isReady: Bool { session.isOpen && session.lastFailure == nil }

    private var title: String {
        if session.lastFailure != nil { return "The microphone didn't start" }
        return session.isOpen ? "Microphone is on" : "Getting ready…"
    }

    private var detail: String {
        if let failure = session.lastFailure { return failure }
        return session.isOpen
            ? "Tap ◀ at the top left to go back, or swipe right on the bar at the very bottom. The keyboard starts listening, so just talk."
            : "This takes a moment the first time."
    }

    /// Points at the "◀ WhatsApp" link that iOS puts in the status bar.
    private var backLinkHint: some View {
        Image(systemName: "arrow.up")
            .font(.title2.bold())
            .foregroundStyle(Brand.accent)
            .offset(y: slides ? 0 : 12)
            .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: slides)
            .padding(.leading, 44)
            .padding(.top, 4)
            .onAppear { slides = true }
            .accessibilityHidden(true)
    }

    /// Runs along the home bar itself, where the swipe has to be. Higher up, iOS ignores it.
    private var swipeHint: some View {
        Image(systemName: "arrow.right")
            .font(.title3.bold())
            .foregroundStyle(Brand.accent)
            .offset(x: slides ? 60 : -60)
            .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false), value: slides)
            .offset(y: 14)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
