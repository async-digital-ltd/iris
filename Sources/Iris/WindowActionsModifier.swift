// Copyright (c) 2026 Async Digital Ltd
// SPDX-License-Identifier: MIT

import SwiftUI

/// Registers the scene's `openWindow` and `dismissWindow` actions with a
/// ``WindowNavigator`` while the view is on screen.
private struct WindowActionsModifier<Route: WindowRoute, Intent: Sendable & Equatable>: ViewModifier {
    let navigator: WindowNavigator<Route, Intent>

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @State private var registration: WindowNavigator<Route, Intent>.Registration?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if let registration { navigator.unregister(registration) }
                registration = navigator.register(
                    WindowActions(
                        openWindow: openWindow,
                        dismissWindow: dismissWindow,
                        supportsMultipleWindows: supportsMultipleWindows
                    )
                )
            }
            .onDisappear {
                if let registration { navigator.unregister(registration) }
                registration = nil
            }
    }
}

public extension View {
    /// Gives a ``WindowNavigator`` this scene's `openWindow` and
    /// `dismissWindow` actions while the view is on screen.
    ///
    /// SwiftUI only exposes those actions through the environment, so a
    /// coordinator cannot reach them on its own. Attach this to the root
    /// view of the app's main scene, the one that is on screen when a link
    /// arrives. Several scenes may attach it; the navigator uses the one
    /// registered most recently and falls back to the earlier ones as
    /// scenes close.
    ///
    /// Where the scene cannot open more than one window, as on iPhone, the
    /// navigator reports ``WindowOutcome/unsupported(_:)`` for every step.
    ///
    /// ```swift
    /// WindowGroup {
    ///     RootView()
    ///         .providingWindowActions(to: coordinator.windows)
    /// }
    /// ```
    func providingWindowActions<Route: WindowRoute, Intent: Sendable & Equatable>(
        to navigator: WindowNavigator<Route, Intent>
    ) -> some View {
        modifier(WindowActionsModifier(navigator: navigator))
    }
}
