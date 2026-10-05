import SwiftUI

/// The quiet "Auto-detected region: Singapore ↻" footer. Everything the app
/// owns — wording, colours, accessibility identifiers — is injected.
public struct RegionFooter: View {
    public struct Copy: Sendable {
        /// Full line for a country name (`nil` while unknown), e.g. "Auto-detected region: \(name ?? "n/a")".
        public var regionText: @Sendable (_ countryName: String?) -> String
        public var redetectLabel: String
        public var detectingLabel: String
        /// Shown when the last refresh failed, e.g. "Couldn't refresh".
        public var failureText: String

        public init(
            regionText: @escaping @Sendable (_ countryName: String?) -> String,
            redetectLabel: String,
            detectingLabel: String,
            failureText: String
        ) {
            self.regionText = regionText
            self.redetectLabel = redetectLabel
            self.detectingLabel = detectingLabel
            self.failureText = failureText
        }
    }

    public struct Identifiers: Sendable {
        public var label: String?
        public var redetectButton: String?

        public init(label: String? = nil, redetectButton: String? = nil) {
            self.label = label
            self.redetectButton = redetectButton
        }
    }

    private let model: RegionDetectionModel
    private let copy: Copy
    private let identifiers: Identifiers
    private let locale: Locale
    private let labelColor: Color?
    private let iconColor: Color?

    public init(
        model: RegionDetectionModel,
        copy: Copy,
        identifiers: Identifiers = .init(),
        locale: Locale = .current,
        labelColor: Color? = nil,
        iconColor: Color? = nil
    ) {
        self.model = model
        self.copy = copy
        self.identifiers = identifiers
        self.locale = locale
        self.labelColor = labelColor
        self.iconColor = iconColor
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // The id sits on the text only: on the HStack it would override the button's own id.
                Text(verbatim: copy.regionText(model.countryName(in: locale)))
                    .foregroundStyle(labelColor ?? .secondary)
                    .optionalIdentifier(identifiers.label)
                redetectButton
            }
            if model.lastError != nil {
                Text(verbatim: copy.failureText)
                    .foregroundStyle(.red)
            }
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, minHeight: 44)
        .task { await model.load() }
    }

    private var redetectButton: some View {
        Button {
            Task { await model.redetect() }
        } label: {
            Group {
                if model.isDetecting {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(Text(verbatim: copy.detectingLabel))
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote)
                }
            }
            // 44 x 44 pt hit area, not just the glyph.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(iconColor ?? .secondary)
        .disabled(model.isDetecting)
        .accessibilityLabel(Text(verbatim: copy.redetectLabel))
        .optionalIdentifier(identifiers.redetectButton)
    }
}

private extension View {
    @ViewBuilder func optionalIdentifier(_ id: String?) -> some View {
        if let id { accessibilityIdentifier(id) } else { self }
    }
}
