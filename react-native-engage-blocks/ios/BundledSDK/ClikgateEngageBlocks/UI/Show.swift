@_spi(ClikgateBlocks) import ClikgateReactNativeEngage
import UIKit

/// One change of a block drawn over time: a Reveal's animation (or its one fade when the phone reduces motion), or a
/// Question's fade from one step to the next. It only draws: a picture of the state that left, and the views of the
/// one that came, already at their planned boxes, moved, turned or faded inside the block's box. No box moves for
/// good and nothing is laid out. Main thread.
@MainActor
enum Show {
    static let flip = Times.flip, open = Times.open, shine = Times.shine, burst = Times.burst, fade = Times.fade, step = Times.step
    static let lengths = Times.lengths
    static let confetti = Times.confetti

    /// When the reward is first seen, from the tap.
    static func appears(_ kind: Int) -> Double {
        kind == flip ? 0.3 : kind == shine ? 0.6 : kind == burst ? 0.2 : 0
    }

    private static func turned(_ angle: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t.m34 = -1 / 600
        return CATransform3DRotate(t, angle, 0, 1, 0)
    }

    private static func later(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    static func run(_ kind: Int, _ stage: Board, _ s: Board.Swapped, confetti: Bool) {
        guard let host = stage.host else { return }
        let content = host.content
        let length = lengths[kind]
        let rtl: CGFloat = content.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let holder = UIView(frame: s.rect)
        holder.clipsToBounds = true
        holder.layer.cornerRadius = s.radius
        holder.isUserInteractionEnabled = false
        holder.accessibilityElementsHidden = true
        // The views of the new state are drawn inside the block's box while it changes (a step: where they are)
        let new = UIView(frame: holder.bounds)
        if kind != step {
            for view in s.new {
                view.frame = view.frame.offsetBy(dx: -s.rect.minX, dy: -s.rect.minY)
                new.addSubview(view)
            }
            holder.addSubview(new)
        }
        for picture in s.old {
            picture.frame = holder.bounds
            holder.addSubview(picture)
        }
        content.addSubview(holder)
        let old = s.old.first ?? UIView()
        let w = s.rect.width, h = s.rect.height
        switch kind {
        case flip:
            // The cover for the first half of the turn, the reward for the second, never mirrored
            new.isHidden = true
            UIView.animate(withDuration: length / 2, delay: 0, options: .curveEaseIn, animations: {
                old.layer.transform = turned(rtl * .pi / 2)
            }, completion: { _ in
                old.isHidden = true
                new.isHidden = false
                new.layer.transform = turned(-rtl * .pi / 2)
                UIView.animate(withDuration: length / 2, delay: 0, options: .curveEaseOut, animations: { new.layer.transform = turned(0) })
            })
        case open:
            // The reward underneath; the cover's halves swing out about their outer edges, gone in the last 200 ms
            for (index, picture) in s.old.enumerated() {
                let door = UIView(frame: CGRect(x: index == 0 ? 0 : w / 2, y: 0, width: w / 2, height: h))
                door.clipsToBounds = true
                picture.frame.origin.x = index == 0 ? 0 : -w / 2
                door.addSubview(picture)
                door.layer.anchorPoint = CGPoint(x: index == 0 ? 0 : 1, y: 0.5)
                door.layer.position = CGPoint(x: index == 0 ? 0 : w, y: h / 2)
                holder.addSubview(door)
                UIView.animate(withDuration: length, delay: 0, options: .curveEaseInOut, animations: {
                    door.layer.transform = turned(index == 0 ? -.pi / 2 : .pi / 2)
                })
                UIView.animate(withDuration: 0.2, delay: length - 0.2, options: [], animations: { door.alpha = 0 })
            }
        case shine:
            // A band of light a quarter of the block wide, tilted 20 degrees, from the start side to the end side
            new.isHidden = true
            let band = CAGradientLayer()
            band.colors = [UIColor(white: 1, alpha: 0).cgColor, UIColor(white: 1, alpha: 0.6).cgColor, UIColor(white: 1, alpha: 0).cgColor]
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.bounds = CGRect(x: 0, y: 0, width: w / 4, height: h + 2 * w)
            band.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 9))
            let from = rtl > 0 ? -w / 8 : w + w / 8, to = rtl > 0 ? w + w / 8 : -w / 8
            band.position = CGPoint(x: to, y: h / 2)
            holder.layer.addSublayer(band)
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = from
            move.toValue = to
            move.duration = 0.6
            band.add(move, forKey: nil)
            later(0.6) {
                band.removeFromSuperlayer()
                new.isHidden = false
                UIView.animate(withDuration: length - 0.6) { old.alpha = 0 }
            }
        case burst:
            // The cover swells, then is gone: its pieces fly out and fade while the reward grows in
            new.alpha = 0
            new.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(withDuration: 0.2, animations: { old.transform = CGAffineTransform(scaleX: 1.06, y: 1.06) }, completion: { _ in
                old.isHidden = true
                pieces(holder.layer, s.colors, 18, CGPoint(x: w / 2, y: h / 2), max(w, h) * 0.6, length - 0.2, falling: false)
                UIView.animate(withDuration: 0.3) {
                    new.alpha = 1
                    new.transform = .identity
                }
            })
            holder.clipsToBounds = false
        default:
            UIView.animate(withDuration: length) { old.alpha = 0 }
        }
        // Confetti from the moment the reward appears, gone 1.5 s after the tap at the latest
        var sky: UIView?
        if confetti {
            let all = UIView(frame: content.bounds)
            all.isUserInteractionEnabled = false
            all.accessibilityElementsHidden = true
            content.addSubview(all)
            sky = all
            later(appears(kind)) {
                pieces(all.layer, s.colors, 36, .zero, 0, Show.confetti - appears(kind), falling: true)
            }
        }
        later(length) {
            // Every view back in its place, in its order, as it was planned
            holder.removeFromSuperview()
            if kind != step {
                let views = host.blockViews
                for (index, view) in views.enumerated() where s.new.contains(view) {
                    view.frame = view.frame.offsetBy(dx: s.rect.minX, dy: s.rect.minY)
                    content.insertSubview(view, at: min(index, content.subviews.count))
                }
                stage.revealed(s.new)
            }
        }
        if let sky = sky { later(Show.confetti) { sky.removeFromSuperview() } }
    }

    /// Small pieces that fly out from `centre` as far as `reach` and fade, or fall over the whole of `layer`, over
    /// `seconds`. The same pieces every time: each one's share of the way comes from its number.
    private static func pieces(_ layer: CALayer, _ colors: [CGColor], _ count: Int, _ centre: CGPoint, _ reach: CGFloat, _ seconds: Double,
                               falling: Bool) {
        let size = layer.bounds.size
        let colours = colors.isEmpty ? [UIColor(white: 0.1, alpha: 1).cgColor] : colors
        for i in 0..<count {
            let a = CGFloat(i * 7919 % 97) / 97, e = CGFloat(i * 104_729 % 89) / 89
            let piece = CALayer()
            piece.bounds = CGRect(x: 0, y: 0, width: 6, height: 4)
            piece.backgroundColor = colours[i % colours.count]
            let start: CGPoint, end: CGPoint
            if falling {
                start = CGPoint(x: size.width * a, y: -10)
                end = CGPoint(x: size.width * a + 12 * sin(e * 6), y: (size.height + 20) * (0.7 + 0.6 * e) - 10)
            } else {
                let angle = (CGFloat(i) / CGFloat(count) + a * 0.05) * 2 * .pi
                let far = reach * (0.35 + 0.65 * e)
                start = centre
                end = CGPoint(x: centre.x + cos(angle) * far, y: centre.y + sin(angle) * far)
            }
            piece.position = end
            piece.opacity = 0
            layer.addSublayer(piece)
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = start
            move.toValue = end
            move.timingFunction = CAMediaTimingFunction(name: falling ? .linear : .easeOut)
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = a * 2 * .pi
            turn.toValue = a * 2 * .pi + 3 * .pi * (e - 0.5)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, falling ? 0.75 : 0, 1]
            let group = CAAnimationGroup()
            group.animations = [move, turn, fade]
            group.duration = seconds
            piece.add(group, forKey: nil)
        }
    }
}
