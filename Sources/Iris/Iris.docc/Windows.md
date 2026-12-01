# Windows

Open and dismiss windows through the coordinator, so a tap and a link
reach a window by the same path.

## Overview

On visionOS, and in multi-window apps on macOS and iPadOS, a screen is
often a window of its own: a `WindowGroup(id:)` opened with
`openWindow(id:)`, or a `WindowGroup(id:for:)` opened with a value through
`openWindow(id:value:)`. SwiftUI exposes those actions only through a
view's environment. Without help, an app calls `openWindow` from a button
and again from its `.onOpenURL` handler. That is two resolvers, and a link
to a window can drift from the tap that opens it.

Iris routes windows through the coordinator instead:

- A ``WindowRoute`` names each window the app can open and maps it to a
  ``WindowRequest``: a window id and, optionally, a value.
- A ``WindowStep`` asks for a window to open or to be dismissed. The flow
  carries it as a side-effect.
- A ``WindowNavigator`` holds the scene's window actions and performs the
  step. The coordinator calls it from `apply(_:_:)`.
- `View/providingWindowActions(to:)` registers the scene's `openWindow`
  and `dismissWindow` actions with the navigator.

Window steps run inside ``RouteCoordinator/route(baton:)`` like every
other step, so a tap baton and a link baton for the same intent produce
the same window request.

## Define the window routes

Conform an enum to ``WindowRoute``. Each case maps to the scene it opens.
The value type must match the `WindowGroup(id:for:)` scene and be
`Codable`, `Hashable` and `Sendable`.

```swift
enum ComposeKind: String, Codable, Hashable, Sendable {
    case reply, forward
}

enum AppWindow: WindowRoute {
    case compose(ComposeKind)
    case note(id: UUID)
    case settings

    var window: WindowRequest {
        switch self {
        case .compose(let kind): WindowRequest(id: "compose", value: kind)
        case .note(let id): WindowRequest(id: "note", value: id)
        case .settings: WindowRequest(id: "settings")
        }
    }
}
```

## Carry window steps in the flow

Add a case that carries a ``WindowStep`` to the flow's `SideEffect`, and
return it from `operations(intent:)` alongside any structural steps:

```swift
enum AppEffect: Sendable, Equatable {
    case window(WindowStep<AppWindow>)
}

enum AppFlow: NavigationFlow {
    typealias Intent = AppIntent
    typealias Route = AppRoute
    typealias SheetRoute = AppSheetRoute
    typealias SideEffect = AppEffect

    static func operations(intent: Intent) -> [Step<Route, SheetRoute, AppEffect>] {
        switch intent {
        case .openNote(let id):
            return [.effect(.window(.open(.note(id: id))))]
        case .closeNote(let id):
            return [.effect(.window(.dismiss(.note(id: id))))]
        // ...
        }
    }
}
```

## Perform them in the coordinator

Give the coordinator a ``WindowNavigator`` and forward window steps to
``WindowNavigator/perform(_:baton:)``:

```swift
@MainActor @Observable
final class AppCoordinator: PlumbedCoordinatorBase<AppFlow> {
    let windows = WindowNavigator<AppWindow, AppIntent>()

    override func apply(_ effect: AppEffect, _ baton: Baton<AppIntent>) async {
        switch effect {
        case .window(let step):
            await windows.perform(step, baton: baton)
        }
    }
}
```

## Register the window actions

Attach `providingWindowActions(to:)` to the root view of the scene that
is on screen when links arrive. It registers the scene's `openWindow` and
`dismissWindow` actions while the view is on screen. If several scenes
attach it, the navigator uses the most recent registration and falls back
to earlier ones as scenes close. `MyURLCodec` is the app's ``URLParsing``
codec; see <doc:URLParsing>.

```swift
@main
struct ExampleApp: App {
    @State private var coordinator = AppCoordinator()

    var body: some Scene {
        WindowGroup {
            RootView()
                .providingWindowActions(to: coordinator.windows)
                .onOpenURL { url in
                    let intent = MyURLCodec().parse(url)
                    coordinator.route(baton: Baton(intent: intent, flow: NavFlow(source: "link")))
                }
        }

        WindowGroup(id: "note", for: UUID.self) { $id in
            if let id {
                NoteView(id: id)
                    .onLink(from: coordinator.windows.handoffs.handoff(for: .note(id: id))) { baton in
                        // Finish setting up from baton.intent.
                    }
            }
        }
    }
}
```

## Hand the baton to the window

``WindowNavigator/handoffs`` is a ``HandoffRegistry`` keyed by window
route. When a step opens a window, the navigator delivers the baton into
the route's handoff, and the window's root view claims it once with
`onLink(from:consume:)`, exactly as a stack or sheet destination does.
If the window is already open and its root view is waiting on its
handoff, that view receives the baton and no fresh handoff is made. A
dismiss step drops any baton the window never claimed. See
<doc:Handoffs>.

Each window route must identify one window. A `WindowGroup(id:)` opened
by id alone makes a new window on every open, and all of those windows
read the same handoff, so a baton can reach a window that was already
open. Use a `Window` scene for an id-only route, or give the route a
value that tells its windows apart.

## When a window cannot open

A step is never dropped silently. ``WindowNavigator/perform(_:baton:)``
returns a ``WindowOutcome`` and stores it in
``WindowNavigator/lastOutcome``:

- ``WindowOutcome/performed(_:)``: the step reached the window actions.
- ``WindowOutcome/noOpener(_:)``: no window actions were registered. The
  navigator also logs an error under the `Iris` subsystem. Check that the
  scene that receives links attaches `providingWindowActions(to:)`.
- ``WindowOutcome/unsupported(_:)``: the registered scene cannot open more
  than one window, as on iPhone or in an iPad app without multiple-scene
  support, where SwiftUI's `openWindow` does nothing. The navigator logs
  an error. Show the destination inside the current window instead.
- ``WindowOutcome/cancelled(_:)``: a newer link cancelled the step before
  it ran. Under latest wins, only the newer window opens.

The log names the step's kind and the window's scene id only. Route
values can carry user data, so they never reach the log.

On a cold launch, SwiftUI can deliver the launch URL before the main
scene's `onAppear` registers its actions. That step returns
``WindowOutcome/noOpener(_:)``. If the app must not lose it, check
``WindowNavigator/lastOutcome`` once the scene is on screen and route the
link again.

## Testing

Register ``WindowActions`` built from closures in place of SwiftUI's
actions, and assert on the requests they receive. No scene is needed.
A tap and a link both reach the coordinator as a baton, so the test
routes one directly, then waits until the coordinator is idle:

```swift
@MainActor
@Test func noteIntentOpensTheNoteWindow() async {
    let id = UUID()
    var opened: [WindowRequest] = []
    let coordinator = AppCoordinator()
    coordinator.windows.register(WindowActions(
        open: { opened.append($0) },
        dismiss: { _ in }
    ))

    coordinator.route(baton: Baton(intent: .openNote(id), flow: NavFlow(source: "link")))
    while coordinator.linkSwitcher.isBusy() { await Task.yield() }

    #expect(opened == [WindowRequest(id: "note", value: id)])
}
```

Pass `supportsMultipleWindows: false` to the closure initialiser to test
how the app handles ``WindowOutcome/unsupported(_:)``.

Two ``WindowRequest`` values are equal when their ids and values are
equal, so the requests from a tap and from a link can be compared
directly.
