import SwiftUI
import TolehCore

enum Tone {
    static let accent = Color(red: 1, green: 0.68, blue: 0.24)
    static let stage = Color(white: 0.07)
    static let panel = Color(white: 0.115)
    static let line = Color(white: 0.2)
    static let clip = Color(white: 0.2)
}

/// A heading and what belongs under it.
struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

/// A slider with a name and a number you can type over.
struct Dial: View {
    let name: String
    let value: Double
    let range: ClosedRange<Double>
    var unit = "°"
    /// Evens out sliders whose low end matters as much as the high one.
    var isLog = false
    let set: (Double) -> Void
    var done: () -> Void = {}

    @State private var typed = ""
    @FocusState private var isTyping: Bool

    private var shown: String { String(Int(value.rounded())) }

    var body: some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 62, alignment: .leading).foregroundStyle(.secondary)
            Slider(value: Binding { isLog ? log(value) : value } set: { set(isLog ? exp($0) : $0) }, in: isLog ? log(range.lowerBound)...log(range.upperBound) : range) { if !$0 { done() } }
                .controlSize(.small)
                .accessibilityLabel(name)
            HStack(spacing: 1) {
                TextField("", text: $typed)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($isTyping)
                    .onSubmit { isTyping = false }
                    .accessibilityLabel("\(name), number")
                Text(unit).foregroundStyle(.secondary)
            }
            .frame(width: 44)
        }
        .onAppear { typed = shown }
        .onChange(of: shown) { if !isTyping { typed = shown } }
        .onChange(of: isTyping) { if !isTyping { commit() } }
    }

    private func commit() {
        if let new = Double(typed: typed, in: range), Int(new.rounded()) != Int(value.rounded()) { set(new); done() }
        typed = shown
    }
}

extension Mood {
    var name: String {
        switch self {
        case .plain: "As Shot"
        case .natural: "Natural"
        case .vivid: "Vivid"
        case .warm: "Warm"
        case .film: "Film"
        }
    }
}

extension Join {
    var name: String {
        switch self {
        case .cut: "Cut"
        case .swing: "Swing"
        case .roll: "Roll"
        case .dive: "Dive"
        case .flash: "Flash"
        }
    }

    var symbol: String {
        switch self {
        case .cut: "scissors"
        case .swing: "arrow.turn.up.right"
        case .roll: "arrow.clockwise"
        case .dive: "arrow.up.left.and.arrow.down.right"
        case .flash: "bolt.fill"
        }
    }
}

/// SwiftUI has a Shape and a Path as well. In this app these are meant:
typealias Shape = TolehCore.Shape
typealias Path = SwiftUI.Path
