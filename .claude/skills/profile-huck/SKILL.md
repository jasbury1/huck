---
name: profile-huck
description: Profile Huck on the user's iPhone with xctrace to find why scrolling or a screen feels slow or stuttery. Use for any "laggy", "stuttery", "hitchy" or "slow" report, before guessing at a fix.
---

# Profiling Huck on a device

Measure first. Guessed fixes for stutter cost several rounds; a trace names the cause. Profile on the physical iPhone, not a simulator: simulator Debug builds stutter far more than a phone and skew the result.

## 1. Record

1. **Stop the Xcode run** (`StopProject`). `xctrace record --attach` cannot find the app while Xcode's debugger owns it, by pid or by name.
2. Find the phone's UDID: `xcrun xctrace list devices`.
3. Record in the background, launching Huck under Instruments, with a long time limit (the user has to read your message, then scroll):

```sh
nohup xcrun xctrace record --template 'SwiftUI' --instrument 'Hitches' \
  --device <UDID> --time-limit 180s --output /tmp/huck-before.trace \
  --no-prompt --launch -- com.jamesasbury.Huck > /tmp/huck-xctrace.log 2>&1 &
```

The instrument is `Hitches`, not "Animation Hitches" (`xcrun xctrace list instruments`).

4. Tell the user exactly what to do (for example: open Feed → Top Stories, scroll steadily 30–45 s, reply "done"). Don't poll.
5. When they reply, stop and save: `pkill -INT -f 'xctrace record'`, then wait until `pgrep -f 'xctrace record'` is empty. Saving a trace takes a minute or so.

## 2. Symbolicate

A Debug build has no dSYM, and `xctrace symbolicate --dsym Huck.debug.dylib` crashes. Build one first:

```sh
xcrun dsymutil <DerivedData>/Build/Products/Debug-iphoneos/Huck.app/Huck.debug.dylib -o /tmp/HuckDebug.dSYM
xcrun xctrace symbolicate --input /tmp/huck-before.trace --dsym /tmp/HuckDebug.dSYM
```

Check that `dwarfdump --uuid` of the dylib matches the `Huck.debug.dylib +0x…` UUID in the trace; if not, the trace is from a different build.

## 3. Read

Start with `xcrun xctrace toc --input <trace>`, and always pass `--time-start/--time-end` to keep output small.

| Question | Command |
|---|---|
| How bad are the hitches? | `show --track Hitches --summary "Summary: Hitches"` and `--list "All Hitches"` |
| Which views update too often or too long? | `show --track SwiftUI --summary "Summary: Long Updates" --time-start 12s --time-end 21s` |
| What does the main thread spend time on? | `show --track "Huck (<pid>)/Main Thread (<tid>)" --calltree Profile …` (get the track name from `list tracks --type "Process/Thread"`) |

Tips:
- **The tell is a parent view's body updating dozens of times** (for example `StoryFeedView.body` 41 times in 9 s). Something it reads is changing per child, so every child change re-runs the parent. Look at what the parent body touches that each row mutates.
- Rank the profile by inclusive time with a short Python script over `--format text` output (split on tabs; column 2 is weight). Raw call trees are enormous.
- Expand a hot closure by aggregating the frames beneath it, to see which SwiftUI modifiers or helpers it spends time in.
- The Cause & Effect graph cannot be read from the CLI; use "Change Call Trees" instead.
- Per-row costs worth checking: `inflect: true` string interpolation, formatters built in `body`, accessibility labels, and observed-property writes that don't change the value (a write redraws every reader even when the value is equal).

## 4. Fix, then verify

Fix one cause, rebuild, and record a second trace into `/tmp/huck-after.trace` with the same scroll. Compare the same numbers: body update counts, worst hitch, hitch durations. Hitch totals are not comparable if the recordings differ in length.

Also run `make lint test` before finishing.

## Past findings (Nov 2026)

- Top Stories stutter: the always-on blocked-users filter read every story's author inside `StoryFeed.visibleStories`, so each story loading re-ran the whole feed body. Fixed by checking blocked authors per row (`FeedStoryRow`, `FeedFilter.judgesDetails`).
- `ThumbnailCache` didn't remember failures, so one PDF link was fetched 14 times in 3 s. It now remembers failures for 5 minutes.
