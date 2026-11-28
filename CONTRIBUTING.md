# Contributing to Huck

Thanks for helping out. This guide covers setting up the project and what a pull request should include.

## Before you start

- **Bugs and ideas** go in [issues](https://github.com/jasbury1/huck/issues). Check the existing issues first to avoid duplicates.
- **Small fixes** like typos, obvious bugs, and minor polish can go straight to a pull request.
- **Bigger changes** like new features, redesigns, and refactors should start as an issue. Larger designs are written up in [`docs/proposals/`](docs/proposals/) before the work starts.

## Setup

You'll need Xcode 27.2 (pinned in [`.xcode-version`](.xcode-version)) and [Homebrew](https://brew.sh).

```sh
git clone https://github.com/jasbury1/huck.git
cd huck
make bootstrap      # installs SwiftFormat, SwiftLint, xcbeautify; creates Config/Local.xcconfig
open Huck.xcodeproj
```

Run the **Huck** scheme. `make help` lists everything you can do from the command line.

### Configuration

Build settings live in [`Config/`](Config/), not in the project file:

| File | Applies to |
|---|---|
| `Base.xcconfig` | Every target: signing team, deployment target, Swift settings |
| `App.xcconfig` | The app: bundle ID, version, Info.plist keys, feature switches |
| `Debug.xcconfig` / `Release.xcconfig` | The app, per configuration |
| `HuckTests.xcconfig` / `HuckUITests.xcconfig` | The test targets |
| `Local.xcconfig` | You alone (git ignores it). Overrides everything above. |

To build with your own Apple developer team, set `DEVELOPMENT_TEAM` in `Local.xcconfig`. A free Personal Team can't use iCloud, so also set `HUCK_ICLOUD_SYNC = NO`. Feature switches, such as iCloud sync and a kill switch that blocks all posting, are explained in `App.xcconfig` and copied (commented out) into `Local.xcconfig.example`.

## Project layout

```
Huck/
├── App/            Entry point, root view, sign-in session, build configuration
├── Features/       One folder per feature: Feed, Story, Thread, Compose,
│                   Account, Search, Collections, Settings, Debug
├── Components/     Reusable views shared across features
├── Networking/     The HackerNewsAPI facade, its services and caches, domain models
├── Stores/         App-wide state that persists: interactions, recently viewed
├── Formatting/     Turning HN's HTML, dates, and counts into display text
├── Common/         Generic building blocks: LRUCache, MinHeap, AsyncSemaphore
├── Resources/      Assets, app icon, string catalog, privacy manifest
└── Preview Content/  Assets for SwiftUI previews only
HuckTests/          Unit tests (Swift Testing), mirroring Huck/
HuckUITests/        UI tests (XCTest)
Config/             xcconfig files and entitlements
docs/               Architecture notes, decision records, proposals
```

Each feature folder holds that feature's views and the models only it uses. Code that two or more features share moves to `Components/`, `Stores/`, or `Formatting/`.

## How the app is put together

- **All Hacker News traffic goes through `HackerNewsAPI`.** Behind it, Huck uses the Algolia API for search and whole comment threads, the official Firebase API for live rankings, and `news.ycombinator.com` itself for signing in and posting. See [`Huck/Networking/README.md`](Huck/Networking/README.md).
- **Swift 6 language mode, main actor by default.** Types that do background work opt out with `nonisolated`, or are actors.
- **Observation (`@Observable`) throughout**, with one owner for each piece of state. See [decision 0001](docs/decisions/0001-story-state-ownership.md).

There's more in [`docs/`](docs/).

## Tests and linting

```sh
make test       # unit tests
make test-ui    # UI tests (offline, over recorded fixtures)
make lint       # SwiftFormat + SwiftLint, as CI runs them
make format     # fix what can be fixed automatically
```

The UI tests replay recorded responses, so they never touch Hacker News. If you change a request, re-record the responses with `make record-fixtures`.

## Pull requests

- Keep each PR to one change, and describe what it does and why. The [PR template](.github/pull_request_template.md) has a short checklist.
- `make lint test test-ui` should pass. [CI](.github/workflows/ci.yml) runs the same checks on every pull request.
- For UI changes, check both iPhone and iPad, and both light and dark mode. Include screenshots.
- Follow Apple's conventions. Huck aims to look and behave like a native iOS app, so prefer system components to custom ones.
- Be gentle with Hacker News's servers. Cache what you can, and don't add requests that poll or fan out without a limit.

## Releases

Xcode Cloud builds archives for TestFlight and the App Store. Its workflows are configured in App Store Connect, and the repository's hook scripts are in [`ci_scripts/`](ci_scripts/). Xcode Cloud sets the build number, so for a release bump only `MARKETING_VERSION` in `Config/App.xcconfig`.
