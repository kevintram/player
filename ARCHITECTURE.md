# Player: architecture (v1)

A native iOS player for your own audio and video files. This document covers how the app is put together. The screens are in the Paper file **Player**, on its one page "Player", under the sections **01 Player** and **02 File import**.

Status: draft for review, 2026-12-02.

---

## 1. Decisions at a glance

| Topic | Decision |
|---|---|
| Platform | iPhone, **iOS 26 minimum** (Liquid Glass). Swift 6, strict concurrency. |
| UI | **UIKit first.** SwiftUI only for small, self-contained views where it's clearly easier, hosted in `UIHostingController`. |
| Architecture | **UIKit view controllers + `@Observable` models + services behind protocols.** No TCA, no MVVM framework. |
| Persistence | **SwiftData.** |
| Formats | Whatever AVFoundation plays: MP3, M4A, M4B, AAC, WAV, AIFF, MP4, M4V, MOV. **No MKV.** |
| Files | Imports are **copied into the app**. The app's folder is visible in the Files app. |
| Video | **Plain video view** (`AVPlayerLayer`) for now. Apple's full video player and controls come later. |
| Third-party code | None. |

---

## 2. Project layout

One Xcode project with three targets:

- **Player**: the app.
- **PlayerShare**: a share extension, so "Player" shows up in the share sheet and accepts many files at once.
- **PlayerTests**: unit tests.

The app and the extension share an **App Group** container, used to hand off files from the extension to the app.

```
Player/
  App/            AppDelegate, SceneDelegate, AppEnvironment (wires everything together)
  Library/        MediaItem model, LibraryStore, LibrarySync, ImportService
  Playback/       PlaybackController, NowPlaying, AudioSession
  UI/
    Library/      LibraryViewController, rows, empty state, add menu
    Player/       PlayerViewController, transport, scrubber, toolbar, VideoView
    UpNext/       UpNextViewController
    Speed/        SpeedPopoverViewController
    Shared/       Glass helpers, toast, artwork tiles
  Support/        SF Symbol helpers, formatters (durations, formats)
PlayerShare/      ShareViewController
PlayerTests/
```

---

## 3. How the pieces fit

```
 UIKit view controllers  ──observe──▶  @Observable models  ──call──▶  Services (protocols)
 (draw screens, forward taps)          (LibraryStore,                 (FileStore, MediaInspector,
                                        PlaybackController)            SwiftData, AVFoundation, MediaPlayer)
```

- **View controllers** stay thin. They draw state and forward user actions to a model, and hold no business logic.
- **Models** are `@Observable` classes on the main actor. In iOS 26, UIKit automatically tracks `@Observable` reads in `updateProperties()` and `viewWillLayoutSubviews()`, so views refresh when a model changes without any extra plumbing.
- **Services** wrap the outside world (files, AVFoundation, the lock screen) behind small protocols. The real app uses the real service; tests use fakes. This is the one idea borrowed from TCA.
- **`AppEnvironment`** is built once in `SceneDelegate` and passed into view controllers through their initialisers. There are no singletons, except the system ones we can't avoid, such as `MPRemoteCommandCenter`.

---

## 4. Data model (SwiftData)

```swift
@Model final class MediaItem {
  @Attribute(.unique) var id: UUID
  var relativePath: String      // inside Documents/
  var fingerprint: String       // file size + hash of first and last 64 KB
  var title: String             // from metadata, else the filename
  var format: String            // "MP4", "M4B"… shown in rows
  var isVideo: Bool
  var duration: Double          // seconds
  var position: Double          // resume point, seconds
  var isPlayed: Bool
  var artworkFile: String?      // in Application Support/Artwork/
  var dateAdded: Date
  var lastPlayedAt: Date?       // stamped when playback starts; drives Search Recently Played
  var importState: ImportState  // .importing(progress) / .ready / .failed
}

@Model final class QueueEntry {   // Up Next, in order
  var item: MediaItem
  var sortIndex: Int
}
```

