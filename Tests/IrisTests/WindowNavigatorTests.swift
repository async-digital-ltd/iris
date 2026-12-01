// Copyright (c) 2026 Async Digital Ltd
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import Iris

@MainActor
struct WindowNavigatorTests {

    // MARK: - Exit tests

    @Test func windowOpensRegisteredWindowWithIdAndValue() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)
        let id = UUID()

        coordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "tap")))
        await coordinator.waitUntilIdle()

        #expect(opener.opened == [WindowRequest(id: "note", value: id)])
        #expect(opener.opened.first?.id == "note")
        #expect(opener.opened.first?.value as? UUID == id)
        #expect(opener.dismissed.isEmpty)
        #expect(coordinator.windows.lastOutcome == .performed(.open(.note(id: id))))
    }

    @Test func tapAndLinkOpenTheSameWindow() async throws {
        let id = UUID()
        let url = try #require(URL(string: "example://note/\(id.uuidString)"))

        let tapCoordinator = WindowTestCoordinator()
        let tapOpener = FakeWindowOpener(registeringWith: tapCoordinator.windows)
        tapCoordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "tap")))
        await tapCoordinator.waitUntilIdle()

        let linkCoordinator = WindowTestCoordinator()
        let linkOpener = FakeWindowOpener(registeringWith: linkCoordinator.windows)
        linkCoordinator.open(url)
        await linkCoordinator.waitUntilIdle()

        #expect(tapOpener.opened.count == 1)
        #expect(tapOpener.opened == linkOpener.opened)
        #expect(tapOpener.dismissed == linkOpener.dismissed)
    }

    @Test func newerBatonCancelsPendingWindowOpen() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)
        let older = UUID()
        let newer = UUID()

        // The older intent loads before it opens its window. Wait until it is
        // suspended in that load, so its open is genuinely pending.
        coordinator.route(baton: Baton(intent: .loadThenOpenNote(older), flow: NavFlow(source: "link")))
        while !coordinator.isLoading { await Task.yield() }

        coordinator.route(baton: Baton(intent: .openNote(newer), flow: NavFlow(source: "link")))
        await coordinator.waitUntilIdle()

        #expect(opener.opened == [WindowRequest(id: "note", value: newer)])
        #expect(coordinator.outcomes.contains(.cancelled(.open(.note(id: older)))))
        #expect(coordinator.windows.handoffs.handoff(for: .note(id: older)) == nil)
    }

    @Test func windowOpenWithoutOpenerIsReported() async {
        let coordinator = WindowTestCoordinator()
        let id = UUID()

        coordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "link")))
        await coordinator.waitUntilIdle()

        #expect(!coordinator.windows.hasActions)
        #expect(coordinator.windows.lastOutcome == .noOpener(.open(.note(id: id))))
        #expect(coordinator.outcomes == [.noOpener(.open(.note(id: id)))])
        #expect(coordinator.windows.handoffs.handoff(for: .note(id: id)) == nil)
    }

    @Test func openedWindowClaimsBatonOnce() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)
        let id = UUID()
        let route = AppWindow.note(id: id)
        let root = SimulatedRootView(route: route, registry: coordinator.windows.handoffs)
        let baton = Baton(intent: AppIntent.openNote(id), flow: NavFlow(source: "link"))

        coordinator.route(baton: baton)
        await coordinator.waitUntilIdle()
        // Give the root view time to pick up any later handoff identity, as
        // its `.task(id:)` would on re-render.
        for _ in 0..<20 { await Task.waitOneTick() }
        await root.unmount()

        #expect(opener.opened == [route.window])
        #expect(root.received == [baton])
    }

    // MARK: - Supporting behaviour

    @Test func idOnlyWindowOpensWithIdAndNoValue() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)

        coordinator.route(baton: Baton(intent: .compose, flow: NavFlow(source: "tap")))
        await coordinator.waitUntilIdle()

        #expect(opener.opened == [WindowRequest(id: "compose")])
        #expect(opener.opened.first?.value == nil)
    }

    @Test func dismissStepCallsDismissWithTheSameRequest() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)
        let id = UUID()

        coordinator.route(baton: Baton(intent: .closeNote(id), flow: NavFlow(source: "tap")))
        await coordinator.waitUntilIdle()

        #expect(opener.opened.isEmpty)
        #expect(opener.dismissed == [WindowRequest(id: "note", value: id)])
        #expect(coordinator.windows.lastOutcome == .performed(.dismiss(.note(id: id))))
    }

    @Test func dismissWithoutOpenerIsReported() async {
        let coordinator = WindowTestCoordinator()
        let id = UUID()

        coordinator.route(baton: Baton(intent: .closeNote(id), flow: NavFlow(source: "tap")))
        await coordinator.waitUntilIdle()

        #expect(coordinator.windows.lastOutcome == .noOpener(.dismiss(.note(id: id))))
    }

    @Test func openOnAlreadyOpenWindowDeliversToWaitingRootView() async {
        let coordinator = WindowTestCoordinator()
        _ = FakeWindowOpener(registeringWith: coordinator.windows)
        let id = UUID()
        let route = AppWindow.note(id: id)

        // The window is open and its root view is waiting on its handoff.
        let existing = coordinator.windows.handoffs.register(for: route)
        async let waited: Baton<AppIntent>? = existing.claim()
        await Task.yield()

        let baton = Baton(intent: AppIntent.openNote(id), flow: NavFlow(source: "link"))
        await coordinator.windows.perform(.open(route), baton: baton)

        let received = await waited
        #expect(received == baton)
        let current = coordinator.windows.handoffs.handoff(for: route)
        #expect(current == nil || current === existing,
                "the waiting handoff must receive the baton; a fresh handoff must never replace it")
    }

    @Test func latestRegistrationWinsAndUnregisterFallsBack() async {
        let navigator = WindowNavigator<AppWindow, AppIntent>()
        let first = FakeWindowOpener(registeringWith: navigator)
        let second = FakeWindowOpener(registeringWith: navigator)
        let baton = Baton(intent: AppIntent.compose, flow: NavFlow(source: "tap"))

        await navigator.perform(.open(.compose), baton: baton)
        #expect(first.opened.isEmpty)
        #expect(second.opened == [WindowRequest(id: "compose")])

        second.unregister()
        await navigator.perform(.open(.compose), baton: baton)
        #expect(first.opened == [WindowRequest(id: "compose")])

        first.unregister()
        #expect(!navigator.hasActions)
        #expect(await navigator.perform(.open(.compose), baton: baton) == .noOpener(.open(.compose)))
    }

    @Test func cancelledTaskDoesNotPerform() async {
        let navigator = WindowNavigator<AppWindow, AppIntent>()
        let opener = FakeWindowOpener(registeringWith: navigator)
        let baton = Baton(intent: AppIntent.compose, flow: NavFlow(source: "tap"))

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await navigator.perform(.open(.compose), baton: baton)
        }

        #expect(await task.value == .cancelled(.open(.compose)))
        #expect(opener.opened.isEmpty)
    }

    @Test func requestEqualityComparesIdAndValue() {
        let id = UUID()
        #expect(WindowRequest(id: "note", value: id) == WindowRequest(id: "note", value: id))
        #expect(WindowRequest(id: "note", value: id) != WindowRequest(id: "note", value: UUID()))
        #expect(WindowRequest(id: "note", value: id) != WindowRequest(id: "other", value: id))
        #expect(WindowRequest(id: "note") != WindowRequest(id: "note", value: id))
        #expect(WindowRequest(id: "kind", value: Kind.draft) == WindowRequest(id: "kind", value: Kind.draft))
        #expect(WindowRequest(id: "kind", value: Kind.draft) != WindowRequest(id: "kind", value: Kind.sent))
        #expect(Set([WindowRequest(id: "note", value: id), WindowRequest(id: "note", value: id)]).count == 1)
    }
}

