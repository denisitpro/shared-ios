import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Centered secondary caption with the build line. Tap copies it and swaps the
/// text for `copiedText` briefly; `secretTapCount` taps call `onSecretTap`
/// (e.g. unlock developer mode). Copy string, accessibility identifier and (optionally)
/// text colour are the app's; the default colour is `.secondary`.
public struct VersionFooter: View {
    private let info: BuildInfo
    private let copiedText: String
    private let accessibilityID: String?
    private let textColor: Color?
    private let copiedDuration: Duration
    private let onSecretTap: (@MainActor () -> Void)?
    private let copyToPasteboard: @MainActor (String) -> Void

    @State private var taps: TapCounter
    @State private var didCopy = false

    public init(
        info: BuildInfo,
        copiedText: String,
        secretTapCount: Int = 7,
        copiedDuration: Duration = .milliseconds(1500),
        accessibilityIdentifier: String? = nil,
        textColor: Color? = nil,
        onSecretTap: (@MainActor () -> Void)? = nil,
        copyToPasteboard: @escaping @MainActor (String) -> Void = VersionFooter.systemPasteboardCopy
    ) {
        self.info = info
        self.copiedText = copiedText
        self.copiedDuration = copiedDuration
        self.accessibilityID = accessibilityIdentifier
        self.textColor = textColor
        self.onSecretTap = onSecretTap
        self.copyToPasteboard = copyToPasteboard
        self._taps = State(initialValue: TapCounter(threshold: secretTapCount))
    }

    public var body: some View {
        Button(action: tapped) {
            Text(verbatim: didCopy ? copiedText : info.displayString)
                .font(.caption)
                .optionalForeground(textColor)
                .contentTransition(.identity)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionalIdentifier(accessibilityID)
        .sensoryFeedback(.success, trigger: didCopy) { _, new in new }
    }

    private func tapped() {
        copyToPasteboard(info.displayString)
        if taps.registerTap() { onSecretTap?() }
        didCopy = true
        Task {
            try? await Task.sleep(for: copiedDuration)
            didCopy = false
        }
    }

    @MainActor public static func systemPasteboardCopy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

private extension View {
    /// `color` when the app supplies one, otherwise the system `.secondary` style.
    @ViewBuilder func optionalForeground(_ color: Color?) -> some View {
        if let color { foregroundStyle(color) } else { foregroundStyle(.secondary) }
    }

    @ViewBuilder func optionalIdentifier(_ id: String?) -> some View {
        if let id { accessibilityIdentifier(id) } else { self }
    }
}
