import UIKit

/// Native-feeling transport control button matching Apple's `MediaControls/Skip.ca`
/// and `AVKit/IntervalSkipGlyph.caml` + `PlayPauseGlyph.caml` Core Animation physics.
final class TransportControlButton: UIControl {
    enum SpinDirection {
        case counterClockwise
        case clockwise
    }

    enum Style {
        case skip(seconds: Int, direction: SpinDirection)
        case playPause(playImage: UIImage?, pauseImage: UIImage?)
    }

    private let style: Style
    private let highlightView = UIView()
    private let iconContainer = UIView()
    private var skipGlyphView: SkipIntervalGlyphView?
    private var playPauseGlyphView: PlayPauseGlyphView?
    private var lastLayoutBounds: CGRect = .zero
    private var suppressHighlightAnimation = false

    private static let pressedHighlightAlpha: CGFloat = 0.18
    private static let pressedScale: CGFloat = 0.88
    private static let restingHighlightScale: CGFloat = 0.86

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
        switch style {
        case .skip:
            return CGSize(width: 56, height: 56)
        case .playPause:
            return CGSize(width: 68, height: 68)
        }
    }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        setupViews()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (self: Self, _) in
            self.updateDynamicColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        clipsToBounds = false
        isAccessibilityElement = true

        highlightView.alpha = 0
        highlightView.transform = CGAffineTransform(scaleX: Self.restingHighlightScale, y: Self.restingHighlightScale)
        highlightView.isUserInteractionEnabled = false
        highlightView.isAccessibilityElement = false
        addSubview(highlightView)

        iconContainer.clipsToBounds = false
        iconContainer.isUserInteractionEnabled = false
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconContainer)

        NSLayoutConstraint.activate([
            iconContainer.topAnchor.constraint(equalTo: topAnchor),
            iconContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconContainer.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        switch style {
        case .skip(let seconds, let direction):
            let glyph = SkipIntervalGlyphView(seconds: seconds, direction: direction)
            glyph.translatesAutoresizingMaskIntoConstraints = false
            iconContainer.addSubview(glyph)
            NSLayoutConstraint.activate([
                glyph.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
                glyph.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
                glyph.widthAnchor.constraint(equalToConstant: 40),
                glyph.heightAnchor.constraint(equalToConstant: 40)
            ])
            skipGlyphView = glyph

        case .playPause(let playImage, let pauseImage):
            let glyph = PlayPauseGlyphView(playImage: playImage, pauseImage: pauseImage)
            glyph.translatesAutoresizingMaskIntoConstraints = false
            iconContainer.addSubview(glyph)
            NSLayoutConstraint.activate([
                glyph.topAnchor.constraint(equalTo: iconContainer.topAnchor),
                glyph.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),
                glyph.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
                glyph.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor)
            ])
            playPauseGlyphView = glyph
        }

        updateDynamicColors()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDynamicColors()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateDynamicColors()
    }

    private func updateDynamicColors() {
        let resolved = tintColor.resolvedColor(with: traitCollection)
        highlightView.backgroundColor = resolved.withAlphaComponent(Self.pressedHighlightAlpha)
        skipGlyphView?.applyResolvedTintColor(resolved)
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

    func setPlaying(_ isPlaying: Bool, animated: Bool) {
        let shouldAnimate = animated && window != nil
        playPauseGlyphView?.setPlaying(isPlaying, animated: shouldAnimate)
    }

    func triggerSkipAnimation() {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        skipGlyphView?.triggerSkip()
    }

    func resetTransientAnimations() {
        suppressHighlightAnimation = true
        defer { suppressHighlightAnimation = false }
        cancelTracking(with: nil)
        isHighlighted = false
        skipGlyphView?.resetAnimations()
        playPauseGlyphView?.resetAnimations()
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

        // Keep highlight pill opacity/scale monotonic so release never ghost-flashes.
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

        if pressed {
            UIView.animate(
                springDuration: 0.16,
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

    var activeSkipSpinAnimationCountForTesting: Int {
        skipGlyphView?.activeSpinAnimationCount ?? 0
    }

    var hasActiveStrokeWhipForTesting: Bool {
        skipGlyphView?.hasActiveStrokeWhip ?? false
    }

    var isShowingPauseForTesting: Bool {
        playPauseGlyphView?.isShowingPause ?? false
    }

    var playPauseImagesLoadedForTesting: Bool {
        playPauseGlyphView?.hasBothImages ?? false
    }

    var skipRingStrokeColorForTesting: CGColor? {
        skipGlyphView?.ringStrokeColor
    }
    #endif
}

// MARK: - Apple Skip.ca / IntervalSkipGlyph Physics

/// Vector skip glyph matching Apple's `MediaControls/Skip.ca` and `AVKit/IntervalSkipGlyph.caml`:
/// 1. Ring arc whips shorter (`strokeEnd`: `0.9 -> 0.5 -> 0.9` in `236 ms`) as it spins.
/// 2. Outer arrow+ring rotates `360°` via an additive punchy spring (`mass: 2, stiffness: 270, damping: 36`)
///    so rapid consecutive taps stack rotational momentum seamlessly.
/// 3. Numeral (`15`/`30`) and outer ring each perform Apple's two-phase pop & bouncy settle via
///    group-relative additive spring animations (immune to Simulator Slow Animations and rapid-tap cancellation).
private final class SkipIntervalGlyphView: UIView {
    private let direction: TransportControlButton.SpinDirection

    private let ringScaleLayer = CALayer()
    private let outerRotationLayer = CALayer()
    private let ringStrokeLayer = CAShapeLayer()
    private let arrowHeadLayer = CAShapeLayer()

    // Real UIView hierarchy for numeral so UIKit manages Retina displayScale, Bold Text, and traits automatically.
    private let numeralScaleView = UIView()
    private let numeralLabel = UILabel()

    private var spinSequence: UInt64 = 0
    private var lastBounds: CGRect = .zero

    // Exact proportions & spring deltas from Apple's 84x84 IntervalSkipGlyph.caml
    private static let restingStrokeEnd: CGFloat = 0.9
    private static let contractedStrokeEnd: CGFloat = 0.5
    private static let ringPopDelta: CGFloat = 0.10
    private static let numeralPopDelta: CGFloat = 0.20
    private static let settleDelay: CFTimeInterval = 0.198

    var activeSpinAnimationCount: Int {
        outerRotationLayer.animationKeys()?.filter { $0.hasPrefix("spin-") }.count ?? 0
    }

    var hasActiveStrokeWhip: Bool {
        ringStrokeLayer.animation(forKey: "strokeWhip") != nil
    }

    var ringStrokeColor: CGColor? {
        ringStrokeLayer.strokeColor
    }

    init(seconds: Int, direction: TransportControlButton.SpinDirection) {
        self.direction = direction
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = false
        layer.masksToBounds = false

        setupRingLayers()
        setupNumeralViews(seconds: seconds)
        registerForTraitChanges([UITraitDisplayScale.self]) { (self: Self, _) in
            self.updateVectorScale()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateVectorScale()
    }

    private func updateVectorScale() {
        let scale = max(1, traitCollection.displayScale)
        ringStrokeLayer.contentsScale = scale
        arrowHeadLayer.contentsScale = scale
    }

    private func setupRingLayers() {
        ringStrokeLayer.fillColor = UIColor.clear.cgColor
        ringStrokeLayer.lineCap = .round
        ringStrokeLayer.strokeStart = 0
        ringStrokeLayer.strokeEnd = Self.restingStrokeEnd

        outerRotationLayer.addSublayer(ringStrokeLayer)
        outerRotationLayer.addSublayer(arrowHeadLayer)
        ringScaleLayer.addSublayer(outerRotationLayer)
        layer.addSublayer(ringScaleLayer)
    }

    private func setupNumeralViews(seconds: Int) {
        numeralScaleView.isUserInteractionEnabled = false
        numeralScaleView.clipsToBounds = false
        addSubview(numeralScaleView)

        let baseFont = UIFont.systemFont(ofSize: 13.5, weight: .bold)
        let roundedFont: UIFont
        if let descriptor = baseFont.fontDescriptor.withDesign(.rounded) {
            roundedFont = UIFont(descriptor: descriptor, size: 13.5)
        } else {
            roundedFont = baseFont
        }
        numeralLabel.text = "\(seconds)"
        numeralLabel.font = roundedFont
        numeralLabel.textAlignment = .center
        numeralLabel.adjustsFontSizeToFitWidth = true
        numeralLabel.minimumScaleFactor = 0.75
        numeralLabel.isUserInteractionEnabled = false
        numeralScaleView.addSubview(numeralLabel)
    }

    func applyResolvedTintColor(_ resolvedColor: UIColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringStrokeLayer.strokeColor = resolvedColor.cgColor
        arrowHeadLayer.fillColor = resolvedColor.cgColor
        CATransaction.commit()
        numeralLabel.textColor = resolvedColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastBounds, bounds.width > 0, bounds.height > 0 else { return }
        lastBounds = bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Ring sits slightly below vertical center to balance the protruding 12 o'clock arrowhead.
        let ringCenter = CGPoint(x: center.x, y: center.y + 1.5)
        let radius: CGFloat = 15.0
        let strokeWidth: CGFloat = 2.85

        ringScaleLayer.bounds = .zero
        ringScaleLayer.position = ringCenter
        outerRotationLayer.bounds = .zero
        outerRotationLayer.position = .zero

        // Ring arc starts at 12 o'clock (-pi/2) right at the arrowhead and wraps 90% in the trailing direction.
        let isClockwise = (direction == .clockwise)
        let startAngle = -CGFloat.pi / 2
        let endAngle = isClockwise ? (startAngle - CGFloat.pi * 2) : (startAngle + CGFloat.pi * 2)
        let ringPath = UIBezierPath(
            arcCenter: .zero,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: !isClockwise
        )
        ringStrokeLayer.path = ringPath.cgPath
        ringStrokeLayer.lineWidth = strokeWidth
        ringStrokeLayer.position = .zero

        // Crisp rounded arrowhead at 12 o'clock pointing in the spin direction (matching Apple's trianglefill).
        arrowHeadLayer.path = Self.makeArrowheadPath(pointingRight: isClockwise)
        arrowHeadLayer.position = CGPoint(x: isClockwise ? 1.1 : -1.1, y: -radius)

        let labelBox = CGSize(width: min(bounds.width, 32), height: 18)
        numeralScaleView.bounds = CGRect(origin: .zero, size: labelBox)
        numeralScaleView.center = CGPoint(x: ringCenter.x, y: ringCenter.y + 0.5)
        numeralLabel.frame = numeralScaleView.bounds

        CATransaction.commit()
    }

    private static func makeArrowheadPath(pointingRight: Bool) -> CGPath {
        // Rounded isosceles triangle (7.0 x 8.8 pt) modeled after Apple's IntervalSkipGlyph trianglefill.
        let sign: CGFloat = pointingRight ? 1 : -1
        let tip = CGPoint(x: sign * 4.4, y: 0)
        let topBack = CGPoint(x: -sign * 2.6, y: -4.4)
        let bottomBack = CGPoint(x: -sign * 2.6, y: 4.4)

        let path = CGMutablePath()
        let r: CGFloat = 1.05
        let midBack = CGPoint(x: -sign * 2.6, y: 0)
        path.move(to: midBack)
        path.addArc(tangent1End: topBack, tangent2End: tip, radius: r)
        path.addArc(tangent1End: tip, tangent2End: bottomBack, radius: r)
        path.addArc(tangent1End: bottomBack, tangent2End: topBack, radius: r)
        path.closeSubpath()
        return path
    }

    func triggerSkip() {
        // 1. Additive 360° whip rotation (Apple: mass 2, stiffness 270, damping 36)
        spinSequence &+= 1
        let spin = CASpringAnimation(keyPath: "transform.rotation.z")
        spin.isAdditive = true
        spin.mass = 2
        spin.stiffness = 270
        spin.damping = 36
        spin.initialVelocity = 0
        spin.fromValue = (direction == .clockwise) ? -Double.pi * 2 : Double.pi * 2
        spin.toValue = 0
        spin.duration = spin.settlingDuration
        spin.isRemovedOnCompletion = true
        outerRotationLayer.add(spin, forKey: "spin-\(spinSequence)")

        // 2. Ring strokeEnd whip contraction from current presentation strokeEnd (0.9 -> 0.5 -> 0.9 in 236 ms)
        let currentStrokeEnd = ringStrokeLayer.presentation()?.strokeEnd ?? Self.restingStrokeEnd
        let whip = CAKeyframeAnimation(keyPath: "strokeEnd")
        whip.values = [currentStrokeEnd, Self.contractedStrokeEnd, Self.restingStrokeEnd]
        whip.keyTimes = [0, 0.2, 1.0]
        whip.calculationMode = .linear
        whip.duration = 0.236
        whip.isRemovedOnCompletion = true
        ringStrokeLayer.add(whip, forKey: "strokeWhip")

        // 3. Two-phase pop & bouncy settle on outer ring and numeral (group-relative timing, Slow-Animations safe)
        animateScalePulse(
            on: ringScaleLayer,
            delta: Self.ringPopDelta,
            popStiffness: 1574.62,
            popDamping: 79.363
        )
        animateScalePulse(
            on: numeralScaleView.layer,
            delta: Self.numeralPopDelta,
            popStiffness: 617.051,
            popDamping: 49.681
        )
    }

    private func animateScalePulse(
        on targetLayer: CALayer,
        delta: CGFloat,
        popStiffness: CGFloat,
        popDamping: CGFloat
    ) {
        let currentScale = (targetLayer.presentation()?.value(forKeyPath: "transform.scale.x") as? CGFloat) ?? 1.0
        let currentDelta = currentScale - 1.0

        let downAnim = CASpringAnimation(keyPath: "transform.scale.xy")
        downAnim.isAdditive = true
        downAnim.mass = 1
        downAnim.stiffness = 209.146
        downAnim.damping = 13.7851
        downAnim.fromValue = 0
        downAnim.toValue = -delta
        downAnim.beginTime = Self.settleDelay
        downAnim.duration = downAnim.settlingDuration
        downAnim.fillMode = .both

        let totalDuration = Self.settleDelay + downAnim.settlingDuration

        let upAnim = CASpringAnimation(keyPath: "transform.scale.xy")
        upAnim.isAdditive = true
        upAnim.mass = 1
        upAnim.stiffness = popStiffness
        upAnim.damping = popDamping
        upAnim.fromValue = currentDelta
        upAnim.toValue = delta
        upAnim.beginTime = 0
        upAnim.duration = max(upAnim.settlingDuration, totalDuration)
        upAnim.fillMode = .forwards

        let group = CAAnimationGroup()
        group.animations = [upAnim, downAnim]
        group.duration = totalDuration
        group.isRemovedOnCompletion = true
        targetLayer.add(group, forKey: "scalePulse")
    }

    func resetAnimations() {
        outerRotationLayer.removeAllAnimations()
        ringStrokeLayer.removeAllAnimations()
        ringScaleLayer.removeAllAnimations()
        numeralScaleView.layer.removeAllAnimations()
    }
}

// MARK: - Asymmetric Play / Pause Spring Transition

/// Two-layer Play / Pause glyph inspired by Apple's `PlayPauseGlyph.caml`, tuned crisp:
/// outgoing glyph snaps out fast (`mass: 1, stiffness: 1100, damping: 66`, ~110 ms) while the
/// incoming glyph pops in with a light bounce (`mass: 1, stiffness: 650, damping: 34`, ~220 ms).
private final class PlayPauseGlyphView: UIView {
    private let playImageView = UIImageView()
    private let pauseImageView = UIImageView()
    private var isPlaying = false
    private var hasAppliedState = false

    var isShowingPause: Bool {
        pauseImageView.layer.opacity > 0.5 && playImageView.layer.opacity < 0.5
    }

    var hasBothImages: Bool {
        playImageView.image != nil && pauseImageView.image != nil
    }

    init(playImage: UIImage?, pauseImage: UIImage?) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = false

        playImageView.image = playImage
        pauseImageView.image = pauseImage

        for imageView in [playImageView, pauseImageView] {
            imageView.contentMode = .center
            imageView.clipsToBounds = false
            imageView.isUserInteractionEnabled = false
            imageView.isAccessibilityElement = false
            imageView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }

        applyStaticState(isPlaying: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setPlaying(_ playing: Bool, animated: Bool) {
        if hasAppliedState && playing == isPlaying {
            if !animated {
                applyStaticState(isPlaying: playing)
            }
            return
        }
        hasAppliedState = true
        isPlaying = playing

        guard animated else {
            applyStaticState(isPlaying: playing)
            return
        }

        let incoming = playing ? pauseImageView : playImageView
        let outgoing = playing ? playImageView : pauseImageView

        if UIAccessibility.isReduceMotionEnabled {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            incoming.layer.transform = CATransform3DIdentity
            outgoing.layer.transform = CATransform3DIdentity
            CATransaction.commit()
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                incoming.alpha = 1
                outgoing.alpha = 0
            }
            return
        }

        // Snappy asymmetric Play/Pause springs: ultra-fast exit (~110 ms) paired with a
        // crisp, lightly bounced entrance (~220 ms).
        animateLayer(
            outgoing.layer,
            toOpacity: 0,
            toScale: 0.01,
            fallbackFromOpacity: 1,
            fallbackFromScale: 1.0,
            mass: 1,
            stiffness: 1100,
            damping: 66
        )
        animateLayer(
            incoming.layer,
            toOpacity: 1,
            toScale: 1.0,
            fallbackFromOpacity: 0,
            fallbackFromScale: 0.01,
            mass: 1,
            stiffness: 650,
            damping: 34
        )
    }

    private func animateLayer(
        _ layer: CALayer,
        toOpacity: Float,
        toScale: CGFloat,
        fallbackFromOpacity: Float,
        fallbackFromScale: CGFloat,
        mass: CGFloat,
        stiffness: CGFloat,
        damping: CGFloat
    ) {
        let presentation = layer.presentation()
        let currentOpacity = presentation?.opacity ?? fallbackFromOpacity
        let rawPresentationScale = presentation?.value(forKeyPath: "transform.scale.x") as? CGFloat
        // If Reduce Motion previously left an invisible incoming layer at scale 1.0, start it from 0.01.
        let currentScale: CGFloat
        if let rawPresentationScale, currentOpacity > 0.05 {
            currentScale = rawPresentationScale
        } else {
            currentScale = fallbackFromScale
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = toOpacity
        layer.transform = CATransform3DMakeScale(toScale, toScale, 1)
        CATransaction.commit()

        let scaleAnim = CASpringAnimation(keyPath: "transform.scale.xy")
        scaleAnim.mass = mass
        scaleAnim.stiffness = stiffness
        scaleAnim.damping = damping
        scaleAnim.fromValue = currentScale
        scaleAnim.toValue = toScale
        scaleAnim.duration = scaleAnim.settlingDuration
        layer.add(scaleAnim, forKey: "playPauseScale")

        let opacityAnim = CASpringAnimation(keyPath: "opacity")
        opacityAnim.mass = mass
        opacityAnim.stiffness = stiffness
        opacityAnim.damping = damping
        opacityAnim.fromValue = currentOpacity
        opacityAnim.toValue = toOpacity
        opacityAnim.duration = opacityAnim.settlingDuration
        layer.add(opacityAnim, forKey: "playPauseOpacity")
    }

    private func applyStaticState(isPlaying: Bool) {
        playImageView.layer.removeAllAnimations()
        pauseImageView.layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playImageView.layer.opacity = isPlaying ? 0 : 1
        playImageView.layer.transform = isPlaying ? CATransform3DMakeScale(0.01, 0.01, 1) : CATransform3DIdentity
        pauseImageView.layer.opacity = isPlaying ? 1 : 0
        pauseImageView.layer.transform = isPlaying ? CATransform3DIdentity : CATransform3DMakeScale(0.01, 0.01, 1)
        CATransaction.commit()
    }

    func resetAnimations() {
        applyStaticState(isPlaying: isPlaying)
    }
}
