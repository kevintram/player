# Handoff: implement Player v1

Paste everything below the line into a new agent session started in `/Users/kevintram/Code/player`.

---

You're picking up the implementation of **Player**, a native iOS app that plays the user's own audio and video files. The design and architecture are done and agreed with the user. Your job is to build v1 by working through the Linear issues in order.

## Read these first

1. **`ARCHITECTURE.md`** (this folder) is the source of truth for how the app is built. Read all of it before writing code.
2. **Linear project "Player v1"** (team Kevin): https://linear.app/kevintram/project/player-v1-dfddc0b90efd. It has 32 issues, KEV-900 to KEV-931, in 7 milestones. Each issue has a "Done when" list. Use the Linear tools to read them.
3. **Paper file "Player"**, on its one page "Player". Use the Paper tools, and load the Paper guide first.
   - **01 Player:** the final screens: 1 Library, 2 Player · audio, 3 Player · video, 4 Up Next, 5 Speed, 6 Dark mode — Gallery Glass.
   - **02 File import:** A1 to A5 and B1 to B3.
   - **03 References** and **04 Archive** are history. Don't build from them.
   - Take exact sizes, colours and spacing from `get_computed_styles` or `get_jsx`, not from screenshots.
4. **`design-assets/`** holds PNG renders of the SF Symbols used in Paper. They're for reference only; in code, use `UIImage(systemName:)`.

## Agreed decisions (don't reopen these)

- **Platform:** iPhone only, iOS 26 minimum, Swift 6 with strict concurrency, no third-party dependencies.
- **UI:** UIKit first. Use SwiftUI only for small, self-contained pieces hosted in `UIHostingController`.
- **Architecture:** UIKit view controllers, `@Observable` models and services behind protocols, wired up by `AppEnvironment`. No TCA and no MVVM framework.
- **Persistence:** SwiftData. Formats are whatever AVFoundation plays, so no MKV.
- **Video:** a plain `AVPlayerLayer` view for now, without AVKit's controls.
- **Imports:** files are copied into the app, never linked in place. The app's folder shows in the Files app. Every import path handles many files at once.
- **Open in / share sheet:** adds the file to Library and does not start playback.
- **Background video:** keeps playing as audio only. Picture in Picture starts only from its button.
- **Not in v1:** chapters, sleep timer, per-file speed, silence trimming, iPad layout, iCloud sync.

## Design rules from the user

- Copy Apple Podcasts conventions wherever they fit.
- Supports Light and Dark mode: pure white/black background and ink; artwork is the only colour.
- Use native iOS 26 UIKit components first, treating Paper as visual guidance (small adjustments to fit native components are fine).
- Use Liquid Glass on floating controls: system components first, otherwise `UIGlassEffect`.
- SF Pro and SF Symbols everywhere. Skip uses `gobackward.15` and `goforward.30`; Up Next uses `list.bullet`; AirPlay uses `airplayaudio`.
- Keep copy to the minimum. No explanatory hints and no "ends at" times.
- No folders anywhere in the UI. Rows do show the file format (MP4, M4B…).
- Autoplay to the next item is always on, with no setting for it.
- Speed has a − / + stepper and the presets 0.8, 1, 1.3, 1.5, 1.8 and 2.
- If an issue and Paper disagree, follow Paper and mention it.

## How to work

1. **Start with KEV-900.** This folder isn't a git repository yet, so run `git init` as part of KEV-900, add a Swift/Xcode `.gitignore`, and make an initial commit.
2. **Work through milestones 1 to 7 in order.** Before starting an issue, check its "blocked by" relations and finish those issues first.
3. **For each issue:**
   - Move it to In Progress in Linear.
   - Build it.
   - Check every "Done when" item, as described in "Verifying" below.
   - Commit, with the issue ID at the start of the message (for example `KEV-903 Build the Library screen and tab bar`).
   - Move it to Done.
   - Leave a short comment on the issue saying what you built and anything left over.
4. **If you find a bug or missing work** outside the current issue, create a new issue in the Player v1 project with the labels Player and Claude. Don't widen the current issue.
5. **Stop and ask the user** before changing any agreed decision above, adding a dependency, or adding anything outside v1.

## Verifying

- Build and run in the iOS Simulator. Screenshot each screen you build and compare it with the matching Paper artboard.
- Write the unit tests listed in ARCHITECTURE.md §10 using fake services: import, LibrarySync, Up Next and resume.
- The simulator can't prove some things: the lock screen, AirPlay, iCloud downloads and background audio from video. Note these on the issue for the user to check on a device (KEV-931 collects them).

## Watch out for

- Set up the App Group and the PlayerShare target in KEV-900. Bolting them on later is painful.
- Info.plist needs `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`, the audio background mode, and document types for the supported formats.
- `scene(_:openURLContexts:)` and the share extension must handle **every** URL they receive, not only the first. Pocket Casts fails at exactly this, and it's why the user cares.
- Copy picked files with `NSFileCoordinator` so iCloud-only files download first, and report progress for each file.
