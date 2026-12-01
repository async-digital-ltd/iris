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

    @Test func windowStepInSingleWindowSceneIsReportedUnsupported() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows, supportsMultipleWindows: false)
        let id = UUID()

        coordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "link")))
        await coordinator.waitUntilIdle()
        coordinator.route(baton: Baton(intent: .closeNote(id), flow: NavFlow(source: "tap")))
        await coordinator.waitUntilIdle()

        #expect(coordinator.outcomes == [
            .unsupported(.open(.note(id: id))),
            .unsupported(.dismiss(.note(id: id)))
        ])
        #expect(opener.opened.isEmpty)
        #expect(opener.dismissed.isEmpty)
        #expect(coordinator.windows.handoffs.handoff(for: .note(id: id)) == nil)
    }

    @Test func dismissDropsUnclaimedHandoff() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)
        let id = UUID()

        // The window opens but its root view never claims the baton.
        coordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "link")))
        await coordinator.waitUntilIdle()
        #expect(coordinator.windows.handoffs.handoff(for: .note(id: id)) != nil)

        coordinator.route(baton: Baton(intent: .closeNote(id), flow: NavFlow(source: "tap")))
        await coordinator.waitUntilIdle()

        #expect(opener.dismissed == [WindowRequest(id: "note", value: id)])
        #expect(coordinator.windows.handoffs.handoff(for: .note(id: id)) == nil)
    }

    @Test func reopenedWindowClaimsEachBatonOnce() async {
        let coordinator = WindowTestCoordinator()
        let opener = FakeWindowOpener(registeringWith: coordinator.windows)
        let id = UUID()
        let route = AppWindow.note(id: id)
        let root = SimulatedRootView(route: route, registry: coordinator.windows.handoffs)
        let first = Baton(intent: AppIntent.openNote(id), flow: NavFlow(source: "link"))
        let second = Baton(intent: AppIntent.openNote(id), flow: NavFlow(source: "tap"))

        coordinator.route(baton: first)
        await coordinator.waitUntilIdle()
        for _ in 0..<20 { await Task.waitOneTick() }
        // The window stays open, as SwiftUI reuses it for the same value.
        coordinator.route(baton: second)
        await coordinator.waitUntilIdle()
        for _ in 0..<20 { await Task.waitOneTick() }
        await root.unmount()

        #expect(opener.opened == [route.window, route.window])
        #expect(root.received == [first, second])
    }

    /// The test shown in the Windows article, kept here so it compiles.
    @Test func articleTestingSnippet() async {
        let id = UUID()
        var opened: [WindowRequest] = []
        let coordinator = WindowTestCoordinator()
        coordinator.windows.register(WindowActions(
            open: { opened.append($0) },
            dismiss: { _ in }
        ))

        coordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "link")))
        while coordinator.linkSwitcher.isBusy() { await Task.yield() }

        #expect(opened == [WindowRequest(id: "note", value: id)])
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
        while await !existing.isWaiting { await Task.yield() }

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

    @Test func optionalNilValueIsNotAnIdOnlyRequest() {
        let request = WindowRequest(id: "note", value: UUID?.none)
        #expect(request.value != nil)
        #expect(request != WindowRequest(id: "note"))
    }
}
