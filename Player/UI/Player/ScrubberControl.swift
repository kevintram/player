import UIKit

final class ScrubberControl: UIControl {
    private let trackView = UIView()
    private let fillView = UIView()
    private var fillWidthConstraint: NSLayoutConstraint?
    private var trackHeightConstraint: NSLayoutConstraint?

    private(set) var progress: Double = 0
    private(set) var isScrubbing: Bool = false

    var duration: Double = 0
    var onBeginScrub: (() -> Void)?
    var onPreviewScrub: ((Double) -> Void)?
    var onEndScrub: ((Double) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        isAccessibilityElement = true
        accessibilityTraits = [.adjustable]
        accessibilityLabel = "Playback position"

        trackView.backgroundColor = ThemeColors.progressTrack
        trackView.layer.cornerRadius = 4
        trackView.clipsToBounds = true
        trackView.isUserInteractionEnabled = false
        trackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(trackView)

        fillView.backgroundColor = ThemeColors.primaryInk
        fillView.layer.cornerRadius = 4
        fillView.isUserInteractionEnabled = false
        fillView.translatesAutoresizingMaskIntoConstraints = false
        trackView.addSubview(fillView)

        let trackHeight = trackView.heightAnchor.constraint(equalToConstant: 8)
        let fillWidth = fillView.widthAnchor.constraint(equalToConstant: 0)
        self.trackHeightConstraint = trackHeight
        self.fillWidthConstraint = fillWidth

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),

            trackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            trackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            trackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            trackHeight,

            fillView.leadingAnchor.constraint(equalTo: trackView.leadingAnchor),
            fillView.topAnchor.constraint(equalTo: trackView.topAnchor),
            fillView.bottomAnchor.constraint(equalTo: trackView.bottomAnchor),
            fillWidth
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateFillWidth()
    }

    func setProgress(_ value: Double) {
        guard !isScrubbing else { return }
        let clamped = value.isFinite ? min(max(value, 0), 1) : 0
        progress = clamped
        updateFillWidth()
    }

    private func updateFillWidth() {
        let width = trackView.bounds.width
        guard width > 0 else { return }
        fillWidthConstraint?.constant = width * CGFloat(progress)
    }

    private func setScrubVisualActive(_ active: Bool) {
        trackHeightConstraint?.constant = active ? 11 : 8
        trackView.layer.cornerRadius = active ? 5.5 : 4
        fillView.layer.cornerRadius = active ? 5.5 : 4
        UIView.animate(withDuration: 0.16) {
            self.layoutIfNeeded()
        }
    }

    private func fraction(for x: CGFloat) -> Double {
        let width = trackView.bounds.width
        guard width > 0 else { return 0 }
        return Double(min(max(x / width, 0), 1))
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: trackView)
        let frac = fraction(for: location.x)

        switch gesture.state {
        case .began:
            isScrubbing = true
            setScrubVisualActive(true)
            onBeginScrub?()
            progress = frac
            updateFillWidth()
            onPreviewScrub?(frac * duration)

        case .changed:
            progress = frac
            updateFillWidth()
            onPreviewScrub?(frac * duration)

        case .ended, .cancelled, .failed:
            progress = frac
            updateFillWidth()
            setScrubVisualActive(false)
            isScrubbing = false
            onEndScrub?(frac * duration)

        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard duration > 0 else { return }
        let frac = fraction(for: gesture.location(in: trackView).x)
        progress = frac
        updateFillWidth()
        onBeginScrub?()
        onEndScrub?(frac * duration)
    }

    override func accessibilityIncrement() {
        guard duration > 0 else { return }
        let next = min(progress * duration + 15, duration)
        onEndScrub?(next)
    }

    override func accessibilityDecrement() {
        guard duration > 0 else { return }
        let prev = max(progress * duration - 15, 0)
        onEndScrub?(prev)
    }
}
