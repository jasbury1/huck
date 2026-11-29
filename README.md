<p align="center">
  <img src="docs/images/huck-icon.png" alt="Huck app icon" width="128" height="128">
</p>

<h1 align="center">Huck</h1>

<p align="center">
  A fast, native Hacker News client for iPhone and iPad.
</p>

<p align="center">
  <a href="https://github.com/jasbury1/huck/actions/workflows/ci.yml"><img src="https://github.com/jasbury1/huck/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <!-- Swap for the public TestFlight link once beta testing opens. -->
  <img src="https://img.shields.io/badge/TestFlight-coming%20soon-0D96F6?logo=apple&logoColor=white" alt="TestFlight: coming soon">
  <img src="https://img.shields.io/badge/iOS-27.1%2B-000000?logo=apple&logoColor=white" alt="iOS 27.1+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-blue" alt="License: GPLv3"></a>
</p>

---

Huck is a Hacker News reader made to feel at home on iOS. No ads, no tracking: just the stories and conversations you came for. It's built entirely in SwiftUI, follows Apple's design conventions, and stays quick even in threads with thousands of comments.

It's named after my family's dog.

<p align="center">
  <img src="docs/images/screenshots/gestures.png" alt="Swipe a story to upvote or favorite it" width="200">
  <img src="docs/images/screenshots/collections.png" alt="Feeds and your own collections" width="200">
  <img src="docs/images/screenshots/light-dark.png" alt="Top Stories in light and dark mode" width="200">
  <img src="docs/images/screenshots/compose.png" alt="Submitting a new post" width="200">
</p>

<p align="center">
  <img src="docs/images/screenshots/split-view.png" alt="A story list and its comment thread side by side" width="820">
</p>

## Features

- **Every feed.** Top, New, Best, Ask HN, Show HN, and Jobs.
- **Native gestures.** Swipe a story to upvote, favorite, or hide it, swipe a comment to collapse its thread, and touch and hold anything for more.
- **Readable threads.** Nested comments you can collapse and sort, inline polls, and formatting for code blocks and quotes. New accounts are highlighted so you can spot them at a glance.
- **Your HN account.** Sign in to upvote, favorite, flag, comment, and submit stories.
- **Search.** Look up stories, comments, polls, Ask HN, Show HN, and users, and filter by author, date, or comment count.
- **Collections.** Save stories into your own collections, synced across your devices with iCloud. There's also a built-in *Trending repos* collection of the GitHub projects HN is talking about right now.
- **Your feed, your rules.** Hide stories you've read, hide individual stories, or block users entirely.
- **Made for iPhone and iPad.** Split view on iPad, light and dark mode, and an in-app browser for links.
- **Private.** No ads, analytics, or tracking. See the [privacy policy](PRIVACY.md).

## Download

Huck isn't on the App Store yet. A public TestFlight beta is on the way, and this page will link to it when it opens. Until then, you can [build it yourself](#building).

## Contributing

Bug reports, feature ideas, and pull requests are all welcome.

- **Found a bug or have an idea?** [Open an issue](https://github.com/jasbury1/huck/issues). For bugs, include your device, your iOS version, and the steps to reproduce.
- **Want to write code?** Read [CONTRIBUTING.md](CONTRIBUTING.md) to get set up. For anything bigger than a small fix, open an issue first so we can agree on the approach before you put time into it.

## Building

You'll need Xcode 27.2 and [Homebrew](https://brew.sh).

```sh
git clone https://github.com/jasbury1/huck.git
cd huck
make bootstrap
open Huck.xcodeproj
```

Then run the **Huck** scheme. [CONTRIBUTING.md](CONTRIBUTING.md) covers configuration, tests, and how the project is laid out.

## License

Huck is free software, released under the [GNU General Public License v3.0](LICENSE).

Huck is an independent project and isn't affiliated with Y Combinator or Hacker News.
