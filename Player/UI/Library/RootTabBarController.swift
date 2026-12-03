import UIKit

final class RootTabBarController: UITabBarController {
    private let environment: AppEnvironment
    let libraryViewController: LibraryViewController
    let searchViewController: SearchViewController
    private var libraryTab: UITab!

    init(environment: AppEnvironment) {
        self.environment = environment
        self.libraryViewController = LibraryViewController(environment: environment)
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

        let libraryNav = UINavigationController(rootViewController: libraryViewController)
        let searchNav = UINavigationController(rootViewController: searchViewController)

        let libTab = UITab(
            title: "Library",
            image: UIImage(systemName: "square.stack"),
            identifier: "library"
        ) { _ in libraryNav }
        self.libraryTab = libTab

        let searchTab = UISearchTab { _ in searchNav }
        tabs = [libTab, searchTab]
        selectedTab = libTab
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

                // Clean up Documents/Inbox copies created by iOS when openInPlace == false.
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
                self.showAddedToLibraryToast()
            }
            if !failures.isEmpty {
                ImportErrorAlert.present(for: failures, from: self)
            }
        }
    }

    func handleSyncResult(_ result: LibrarySyncResult) {
        if !result.incomingAddedIDs.isEmpty {
            selectedTab = libraryTab
            environment.libraryStore.highlightBriefly(result.incomingAddedIDs)
            showAddedToLibraryToast()
        }
        if !result.failures.isEmpty {
            ImportErrorAlert.present(for: result.failures, from: self)
        }
    }

    func showAddedToLibraryToast() {
        let extraOffset: CGFloat = bottomAccessory != nil ? 76 : 14
        ToastView.show(
            message: "Added to Library",
            in: view,
            above: tabBar.topAnchor,
            bottomOffset: extraOffset
        )
    }
}
