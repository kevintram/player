import UIKit

/// How a row relates to what's loaded in the player.
enum NowPlayingRowState {
    case notCurrent
    case playing
    case paused

    var barsState: PlayingBarsView.State? {
        switch self {
        case .notCurrent: return nil
        case .playing: return .playing
        case .paused: return .paused
        }
    }
}

extension PlaybackController {
    func rowState(for itemID: UUID) -> NowPlayingRowState {
        guard currentItem?.id == itemID else { return .notCurrent }
        return isPlaying ? .playing : .paused
    }
}

/// Apple Podcasts-style grey capsule under a row's title: ▶ and the length, a mini progress bar
/// once started, "Played" when finished, and moving bars in place of ▶ for the current item.
final class PlayPillView: UIView {
    static let trackWidth: CGFloat = 28

    private let playIcon = UIImageView()
    private let bars = PlayingBarsView()
    private let track = UIView()
    private let fill = UIView()
    private let label = UILabel()
    private var fillWidth: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backgroundColor = ThemeColors.pillBackground
        isUserInteractionEnabled = false

        playIcon.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        )
        playIcon.tintColor = ThemeColors.primaryInk
        playIcon.contentMode = .center

        bars.tintColor = ThemeColors.primaryInk

        track.backgroundColor = ThemeColors.progressTrack
        track.layer.cornerRadius = 1.5
        track.clipsToBounds = true
        fill.backgroundColor = ThemeColors.primaryInk
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        )
        label.adjustsFontForContentSizeCategory = true
        label.textColor = ThemeColors.primaryInk

        let stack = UIStackView(arrangedSubviews: [playIcon, bars, track, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        fillWidth = fill.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),

            playIcon.widthAnchor.constraint(equalToConstant: 11),
            bars.heightAnchor.constraint(equalToConstant: 12),

            track.widthAnchor.constraint(equalToConstant: Self.trackWidth),
            track.heightAnchor.constraint(equalToConstant: 3),
            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fillWidth
        ])
    }

    func setBarsOnScreen(_ isOnScreen: Bool) {
        bars.isOnScreen = isOnScreen
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Stays a capsule as Dynamic Type grows the pill.
        layer.cornerRadius = bounds.height / 2
    }

    func configure(with item: MediaItemRecord, rowState: NowPlayingRowState, levelMeter: AudioLevelMeter?) {
        bars.levelMeter = levelMeter
        if let barsState = rowState.barsState {
            bars.state = barsState
            bars.isHidden = false
            playIcon.isHidden = true
        } else {
            bars.state = .paused
            bars.isHidden = true
            playIcon.isHidden = false
        }

        let isStarted = !item.isPlayed && item.position > 0 && item.duration > 0
        track.isHidden = !isStarted
        fillWidth.constant = Self.trackWidth * CGFloat(max(item.playbackProgress, 0.08))

        if item.isPlayed {
            label.text = "Played"
        } else if isStarted {
            label.text = DurationFormatter.formatLength(item.remainingDuration)
        } else {
            label.text = DurationFormatter.formatLength(item.duration)
        }
    }
}
