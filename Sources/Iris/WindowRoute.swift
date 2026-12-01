// Copyright (c) 2026 Async Digital Ltd
// SPDX-License-Identifier: MIT

import SwiftUI

/// A destination that is a window of its own rather than a screen inside a
/// `NavigationStack` or a sheet.
///
/// Conform the app's window enum and map each case to the scene it opens.
/// The mapping mirrors SwiftUI's two ways of opening a window:
/// `openWindow(id:)` for a `WindowGroup(id:)`, and
/// `openWindow(id:value:)` for a `WindowGroup(id:for:)`.
///
/// ```swift
/// enum AppWindow: WindowRoute {
///     case compose
///     case note(id: UUID)
///
///     var window: WindowRequest {
///         switch self {
///         case .compose: WindowRequest(id: "compose")
///         case .note(let id): WindowRequest(id: "note", value: id)
///         }
///     }
/// }
/// ```
///
/// A window route is the key a ``WindowNavigator`` uses for its
/// ``WindowNavigator/handoffs`` registry, so the opened window's root view
/// claims the link baton the same way a stack or sheet destination does.
///
/// Each route must identify one window. A `WindowGroup(id:)` opened by id
/// alone makes a new window on every open, and every one of those windows
/// reads the same handoff, so a baton can reach a window that was already
/// open rather than the new one. Use a `Window` scene for an id-only route,
/// or give the route a value that tells its windows apart.
public protocol WindowRoute: Hashable, Sendable {
    /// The window id, and the value if the window is opened with one.
    var window: WindowRequest { get }
}

/// The window id and optional value that SwiftUI's `openWindow` and
/// `dismissWindow` actions take.
///
/// Two requests are equal when their ids and values are equal, so a test
/// can compare the requests a fake opener received from a tap with those it
/// received from a link.
public struct WindowRequest: Hashable, Sendable, CustomDebugStringConvertible {
    /// The id of the `WindowGroup` (or `Window`) scene.
    public let id: String

    /// The value the window is opened with, or `nil` for a window opened by
    /// id alone.
    public let value: (any Hashable & Sendable)?

    private let openAction: @MainActor @Sendable (OpenWindowAction) -> Void
    private let dismissAction: @MainActor @Sendable (DismissWindowAction) -> Void

    /// A request for a window opened by id alone, as `openWindow(id:)` does.
    public init(id: String) {
        self.id = id
        self.value = nil
        self.openAction = { open in open(id: id) }
        self.dismissAction = { dismiss in dismiss(id: id) }
    }

    /// A request for a window opened with a value, as `openWindow(id:value:)`
    /// does. The value's type must match the `WindowGroup(id:for:)` scene.
    public init<Value: Codable & Hashable & Sendable>(id: String, value: Value) {
        self.id = id
        self.value = value
        self.openAction = { open in open(id: id, value: value) }
        self.dismissAction = { dismiss in dismiss(id: id, value: value) }
    }

    /// Opens this window with SwiftUI's environment action.
    @MainActor
    func open(with action: OpenWindowAction) {
        openAction(action)
    }

    /// Dismisses this window with SwiftUI's environment action.
    @MainActor
    func dismiss(with action: DismissWindowAction) {
        dismissAction(action)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.value.map { AnyHashable($0) } == rhs.value.map { AnyHashable($0) }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(value.map { AnyHashable($0) })
    }

    public var debugDescription: String {
        if let value {
            return "WindowRequest(id:\(id), value:\(String(reflecting: value)))"
        }
        return "WindowRequest(id:\(id))"
    }
}

/// One window operation a flow asks the coordinator to perform.
///
/// Carry it in the flow's `SideEffect` and hand it to
/// ``WindowNavigator/perform(_:baton:)`` from the coordinator's
/// `apply(_:_:)`:
///
/// ```swift
/// enum AppEffect: Sendable, Equatable {
///     case window(WindowStep<AppWindow>)
/// }
/// ```
public enum WindowStep<Route: WindowRoute>: Sendable, Hashable {
    /// Opens the route's window, or brings it forward if it is open.
    case open(Route)

    /// Dismisses the route's window.
    case dismiss(Route)

    /// The route the step acts on.
    public var route: Route {
        switch self {
        case .open(let route), .dismiss(let route):
            return route
        }
    }
}

/// What a ``WindowNavigator`` did with a ``WindowStep``.
public enum WindowOutcome<Route: WindowRoute>: Sendable, Hashable {
    /// The step reached the registered window actions.
    case performed(WindowStep<Route>)

    /// No window actions were registered, so the step was not performed.
    ///
    /// Attach `providingWindowActions(to:)` to a view in a scene that is on
    /// screen before the link arrives.
    case noOpener(WindowStep<Route>)

    /// The registered window actions come from a scene that cannot open
    /// more than one window, as on iPhone or in an iPad app without
    /// multiple-scene support, so the step was not performed.
    ///
    /// SwiftUI's `openWindow` does nothing there. Show the destination
    /// inside the current window instead, for example as a stack or sheet
    /// route.
    case unsupported(WindowStep<Route>)

    /// The task running the step was cancelled before the step was
    /// performed, usually because a newer link superseded it.
    case cancelled(WindowStep<Route>)
}

/// The open and dismiss actions a ``WindowNavigator`` calls.
///
/// SwiftUI only exposes `openWindow` and `dismissWindow` through a view's
/// environment. `providingWindowActions(to:)` builds this value from them
/// and registers it. Tests build it from closures that record each
/// request, so no scene is needed.
@MainActor
public struct WindowActions {
    let open: @MainActor (WindowRequest) -> Void
    let dismiss: @MainActor (WindowRequest) -> Void

    /// Whether the scene can open more than one window. When it cannot,
    /// the navigator reports ``WindowOutcome/unsupported(_:)`` and calls
    /// neither action.
    let supportsMultipleWindows: Bool

    /// Window actions backed by closures. Use this in tests to record the
    /// requests the navigator makes.
    ///
    /// - Parameters:
    ///   - open: Called with each request to open a window.
    ///   - dismiss: Called with each request to dismiss a window.
    ///   - supportsMultipleWindows: Pass `false` to stand in for a scene
    ///     that cannot open more than one window, such as on iPhone.
    public init(
        open: @escaping @MainActor (WindowRequest) -> Void,
        dismiss: @escaping @MainActor (WindowRequest) -> Void,
        supportsMultipleWindows: Bool = true
    ) {
        self.open = open
        self.dismiss = dismiss
        self.supportsMultipleWindows = supportsMultipleWindows
    }

    /// Window actions backed by SwiftUI's environment actions.
    ///
    /// - Parameters:
    ///   - openWindow: The scene's `openWindow` environment action.
    ///   - dismissWindow: The scene's `dismissWindow` environment action.
    ///   - supportsMultipleWindows: The scene's `supportsMultipleWindows`
    ///     environment value.
    public init(
        openWindow: OpenWindowAction,
        dismissWindow: DismissWindowAction,
        supportsMultipleWindows: Bool
    ) {
        self.open = { request in request.open(with: openWindow) }
        self.dismiss = { request in request.dismiss(with: dismissWindow) }
        self.supportsMultipleWindows = supportsMultipleWindows
    }
}
