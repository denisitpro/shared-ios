import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension AppLockScenePhase {
    public init(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .active: self = .active
        case .background: self = .background
        default: self = .inactive
        }
    }
}

extension View {
    /// Hooks the lock into the root view: forwards the scene phase to the controller (`initial:
    /// true`, so a cold launch counts), runs the automatic prompt when `shouldAutoPrompt` turns on,
    /// and covers the content with the app's `lockScreen` whenever `controller.isCovering`.
    ///
    /// Two layers, on purpose:
    /// - an in-hierarchy overlay, which covers the root content from the very first frame, before
    ///   any window scene is connected;
    /// - on iOS, with `coversPresentedViews` (default), a window above the app's own
    ///   (`windowLevel = .alert + 1`), because an overlay on the root view sits UNDER any sheet or
    ///   full-screen cover presented from it. The keyboard is dismissed first (it is its own,
    ///   higher window).
    ///
    /// `lockScreen` is built in both places; the window has no parent SwiftUI environment, so apply
    /// anything the lock screen needs from it (locale, colour scheme, injected objects) inside the
    /// closure. It must paint its own opaque background. Do not also call `sceneChanged` yourself.
    public func appLock<LockScreen: View>(
        _ controller: AppLockController,
        coversPresentedViews: Bool = true,
        @ViewBuilder lockScreen: @escaping () -> LockScreen
    ) -> some View {
        modifier(AppLockHostModifier(controller: controller, coversPresentedViews: coversPresentedViews,
                                     lockScreen: lockScreen))
    }
}

struct AppLockHostModifier<LockScreen: View>: ViewModifier {
    let controller: AppLockController
    let coversPresentedViews: Bool
    let lockScreen: () -> LockScreen

    @Environment(\.scenePhase) private var scenePhase
    #if canImport(UIKit) && !os(watchOS)
    @State private var window = AppLockWindow()
    #endif

    func body(content: Content) -> some View {
        content
            .overlay {
                if controller.isCovering {
                    lockScreen()
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                controller.sceneChanged(AppLockScenePhase(phase))
                #if canImport(UIKit) && !os(watchOS)
                // At a cold launch the window scene may not be connected yet when the lock first
                // covers; retry on every phase change (no-op while the window is already up).
                syncWindow()
                #endif
            }
            .task(id: controller.shouldAutoPrompt) {
                if controller.shouldAutoPrompt { await controller.runAutomaticPrompt() }
            }
            #if canImport(UIKit) && !os(watchOS)
            .onChange(of: controller.isCovering, initial: true) { _, _ in syncWindow() }
            #endif
    }

    #if canImport(UIKit) && !os(watchOS)
    private func syncWindow() {
        window.setVisible(controller.isCovering && coversPresentedViews) { AnyView(lockScreen()) }
    }
    #endif
}

#if canImport(UIKit) && !os(watchOS)
/// The window-level layer of `appLock(_:)`. Shown above the app's own windows, in the foreground
/// scene (or the first connected one).
@MainActor
final class AppLockWindow {
    private var window: UIWindow?

    func setVisible(_ visible: Bool, content: () -> AnyView) {
        guard visible else {
            window?.isHidden = true
            window = nil
            return
        }
        guard window == nil, let scene = Self.scene() else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: content())
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        self.window = window
    }

    private static func scene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}
#endif
