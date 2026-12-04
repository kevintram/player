import UIKit

final class SearchViewController: UIViewController {
    private enum Section: Int {
        case recentlyPlayed
        case results
    }

    private enum Item: Hashable {
        case recent(UUID)
        case result(UUID)

        var mediaID: UUID {
            switch self {
            case .recent(let id), .result(let id):
                return id
            }
        }
    }

    private let environment: AppEnvironment
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let searchController = UISearchController(searchResultsController: nil)
    private let noResultsContainer = UILayoutGuide()
    private let noResultsLabel = UILabel()
    private var currentQuery: String = ""
    private var lastRenderedRecords: [Item: MediaItemRecord] = [:]
    private var lastRenderedCurrentItemID: UUID?
    private var lastRenderedIsPlaying = false

    var onSelectItem: ((MediaItemRecord) -> Void)?
    var onPlayNext: ((MediaItemRecord) -> Void)?
    var onPlayLast: ((MediaItemRecord) -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeColors.background
        title = "Search"
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .inline

        setupCollectionView()
        setupNoResultsLabel()
        configureDataSource()
        setupSearchController()
    }

    override func updateProperties() {
        super.updateProperties()
        // Tracks @Observable LibraryStore.items and the player's current item automatically.
        applyContent()
    }

    private func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        searchController.searchBar.placeholder = "Search your library"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            guard let self else {
                return NSCollectionLayoutSection.list(
                    using: UICollectionLayoutListConfiguration(appearance: .plain),
                    layoutEnvironment: layoutEnvironment
                )
            }
            let section = self.dataSource?.sectionIdentifier(for: sectionIndex) ?? .results
            switch section {
            case .recentlyPlayed:
                return Self.makeRecentlyPlayedSection()
            case .results:
                return self.makeResultsSection(layoutEnvironment: layoutEnvironment)
            }
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = ThemeColors.background
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private static func makeRecentlyPlayedSection() -> NSCollectionLayoutSection {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0 / 3.0),
            heightDimension: .estimated(156)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(156)
        )
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: 3)
        group.interItemSpacing = .fixed(12)

        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 20, trailing: 20)

        let headerSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(32)
        )
        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: headerSize,
            elementKind: UICollectionView.elementKindSectionHeader,
            alignment: .top
        )
        section.boundarySupplementaryItems = [header]
        return section
    }

    private func makeResultsSection(layoutEnvironment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.backgroundColor = ThemeColors.background
        listConfig.showsSeparators = false
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self,
                  case .result(let itemID) = self.dataSource.itemIdentifier(for: indexPath),
                  let record = self.environment.libraryStore.item(withID: itemID),
                  record.importState == .ready else {
                return nil
            }
            let deleteAction = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                Task { @MainActor in
                    await self.environment.libraryStore.deleteItem(id: itemID)
                    let deleted = self.environment.libraryStore.item(withID: itemID) == nil
                    completion(deleted)
                    if deleted {
                        self.applyContent()
                    }
                }
            }
            return UISwipeActionsConfiguration(actions: [deleteAction])
        }
        return NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: layoutEnvironment)
    }

    private func setupNoResultsLabel() {
        view.addLayoutGuide(noResultsContainer)

        noResultsLabel.text = "No Results"
        noResultsLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(
            for: .systemFont(ofSize: 17, weight: .semibold)
        )
        noResultsLabel.adjustsFontForContentSizeCategory = true
        noResultsLabel.textColor = ThemeColors.secondaryInk
        noResultsLabel.textAlignment = .center
        noResultsLabel.isHidden = true
        noResultsLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(noResultsLabel)

        NSLayoutConstraint.activate([
            noResultsContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            noResultsContainer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            noResultsContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            noResultsContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            noResultsLabel.centerXAnchor.constraint(equalTo: noResultsContainer.centerXAnchor),
            noResultsLabel.centerYAnchor.constraint(equalTo: noResultsContainer.centerYAnchor)
        ])
    }

    private func configureDataSource() {
        let recentRegistration = UICollectionView.CellRegistration<RecentTileCell, UUID> { [weak self] cell, _, itemID in
            guard let self, let item = self.environment.libraryStore.item(withID: itemID) else { return }
            cell.configure(with: item, loader: self.environment.artworkLoader)
        }

        let resultRegistration = UICollectionView.CellRegistration<MediaItemCell, UUID> { [weak self] cell, _, itemID in
            guard let self, let item = self.environment.libraryStore.item(withID: itemID) else { return }
            let playback = self.environment.playbackController
            cell.configure(
                with: item,
                isHighlighted: false,
                rowState: playback.rowState(for: itemID),
                levelMeter: playback.levelMeter,
                loader: self.environment.artworkLoader
            )
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<RecentlyPlayedHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { headerView, _, _ in
            headerView.configure(title: "Recently Played")
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            switch item {
            case .recent(let id):
                return collectionView.dequeueConfiguredReusableCell(
                    using: recentRegistration,
                    for: indexPath,
                    item: id
                )
            case .result(let id):
                return collectionView.dequeueConfiguredReusableCell(
                    using: resultRegistration,
                    for: indexPath,
                    item: id
                )
            }
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    private func applyContent() {
        guard isViewLoaded, dataSource != nil else { return }
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        let targetSection: Section?
        let records: [MediaItemRecord]
        let items: [Item]

        if trimmed.isEmpty {
            records = environment.libraryStore.recentlyPlayed(limit: 3)
            targetSection = records.isEmpty ? nil : .recentlyPlayed
            items = records.map { .recent($0.id) }
            noResultsLabel.isHidden = true
        } else {
            records = environment.libraryStore.items(matching: trimmed)
            targetSection = .results
            items = records.map { .result($0.id) }
            noResultsLabel.isHidden = !records.isEmpty
        }

        let currentSnapshot = dataSource.snapshot()
        var changedItems: [Item] = []
        var newRecords: [Item: MediaItemRecord] = [:]
        for (record, item) in zip(records, items) {
            newRecords[item] = record
            if let prev = lastRenderedRecords[item], prev != record, currentSnapshot.indexOfItem(item) != nil {
                changedItems.append(item)
            }
        }

        let playback = environment.playbackController
        let currentItemID = playback.currentItem?.id
        let isPlaying = playback.isPlaying
        if currentItemID != lastRenderedCurrentItemID || isPlaying != lastRenderedIsPlaying {
            let affected = [currentItemID, lastRenderedCurrentItemID].compactMap { $0 }.map(Item.result)
            changedItems += affected.filter { currentSnapshot.indexOfItem($0) != nil && !changedItems.contains($0) }
        }
        lastRenderedCurrentItemID = currentItemID
        lastRenderedIsPlaying = isPlaying

        let desiredSections = targetSection.map { [$0] } ?? []
        if currentSnapshot.sectionIdentifiers != desiredSections
            || currentSnapshot.itemIdentifiers != items
            || !changedItems.isEmpty
        {
            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            if let targetSection {
                snapshot.appendSections([targetSection])
                snapshot.appendItems(items, toSection: targetSection)
                let validChanged = changedItems.filter {
                    currentSnapshot.indexOfItem($0) != nil && snapshot.indexOfItem($0) != nil
                }
                if !validChanged.isEmpty {
                    snapshot.reconfigureItems(validChanged)
                }
            }
            dataSource.apply(snapshot, animatingDifferences: false)
        }

        lastRenderedRecords = newRecords
    }
}

extension SearchViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        currentQuery = searchController.searchBar.text ?? ""
        applyContent()
    }
}

