import SwiftUI

/// Four dots and a 0-9 keypad (biometry key left of 0, delete right of it), with an optional header
/// icon, title, subtitle, message line, wrong-PIN countdown and "Forgot PIN?" button. It owns only
/// the digits typed so far: once four are in it hands them to `onComplete` and clears itself, so the
/// caller decides what the entry means (unlock, create, confirm, verify). No system keyboard, so
/// nothing typed lands in a keyboard's learning cache.
///
/// Every text is a ready-made `Text` built at the app's call site (`Text("Enter your PIN")`), so the
/// app's own string extraction and localization checks see it. Colours, fonts, sizes and
/// accessibility identifiers are injected (`Style`, `Identifiers`).
public struct PINPadView: View {
    public struct Style {
        public var headerSystemImage: String?
        public var headerColor: Color
        public var titleFont: Font
        public var titleColor: Color
        public var subtitleFont: Font
        public var subtitleColor: Color
        public var messageFont: Font
        public var messageColor: Color
        public var dotFill: Color
        public var dotStroke: Color
        public var dotSize: CGFloat
        public var keyFont: Font
        public var keyForeground: Color
        public var keyBackground: Color
        /// Ring around each digit key; nil = none.
        public var keyBorder: Color?
        public var keySize: CGFloat
        public var keySpacing: CGFloat
        public var rowSpacing: CGFloat
        /// Biometry key and "Forgot PIN?".
        public var accent: Color
        /// Delete key.
        public var secondary: Color
        /// Lets the fourth dot render filled before the entry is handed over.
        public var submitDelay: Duration

        public init(
            headerSystemImage: String? = nil,
            headerColor: Color = .secondary,
            titleFont: Font = .title3.weight(.semibold),
            titleColor: Color = .primary,
            subtitleFont: Font = .footnote,
            subtitleColor: Color = .secondary,
            messageFont: Font = .footnote,
            messageColor: Color = .red,
            dotFill: Color = .accentColor,
            dotStroke: Color = .accentColor,
            dotSize: CGFloat = 14,
            keyFont: Font = .title.weight(.medium),
            keyForeground: Color = .primary,
            keyBackground: Color = Color.gray.opacity(0.15),
            keyBorder: Color? = nil,
            keySize: CGFloat = 72,
            keySpacing: CGFloat = 24,
            rowSpacing: CGFloat = 16,
            accent: Color = .accentColor,
            secondary: Color = .secondary,
            submitDelay: Duration = .zero
        ) {
            self.headerSystemImage = headerSystemImage
            self.headerColor = headerColor
            self.titleFont = titleFont
            self.titleColor = titleColor
            self.subtitleFont = subtitleFont
            self.subtitleColor = subtitleColor
            self.messageFont = messageFont
            self.messageColor = messageColor
            self.dotFill = dotFill
            self.dotStroke = dotStroke
            self.dotSize = dotSize
            self.keyFont = keyFont
            self.keyForeground = keyForeground
            self.keyBackground = keyBackground
            self.keyBorder = keyBorder
            self.keySize = keySize
            self.keySpacing = keySpacing
            self.rowSpacing = rowSpacing
            self.accent = accent
            self.secondary = secondary
            self.submitDelay = submitDelay
        }
    }

    public struct Identifiers: Sendable {
        public var title: String?
        public var dots: String?
        public var message: String?
        /// Each digit key gets `"\(keyPrefix)-\(digit)"`.
        public var keyPrefix: String?
        public var biometry: String?
        public var delete: String?
        public var forgotPIN: String?

        public init(title: String? = nil, dots: String? = nil, message: String? = nil, keyPrefix: String? = nil,
                    biometry: String? = nil, delete: String? = nil, forgotPIN: String? = nil) {
            self.title = title
            self.dots = dots
            self.message = message
            self.keyPrefix = keyPrefix
            self.biometry = biometry
            self.delete = delete
            self.forgotPIN = forgotPIN
        }
    }

