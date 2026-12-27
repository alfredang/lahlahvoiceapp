import NovaVoiceBridge
import Observation
import SwiftUI

/// State for the keyboard. The app's setup screen uses the same view as a live preview.
@MainActor
@Observable
final class KeyboardModel {
    enum Layer { case letters, numbers, symbols }
    enum Shift { case off, once, locked }

    var layer: Layer = .letters
    var shift: Shift = .once
    var sessionState: SessionState = .inactive
    /// The mic was tapped and the microphone is still turning on.
    var isStarting = false
    var level: Float = 0
    var hint: String?
    var style: WritingStyle = .clear
    var hasFullAccess = true
    var showsNextKeyboard = true
    var returnTitle = "return"

    var insert: (String) -> Void = { _ in }
    var deleteBackward: () -> Void = {}
    var nextKeyboard: () -> Void = {}
    var micTapped: () -> Void = {}
    var cancelTapped: () -> Void = {}
    var styleChanged: (WritingStyle) -> Void = { _ in }
    /// The text just before the cursor, used for double-space and auto-capitals.
    var textBeforeCursor: () -> String? = { nil }

    func tap(character: String) {
        let text = (layer == .letters && shift != .off) ? character.uppercased() : character
        insert(text)
        if shift == .once { shift = .off }
    }

    func tapSpace() {
        // Two spaces make a full stop, as on the system keyboard.
        if let before = textBeforeCursor(), before.hasSuffix(" "),
            let previous = before.dropLast().last, previous.isLetter || previous.isNumber
        {
            deleteBackward()
            insert(". ")
            shift = .once
            return
        }
        insert(" ")
        updateAutoShift()
    }

    func tapShift() {
        switch shift {
        case .off: shift = .once
        case .once: shift = .locked
        case .locked: shift = .off
        }
    }

    func updateAutoShift() {
        guard layer == .letters, shift != .locked else { return }
        guard let before = textBeforeCursor(), !before.isEmpty else {
            shift = .once
            return
        }
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        let endsSentence = trimmed.last.map { ".!?\n".contains($0) } ?? true
        shift = endsSentence && (before.hasSuffix(" ") || before.hasSuffix("\n")) ? .once : .off
    }
}

struct KeyboardView: View {
    @Bindable var model: KeyboardModel
    @Environment(\.colorScheme) private var scheme

    private let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    private let numberRows = ["1234567890", "-/:;()$&@\"", ".,?!'"]
    private let symbolRows = ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'"]

    /// Full-width iPad keyboards get taller keys and wider gaps; the iPad's floating keyboard is as
    /// narrow as an iPhone's and keeps the iPhone sizes.
    @State private var isWide = false
    private var keyHeight: CGFloat { isWide ? 56 : 42 }
    private var gap: CGFloat { isWide ? 10 : 6 }
    private var rowGap: CGFloat { isWide ? 10 : 8 }
    private var sideKey: CGFloat { isWide ? 84 : 44 }
    private let barHeight: CGFloat = 44

