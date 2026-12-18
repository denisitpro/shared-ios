import SwiftUI

/// Compact menu for choosing an app-provided language option.
public struct LanguagePicker: View {
    public struct Option: Identifiable, Sendable, Equatable {
        public let code: String
        public let flagEmoji: String
        public let endonym: String

        public var id: String { code }
        public var triggerLabel: String { "\(flagEmoji) \(code.uppercased())" }
        public var rowLabel: String { "\(flagEmoji) \(endonym)" }

        public init(code: String, flagEmoji: String, endonym: String) {
            self.code = code
            self.flagEmoji = flagEmoji
            self.endonym = endonym
        }
    }

    @Binding private var selection: String
    private let options: [Option]
    private let accessibilityLabel: String

    public init(
        selection: Binding<String>,
        options: [Option],
        accessibilityLabel: String
    ) {
        self._selection = selection
        self.options = options
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(options) { option in
                    Text(verbatim: option.rowLabel)
                        .tag(option.code)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            Text(verbatim: selectedOption?.triggerLabel ?? selection.uppercased())
                .accessibilityLabel(Text(verbatim: accessibilityLabel))
                .accessibilityValue(Text(verbatim: selectedOption?.endonym ?? selection))
        }
    }

    private var selectedOption: Option? {
        options.first { $0.code == selection }
    }
}
