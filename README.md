<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/iris-wordmark-dark.svg">
  <img src="docs/assets/iris-wordmark-light.svg" alt="Iris" width="340">
</picture>

[![Swift Versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fasync-digital-ltd%2Firis%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/async-digital-ltd/iris) [![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fasync-digital-ltd%2Firis%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/async-digital-ltd/iris) [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A small Swift package for routing incoming URLs (custom-scheme deep links
and Universal Links alike) into typed SwiftUI navigation, without
hand-rolling navigation plumbing for each new screen.

## What it does

- Turns an incoming URL into an app-defined `Intent` via your `URLParsing` codec.
- A `NavigationFlow` translates each intent into a list of `Step` values:
  - `Step.nav(.push/.present/.popToRoot/.dismissSheet)`: structural navigation, dispatched by Iris.
  - `Step.effect(_)`: consumer-defined side-effects, handled in your coordinator's `apply(_:_:)`.
- `PlumbedCoordinatorBase<Flow>` ships the navigators, facade, executors,
  and stack/sheet `HandoffRegistry`s out of the box; subclasses just declare
  their `Flow` and override `apply(_:_:)` when there are effects to handle.
- Latest-wins cancellation so a newer link supersedes one in flight.
- Hand-off batons let destination views consume the link payload once
  the screen mounts; the registry auto-cleans on `.delivered`.
- Window routes: a `WindowNavigator` opens and dismisses windows from the
  coordinator's `apply(_:_:)`, so a tap and a link open the same window
  on visionOS, macOS and iPadOS.

## Case studies

Iris is the package behind [Deep linking as an input
language](https://async-digital.com/case-studies/deep-linking/), a series of
measurement-led writeups on the problems it exists to solve: where URL
handling should live, resolving the same URL to the right meaning from
anywhere in the app, keeping taps and URLs on one resolver, and what happens
when links arrive faster than the UI can mount them. [Iris internals: how it
works](https://async-digital.com/case-studies/deep-linking/internals/) walks
the pipeline this package implements.

## Requirements

- iOS 17+, macOS 14+ or visionOS 1+
- Swift 6.0 / Xcode 16+

## Installation

Add to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/async-digital-ltd/iris.git", from: "1.0.0")
]
```

…and depend on the `Iris` product from any target that needs it.

## Quick sketch

```swift
// 1. Define your flow.
enum MyFlow: NavigationFlow {
    typealias Intent = MyIntent
    typealias Route = TopLevel.StackRoute
    typealias SheetRoute = TopLevel.SheetRoute

    static func operations(intent: Intent) -> [Step<Route, SheetRoute, Never>] {
        switch intent {
        case .showInbox:
            return [.nav(.popToRoot), .nav(.push(.inbox))]
        case .showProfile(let id):
            return [.nav(.popToRoot), .nav(.push(.profile(id: id)))]
        case .unknown:
            return []
        }
    }
}

// 2. Subclass PlumbedCoordinatorBase.
@MainActor @Observable
final class AppCoordinator: PlumbedCoordinatorBase<MyFlow> {}

// 3. Drive NavigationStack from the inherited facade.
NavigationStack(path: coordinator.nav.pathBinding) {
    RootView()
        .navigationDestination(for: TopLevel.StackRoute.self) { route in
            // …
        }
}
.sheet(item: coordinator.nav.sheetBinding) { route in
    // …
}
```

### Windows

A screen that is a window of its own goes through the same coordinator.
Name each window as a route, carry window steps as a side-effect, and let
a `WindowNavigator` perform them:

```swift
// 1. Map each window to its scene id and, optionally, a value.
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

// 2. The flow returns window steps as a side-effect.
enum MyEffect: Sendable, Equatable {
    case window(WindowStep<AppWindow>)
}
// operations(intent:) returns [.effect(.window(.open(.note(id: id))))]

// 3. The coordinator forwards them to its navigator.
@MainActor @Observable
final class AppCoordinator: PlumbedCoordinatorBase<MyFlow> {
    let windows = WindowNavigator<AppWindow, MyIntent>()

    override func apply(_ effect: MyEffect, _ baton: Baton<MyIntent>) async {
        switch effect {
        case .window(let step):
            await windows.perform(step, baton: baton)
        }
    }
}

// 4. The main scene gives the navigator its window actions. A link
//    reaches the coordinator as a baton, the same way a tap does.
WindowGroup {
    RootView()
        .providingWindowActions(to: coordinator.windows)
        .onOpenURL { url in
            let intent = MyURLCodec().parse(url)
            coordinator.route(baton: Baton(intent: intent, flow: NavFlow(source: "link")))
        }
}
```

A window step that cannot be performed is never dropped silently. With
no registered actions it returns `.noOpener`; where the scene cannot open
more than one window, as on iPhone, it returns `.unsupported`. Both are
logged. The DocC article "Windows" covers hand-offs to the opened window
and testing with a fake opener.

## Scaffolding skills

`Sources/Iris/Excluded/Skills/` holds five `SKILL.md` templates aimed
at coding agents (excluded from the SwiftPM target). They scaffold a new
consumer end to end:

- `iris-bootstrap`: generates the Intent / routes / flow / codec /
  coordinator / app-entry wiring.
- `iris-test-scaffold`: generates Swift Testing suites for codec, flow,
  and handoff lifecycle.
- `iris-audit`: runs eight wiring-coverage checks against an existing
  consumer.
- `iris-visualize`: produces a Mermaid diagram of the URL → Intent →
  Step → Route → View pipeline.
- `iris-url-catalog`: produces a Markdown table of every supported URL.

## Stability

Iris follows [Semantic Versioning](https://semver.org). The public API is
stable and will not break within a major version: no source-breaking change
ships in a minor or patch release. Anything that would break a consumer
waits for the next major version and is documented in that release's notes.

The promise covers the public surface of the `Iris` product. Internal
symbols and the templates under `Sources/Iris/Excluded/` are outside it and
may change at any time.

## Contributing

Issues are welcome: bug reports, questions about wiring a host app, and
proposals for changes all belong in the
[issue tracker](https://github.com/async-digital-ltd/iris/issues).

Please open an issue before opening a pull request. Agreeing the shape of a
change first avoids work that cannot be merged, and keeps the public API
promise above intact.

## Licence

Iris is available under the MIT License. See [LICENSE](LICENSE) for the
full text.
