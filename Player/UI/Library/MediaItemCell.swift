import UIKit

final class MediaItemCell: UICollectionViewListCell {
    static let reuseIdentifier = "MediaItemCell"

    private let highlightBackdrop = UIView()
    private let artworkView = ArtworkTileView(cornerRadius: 12)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressFillWidthConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.resetForReuse()
        titleLabel.text = nil
        subtitleLabel.text = nil
        progressTrack.isHidden = true
        highlightBackdrop.isHidden = true
        accessibilityLabel = nil
        accessibilityValue = nil
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        var config = UIBackgroundConfiguration.listCell()
        config.backgroundColor = state.isHighlighted ? ThemeColors.highlightRowBackground : .clear
        backgroundConfiguration = config
    }

    private func setupViews() {
        highlightBackdrop.backgroundColor = ThemeColors.highlightRowBackground
        highlightBackdrop.layer.cornerRadius = 14
        highlightBackdrop.layer.cornerCurve = .continuous
        highlightBackdrop.isHidden = true
        highlightBackdrop.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(highlightBackdrop)

        artworkView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkView)

        titleLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .semibold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        )
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = ThemeColors.secondaryInk
        subtitleLabel.numberOfLines = 1

        progressTrack.backgroundColor = ThemeColors.progressTrack
        progressTrack.layer.cornerRadius = 1.5
        progressTrack.clipsToBounds = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false

        progressFill.backgroundColor = ThemeColors.primaryInk
        progressFill.layer.cornerRadius = 1.5
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        let widthConstraint = progressFill.widthAnchor.constraint(equalToConstant: 0)
        widthConstraint.priority = .defaultHigh
        progressFillWidthConstraint = widthConstraint

        let trackWidth = progressTrack.widthAnchor.constraint(equalToConstant: 120)
        trackWidth.priority = UILayoutPriority(999)
        let trackHeight = progressTrack.heightAnchor.constraint(equalToConstant: 3)
        trackHeight.priority = UILayoutPriority(999)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, progressTrack])
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.setCustomSpacing(5, after: subtitleLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(textStack)

        let sepLeading = separatorLayoutGuide.leadingAnchor.constraint(equalTo: artworkView.leadingAnchor)
        sepLeading.priority = UILayoutPriority(999)
        let sepTrailing = separatorLayoutGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20)
        sepTrailing.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            highlightBackdrop.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            highlightBackdrop.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            highlightBackdrop.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            highlightBackdrop.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),

            artworkView.widthAnchor.constraint(equalToConstant: 52),
            artworkView.heightAnchor.constraint(equalToConstant: 52),
            artworkView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            artworkView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artworkView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 10),
            artworkView.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10),

            trackWidth,
            trackHeight,

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            widthConstraint,

            sepLeading,
            sepTrailing
        ])
    }

    func configure(with item: MediaItemRecord, isHighlighted: Bool, loader: ArtworkLoader) {
        artworkView.configure(
            artworkFile: item.artworkFile,
            isVideo: item.isVideo,
            showsVideoBadge: item.importState == .ready,
            loader: loader
        )

        titleLabel.text = item.title
        subtitleLabel.text = item.subtitleText
        highlightBackdrop.isHidden = !isHighlighted

        isAccessibilityElement = true
        accessibilityLabel = "\(item.title), \(item.subtitleText)"

        switch item.importState {
        case .importing(let progress):
            artworkView.alpha = 0.5
            titleLabel.textColor = ThemeColors.secondaryInk
            progressTrack.isHidden = false
            progressFill.backgroundColor = ThemeColors.secondaryInk
            progressFillWidthConstraint?.constant = CGFloat(min(max(progress, 0.04), 1.0)) * 120
            accessibilityValue = "\(Int((progress * 100).rounded())) percent imported"

        case .waiting:
            artworkView.alpha = 0.5
            titleLabel.textColor = ThemeColors.secondaryInk
            progressTrack.isHidden = true
            accessibilityValue = "Waiting to import"

        case .failed:
            artworkView.alpha = 0.5
            titleLabel.textColor = ThemeColors.secondaryInk
            progressTrack.isHidden = true
            accessibilityValue = "Import failed"

        case .ready:
            artworkView.alpha = item.isPlayed ? 0.78 : 1.0
            titleLabel.textColor = ThemeColors.primaryInk
            if !item.isPlayed && item.position > 0 && item.duration > 0 {
                progressTrack.isHidden = false
                progressFill.backgroundColor = ThemeColors.primaryInk
                progressFillWidthConstraint?.constant = CGFloat(max(item.playbackProgress, 0.03)) * 120
                accessibilityValue = "\(Int((item.playbackProgress * 100).rounded())) percent played"
            } else {
                progressTrack.isHidden = true
                accessibilityValue = nil
            }
        }
    }
}
