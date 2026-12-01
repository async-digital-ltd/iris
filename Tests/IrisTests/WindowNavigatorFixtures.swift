// Copyright (c) 2026 Async Digital Ltd
// SPDX-License-Identifier: MIT

import Foundation
@testable import Iris

// Fixtures for WindowNavigatorTests.

enum Kind: String, Codable, Hashable, Sendable {
    case draft, sent
}

enum AppWindow: WindowRoute {
    case compose
    case note(id: UUID)

    var window: WindowRequest {
        switch self {
        case .compose: WindowRequest(id: "compose")
        case .note(let id): WindowRequest(id: "note", value: id)
        }
    }
}

enum AppIntent: Sendable, Equatable {
    case compose
    case openNote(UUID)
    case closeNote(UUID)
    case loadThenOpenNote(UUID)
}

enum AppEffect: Sendable, Equatable {
    case window(WindowStep<AppWindow>)
    case loadThenOpen(AppWindow)
}

enum AppRoute: Hashable, Sendable {
    case detail
}

enum AppSheet: Identifiable, Hashable, Sendable {
    case unused
    var id: Self { self }
}

enum AppFlow: NavigationFlow {
    typealias Intent = AppIntent
    typealias Route = AppRoute
    typealias SheetRoute = AppSheet
    typealias SideEffect = AppEffect

    static func operations(intent: AppIntent) -> [Step<AppRoute, AppSheet, AppEffect>] {
        switch intent {
        case .compose:
            return [.nav(.dismissSheet), .effect(.window(.open(.compose)))]
        case .openNote(let id):
            return [.nav(.dismissSheet), .effect(.window(.open(.note(id: id))))]
        case .closeNote(let id):
            return [.effect(.window(.dismiss(.note(id: id))))]
        case .loadThenOpenNote(let id):
            return [.effect(.loadThenOpen(.note(id: id)))]
        }
    }
}

private let codec = URLPathRouter<AppIntent>(
    scheme: "example",
    routes: [
        URLRoute(
            "note/:id",
            parse: { captures in
                guard let raw = captures["id"], let id = UUID(uuidString: raw) else { return nil }
                return .openNote(id)
            },
            emit: { intent in
                if case .openNote(let id) = intent { return URLEmission(id.uuidString) }
                return nil
            }
        )
    ]
)

@MainActor
final class WindowTestCoordinator: PlumbedCoordinatorBase<AppFlow> {
    let windows = WindowNavigator<AppWindow, AppIntent>()
    private(set) var outcomes: [WindowOutcome<AppWindow>] = []
    private(set) var isLoading = false

    func open(_ url: URL) {
        guard let intent = codec.parse(url) else { return }
        route(baton: Baton(intent: intent, flow: NavFlow(source: "link")))
    }

    override func apply(_ effect: AppEffect, _ baton: Baton<AppIntent>) async {
        switch effect {
        case .window(let step):
            outcomes.append(await windows.perform(step, baton: baton))
        case .loadThenOpen(let route):
            isLoading = true
            try? await Task.sleep(for: .seconds(5))
            isLoading = false
            outcomes.append(await windows.perform(.open(route), baton: baton))
        }
    }

    func waitUntilIdle() async {
        while linkSwitcher.isBusy() { await Task.yield() }
    }
}

/// Records every request in place of SwiftUI's `openWindow` and
/// `dismissWindow`.
@MainActor
final class FakeWindowOpener {
    private(set) var opened: [WindowRequest] = []
    private(set) var dismissed: [WindowRequest] = []
    private var registration: WindowNavigator<AppWindow, AppIntent>.Registration?
    private weak var navigator: WindowNavigator<AppWindow, AppIntent>?

    init(
        registeringWith navigator: WindowNavigator<AppWindow, AppIntent>,
        supportsMultipleWindows: Bool = true
    ) {
        self.navigator = navigator
        registration = navigator.register(WindowActions(
            open: { [weak self] request in self?.opened.append(request) },
            dismiss: { [weak self] request in self?.dismissed.append(request) },
            supportsMultipleWindows: supportsMultipleWindows
        ))
    }

    func unregister() {
        if let registration { navigator?.unregister(registration) }
        registration = nil
    }
}

/// Stands in for a window root view carrying
/// `.onLink(from: registry.handoff(for: route))`: whenever the registry
/// shows a handoff identity it has not claimed from, it claims from it, as
/// the view's `.task(id: ObjectIdentifier(handoff))` restarts on re-render.
///
/// Claimed handoffs are held strongly, so a freed handoff's address cannot
/// be reused by a later one and hide it from the identity check.
@MainActor
final class SimulatedRootView {
    private(set) var received: [Baton<AppIntent>] = []
    private var task: Task<Void, Never>?

    init(route: AppWindow, registry: HandoffRegistry<AppWindow, AppIntent>) {
        task = Task { @MainActor [weak self] in
            var claimed: [Handoff<AppIntent>] = []
            while !Task.isCancelled {
                if let handoff = registry.handoff(for: route),
                   !claimed.contains(where: { $0 === handoff }) {
                    claimed.append(handoff)
                    if let baton = await handoff.claim() {
                        self?.received.append(baton)
                    }
                } else {
                    await Task.yield()
                }
            }
        }
    }

    func unmount() async {
        task?.cancel()
        await task?.value
    }
}
