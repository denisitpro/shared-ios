import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Centered secondary caption with the build line. Tap copies it and swaps the
/// text for `copiedText` briefly; `secretTapCount` taps call `onSecretTap`
/// (e.g. unlock developer mode). Copy string and accessibility identifier are the app's.
public struct VersionFooter: View {
    private let info: BuildInfo
    private let copiedText: String
    private let accessibilityID: String?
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
        onSecretTap: (@MainActor () -> Void)? = nil,
        copyToPasteboard: @escaping @MainActor (String) -> Void = VersionFooter.systemPasteboardCopy
    ) {
        self.info = info
        self.copiedText = copiedText
        self.copiedDuration = copiedDuration
        self.accessibilityID = accessibilityIdentifier
        self.onSecretTap = onSecretTap
        self.copyToPasteboard = copyToPasteboard
        self._taps = State(initialValue: TapCounter(threshold: secretTapCount))
    }

    public var body: some View {
        Button(action: tapped) {
            Text(verbatim: didCopy ? copiedText : info.displayString)
                .font(.caption)
                .foregroundStyle(.secondary)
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
    @ViewBuilder func optionalIdentifier(_ id: String?) -> some View {
        if let id { accessibilityIdentifier(id) } else { self }
    }
}
