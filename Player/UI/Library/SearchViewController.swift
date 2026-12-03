import UIKit

final class SearchViewController: UIViewController {
    private enum Section: Int {
        case results
    }

    private let environment: AppEnvironment
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, UUID>!
    private let searchController = UISearchController(searchResultsController: nil)
    private let noResultsContainer = UILayoutGuide()
    private let noResultsLabel = UILabel()
    private var currentQuery: String = ""
    private var lastRenderedRecords: [UUID: MediaItemRecord] = [:]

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

        setupSearchController()
        setupCollectionView()
        setupNoResultsLabel()
        configureDataSource()
    }

    override func updateProperties() {
        super.updateProperties()
        // Tracks @Observable LibraryStore.items automatically.
        let results = environment.libraryStore.items(matching: currentQuery)
        applyResults(results)
    }

    private func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Library"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func setupCollectionView() {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.backgroundColor = ThemeColors.background
        listConfig.showsSeparators = false
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self,
                  let itemID = self.dataSource.itemIdentifier(for: indexPath) else {
                return nil
            }
            let deleteAction = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                Task { @MainActor in
                    await self.environment.libraryStore.deleteItem(id: itemID)
                    self.applyResults(self.environment.libraryStore.items(matching: self.currentQuery))
                    completion(true)
                }
            }
            return UISwipeActionsConfiguration(actions: [deleteAction])
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = ThemeColors.background
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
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
        let cellRegistration = UICollectionView.CellRegistration<MediaItemCell, UUID> { [weak self] cell, _, itemID in
            guard let self, let item = self.environment.libraryStore.item(withID: itemID) else { return }
            cell.configure(with: item, isHighlighted: false, loader: self.environment.artworkLoader)
        }

        dataSource = UICollectionViewDiffableDataSource<Section, UUID>(
            collectionView: collectionView
        ) { collectionView, indexPath, itemID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemID)
        }
    }

    private func applyResults(_ results: [MediaItemRecord]) {
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        noResultsLabel.isHidden = trimmed.isEmpty || !results.isEmpty

        let ids = results.map(\.id)
        let currentIDs = dataSource.snapshot().itemIdentifiers
        var changedIDs: [UUID] = []
        var newRecords: [UUID: MediaItemRecord] = [:]

        for item in results {
            newRecords[item.id] = item
            if let prev = lastRenderedRecords[item.id], prev != item {
                changedIDs.append(item.id)
            }
        }

        if ids != currentIDs || !changedIDs.isEmpty {
            var snapshot = NSDiffableDataSourceSnapshot<Section, UUID>()
            snapshot.appendSections([.results])
            snapshot.appendItems(ids, toSection: .results)
            let validChanged = changedIDs.filter { snapshot.indexOfItem($0) != nil }
            if !validChanged.isEmpty {
                snapshot.reconfigureItems(validChanged)
            }
            dataSource.apply(snapshot, animatingDifferences: false)
        }

        lastRenderedRecords = newRecords
    }
}

extension SearchViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        currentQuery = searchController.searchBar.text ?? ""
        applyResults(environment.libraryStore.items(matching: currentQuery))
    }
}

extension SearchViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let itemID = dataSource.itemIdentifier(for: indexPath),
              let item = environment.libraryStore.item(withID: itemID),
              item.importState == .ready else {
            return
        }
        onSelectItem?(item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let itemID = dataSource.itemIdentifier(for: indexPath),
              let item = environment.libraryStore.item(withID: itemID),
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
                    await self?.environment.libraryStore.deleteItem(id: itemID)
                }
            })
            return UIMenu(children: actions)
        }
    }
}
