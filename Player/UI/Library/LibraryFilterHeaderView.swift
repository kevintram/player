import UIKit

final class LibraryFilterHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "LibraryFilterHeaderView"

    private let stackView = UIStackView()
    private var chipButtons: [LibraryFilter: ChipControl] = [:]
    var onSelectFilter: ((LibraryFilter) -> Void)?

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
        stackView.alignment = .center
        stackView.spacing = 8
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        for filter in LibraryFilter.allCases {
            let chip = ChipControl(title: filter.title)
            chip.addAction(UIAction { [weak self] _ in
                self?.onSelectFilter?(filter)
            }, for: .touchUpInside)
            chipButtons[filter] = chip
            stackView.addArrangedSubview(chip)
        }

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    func updateSelectedFilter(_ selected: LibraryFilter) {
        for (filter, button) in chipButtons {
            button.isSelectedChip = (filter == selected)
        }
    }
}

private final class ChipControl: UIControl {
    private let glassBackground: UIVisualEffectView
    private let selectedBackground = UIView()
    private let glassTitleLabel = UILabel()
    private let selectedTitleLabel = UILabel()

    var isSelectedChip: Bool = false {
        didSet {
            updateAppearance()
        }
    }

    init(title: String) {
        self.glassBackground = GlassFactory.makeGlassView(style: .regular, cornerRadius: 17, interactive: true)
        super.init(frame: .zero)
        setup(title: title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Expand vertical touch target to 44pt HIG minimum without altering visual chip height.
        let verticalInset = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -4, dy: -verticalInset).contains(point)
    }

    private func setup(title: String) {
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title

        let font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 14, weight: .semibold)
        )

        glassBackground.isUserInteractionEnabled = false
        glassBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassBackground)

        glassTitleLabel.text = title
        glassTitleLabel.font = font
        glassTitleLabel.adjustsFontForContentSizeCategory = true
        glassTitleLabel.textColor = ThemeColors.primaryInk
        glassTitleLabel.textAlignment = .center
        glassTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        glassBackground.contentView.addSubview(glassTitleLabel)

        selectedBackground.backgroundColor = ThemeColors.invertedBackground
        selectedBackground.layer.cornerRadius = 17
        selectedBackground.layer.cornerCurve = .continuous
        selectedBackground.isUserInteractionEnabled = false
        selectedBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(selectedBackground)

        selectedTitleLabel.text = title
        selectedTitleLabel.font = font
        selectedTitleLabel.adjustsFontForContentSizeCategory = true
        selectedTitleLabel.textColor = ThemeColors.invertedInk
        selectedTitleLabel.textAlignment = .center
        selectedTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        selectedBackground.addSubview(selectedTitleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 34),

            glassBackground.topAnchor.constraint(equalTo: topAnchor),
            glassBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassBackground.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassBackground.bottomAnchor.constraint(equalTo: bottomAnchor),

            glassTitleLabel.leadingAnchor.constraint(equalTo: glassBackground.contentView.leadingAnchor, constant: 16),
            glassTitleLabel.trailingAnchor.constraint(equalTo: glassBackground.contentView.trailingAnchor, constant: -16),
            glassTitleLabel.topAnchor.constraint(equalTo: glassBackground.contentView.topAnchor, constant: 7),
            glassTitleLabel.bottomAnchor.constraint(equalTo: glassBackground.contentView.bottomAnchor, constant: -7),

            selectedBackground.topAnchor.constraint(equalTo: topAnchor),
            selectedBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
            selectedBackground.trailingAnchor.constraint(equalTo: trailingAnchor),
            selectedBackground.bottomAnchor.constraint(equalTo: bottomAnchor),

            selectedTitleLabel.leadingAnchor.constraint(equalTo: selectedBackground.leadingAnchor, constant: 16),
            selectedTitleLabel.trailingAnchor.constraint(equalTo: selectedBackground.trailingAnchor, constant: -16),
            selectedTitleLabel.centerYAnchor.constraint(equalTo: selectedBackground.centerYAnchor)
        ])

        updateAppearance()
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            }
        }
    }

    private func updateAppearance() {
        selectedBackground.isHidden = !isSelectedChip
        glassBackground.isHidden = isSelectedChip
        accessibilityTraits = isSelectedChip ? [.button, .selected] : .button
    }
}
