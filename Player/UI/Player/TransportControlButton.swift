import Symbols
import UIKit

/// Native-feeling transport control button for the full-screen Player.
/// Separates the press-scale container from the `UIImageView` so interruptible press springs
/// and circular highlight pills never conflict with SF Symbols `.rotate` / `.replace` animations.
final class TransportControlButton: UIControl {
    enum SpinDirection {
        case counterClockwise
        case clockwise
    }

    private let highlightView = UIView()
    private let iconContainer = UIView()
    private let iconImageView = UIImageView()
    private var lastLayoutBounds: CGRect = .zero
    private var suppressHighlightAnimation = false

    private static let pressedHighlightAlpha: CGFloat = 0.18
    private static let pressedScale: CGFloat = 0.88
    private static let restingHighlightScale: CGFloat = 0.86
    private static let skipSpinSpeed: Double = 1.6
    private static let replaceTransitionSpeed: Double = 1.5

    var image: UIImage? {
        iconImageView.image
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            var traits = super.accessibilityTraits
            traits.insert(.button)
            if isEnabled {
                traits.remove(.notEnabled)
            } else {
                traits.insert(.notEnabled)
            }
            return traits
        }
        set {
            super.accessibilityTraits = newValue
        }
    }

    override var intrinsicContentSize: CGSize {
        let iconSize = iconImageView.intrinsicContentSize
        let width = iconSize.width == UIView.noIntrinsicMetric ? 44 : max(44, iconSize.width)
        let height = iconSize.height == UIView.noIntrinsicMetric ? 44 : max(44, iconSize.height)
        return CGSize(width: width, height: height)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        clipsToBounds = false
        isAccessibilityElement = true

        highlightView.backgroundColor = tintColor.withAlphaComponent(Self.pressedHighlightAlpha)
        highlightView.alpha = 0
        highlightView.transform = CGAffineTransform(scaleX: Self.restingHighlightScale, y: Self.restingHighlightScale)
        highlightView.isUserInteractionEnabled = false
        highlightView.isAccessibilityElement = false
        addSubview(highlightView)

        iconContainer.clipsToBounds = false
        iconContainer.isUserInteractionEnabled = false
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconContainer)

        iconImageView.contentMode = .center
        iconImageView.clipsToBounds = false
        iconImageView.isUserInteractionEnabled = false
        iconImageView.isAccessibilityElement = false
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconImageView)

        // Pin iconImageView to fixed container edges so swapping symbols with different intrinsic
        // widths (e.g. play.fill vs pause.fill) never triggers Auto Layout passes mid-transition.
        NSLayoutConstraint.activate([
            iconContainer.topAnchor.constraint(equalTo: topAnchor),
            iconContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            iconImageView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
            iconImageView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),
            iconImageView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconImageView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor)
        ])
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        highlightView.backgroundColor = tintColor.withAlphaComponent(Self.pressedHighlightAlpha)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastLayoutBounds else { return }
        lastLayoutBounds = bounds
        let diameter = min(bounds.width, bounds.height)
        highlightView.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        highlightView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        highlightView.layer.cornerRadius = diameter / 2
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue, !suppressHighlightAnimation else { return }
            animateHighlight(pressed: isHighlighted)
        }
    }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled && isHighlighted {
                cancelTracking(with: nil)
                isHighlighted = false
            }
            iconContainer.alpha = isEnabled ? 1.0 : 0.4
        }
    }

    func setImage(_ image: UIImage?, animated: Bool = false) {
        guard let image else {
            iconImageView.removeAllSymbolEffects(animated: false)
            iconImageView.image = nil
            return
        }
        let shouldAnimate = animated
            && image.isSymbolImage
            && iconImageView.image?.isSymbolImage == true
            && window != nil
            && !UIAccessibility.isReduceMotionEnabled
        if shouldAnimate {
            iconImageView.setSymbolImage(
                image,
                contentTransition: .replace.magic(fallback: .downUp),
                options: .speed(Self.replaceTransitionSpeed)
            )
        } else {
            iconImageView.removeAllSymbolEffects(animated: false)
            iconImageView.image = image
        }
    }

    func triggerSkipSpin(_ direction: SpinDirection) {
        guard window != nil,
              iconImageView.image?.isSymbolImage == true,
              !UIAccessibility.isReduceMotionEnabled else {
            return
        }
        let options = SymbolEffectOptions.nonRepeating.speed(Self.skipSpinSpeed)
        switch direction {
        case .counterClockwise:
            iconImageView.addSymbolEffect(.rotate.counterClockwise.byLayer, options: options)
        case .clockwise:
            iconImageView.addSymbolEffect(.rotate.clockwise.byLayer, options: options)
        }
    }

    func resetTransientAnimations() {
        suppressHighlightAnimation = true
        defer { suppressHighlightAnimation = false }
        cancelTracking(with: nil)
        isHighlighted = false
        iconImageView.removeAllSymbolEffects(animated: false)
        iconContainer.layer.removeAllAnimations()
        highlightView.layer.removeAllAnimations()
        iconContainer.transform = .identity
        highlightView.alpha = 0
        highlightView.transform = CGAffineTransform(
            scaleX: Self.restingHighlightScale,
            y: Self.restingHighlightScale
        )
    }

    private func animateHighlight(pressed: Bool) {
        if UIAccessibility.isReduceMotionEnabled {
            highlightView.transform = .identity
            iconContainer.transform = .identity
            UIView.animate(
                withDuration: pressed ? 0.12 : 0.18,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
            ) {
                self.highlightView.alpha = pressed ? 1 : 0
            }
            return
        }

        // Keep highlight pill opacity/scale monotonic (no underdamped bounce) so alpha never ghost-flashes.
        UIView.animate(
            withDuration: pressed ? 0.12 : 0.20,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
        ) {
            self.highlightView.alpha = pressed ? 1 : 0
            self.highlightView.transform = pressed
                ? .identity
                : CGAffineTransform(scaleX: Self.restingHighlightScale, y: Self.restingHighlightScale)
        }

        // Use iOS 17+ springDuration/bounce so rapid press/release preserves actual in-flight velocity.
        if pressed {
            UIView.animate(
                springDuration: 0.18,
                bounce: 0.0,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.iconContainer.transform = CGAffineTransform(
                    scaleX: Self.pressedScale,
                    y: Self.pressedScale
                )
            }
        } else {
            UIView.animate(
                springDuration: 0.34,
                bounce: 0.25,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.iconContainer.transform = .identity
            }
        }
    }

    #if DEBUG
    var highlightAlphaForTesting: CGFloat {
        highlightView.alpha
    }

    var iconTransformForTesting: CGAffineTransform {
        iconContainer.transform
    }
    #endif
}