    /// VoiceOver texts.
    public struct Labels {
        public var delete: Text
        public var biometry: (BiometryKind) -> Text
        /// Value of the dots element: (entered, total).
        public var dots: (Int, Int) -> Text

        public init(
            delete: Text = Text(verbatim: "Delete"),
            biometry: @escaping (BiometryKind) -> Text = { kind in
                switch kind {
                case .faceID: Text(verbatim: "Face ID")
                case .touchID: Text(verbatim: "Touch ID")
                case .opticID: Text(verbatim: "Optic ID")
                }
            },
            dots: @escaping (Int, Int) -> Text = { Text(verbatim: "\($0)/\($1)") }
        ) {
            self.delete = delete
            self.biometry = biometry
            self.dots = dots
        }
    }

    private let title: Text
    private let subtitle: Text?
    private let message: Text?
    private let pauseRemaining: (() -> TimeInterval?)?
    private let pauseMessage: ((TimeInterval) -> Text)?
    private let biometry: BiometryKind?
    private let onBiometry: (() -> Void)?
    private let forgotPIN: Text?
    private let onForgotPIN: (() -> Void)?
    private let style: Style
    private let identifiers: Identifiers
    private let labels: Labels
    private let onComplete: (String) -> Void

    @State private var entry = ""
    @State private var isSubmitting = false

    /// - Parameters:
    ///   - message: feedback line under the dots (space reserved when nil, so the pad never jumps).
    ///   - pauseRemaining: read once a second (e.g. `controller.pinPauseRemaining`); while it returns
    ///     a value, digit and delete keys are disabled (the biometry key stays usable) and
    ///     `pauseMessage` replaces `message`.
    ///   - biometry / onBiometry: both set = show the biometry key.
    ///   - forgotPIN / onForgotPIN: both set = show the button under the pad.
    public init(
        title: Text,
        subtitle: Text? = nil,
        message: Text? = nil,
        pauseRemaining: (() -> TimeInterval?)? = nil,
        pauseMessage: ((TimeInterval) -> Text)? = nil,
        biometry: BiometryKind? = nil,
        onBiometry: (() -> Void)? = nil,
        forgotPIN: Text? = nil,
        onForgotPIN: (() -> Void)? = nil,
        style: Style = .init(),
        identifiers: Identifiers = .init(),
        labels: Labels = .init(),
        onComplete: @escaping (String) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.message = message
        self.pauseRemaining = pauseRemaining
        self.pauseMessage = pauseMessage
        self.biometry = biometry
        self.onBiometry = onBiometry
        self.forgotPIN = forgotPIN
        self.onForgotPIN = onForgotPIN
        self.style = style
        self.identifiers = identifiers
        self.labels = labels
        self.onComplete = onComplete
    }

