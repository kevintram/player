import UIKit

enum ThemeColors {
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .white
    }

    static let primaryInk = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : .black
    }

    static let secondaryInk = UIColor.secondaryLabel

    static let invertedBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : .black
    }

    static let invertedInk = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .white
    }

    static let progressTrack = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.18)
            : UIColor.black.withAlphaComponent(0.10)
    }

    static let pillBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.14)
            : UIColor.black.withAlphaComponent(0.06)
    }

    static let waveformTileBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.14, alpha: 1)
            : UIColor(red: 242 / 255, green: 242 / 255, blue: 247 / 255, alpha: 1)
    }

    static let waveformIconTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.52, alpha: 1)
            : UIColor(red: 174 / 255, green: 174 / 255, blue: 178 / 255, alpha: 1)
    }

    static let highlightRowBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.05)
    }
}

enum GlassFactory {
    @MainActor
    static func makeGlassView(
        style: UIGlassEffect.Style = .regular,
        cornerRadius: CGFloat? = nil,
        interactive: Bool = false
    ) -> UIVisualEffectView {
        let effect = UIGlassEffect(style: style)
        effect.isInteractive = interactive
        let view = UIVisualEffectView(effect: effect)
        if let cornerRadius {
            view.cornerConfiguration = .uniformCorners(radius: .fixed(cornerRadius))
        } else {
            view.cornerConfiguration = .capsule()
        }
        return view
    }
}
