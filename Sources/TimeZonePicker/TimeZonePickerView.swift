import SwiftUI

/// The pushed picker screen: a searchable list of zones (`GMT±N`, name, cities),
/// sorted by current offset, with the selection checked and scrolled into view on open.
/// Tapping a zone writes its IANA identifier to `selection` and pops the screen.
/// Wording, tint and accessibility identifiers are injected. Names, cities and search use `locale`
/// when given, otherwise the SwiftUI environment locale (`\.locale`, which carries an in-app language).
public struct TimeZonePickerView: View {
    public struct Copy: Sendable {
        public var title: String
        /// Shown when the search matches nothing.
        public var noResults: String

        public init(title: String = "Time Zone", noResults: String = "No results") {
            self.title = title
            self.noResults = noResults
        }
    }

    public struct Identifiers: Sendable {
        public var list: String?
        /// Each row gets `"\(rowPrefix)-\(ianaIdentifier)"`.
        public var rowPrefix: String?

        public init(list: String? = nil, rowPrefix: String? = nil) {
            self.list = list
            self.rowPrefix = rowPrefix
        }
    }

    @Binding private var selection: String
    private let copy: Copy
    private let identifiers: Identifiers
    private let locale: Locale?
    private let now: Date
    private let tint: Color?

    @State private var query = ""
    @Environment(\.locale) private var environmentLocale
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var offsetWidth: CGFloat = 84

    public init(
        selection: Binding<String>,
        copy: Copy = .init(),
        identifiers: Identifiers = .init(),
        locale: Locale? = nil,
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
        let rows = TimeZoneDirectory(locale: locale ?? environmentLocale, now: now).rows(including: selection, matching: query)
        ScrollViewReader { proxy in
            List {
                ForEach(rows) { row in
                    Button { choose(row) } label: { rowLabel(row) }
                        .buttonStyle(.plain)
                        .id(row.identifier)
                        .accessibilityAddTraits(row.identifier == selection ? .isSelected : [])
                        .optionalIdentifier(identifiers.rowPrefix.map { "\($0)-\(row.identifier)" })
                }
            }
            .optionalIdentifier(identifiers.list)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label { Text(verbatim: copy.noResults) } icon: { Image(systemName: "magnifyingglass") }
                    }
                }
            }
            .task {
                // Let the list lay out first, otherwise scrollTo is a no-op.
                await Task.yield()
                proxy.scrollTo(selection, anchor: .center)
            }
        }
        .searchable(text: $query)
        .navigationTitle(Text(verbatim: copy.title))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func choose(_ row: TimeZoneRow) {
        selection = row.identifier
        dismiss()
    }

    private func rowLabel(_ row: TimeZoneRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: row.gmtLabel)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: offsetWidth, alignment: .leading)
            nameText(row)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(tint ?? .accentColor)
                .opacity(row.identifier == selection ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func nameText(_ row: TimeZoneRow) -> Text {
        let name = Text(verbatim: row.name)
        guard !row.cities.isEmpty else { return name }
        let cities = Text(verbatim: " \u{2014} \(row.citiesText)").foregroundStyle(.secondary)
        return Text("\(name)\(cities)")
    }
}

extension View {
    @ViewBuilder func optionalIdentifier(_ id: String?) -> some View {
        if let id { accessibilityIdentifier(id) } else { self }
    }
}
