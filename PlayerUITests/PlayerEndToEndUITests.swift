import XCTest

@MainActor
final class PlayerEndToEndUITests: XCTestCase {
    private var screenshotDir: URL? {
        guard let path = ProcessInfo.processInfo.environment["PLAYER_E2E_SCREENSHOT_DIR"],
              !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private var appearancePrefix: String {
        ProcessInfo.processInfo.environment["PLAYER_E2E_PREFIX"] ?? "light"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(appearancePrefix)_\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)

        if let dir = screenshotDir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = dir.appendingPathComponent("\(appearancePrefix)_\(name).png")
            try? screenshot.pngRepresentation.write(to: fileURL)
        }
    }

    private func mediaRow(in app: XCUIApplication, startingWith title: String) -> XCUIElement {
        app.cells.matching(
            NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "mediaItemRow", title)
        ).firstMatch
    }

    func testEmptyLibraryAndImportMenu() throws {
        let app = XCUIApplication()
        app.launch()

        let emptyTitle = app.staticTexts["Add Audio & Video"]
        guard emptyTitle.waitForExistence(timeout: 4) else {
            throw XCTSkip("Library is non-empty; empty-state check only runs on a fresh install.")
        }

        XCTAssertTrue(app.buttons["Choose Files"].exists)
        XCTAssertTrue(app.buttons["Choose from Photos"].exists)
        capture("00_empty_library")

        let addButton = app.buttons["Add Media"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 3))
        addButton.tap()

        // Verify the UIMenu opened (a second "Choose Files" action appears alongside the empty-state button).
        let menuChooseFiles = app.buttons.matching(identifier: "Choose Files")
        let predicate = NSPredicate(format: "count >= 2")
        expectation(for: predicate, evaluatedWith: menuChooseFiles)
        waitForExpectations(timeout: 3)
        capture("00_import_menu")
    }

    func testFullLibraryPlaybackSpeedUpNextSearchAndVideoFlow() throws {
        let app = XCUIApplication()
        app.launch()

        let trunkRow = mediaRow(in: app, startingWith: "Part 2 — Trunk")
        if !trunkRow.waitForExistence(timeout: 10) {
            throw XCTSkip("Seeded demo media not present in simulator Documents container.")
        }

        let ep12Row = mediaRow(in: app, startingWith: "Ep 12: How we see the dark")
        let calmRow = mediaRow(in: app, startingWith: "Designing calm technology")
        XCTAssertTrue(ep12Row.waitForExistence(timeout: 5))
        XCTAssertTrue(calmRow.waitForExistence(timeout: 5))

        // 1. Verify filter chips (Audio / Video / All)
        let audioChip = app.buttons["Audio"]
        let videoChip = app.buttons["Video"]
        let allChip = app.buttons["All"]
        XCTAssertTrue(audioChip.waitForExistence(timeout: 3))
        XCTAssertTrue(videoChip.exists)
        XCTAssertTrue(allChip.exists)

        audioChip.tap()
        XCTAssertTrue(trunkRow.waitForExistence(timeout: 3))
        XCTAssertFalse(ep12Row.exists)

        videoChip.tap()
        XCTAssertTrue(ep12Row.waitForExistence(timeout: 3))
        XCTAssertFalse(trunkRow.exists)

        allChip.tap()
        XCTAssertTrue(trunkRow.waitForExistence(timeout: 3))
        XCTAssertTrue(ep12Row.waitForExistence(timeout: 3))

        // 2. Queue two items via long-press context menu
        ep12Row.press(forDuration: 0.9)
        let playNextButton = app.buttons["Play Next"]
        XCTAssertTrue(playNextButton.waitForExistence(timeout: 3))
        playNextButton.tap()
        sleep(1)

        calmRow.press(forDuration: 0.9)
        let playLastButton = app.buttons["Play Last"]
        XCTAssertTrue(playLastButton.waitForExistence(timeout: 3))
        playLastButton.tap()
        sleep(1)

        // 3. Open Audio Player
        trunkRow.tap()
        let closePlayer = app.buttons["Close Player"]
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 5))
        let speedButton = app.buttons["Playback Speed"]
        XCTAssertTrue(speedButton.waitForExistence(timeout: 3))
        sleep(1)
        capture("02_player_audio")

        // 4. Open Speed Popover, select 1.5x, and verify tapping readout cycles through presets
        speedButton.tap()
        let preset15 = app.buttons["1.5"]
        XCTAssertTrue(preset15.waitForExistence(timeout: 3))
        preset15.tap()
        let readout = app.buttons["speedReadoutButton"]
        XCTAssertTrue(readout.waitForExistence(timeout: 3))
        XCTAssertEqual(readout.label, "Playback speed, 1.5×")
        readout.tap()
        XCTAssertEqual(readout.label, "Playback speed, 1.8×")
        readout.tap()
        XCTAssertEqual(readout.label, "Playback speed, 2×")
        readout.tap()
        XCTAssertEqual(readout.label, "Playback speed, 0.8×")
        let increaseSpeed = app.buttons["Increase speed"]
        let decreaseSpeed = app.buttons["Decrease speed"]
        XCTAssertFalse(decreaseSpeed.isEnabled)
        increaseSpeed.tap()
        XCTAssertEqual(readout.label, "Playback speed, 1×")
        increaseSpeed.tap()
        XCTAssertEqual(readout.label, "Playback speed, 1.3×")
        decreaseSpeed.tap()
        XCTAssertEqual(readout.label, "Playback speed, 1×")
        preset15.tap()
        sleep(1)
        capture("05_speed_popover")

        // Dismiss Speed popover by tapping upper artwork area
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(preset15.waitForNonExistence(timeout: 4))

        // 5. Open Up Next Sheet (medium & expanded large detents)
        let upNextButton = app.buttons["Up Next"]
        XCTAssertTrue(upNextButton.waitForExistence(timeout: 3))
        upNextButton.tap()
        let upNextHeading = app.staticTexts["Up Next"]
        XCTAssertTrue(upNextHeading.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Ep 12: How we see the dark"].waitForExistence(timeout: 3))
        sleep(1)
        capture("04_up_next")

        // Expand Up Next sheet to large detent and verify readability
        let startDrag = upNextHeading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let endDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        startDrag.press(forDuration: 0.05, thenDragTo: endDrag)
        sleep(1)
        capture("04b_up_next_expanded")

        // Dismiss expanded Up Next sheet by swiping down
        let dismissStart = upNextHeading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let dismissEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        dismissStart.press(forDuration: 0.05, thenDragTo: dismissEnd)
        XCTAssertTrue(upNextHeading.waitForNonExistence(timeout: 4))

        // 6. Dismiss Player -> verify Library + floating Liquid Glass Mini Player
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 3))
        closePlayer.tap()
        XCTAssertTrue(audioChip.waitForExistence(timeout: 5))
        let miniPlayerButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Now Playing:'")
        ).firstMatch
        XCTAssertTrue(miniPlayerButton.waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.isHittable)
        sleep(1)
        capture("01_library_with_mini_player")

        // Verify tapping the floating Mini Player opens Player via .zoom and dismisses cleanly
        miniPlayerButton.tap()
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 4))
        closePlayer.tap()
        XCTAssertTrue(miniPlayerButton.waitForExistence(timeout: 4))

        // 7. Open Collections tab -> verify Coming Soon & Mini Player visible
        let collectionsTab = app.tabBars.buttons["Collections"]
        let libraryTab = app.tabBars.buttons["Library"]
        XCTAssertTrue(collectionsTab.waitForExistence(timeout: 3))
        collectionsTab.tap()
        XCTAssertTrue(app.staticTexts["Coming Soon"].waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.waitForExistence(timeout: 3))
        XCTAssertTrue(miniPlayerButton.isHittable)
        sleep(1)
        capture("08_collections")

        // Verify Collections -> Search -> ✕ returns to Collections cleanly with tab bar & Mini Player intact
        let searchTab = app.tabBars.buttons["Search"]
        XCTAssertTrue(searchTab.waitForExistence(timeout: 3))
        searchTab.tap()
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.waitForNonExistence(timeout: 3))
        let cancelSearchButton = app.buttons["Close"]
        let fallbackCancelButton = app.buttons["Cancel"]
        if cancelSearchButton.waitForExistence(timeout: 2) {
            cancelSearchButton.tap()
        } else {
            XCTAssertTrue(fallbackCancelButton.waitForExistence(timeout: 2))
            fallbackCancelButton.tap()
        }
        XCTAssertTrue(app.staticTexts["Coming Soon"].waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.waitForExistence(timeout: 4))
        XCTAssertTrue(collectionsTab.waitForExistence(timeout: 3) && collectionsTab.isHittable)
        XCTAssertTrue(libraryTab.exists && libraryTab.isHittable)
        XCTAssertTrue(searchTab.exists && searchTab.isHittable)

        // Switch back to Library before opening Search so previous tab is Library
        libraryTab.tap()
        XCTAssertTrue(audioChip.waitForExistence(timeout: 4))

        // 8. Open Photos-style Search -> verify Recently Played, auto-focused bottom search bar & hidden mini player
        XCTAssertTrue(searchTab.waitForExistence(timeout: 3))
        searchTab.tap()

        XCTAssertTrue(searchField.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Recently Played"].waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.waitForNonExistence(timeout: 3))
        sleep(1)
        capture("07a_search_opened")

        // Verify tapping ✕ dismisses Search back to Library and restores tab bar + Mini Player
        if cancelSearchButton.waitForExistence(timeout: 2) {
            cancelSearchButton.tap()
        } else {
            XCTAssertTrue(fallbackCancelButton.waitForExistence(timeout: 2))
            fallbackCancelButton.tap()
        }
        XCTAssertTrue(audioChip.waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.isHittable)
        XCTAssertTrue(libraryTab.exists && libraryTab.isHittable)
        XCTAssertTrue(collectionsTab.exists && collectionsTab.isHittable)
        XCTAssertTrue(searchTab.exists && searchTab.isHittable)

        // Re-open Search and filter
        XCTAssertTrue(searchTab.waitForExistence(timeout: 3))
        searchTab.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 4))
        XCTAssertTrue(miniPlayerButton.waitForNonExistence(timeout: 3))

        searchField.typeText("dark")

        let videoResult = mediaRow(in: app, startingWith: "Ep 12: How we see the dark")
        XCTAssertTrue(videoResult.waitForExistence(timeout: 4))
        sleep(1)
        capture("07b_search_results")

        // 9. Tap video item -> verify Video Player (AVPlayerLayer)
        videoResult.tap()
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ep 12: How we see the dark"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["MP4"].waitForExistence(timeout: 4))
        sleep(2)
        capture("03_player_video")
    }

    func testTransportControlAnimations() throws {
        let app = XCUIApplication()
        app.launch()

        let trunkRow = mediaRow(in: app, startingWith: "Part 2 — Trunk")
        if !trunkRow.waitForExistence(timeout: 10) {
            throw XCTSkip("Seeded demo media not present in simulator Documents container.")
        }

        trunkRow.tap()
        let skipForward = app.buttons["Skip Forward 30 Seconds"]
        let skipBack = app.buttons["Skip Back 15 Seconds"]
        let pauseButton = app.buttons["Pause"]
        let playButton = app.buttons["Play"]
        XCTAssertTrue(skipForward.waitForExistence(timeout: 5))
        XCTAssertTrue(skipBack.exists)
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 5))

        // Pause -> Play -> Pause symbol transition
        pauseButton.tap()
        XCTAssertTrue(playButton.waitForExistence(timeout: 3))
        usleep(450_000)
        playButton.tap()
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 3))
        usleep(450_000)

        // Single skip forward + rapid consecutive skip forward taps
        skipForward.tap()
        usleep(550_000)
        skipForward.tap()
        usleep(180_000)
        skipForward.tap()
        usleep(550_000)

        // Single skip back + rapid consecutive skip back taps
        skipBack.tap()
        usleep(550_000)
        skipBack.tap()
        usleep(180_000)
        skipBack.tap()
        usleep(550_000)

        capture("transport_controls")
    }
}