    var body: some View {
        VStack(spacing: 10) {
            voiceBar
            if let hint = model.hint {
                hintView(hint)
            } else {
                keys
            }
        }
        .padding(.horizontal, 3)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width > 600 } action: { isWide = $0 }
    }

    // MARK: - Voice bar

    @ViewBuilder private var voiceBar: some View {
        if model.isStarting {
            HStack(spacing: 12) {
                roundButton("xmark", label: "Cancel", background: controlColor, foreground: .primary, action: model.cancelTapped)
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Turning on the mic…").font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                Color.clear.frame(width: barHeight + 12, height: barHeight)
            }
            .frame(height: barHeight)
        } else {
            sessionBar
        }
    }

    @ViewBuilder private var sessionBar: some View {
        switch model.sessionState {
        case .listening:
            HStack(spacing: 12) {
                roundButton("xmark", label: "Cancel", background: controlColor, foreground: .primary, action: model.cancelTapped)
                ListeningWave(level: model.level)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(brandEmber)
                    .accessibilityLabel("Listening")
                roundButton("checkmark", label: "Finish dictating", background: brandEmber, foreground: .white, action: model.micTapped)
            }
            .frame(height: barHeight)
        case .working:
            HStack(spacing: 8) {
                ProgressView()
                Text("Writing what you meant…").font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
        case .ready, .inactive:
            HStack(spacing: 12) {
                styleMenu
                Spacer()
                roundButton("mic.fill", label: "Start dictating", background: brandEmber, foreground: .white, action: model.micTapped)
            }
            .frame(height: barHeight)
        }
    }

    private var styleMenu: some View {
        Menu {
            Picker("Writing style", selection: Binding(
                get: { model.style },
                set: { model.style = $0; model.styleChanged($0) }
            )) {
                ForEach(WritingStyle.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal").font(.system(size: 18, weight: .medium))
                Text(model.style.title).font(.footnote.weight(.medium))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .frame(height: barHeight)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("Writing style, \(model.style.title)")
    }

    private func roundButton(
        _ symbol: String, label: String, background: Color, foreground: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: barHeight, height: barHeight)
                .background(background, in: Circle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityLabel(label)
    }

    private func hintView(_ hint: String) -> some View {
        VStack(spacing: 12) {
            Text(hint)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Back to keyboard") { model.hint = nil }
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: keyHeight * 4 + rowGap * 3)
    }

    // MARK: - Keys

    private var keys: some View {
        VStack(spacing: rowGap) {
            switch model.layer {
            case .letters:
                row(letterRows[0])
                row(letterRows[1]).padding(.horizontal, isWide ? 40 : 18)
                thirdRow(letterRows[2], leading: shiftKey)
            case .numbers:
                row(numberRows[0])
                row(numberRows[1])
                thirdRow(numberRows[2], leading: layerKey("#+=", to: .symbols))
            case .symbols:
                row(symbolRows[0])
                row(symbolRows[1])
                thirdRow(symbolRows[2], leading: layerKey("123", to: .numbers))
            }
            bottomRow
        }
    }

    private func row(_ characters: String) -> some View {
        HStack(spacing: gap) {
            ForEach(Array(characters), id: \.self) { character in
                characterKey(String(character))
            }
        }
    }

    private func thirdRow(_ characters: String, leading: some View) -> some View {
        HStack(spacing: gap) {
            leading.frame(width: sideKey)
            Spacer(minLength: 4)
            HStack(spacing: gap) {
                ForEach(Array(characters), id: \.self) { character in
                    characterKey(String(character))
                }
            }
            Spacer(minLength: 4)
            KeyCap(height: keyHeight, background: controlColor, repeats: true, action: model.deleteBackward) {
                Image(systemName: "delete.left")
            }
            .frame(width: sideKey)
            .accessibilityLabel("Delete")
        }
    }

    private func characterKey(_ character: String) -> some View {
        let shown = (model.layer == .letters && model.shift != .off) ? character.uppercased() : character
        return KeyCap(height: keyHeight, background: keyColor) {
            model.tap(character: character)
        } label: {
            Text(shown).font(.system(size: 22))
        }
        .accessibilityLabel(shown)
    }

    private var shiftKey: some View {
        KeyCap(height: keyHeight, background: model.shift == .off ? controlColor : keyColor, action: model.tapShift) {
            Image(systemName: model.shift == .locked ? "capslock.fill" : (model.shift == .once ? "shift.fill" : "shift"))
        }
        .accessibilityLabel("Shift")
    }

    private func layerKey(_ title: String, to layer: KeyboardModel.Layer) -> some View {
        KeyCap(height: keyHeight, background: controlColor, action: { model.layer = layer }) {
            Text(title).font(.system(size: 15))
        }
    }

    private var bottomRow: some View {
        HStack(spacing: gap) {
            KeyCap(height: keyHeight, background: controlColor, action: {
                model.layer = model.layer == .letters ? .numbers : .letters
                model.updateAutoShift()
            }) {
                Text(model.layer == .letters ? "123" : "ABC").font(.system(size: 15))
            }
            .frame(width: isWide ? 92 : 48)

            if model.showsNextKeyboard {
                KeyCap(height: keyHeight, background: controlColor, action: model.nextKeyboard) {
                    Image(systemName: "globe")
                }
                .frame(width: sideKey)
                .accessibilityLabel("Next keyboard")
            }

            KeyCap(height: keyHeight, background: keyColor, action: model.tapSpace) {
                Text("LahLah Voice").font(.system(size: 15)).lineLimit(1).minimumScaleFactor(0.7)
            }

            KeyCap(height: keyHeight, background: controlColor, action: {
                model.insert("\n")
                model.updateAutoShift()
            }) {
                Text(model.returnTitle).font(.system(size: 15))
            }
            .frame(width: isWide ? 140 : 88)
        }
    }

    // MARK: - Colours

    private var keyColor: Color {
        scheme == .dark ? Color(white: 0.42) : .white
    }

    private var controlColor: Color {
        scheme == .dark ? Color(white: 0.26) : Color(red: 0.68, green: 0.70, blue: 0.74)
    }

    // The keyboard doesn't link the app's Brand file, so it keeps its own copy of the colour.
    private var brandEmber: Color { Color(red: 0.91, green: 0.455, blue: 0.231) }
}

/// The live waveform across the bar while listening.
struct ListeningWave: View {
    var level: Float

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<24, id: \.self) { index in
                // Taller in the middle, uneven like speech.
                let shape = sin(Double(index) / 23 * .pi) * (index % 3 == 0 ? 1 : (index % 2 == 0 ? 0.7 : 0.45))
                Capsule().frame(width: 3, height: 4 + CGFloat(level) * 32 * shape)
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
    }
}

/// One key. It acts on touch-down so that fast typing never drops a letter.
struct KeyCap<Label: View>: View {
    let height: CGFloat
    let background: Color
    var repeats = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isPressed = false
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        label()
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                isPressed ? background.opacity(0.55) : background,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .shadow(color: .black.opacity(0.18), radius: 0, y: 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        action()
                        startRepeating()
                    }
                    .onEnded { _ in
                        isPressed = false
                        repeatTask?.cancel()
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private func startRepeating() {
        guard repeats else { return }
        repeatTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
    }
}