extension SearchViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PlayingBarsHosting)?.setBarsOnScreen(true)
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PlayingBarsHosting)?.setBarsOnScreen(false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let itemIdentifier = dataSource.itemIdentifier(for: indexPath),
              let item = environment.libraryStore.item(withID: itemIdentifier.mediaID),
              item.importState == .ready else {
            return
        }
        searchController.searchBar.resignFirstResponder()
        onSelectItem?(item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let itemIdentifier = dataSource.itemIdentifier(for: indexPath),
              let item = environment.libraryStore.item(withID: itemIdentifier.mediaID),
              item.importState == .ready else {
            return nil
        }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = []

            if let onPlayNext = self.onPlayNext {
                actions.append(UIAction(
                    title: "Play Next",
                    image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")
                ) { _ in
                    onPlayNext(item)
                })
            }
            if let onPlayLast = self.onPlayLast {
                actions.append(UIAction(
                    title: "Play Last",
                    image: UIImage(systemName: "text.line.last.and.arrowtriangle.forward")
                ) { _ in
                    onPlayLast(item)
                })
            }

            actions.append(UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.environment.libraryStore.deleteItem(id: item.id)
                }
            })
            return UIMenu(children: actions)
        }
    }
}

extension SearchViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let dataSource else { return }
        var thumbs: [String] = []
        var large: [String] = []
        for indexPath in indexPaths {
            guard let itemID = dataSource.itemIdentifier(for: indexPath),
                  let artwork = environment.libraryStore.item(withID: itemID.mediaID)?.artworkFile else {
                continue
            }
            switch itemID {
            case .recent: large.append(artwork)
            case .result: thumbs.append(artwork)
            }
        }
        if !thumbs.isEmpty {
            environment.artworkLoader.prefetch(filenames: thumbs, bucket: .thumbnail)
        }
        if !large.isEmpty {
            environment.artworkLoader.prefetch(filenames: large, bucket: .large)
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        guard let dataSource else { return }
        var thumbs: [String] = []
        var large: [String] = []
        for indexPath in indexPaths {
            guard let itemID = dataSource.itemIdentifier(for: indexPath),
                  let artwork = environment.libraryStore.item(withID: itemID.mediaID)?.artworkFile else {
                continue
            }
            switch itemID {
            case .recent: large.append(artwork)
            case .result: thumbs.append(artwork)
            }
        }
        if !thumbs.isEmpty {
            environment.artworkLoader.cancelPrefetch(filenames: thumbs, bucket: .thumbnail)
        }
        if !large.isEmpty {
            environment.artworkLoader.cancelPrefetch(filenames: large, bucket: .large)
        }
    }
}

private final class RecentlyPlayedHeaderView: UICollectionReusableView {
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(
            for: .systemFont(ofSize: 20, weight: .bold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabel.text = title
    }
}

private final class RecentTileCell: UICollectionViewCell {
    private let artworkView = ArtworkTileView(cornerRadius: 14)
    private let titleLabel = UILabel()

    override var isHighlighted: Bool {
        didSet {
            contentView.alpha = isHighlighted ? 0.72 : 1.0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        artworkView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkView)

        titleLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .semibold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            artworkView.topAnchor.constraint(equalTo: contentView.topAnchor),
            artworkView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            artworkView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor),

            titleLabel.topAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: 7),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.resetForReuse()
        titleLabel.text = nil
    }

    func configure(with item: MediaItemRecord, loader: ArtworkLoader) {
        artworkView.configure(
            artworkFile: item.artworkFile,
            isVideo: item.isVideo,
            showsVideoBadge: false,
            bucket: .large,
            loader: loader
        )
        titleLabel.text = item.title
        isAccessibilityElement = true
        accessibilityLabel = item.title
        accessibilityTraits = .button
    }
}
