import UIKit

/// Four bars marking the current item. While playing they follow `levelMeter`, or bounce on their
/// own when it has no audio data. Paused, they lie flat. With Reduce Motion they hold still at
/// mixed heights, so playing and paused still read differently.
/// Cells that contain playing bars, so collection views can pause them while off screen.
@MainActor
protocol PlayingBarsHosting {
    func setBarsOnScreen(_ isOnScreen: Bool)
}

final class PlayingBarsView: UIView {
    enum State {
        case playing
        case paused
    }

    var state: State = .paused {
        didSet {
            guard state != oldValue else { return }
            refresh(animated: window != nil)
        }
    }

    /// Collection views keep off-screen cells in their window, so hosts clear this between
    /// `didEndDisplaying` and `willDisplay` to stop the animation and the audio analysis.
    var isOnScreen = true {
        didSet {
            guard isOnScreen != oldValue else { return }
            refresh(animated: false)
        }
    }

    /// Set once per configuration; the view registers as a consumer only while it animates.
    var levelMeter: AudioLevelMeter? {
        didSet {
            guard levelMeter !== oldValue, displayLink != nil else { return }
            oldValue?.removeConsumer()
            levelMeter?.addConsumer()
        }
    }

    private static let barCount = AudioLevelMeter.bandCount
    private static let stillLevels: [CGFloat] = [0.55, 1, 0.75, 0.35]
    private static let bounceSpeeds: [Double] = [7.1, 9.3, 6.2, 8.4]
    private static let bouncePhases: [Double] = [0, 1.7, 3.1, 4.6]

    private let barWidth: CGFloat
    private let spacing: CGFloat
    private let bars: [CALayer]
    private var displayed: [CGFloat]
    private var displayLink: CADisplayLink?

    init(barWidth: CGFloat = 2.5, spacing: CGFloat = 2) {
        self.barWidth = barWidth
        self.spacing = spacing
        bars = (0..<Self.barCount).map { _ in CALayer() }
        displayed = Array(repeating: 0, count: Self.barCount)
        super.init(frame: .zero)

        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for bar in bars {
            bar.cornerRadius = barWidth / 2
            layer.addSublayer(bar)
        }
        updateBarColor()

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.updateBarColor()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
        // Background audio keeps the view in its window, so stop analysing while nobody can see it.
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(applicationStateChanged), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        let count = CGFloat(Self.barCount)
        return CGSize(width: count * barWidth + (count - 1) * spacing, height: UIView.noIntrinsicMetric)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh(animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutBars(animated: false)
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateBarColor()
    }

    // MARK: - Motion

    private var shouldAnimate: Bool {
        state == .playing && window != nil && isOnScreen
            && UIApplication.shared.applicationState != .background
            && !UIAccessibility.isReduceMotionEnabled
    }

    private func refresh(animated: Bool) {
        if shouldAnimate {
            startDisplayLink()
            return
        }
        stopDisplayLink()
        displayed = state == .playing ? Self.stillLevels : Array(repeating: 0, count: Self.barCount)
        layoutBars(animated: animated)
    }

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var target: PlayingBarsView?

        init(target: PlayingBarsView) {
            self.target = target
        }

        @objc func tick(_ link: CADisplayLink) {
            guard let target else {
                link.invalidate()
                return
            }
            target.step(link)
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
        levelMeter?.addConsumer()
    }

    private func stopDisplayLink() {
        guard let link = displayLink else { return }
        link.invalidate()
        displayLink = nil
        levelMeter?.removeConsumer()
    }

    isolated deinit {
        stopDisplayLink()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func step(_ link: CADisplayLink) {
        let targets: [CGFloat]
        if let levels = levelMeter?.currentLevels() {
            targets = (0..<Self.barCount).map { CGFloat(levels[$0]) }
        } else {
            let time = link.timestamp
            targets = (0..<Self.barCount).map { index in
                CGFloat(0.5 + 0.45 * sin(time * Self.bounceSpeeds[index] + Self.bouncePhases[index]))
            }
        }
        for index in displayed.indices {
            // Rise quickly, fall slowly, like a level meter.
            let smoothing: CGFloat = targets[index] > displayed[index] ? 0.6 : 0.2
            displayed[index] += (targets[index] - displayed[index]) * smoothing
        }
        layoutBars(animated: false)
    }

    @objc private func reduceMotionChanged() {
        refresh(animated: true)
    }

    @objc private func applicationStateChanged() {
        refresh(animated: false)
    }

    // MARK: - Drawing

    private func layoutBars(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.2)
        let available = max(0, bounds.height - barWidth)
        for (index, bar) in bars.enumerated() {
            let height = barWidth + available * min(max(displayed[index], 0), 1)
            bar.frame = CGRect(
                x: CGFloat(index) * (barWidth + spacing),
                y: (bounds.height - height) / 2,
                width: barWidth,
                height: height
            )
        }
        CATransaction.commit()
    }

    private func updateBarColor() {
        let color = tintColor.resolvedColor(with: traitCollection).cgColor
        for bar in bars {
            bar.backgroundColor = color
        }
    }
}