App-wide settings (playback speed, now-playing item) go in `UserDefaults`. Speed is one global value: v1 has no per-file speed.

**The fingerprint** lets us:
- skip duplicates when the same file is imported twice, and
- keep progress when a file is renamed in the Files app.

---

## 5. Where files live

| Location | What | Visible in the Files app? |
|---|---|---|
| `Documents/` | The media files themselves | **Yes** (On My iPhone › Player) |
| `Application Support/` | SwiftData store, artwork thumbnails | No |
| App Group `Incoming/` | Files handed over by the share extension | No |

Info.plist: `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` are both on. Together they make the Files-app folder appear and let other apps' "Open in" hand us files.

**LibrarySync** runs at launch and every time the app returns to the foreground:
1. Scan `Documents/`, including subfolders. Library shows no folders; everything appears in one flat list.
2. A file with no `MediaItem` gets imported: either a new file, or a renamed one matched by fingerprint.
3. A `MediaItem` whose file is gone is removed from Library and Up Next.
4. Move anything in the App Group's `Incoming/` folder into `Documents/`, then import it.

Deleting an item in Library deletes its file in `Documents/`.

---

## 6. Import

Every way in ends up in one **`ImportService`** (an actor). It takes a list of URLs, so many files at once is the normal case, not a special one.

| Way in | Screen | How it arrives |
|---|---|---|
| Choose Files | A2, A3 | `UIDocumentPickerViewController`, `allowsMultipleSelection = true`, limited to playable types. We copy the files ourselves (not `asCopy`) so each row can show its own progress. |
| Choose from Photos | A2 | `PHPickerViewController`, videos only, `selectionLimit = 0` (unlimited). We copy each video out with `loadFileRepresentation`. |
| Open in / share sheet | B1, B2 | The share extension copies the files into the App Group, then the app picks them up next time it's active. A single "Open in" goes through `scene(_:openURLContexts:)`, which handles every URL it receives, not just the first. |
| Files-app folder | B3 | LibrarySync (section 5). |

**For each file:**
1. Check the type is playable. If it isn't, collect the error.
2. Compute the fingerprint. If it's a duplicate, skip the file.
3. Add a `MediaItem` straight away with `importState = .importing`. It appears greyed out at the top of Library (A4).
4. Copy into `Documents/` with `NSFileCoordinator`, which also downloads iCloud files first, and update the progress as it goes.
5. Read the metadata through `MediaInspector` (AVFoundation): duration, title and artwork. Video files get a thumbnail from `AVAssetImageGenerator`.
6. Mark the item `.ready`.

At the end of a batch, all failures are shown in **one** alert (A5). When files came from another app, a short "Added to Library" toast is shown (B2), and nothing starts playing.

---

## 7. Playback

**`PlaybackController`** is a `@MainActor @Observable` class that owns a single `AVPlayer`.

- **Up Next:** our own ordered list (`QueueEntry`), not `AVQueuePlayer`. When an item finishes, the next one starts automatically; there's no setting for this.
- **Speed:** `defaultRate` and `rate`, with `audioTimePitchAlgorithm = .timeDomain` so voices sound natural at higher speeds. The speed popover offers − / + steps and the presets 0.8, 1, 1.3, 1.5, 1.8 and 2.
- **Skip:** back 15 seconds and forward 30, drawn with the `gobackward.15` and `goforward.30` SF Symbols.
- **Resume:** the position is saved every 5 seconds while playing, plus on pause, on item change and when the app goes to the background. Near the end counts as played.
- **UI updates:** a periodic time observer at about 4 updates a second drives the scrubber. Nothing else reads the clock.
- **Audio session** (`AudioSession` service): category `.playback`. It handles interruptions such as calls, and pauses when headphones are unplugged.
- **Lock screen** (`NowPlaying` service): `MPNowPlayingInfoCenter` plus `MPRemoteCommandCenter` for play/pause, skip 15/30, scrubbing and speed.
- **Video:** `VideoView` hosts an `AVPlayerLayer`. When the app goes to the background, we set `layer.player = nil` so playback continues as audio only, then reconnect when it comes back. Picture in Picture never starts by itself.
- **Picture in Picture** (manual, in v1): `AVPictureInPictureController(playerLayer:)`. This is built after the plain video view works.
- **AirPlay:** `AVRoutePickerView` behind the AirPlay toolbar button.