// MARK: - Fixtures

private enum Kind: String, Codable, Hashable, Sendable {
    case draft, sent
}

private enum AppWindow: WindowRoute {
    case compose
    case note(id: UUID)

    var window: WindowRequest {
        switch self {
        case .compose: WindowRequest(id: "compose")
        case .note(let id): WindowRequest(id: "note", value: id)
        }
    }
}

private enum AppIntent: Sendable, Equatable {
    case compose
    case openNote(UUID)
    case closeNote(UUID)
    case loadThenOpenNote(UUID)
}

private enum AppEffect: Sendable, Equatable {
    case window(WindowStep<AppWindow>)
    case loadThenOpen(AppWindow)
}

private enum AppRoute: Hashable, Sendable {
    case detail
}

private enum AppSheet: Identifiable, Hashable, Sendable {
    case unused
    var id: Self { self }
}

private enum AppFlow: NavigationFlow {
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
private final class WindowTestCoordinator: PlumbedCoordinatorBase<AppFlow> {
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
private final class FakeWindowOpener {
    private(set) var opened: [WindowRequest] = []
    private(set) var dismissed: [WindowRequest] = []
    private var registration: WindowNavigator<AppWindow, AppIntent>.Registration?
    private weak var navigator: WindowNavigator<AppWindow, AppIntent>?

    init(registeringWith navigator: WindowNavigator<AppWindow, AppIntent>) {
        self.navigator = navigator
        registration = navigator.register(WindowActions(
            open: { [weak self] request in self?.opened.append(request) },
            dismiss: { [weak self] request in self?.dismissed.append(request) }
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
private final class SimulatedRootView {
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
