import AVFoundation
import UIKit

final class VideoView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        guard let avLayer = layer as? AVPlayerLayer else {
            fatalError("VideoView layer must be AVPlayerLayer")
        }
        return avLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        clipsToBounds = true
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(player: AVPlayer?) {
        if playerLayer.player !== player {
            playerLayer.player = player
        }
    }

    func detachPlayer() {
        playerLayer.player = nil
    }
}