---

## 8. Screens (UIKit)

- **Root:** `UITabBarController` matching Apple Photos' exact iOS 26 tab bar configuration: a compact `[Library | Collections]` glass pill on the bottom left (`square.stack` / `square.grid.2x2`) and a detached round `UISearchTab` (`automaticallyActivatesSearch = true`) on the bottom right, with no `UITabAccessory` so the tab pill keeps its compact width and Photos-native search morph. The **mini player** floats as an independent Liquid Glass capsule right above the tab bar on Library and Collections and fades out cleanly while searching.
- **Library:** `UICollectionView` with a list layout (no row separators) and a diffable data source. It contains the All / Audio / Video filter, the rows and the empty state (A1). The + button opens a `UIMenu` (A2).
- **Collections:** placeholder screen with a large "Collections" title and a centered faded `square.grid.2x2` icon with "Coming Soon".
- **Search:** Photos-style bottom search bar (`Search your library`) with keyboard auto-activation and a dismiss `✕` returning to the previous tab. Before typing, shows a large "Search" title and a "Recently Played" row of up to 3 square artwork tiles (backed by `MediaItem.lastPlayedAt`); typing replaces it with matching Library-style rows (no separators, swipe to delete, long-press menu).
- **Player:** presented full-screen over Library with an Apple Podcasts-style full-bleed artwork backdrop and light status bar. It's one screen for audio and video: artwork or `VideoView`, title, format, scrubber, transport, and a glass toolbar with speed, AirPlay and Up Next.
- **Up Next:** a dark smoked-glass sheet (`UISheetPresentationController`) with drag to reorder, swipe to remove, and Clear.
- **Speed:** a dark glass popover anchored to the speed button.
- **Glass:** system components where they exist; for our own floating views, `UIGlassEffect` in a `UIVisualEffectView`.
- **Appearance:** supports both Light and Dark mode (white/black ground and ink; artwork is the only colour).
- **Text:** SF Pro (the system font) everywhere. **Icons:** SF Symbols everywhere.

---

## 9. Concurrency

- UI, models and `PlaybackController` run on the main actor.
- `ImportService` is an actor. File copying and metadata reading happen off the main thread.
- SwiftData: the UI reads from the main `ModelContext`. Imports write through a `@ModelActor`, so large batches don't block the UI.

---

## 10. Testing

Unit tests cover the logic that would hurt most if it broke, using fake services:

- **Import:** many files at once, duplicates, unsupported types, and a failure partway through a batch.
- **LibrarySync:** files added, removed and renamed in the Files-app folder.
- **Queue:** autoplay to the next item, reorder, remove, clear.
- **Resume:** the position is saved and restored, and items near the end are marked played.

Manual checks on a device: lock screen, AirPlay, background audio from video, and imports from iCloud.

---

## 11. Build order

1. Project setup: targets, App Group, Info.plist keys, SwiftData store.
2. Library: model, list, empty state, LibrarySync with the Files-app folder.
3. Import: Choose Files, then Photos, then the share extension and Open in.
4. Playback: audio player screen, speed, skip, scrubbing, resume, Up Next.
5. System: background audio, lock screen, AirPlay, interruptions.
6. Video: plain video view, background-as-audio, then manual Picture in Picture.
7. Polish: glass, mini player, toasts, error alerts.

---

## 12. Not in v1

- Chapters
- Sleep timer
- Per-file speed
- Silence trimming
- MKV and other formats AVFoundation can't play
- Apple's full video player controls
- iPad layout
- iCloud sync of progress between devices