    public var body: some View {
        if let pauseRemaining {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                content(pause: pauseRemaining())
            }
        } else {
            content(pause: nil)
        }
    }

    private func content(pause: TimeInterval?) -> some View {
        let paused = pause != nil
        return VStack(spacing: 0) {
            Spacer(minLength: 16)
            if let image = style.headerSystemImage {
                Image(systemName: image)
                    .font(.system(size: 30))
                    .foregroundStyle(style.headerColor)
                    .padding(.bottom, 14)
                    .accessibilityHidden(true)
            }
            title
                .font(style.titleFont)
                .foregroundStyle(style.titleColor)
                .multilineTextAlignment(.center)
                .optionalIdentifier(identifiers.title)
            if let subtitle {
                subtitle
                    .font(style.subtitleFont)
                    .foregroundStyle(style.subtitleColor)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.top, 8)
            }
            dots
                .padding(.top, 28)
            messageLine(pause: pause)
                .font(style.messageFont)
                .foregroundStyle(style.messageColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .optionalIdentifier(identifiers.message)
            Spacer(minLength: 24)
            keypad(paused: paused)
            if let forgotPIN, let onForgotPIN {
                Button(action: onForgotPIN) { forgotPIN }
                    .font(.footnote)
                    .foregroundStyle(style.accent)
                    .padding(.top, 16)
                    .optionalIdentifier(identifiers.forgotPIN)
            }
            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func messageLine(pause: TimeInterval?) -> some View {
        if let pause, let pauseMessage {
            pauseMessage(pause)
        } else if pause == nil, let message {
            message
        } else {
            Text(verbatim: " ")
        }
    }

    private var dots: some View {
        HStack(spacing: 18) {
            ForEach(0..<AppLockPIN.length, id: \.self) { index in
                let filled = index < entry.count
                Circle()
                    .fill(filled ? style.dotFill : Color.clear)
                    .overlay(Circle().stroke(filled ? style.dotFill : style.dotStroke, lineWidth: 1.5))
                    .frame(width: style.dotSize, height: style.dotSize)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(labels.dots(entry.count, AppLockPIN.length))
        .optionalIdentifier(identifiers.dots)
    }

    private func keypad(paused: Bool) -> some View {
        VStack(spacing: style.rowSpacing) {
            ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in
                HStack(spacing: style.keySpacing) {
                    ForEach(row, id: \.self) { digitKey($0, paused: paused) }
                }
            }
            HStack(spacing: style.keySpacing) {
                biometryKey
                digitKey("0", paused: paused)
                deleteKey(paused: paused)
            }
        }
    }

    private func digitKey(_ digit: String, paused: Bool) -> some View {
        Button {
            append(digit)
        } label: {
            Text(verbatim: digit)
                .font(style.keyFont)
                .foregroundStyle(style.keyForeground)
                .frame(width: style.keySize, height: style.keySize)
                .background(Circle().fill(style.keyBackground))
                .overlay {
                    if let border = style.keyBorder { Circle().stroke(border, lineWidth: 1) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(paused)
        .opacity(paused ? 0.4 : 1)
        .optionalIdentifier(identifiers.keyPrefix.map { "\($0)-\(digit)" })
    }

    @ViewBuilder
    private var biometryKey: some View {
        if let biometry, let onBiometry {
            Button(action: onBiometry) {
                Image(systemName: biometry.systemImage)
                    .font(.system(size: 26))
                    .foregroundStyle(style.accent)
                    .frame(width: style.keySize, height: style.keySize)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(labels.biometry(biometry))
            .optionalIdentifier(identifiers.biometry)
        } else {
            Color.clear.frame(width: style.keySize, height: style.keySize)
        }
    }

    private func deleteKey(paused: Bool) -> some View {
        Button {
            guard !isSubmitting, !entry.isEmpty else { return }
            entry.removeLast()
        } label: {
            Image(systemName: "delete.left")
                .font(.system(size: 22))
                .foregroundStyle(style.secondary)
                .frame(width: style.keySize, height: style.keySize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(paused)
        .opacity(paused ? 0.4 : 1)
        .accessibilityLabel(labels.delete)
        .optionalIdentifier(identifiers.delete)
    }

    private func append(_ digit: String) {
        guard !isSubmitting, entry.count < AppLockPIN.length else { return }
        entry.append(digit)
        guard entry.count == AppLockPIN.length else { return }
        let pin = entry
        guard style.submitDelay > .zero else {
            entry = ""
            onComplete(pin)
            return
        }
        isSubmitting = true
        let delay = style.submitDelay
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            entry = ""
            isSubmitting = false
            onComplete(pin)
        }
    }
}

/// Wrong-PIN countdown text helpers.
public enum AppLockCountdown {
    /// `m:ss`, rounded up so it never shows 0:00 while still paused. Language-neutral, so a
    /// localized "Try again in %@" interpolates a String, never a bare Int.
    public static func minutesSeconds(_ remaining: TimeInterval) -> String {
        let total = max(0, Int(remaining.rounded(.up)))
        let seconds = total % 60
        return String(total / 60) + ":" + (seconds < 10 ? "0" : "") + String(seconds)
    }
}

extension View {
    @ViewBuilder func optionalIdentifier(_ id: String?) -> some View {
        if let id { accessibilityIdentifier(id) } else { self }
    }
}
