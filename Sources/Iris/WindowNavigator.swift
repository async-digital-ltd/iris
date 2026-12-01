// Copyright (c) 2026 Async Digital Ltd
// SPDX-License-Identifier: MIT

import Foundation
import Observation
import os

/// Opens and dismisses windows on the coordinator's behalf, so a tap and a
/// link reach a window through the same coordinator path.
///
/// SwiftUI's `openWindow` and `dismissWindow` actions live only in a view's
/// environment. Without a navigator, an app calls them from a button and,
/// separately, from its URL handler: two resolvers that can drift apart.
/// The navigator holds the actions that a scene registers with
/// `providingWindowActions(to:)`, and the coordinator
/// calls it from `apply(_:_:)`:
///
/// ```swift
/// @MainActor @Observable
/// final class AppCoordinator: PlumbedCoordinatorBase<AppFlow> {
///     let windows = WindowNavigator<AppWindow, AppIntent>()
///
///     override func apply(_ effect: AppEffect, _ baton: Baton<AppIntent>) async {
///         switch effect {
///         case .window(let step):
///             await windows.perform(step, baton: baton)
///         }
///     }
/// }
/// ```
///
/// Window steps run inside ``RouteCoordinator/route(baton:)`` like every
/// other step, so latest wins applies: a newer link cancels a window open
/// that has not happened yet, and ``perform(_:baton:)`` reports
/// ``WindowOutcome/cancelled(_:)`` for it.
///
/// A step that cannot be performed is never dropped silently. When no
/// actions are registered, ``perform(_:baton:)`` returns
/// ``WindowOutcome/noOpener(_:)``; when the registered scene cannot open
/// more than one window, it returns ``WindowOutcome/unsupported(_:)``. Either
/// way it stores the outcome in ``lastOutcome`` and logs it.
@Observable
@MainActor
public final class WindowNavigator<Route: WindowRoute, Intent: Sendable & Equatable> {
    /// A token for one registration of window actions, used to remove it.
    public struct Registration: Hashable, Sendable {
        let id: UUID
    }

    /// Handoffs keyed by window route. The opened window's root view claims
    /// its baton with `.onLink(from: navigator.handoffs.handoff(for: route))`.
    public let handoffs = HandoffRegistry<Route, Intent>()

    /// The outcome of the most recent ``perform(_:baton:)`` call, or `nil`
    /// before the first one.
    public private(set) var lastOutcome: WindowOutcome<Route>?

    /// Registered actions, oldest first. The newest is the one used, so a
    /// scene that closes hands back to the scene registered before it.
    /// Observed, so a view reading ``hasActions`` updates as scenes come and
    /// go.
    private var registrations: [(registration: Registration, actions: WindowActions)] = []

    @ObservationIgnored
    private let logger = Logger(subsystem: "Iris", category: "WindowNavigator")

    public init() {}

    /// Whether any window actions are registered.
    public var hasActions: Bool {
        !registrations.isEmpty
    }

    /// Registers window actions. The newest registration is the one the
    /// navigator calls.
    ///
    /// - Returns: A token to pass to ``unregister(_:)``.
    @discardableResult
    public func register(_ actions: WindowActions) -> Registration {
        let registration = Registration(id: UUID())
        registrations.append((registration, actions))
        return registration
    }

    /// Removes a registration. Removing one that is already gone does
    /// nothing.
    public func unregister(_ registration: Registration) {
        registrations.removeAll { $0.registration == registration }
    }

    /// Performs a window step through the registered actions.
    ///
    /// For ``WindowStep/open(_:)``, the window is asked to open and the
    /// baton is then delivered through ``handoffs``, where the window's root
    /// view claims it. For ``WindowStep/dismiss(_:)``, the window is asked
    /// to close and any baton still waiting in the route's handoff is
    /// dropped, so a later mount of that window cannot claim a stale link.
    ///
    /// Cancellation is checked once, before anything happens. A step that
    /// has opened its window always delivers its baton.
    ///
    /// - Parameters:
    ///   - step: The window operation to perform.
    ///   - baton: The baton that caused the step.
    /// - Returns: What happened to the step. The same value is stored in
    ///   ``lastOutcome``.
    @discardableResult
    public func perform(_ step: WindowStep<Route>, baton: Baton<Intent>) async -> WindowOutcome<Route> {
        let outcome = await outcome(of: step, baton: baton)
        lastOutcome = outcome
        log(outcome)
        return outcome
    }

    /// Logs a step that was not performed. Only the step's kind and the
    /// window's scene id are public; route values can carry user data.
    private func log(_ outcome: WindowOutcome<Route>) {
        switch outcome {
        case .noOpener(let step):
            let kind = step.kind
            let window = step.route.window.id
            logger.error("No window actions: \(kind, privacy: .public) \(window, privacy: .public) not performed")
        case .unsupported(let step):
            let kind = step.kind
            let window = step.route.window.id
            logger.error("No multiple windows: \(kind, privacy: .public) \(window, privacy: .public) not performed")
        case .performed, .cancelled:
            break
        }
    }

    private func outcome(of step: WindowStep<Route>, baton: Baton<Intent>) async -> WindowOutcome<Route> {
        if Task.isCancelled { return .cancelled(step) }
        guard let actions = registrations.last?.actions else { return .noOpener(step) }
        guard actions.supportsMultipleWindows else { return .unsupported(step) }

        switch step {
        case .open(let route):
            actions.open(route.window)
            await deliver(baton, to: route)
            await Task.waitOneTick()
        case .dismiss(let route):
            actions.dismiss(route.window)
            handoffs.remove(for: route)
        }
        return .performed(step)
    }

    /// Mirrors ``GenericRouteNavigator/pushRoute(_:registry:baton:)``: wake a
    /// root view already waiting on the route's handoff, or register a fresh
    /// handoff and buffer the baton in it.
    private func deliver(_ baton: Baton<Intent>, to route: Route) async {
        if let existing = handoffs.handoff(for: route), await existing.deliver(baton) {
            return
        }
        let handoff = handoffs.register(for: route)
        await handoff.deliver(baton)
    }
}

private extension WindowStep {
    /// The step's kind, safe to log in public: it carries no route data.
    var kind: String {
        switch self {
        case .open: "open"
        case .dismiss: "dismiss"
        }
    }
}
