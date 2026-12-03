import UIKit

final class RootTabBarController: UITabBarController {
    private let environment: AppEnvironment
    let libraryViewController: LibraryViewController
    let collectionsViewController: CollectionsViewController
    let searchViewController: SearchViewController
    private var libraryTab: UITab!
    private var collectionsTab: UITab!
    private var searchTab: UISearchTab!
    private let miniPlayerView = MiniPlayerAccessoryView()
    private var miniPlayerAccessory: UITabAccessory?
    private weak var presentedPlayer: PlayerViewController?
    private var activePiPPlayer: PlayerViewController?

    override var selectedTab: UITab? {
        didSet {
            if isViewLoaded {
                updateMiniPlayerVisibility()
            }
        }
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        self.libraryViewController = LibraryViewController(environment: environment)
        self.collectionsViewController = CollectionsViewController()
        self.searchViewController = SearchViewController(environment: environment)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeColors.background
        view.tintColor = ThemeColors.primaryInk

        delegate = self
        wireCallbacks()

        let libraryNav = UINavigationController(rootViewController: libraryViewController)
        let collectionsNav = UINavigationController(rootViewController: collectionsViewController)
        let searchNav = UINavigationController(rootViewController: searchViewController)

        let libTab = UITab(
            title: "Library",
            image: UIImage(systemName: "square.stack"),
            identifier: "library"
        ) { _ in libraryNav }
        self.libraryTab = libTab

        let collTab = UITab(
            title: "Collections",
            image: UIImage(systemName: "square.grid.2x2"),
            identifier: "collections"
        ) { _ in collectionsNav }
        self.collectionsTab = collTab

        let searchTab = UISearchTab { _ in searchNav }
        searchTab.automaticallyActivatesSearch = true
        self.searchTab = searchTab

        tabs = [libTab, collTab, searchTab]
        selectedTab = libTab

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.environment.libraryStore.reload()
            await self.environment.queueStore.reload()
            self.environment.playbackController.restoreLastPlayedItem(from: self.environment.libraryStore.items)
        }
    }

    override func updateProperties() {
        super.updateProperties()
        let playback = environment.playbackController
        let item = playback.currentItem
        let isPlaying = playback.isPlaying

        if let item {
            miniPlayerView.configure(item: item, isPlaying: isPlaying, loader: environment.artworkLoader)
            if !item.isVideo {
                activePiPPlayer?.stopPictureInPictureIfNeeded()
            }
        } else {
            activePiPPlayer?.stopPictureInPictureIfNeeded()
        }
        updateMiniPlayerVisibility()
    }

    private func updateMiniPlayerVisibility() {
        let shouldShow = environment.playbackController.currentItem != nil && selectedTab !== searchTab
        if shouldShow {
            if bottomAccessory == nil {
                let accessory = miniPlayerAccessory ?? UITabAccessory(contentView: miniPlayerView)
                miniPlayerAccessory = accessory
                setBottomAccessory(accessory, animated: view.window != nil)
            }
        } else if bottomAccessory != nil {
            setBottomAccessory(nil, animated: view.window != nil)
        }
    }

    private func wireCallbacks() {
        let openAndPlay: (MediaItemRecord) -> Void = { [weak self] item in
            guard let self else { return }
            if self.environment.playbackController.currentItem?.id != item.id {
                self.environment.playbackController.loadAndPlay(item)
            } else if !self.environment.playbackController.isPlaying {
                self.environment.playbackController.play()
            }
            self.presentPlayer()
        }

        let playNext: (MediaItemRecord) -> Void = { [weak self] item in
            guard let self else { return }
            Task { @MainActor in
                await self.environment.queueStore.playNext(itemID: item.id)
                self.showToast("Playing Next")
            }
        }

        let playLast: (MediaItemRecord) -> Void = { [weak self] item in
            guard let self else { return }
            Task { @MainActor in
                await self.environment.queueStore.playLast(itemID: item.id)
                self.showToast("Added to Up Next")
            }
        }

        libraryViewController.onSelectItem = openAndPlay
        libraryViewController.onPlayNext = playNext
        libraryViewController.onPlayLast = playLast

        searchViewController.onSelectItem = openAndPlay
        searchViewController.onPlayNext = playNext
        searchViewController.onPlayLast = playLast

        miniPlayerView.onTapOpenPlayer = { [weak self] in
            self?.presentPlayer()
        }
        miniPlayerView.onTogglePlayPause = { [weak self] in
            self?.environment.playbackController.togglePlayPause()
        }
    }

    func presentPlayer() {
        guard environment.playbackController.currentItem != nil else { return }
        if presentedPlayer?.presentingViewController != nil { return }

        let playerVC = activePiPPlayer ?? PlayerViewController(environment: environment)
        playerVC.onPiPStateChanged = { [weak self] controller, isActive in
            self?.activePiPPlayer = isActive ? controller : nil
        }
        playerVC.onRestoreFromPiP = { [weak self] controller, completion in
            guard let self else {
                completion(false)
                return
            }
            if controller.presentingViewController != nil {
                completion(true)
                return
            }
            if self.presentedViewController != nil {
                self.dismiss(animated: false) { [weak self] in
                    guard let self, self.presentedViewController == nil else {
                        completion(false)
                        return
                    }
                    self.presentedPlayer = controller
                    self.present(controller, animated: true) {
                        completion(true)
                    }
                }
                return
            }
            self.presentedPlayer = controller
            self.present(controller, animated: true) {
                completion(true)
            }
        }
        playerVC.modalPresentationStyle = .fullScreen
        playerVC.modalPresentationCapturesStatusBarAppearance = true
        let zoomOptions = UIViewController.Transition.ZoomOptions()
        zoomOptions.interactiveDismissShouldBegin = { [weak playerVC] context in
            guard let playerVC else { return true }
            return playerVC.allowsInteractiveDismiss(at: context.location)
        }
        playerVC.preferredTransition = .zoom(options: zoomOptions) { [weak self] _ in
            guard let self, self.miniPlayerView.window != nil else { return nil }
            return self.miniPlayerView
        }
        presentedPlayer = playerVC
        present(playerVC, animated: true)
    }

    func handleDidEnterBackground() {
        (presentedPlayer ?? activePiPPlayer)?.handleDidEnterBackground()
    }

    func handleWillEnterForeground() {
        (presentedPlayer ?? activePiPPlayer)?.handleWillEnterForeground()
    }

    func importExternalURLs(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return }
        selectedTab = libraryTab

        let docsPath = environment.fileStore.documentsURL.resolvingSymlinksInPath().standardizedFileURL.path
        let docsPrefix = docsPath.hasSuffix("/") ? docsPath : docsPath + "/"
        let inboxPrefix = docsPrefix + "Inbox/"

        var externalURLsToImport: [URL] = []
        var inboxURLsToClean: [URL] = []
        var alreadyInDocuments = false

        for url in fileURLs {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            if resolved.hasPrefix(inboxPrefix) {
                externalURLsToImport.append(url)
                inboxURLsToClean.append(url)
            } else if resolved.hasPrefix(docsPrefix) {
                alreadyInDocuments = true
            } else {
                externalURLsToImport.append(url)
            }
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var addedIDs: [UUID] = []
            var failures: [ImportFailure] = []

            if !externalURLsToImport.isEmpty {
                let result = await self.environment.importService.importFiles(urls: externalURLsToImport)
                addedIDs.append(contentsOf: result.importedIDs)
                failures.append(contentsOf: result.failures)

                for inboxURL in inboxURLsToClean {
                    try? FileManager.default.removeItem(at: inboxURL)
                }
            }

            if alreadyInDocuments {
                let syncResult = await self.environment.librarySync.sync()
                addedIDs.append(contentsOf: syncResult.addedIDs)
                failures.append(contentsOf: syncResult.failures)
            }

            await self.environment.libraryStore.reload()

            if !addedIDs.isEmpty {
                self.environment.libraryStore.highlightBriefly(addedIDs)
                self.showToast("Added to Library")
            }
            if !failures.isEmpty {
                ImportErrorAlert.present(for: failures, from: self)
            }
        }
    }

    func handleSyncResult(_ result: LibrarySyncResult) {
        if !result.removedIDs.isEmpty {
            for removedID in result.removedIDs {
                environment.playbackController.handleItemDeleted(id: removedID)
            }
        }
        if !result.incomingAddedIDs.isEmpty {
            selectedTab = libraryTab
            environment.libraryStore.highlightBriefly(result.incomingAddedIDs)
            showToast("Added to Library")
        }
        if !result.failures.isEmpty {
            ImportErrorAlert.present(for: result.failures, from: self)
        }
    }

    func showToast(_ message: String) {
        if selectedTab === searchTab {
            ToastView.show(
                message: message,
                in: view,
                above: view.keyboardLayoutGuide.topAnchor,
                bottomOffset: 14
            )
            return
        }
        let extraOffset: CGFloat = bottomAccessory != nil ? 76 : 14
        ToastView.show(
            message: message,
            in: view,
            above: tabBar.topAnchor,
            bottomOffset: extraOffset
        )
    }
}

extension RootTabBarController: UITabBarControllerDelegate {
    func tabBarController(
        _ tabBarController: UITabBarController,
        didSelectTab selectedTab: UITab,
        previousTab: UITab?
    ) {
        updateMiniPlayerVisibility()
    }
}
