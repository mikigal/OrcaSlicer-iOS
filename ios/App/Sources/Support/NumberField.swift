import SwiftUI

/// A field for one number with its unit. Typing replaces the old value, a decimal comma is fine, and the number is
/// handed over when editing ends, also when the field disappears. Text that is no number is dropped, and so is a field
/// that was only touched: its value may have changed meanwhile.
struct NumberField: View {
    let title: String
    let value: Double
    let unit: String
    var digits = 1
    let commit: (Double) -> Void
    @ScaledMetric private var width = 50.0
    @State private var typed = ""
    @State private var selection: TextSelection?
    /// The value when editing began, as text; nil while nobody edits.
    @State private var before: String?
    @State private var id = UUID()
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField(title, text: $typed, selection: $selection)
                .focused($isFocused)
                .multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation) // the number pad has no minus
                .submitLabel(.done)
                .frame(width: width)
                .frame(minHeight: 36)
                .padding(.horizontal, 6)
                .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
                .onChange(of: isFocused) {
                    if isFocused {
                        // Not what the field shows: on a busy phone this can come after the first digits.
                        before = text
                        AppNavigation.shared.beganEditing(id)
                        if !typed.isEmpty { selection = TextSelection(range: typed.startIndex..<typed.endIndex) }
                    } else {
                        finish()
                    }
                }
                .onDisappear(perform: finish)
                .onChange(of: value, initial: true) { if !isFocused { typed = text } }
            if !unit.isEmpty { Text(unit).foregroundStyle(Color.subdued).fixedSize().accessibilityHidden(true) }
        }
    }

    private func finish() {
        guard let before else { return }
        defer { AppNavigation.shared.endedEditing(id) }
        self.before = nil
        if typed != before, let number = Double(typed.replacing(",", with: ".").trimmingCharacters(in: .whitespaces)) { commit(number) }
        typed = text
    }

    private var text: String {
        let text = String(format: "%.\(digits)f", value)
        // "-0.0" and "20.0" read better without the rest.
        let short = text.contains(".") ? String(text.reversed().drop { $0 == "0" }.reversed()).replacing(/\.$/, with: "") : text
        return short == "-0" ? "0" : short
    }
}
