import Foundation
import Testing

@testable import NovaVoiceBridge
@testable import NovaVoiceCore

@Suite struct HandoffTests {
    private func bridge() -> SessionBridge {
        let name = "handoff-\(UUID().uuidString)"
        return SessionBridge(defaults: UserDefaults(suiteName: name))
    }

    @Test func listensOnceAfterTheSpeakerReturns() {
        let bridge = bridge()
        bridge.askForHandoff()
        #expect(bridge.wasJustAskedForHandoff())
        // Still in the app: the keyboard must not start.
        #expect(!bridge.takeReturnedHandoff())
        bridge.markHandoffReturned()
        #expect(bridge.takeReturnedHandoff())
        #expect(!bridge.takeReturnedHandoff())
    }

    @Test func aLinkFromElsewhereCannotTurnTheMicrophoneOn() {
        let bridge = bridge()
        #expect(!bridge.wasJustAskedForHandoff())
        bridge.markHandoffReturned()
        #expect(!bridge.takeReturnedHandoff())
        bridge.askForHandoff(now: Date().addingTimeInterval(-60))
        #expect(!bridge.wasJustAskedForHandoff())
    }

    @Test func anOldHandoffDoesNotStartListeningLater() {
        let bridge = bridge()
        bridge.askForHandoff(now: Date().addingTimeInterval(-600))
        bridge.markHandoffReturned()
        #expect(!bridge.takeReturnedHandoff())
    }
}

@Suite struct IntentEditorTests {
    @Test(arguments: [
        ("Hey so I was thinking you know about dinner on Saturday.", "About dinner on Saturday."),
        ("Yeah so it's cold there okay.", "It's cold there."),
        ("Ok thanks see you later.", "Ok thanks see you later."),
        ("We need the wifi and oh ya also tell the trainer.", "We need the wifi and also tell the trainer."),
        ("Do you know what time it starts?", "Do you know what time it starts?"),
        ("Turn right and then stop.", "Turn right and then stop."),
        ("I hope that's okay.", "I hope that's okay."),
        ("The plan is fine right but it's late.", "The plan is fine, but it's late."),
        (
            "We should have a short video or maybe a picture guide no a video is better and put it first.",
            "We should have a short video and put it first."
        ),
    ])
    func dropsThinkingAloud(said: String, expected: String) {
        #expect(IntentEditor.withoutThinkingAloud(said) == expected)
    }

    @Test func requestAfterMakeItSurvivesSettling() {
        let said = "I think the logo is too big and the colour is a bit dull maybe make it orange yeah orange and the font let's leave the font first"
        #expect(!IntentEditor.isSettledVersion(
            "I think the logo is too big and the colour is a bit dull and the font let's leave the font first", of: said))
        #expect(IntentEditor.isSettledVersion(
            "Pick me up at four because the class ends late",
            of: "Pick me up at three actually make it four because the class ends late"))
    }

    @Test func losingAWholePhraseIsNoticed() {
        let said = "The projector is broken so please order another bulb and tell the students class starts late"
        #expect(IntentEditor.losesPhrase("The projector is broken.", of: said))
        #expect(!IntentEditor.losesPhrase(
            "The projector broke. Please order another bulb and tell students that class is starting late.", of: said))
    }

    @Test func settlingOnlyDeletesAndKeepsTheEnding() {
        let said = "I got the red one instead I hope that's fine if not I can return it by Friday."
        #expect(!IntentEditor.isSettledVersion("I got the red one instead. I hope that's fine.", of: said))
        #expect(!IntentEditor.isSettledVersion("I got the blue one instead I hope that's fine if not I can return it by Friday.", of: said))
        #expect(IntentEditor.isSettledVersion(
            "Let's do the call at four and send the link.", of: "Let's do the call at three or maybe at four and send the link."))
    }

    @Test func detailsMustSurvive() {
        let said = "Book a table for 6 people on Saturday with Priya."
        #expect(IntentEditor.keepsDetails("Please book a table for 6 on Saturday with Priya.", of: said))
        #expect(!IntentEditor.keepsDetails("Please book a table for 7 on Saturday with Priya.", of: said))
        #expect(!IntentEditor.keepsDetails("Please book a table for 6 with Priya.", of: said))
        #expect(!IntentEditor.keepsDetails("Please book a table for 6 on Saturday.", of: said))
    }
}
