import SwiftUI

/// Settings row: title and the zone's generic name on the left, `UTC±N` in the tint
/// colour and a chevron on the right. Tapping pushes `TimeZonePickerView`, so the host
/// must put it inside a `NavigationStack`. The explanatory footnote under the row
/// ("Calculations always use UTC") is NOT part of this component: the host supplies
/// its own `Section` footer.
public struct TimeZoneSettingRow: View {
    public struct Copy: Sendable {
        public var title: String
        public var picker: TimeZonePickerView.Copy

        public init(title: String = "Time zone", picker: TimeZonePickerView.Copy = .init()) {
            self.title = title
            self.picker = picker
        }
    }

    public struct Identifiers: Sendable {
        public var row: String?
        public var picker: TimeZonePickerView.Identifiers

        public init(row: String? = nil, picker: TimeZonePickerView.Identifiers = .init()) {
            self.row = row
            self.picker = picker
        }
    }

    @Binding private var selection: String
    private let copy: Copy
    private let identifiers: Identifiers
    private let locale: Locale
    private let now: Date
    private let tint: Color?

    @State private var isPresented = false

    public init(
        selection: Binding<String>,
        copy: Copy = .init(),
        identifiers: Identifiers = .init(),
        locale: Locale = .current,
        now: Date = .now,
        tint: Color? = nil
    ) {
        self._selection = selection
        self.copy = copy
        self.identifiers = identifiers
        self.locale = locale
        self.now = now
        self.tint = tint
    }

    public var body: some View {
        let row = TimeZoneDirectory(locale: locale, now: now).row(for: selection)
        Button { isPresented = true } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: copy.title)
                        .foregroundStyle(.primary)
                    Text(verbatim: row.name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: row.utcLabel)
                    .foregroundStyle(tint ?? .accentColor)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .optionalIdentifier(identifiers.row)
        .navigationDestination(isPresented: $isPresented) {
            TimeZonePickerView(
                selection: $selection,
                copy: copy.picker,
                identifiers: identifiers.picker,
                locale: locale,
                now: now,
                tint: tint
            )
        }
    }
}
