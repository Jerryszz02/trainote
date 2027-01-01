import SwiftUI

/// Keep SwiftUI's text editor and its parsing format stable across presentation-language updates.
/// The raw, unfinished text belongs to TextField; it is not reformatted in an onChange callback.
struct StableNumberField<Format: ParseableFormatStyle>: View where Format.FormatOutput == String {
  private let title: String
  @Binding private var value: Format.FormatInput
  @State private var editingFormat: Format
  @State private var editingLocale: Locale

  init(_ title: String, value: Binding<Format.FormatInput>, format: Format) {
    self.title = title
    _value = value
    _editingFormat = State(initialValue: format)
    _editingLocale = State(initialValue: L10n.locale)
  }

  var body: some View {
    TextField(title, value: $value, format: editingFormat)
      .environment(\.locale, editingLocale)
  }
}

extension View {
  @ViewBuilder func localizationTestControls() -> some View {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("-ui-testing-localization-controls") {
      self.overlay(alignment: .topTrailing) {
        HStack {
          Button("EN") { LanguageSettings.shared.preference = .english }
            .accessibilityIdentifier("localization.switch.en")
            .accessibilityValue(LanguageSettings.shared.preference.rawValue)
          Button("中") { LanguageSettings.shared.preference = .simplifiedChinese }
            .accessibilityIdentifier("localization.switch.zh-Hans")
            .accessibilityValue(LanguageSettings.shared.preference.rawValue)
        }
        .buttonStyle(.bordered).padding(4).background(.regularMaterial)
      }
    } else { self }
    #else
    self
    #endif
  }
}

/// Keep invalid paste visible and block committing an older value behind the user's text.
struct ValidatedDecimalField: View {
  @Binding var value: Double
  @Binding var invalid: Set<String>
  let identifier: String
  let precision: Int
  @State private var locale = L10n.locale
  @State private var raw: String?
  @FocusState private var focused: Bool

  var body: some View {
    TextField("0", text: Binding(get: {
      raw ?? value.formatted(.number.grouping(.never).precision(.fractionLength(0...precision)).locale(locale))
    }, set: { text in
      raw = text
      guard let parsed = DecimalInput.parse(text, locale: locale), parsed.isValidNonnegativeNumber else {
        invalid.insert(identifier)
        return
      }
      invalid.remove(identifier)
      value = parsed
    }))
    .focused($focused)
    .onChange(of: focused) { _, active in
      if !active && !invalid.contains(identifier) { raw = nil }
    }
    .foregroundStyle(invalid.contains(identifier) ? Color.red : .primary)
    .keyboardType(.decimalPad)
    .accessibilityIdentifier(identifier)
  }
}
