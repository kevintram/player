import UIKit

/// A card in Library's Continue Playing shelf: square artwork, a two-line title, and a mini
/// progress bar with the time left. The current item shows playing bars before the bar.
final class ContinuePlayingCell: UICollectionViewCell, PlayingBarsHosting {
    static let cardWidth: CGFloat = 150
    private static let trackWidth: CGFloat = 36

    private let artworkView = ArtworkTileView(cornerRadius: 14)
    private let titleLabel = UILabel()
    private let bars = PlayingBarsView(barWidth: 2, spacing: 1.5)
    private let track = UIView()
    private let fill = UIView()
    private let remainingLabel = UILabel()
    private var fillWidth: NSLayoutConstraint!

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
        remainingLabel.text = nil
        bars.state = .paused
        bars.levelMeter = nil
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15) {
                self.contentView.alpha = self.isHighlighted ? 0.6 : 1
            }
        }
    }

    func setBarsOnScreen(_ isOnScreen: Bool) {
        bars.isOnScreen = isOnScreen
    }

    private func setupViews() {
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .semibold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        bars.tintColor = ThemeColors.primaryInk

        track.backgroundColor = ThemeColors.progressTrack
        track.layer.cornerRadius = 1.5
        track.clipsToBounds = true
        fill.backgroundColor = ThemeColors.primaryInk
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        remainingLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        )
        remainingLabel.adjustsFontForContentSizeCategory = true
        remainingLabel.textColor = ThemeColors.secondaryInk

        let metaRow = UIStackView(arrangedSubviews: [bars, track, remainingLabel])
        metaRow.axis = .horizontal
        metaRow.alignment = .center
        metaRow.spacing = 6

        let stack = UIStackView(arrangedSubviews: [artworkView, titleLabel, metaRow])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(10, after: artworkView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        fillWidth = fill.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),

            artworkView.widthAnchor.constraint(equalToConstant: Self.cardWidth),
            artworkView.heightAnchor.constraint(equalToConstant: Self.cardWidth),
            bars.heightAnchor.constraint(equalToConstant: 10),

            track.widthAnchor.constraint(equalToConstant: Self.trackWidth),
            track.heightAnchor.constraint(equalToConstant: 3),
            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fillWidth
        ])
    }

    func configure(
        with item: MediaItemRecord,
        rowState: NowPlayingRowState,
        levelMeter: AudioLevelMeter?,
        loader: ArtworkLoader
    ) {
        artworkView.configure(
            artworkFile: item.artworkFile,
            isVideo: item.isVideo,
            showsVideoBadge: false,
            bucket: .large,
            loader: loader
        )
        titleLabel.text = item.title

        bars.levelMeter = levelMeter
        bars.state = rowState.barsState ?? .paused
        bars.isHidden = rowState.barsState == nil

        fillWidth.constant = Self.trackWidth * CGFloat(max(item.playbackProgress, 0.08))
        remainingLabel.text = DurationFormatter.formatRemaining(item.remainingDuration)

        isAccessibilityElement = true
        accessibilityIdentifier = "continuePlayingCard"
        accessibilityTraits = .button
        switch rowState {
        case .notCurrent: accessibilityLabel = item.title
        case .playing: accessibilityLabel = "\(item.title), Playing"
        case .paused: accessibilityLabel = "\(item.title), Paused"
        }
        accessibilityValue = remainingLabel.text
    }
}

/// "Continue Playing" heading above the shelf.
final class ContinuePlayingHeaderView: UICollectionReusableView {
    static let elementKind = "continue-playing-header"

    override init(frame: CGRect) {
        super.init(frame: frame)
        let label = UILabel()
        label.text = "Continue Playing"
        label.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = ThemeColors.primaryInk
        label.accessibilityTraits = .header
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
