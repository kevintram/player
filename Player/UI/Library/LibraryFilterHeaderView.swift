import UIKit

final class LibraryFilterHeaderView: UICollectionReusableView {
    var onSelectFilter: ((LibraryFilter) -> Void)?

    private let stackView = UIStackView()
    private var chipButtons: [LibraryFilter: UIButton] = [:]
    private var selectedFilter: LibraryFilter = .all

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        stackView.axis = .horizontal
        stackView.spacing = 8
        stackView.alignment = .center
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        for filter in LibraryFilter.allCases {
            let button = UIButton(type: .system)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.configurationUpdateHandler = { btn in
                var config: UIButton.Configuration = btn.isSelected ? .filled() : .glass()
                config.title = filter.title
                config.cornerStyle = .capsule
                config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
                if btn.isSelected {
                    config.baseBackgroundColor = ThemeColors.invertedBackground
                    config.baseForegroundColor = ThemeColors.invertedInk
                } else {
                    config.baseForegroundColor = ThemeColors.primaryInk
                }
                let scaledFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                    for: .systemFont(ofSize: 14, weight: .semibold),
                    compatibleWith: btn.traitCollection
                )
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = scaledFont
                    return out
                }
                btn.configuration = config
            }
            button.accessibilityLabel = filter.title
            button.addAction(UIAction { [weak self] _ in
                self?.onSelectFilter?(filter)
            }, for: .touchUpInside)
            chipButtons[filter] = button
            stackView.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])

        updateSelectedFilter(.all)
    }

    func updateSelectedFilter(_ filter: LibraryFilter) {
        selectedFilter = filter
        for (item, button) in chipButtons {
            button.isSelected = (item == filter)
            button.setNeedsUpdateConfiguration()
        }
    }
}
