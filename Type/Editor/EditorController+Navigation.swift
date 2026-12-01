import AppKit
import QuartzCore

/// Back and Forward in the editor: putting the caret and scroll back, and the short slide between pages.
extension EditorController {
    /// Puts the caret and the scroll back where a history entry left them.
    func restorePosition(selection: NSRange, scrollY: CGFloat, animated: Bool) {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return }
        let clip = scroll.contentView
        let length = (tv.string as NSString).length
        let location = min(selection.location, length)
        // A fold or a zoom may hide the spot since it was left: show it again first.
        tv.revealOutline(NSRange(location: location, length: min(selection.length, length - location)))
        tv.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        tv.window?.makeFirstResponder(tv)
        let y = max(-scroll.contentInsets.top, min(scrollY, tv.frame.height - clip.bounds.height))
        if animated, !Motion.reduced {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            }
        } else {
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        }
        scroll.reflectScrolledClipView(clip)
    }

    /// Covers the editor with a picture of the page being left, so the next page can slide in under
    /// it (see `finishPageTransition`). Nil when there's nothing to picture.
    func beginPageTransition() -> NSView? {
        guard let scroll = textView?.enclosingScrollView, let host = scroll.superview, scroll.bounds.width > 0,
              let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else { return nil }
        scroll.cacheDisplay(in: scroll.bounds, to: rep)
        let image = NSImage(size: scroll.bounds.size)
        image.addRepresentation(rep)
        let overlay = NSImageView(frame: scroll.frame)
        overlay.image = image
        overlay.imageScaling = .scaleNone
        overlay.wantsLayer = true
        host.addSubview(overlay, positioned: .above, relativeTo: scroll)
        return overlay
    }

    /// The new page is in place: it shifts in from about 12 points along the direction of travel while
    /// the old one's picture fades away (a plain crossfade with Reduce Motion), about 0.22 s.
    func finishPageTransition(_ overlay: NSView, forward: Bool) {
        guard let scroll = textView?.enclosingScrollView else { overlay.removeFromSuperview(); return }
        scroll.wantsLayer = true
        let shift: CGFloat = Motion.reduced ? 0 : 12
        let direction: CGFloat = forward ? 1 : -1
        let duration: CFTimeInterval = 0.22
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.0, 1.0)

        func animate(_ layer: CALayer?, opacity: (Float, Float), x: (CGFloat, CGFloat)) {
            guard let layer else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = opacity.0
            fade.toValue = opacity.1
            let move = CABasicAnimation(keyPath: "transform.translation.x")
            move.fromValue = x.0
            move.toValue = x.1
            let group = CAAnimationGroup()
            group.animations = shift > 0 ? [fade, move] : [fade]
            group.duration = duration
            group.timingFunction = timing
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "pageTransition")
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak scroll] in
            overlay.removeFromSuperview()
            scroll?.layer?.removeAnimation(forKey: "pageTransition")
        }
        animate(scroll.layer, opacity: (0, 1), x: (direction * shift, 0))
        animate(overlay.layer, opacity: (1, 0), x: (0, -direction * shift))
        CATransaction.commit()
    }

    /// `[[Page#Heading]]` for the section the caret is in, or `[[Page]]` outside any heading (or in the title).
    func linkToCurrentSection(pageTitle: String, notebook: String?) -> String {
        updateCurrentHeading()
        var heading = currentHeading?.title
        if let first = outline.first, currentHeading == first, PageLinks.key(first.title) == PageLinks.key(pageTitle) { heading = nil }
        return PageLinks.markdown(title: pageTitle, notebook: notebook, heading: heading)
    }
}
