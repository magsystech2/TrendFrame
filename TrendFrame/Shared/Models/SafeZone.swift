import CoreGraphics

/// Where text may go on a 9:16 frame. `SafeZoneOverlay` draws these rects as guides and the
/// text layout follows them, so the guides the user sees are the rules the renderer obeys.
///
/// Every value is normalized to the frame, with y pointing down (0 at the top, 1 at the
/// bottom). The covered areas approximate TikTok's and Reels' current layouts.
enum SafeZone {
    // MARK: Platform UI

    /// Covered by the apps' top bar.
    static let topBar = CGRect(x: 0, y: 0, width: 1, height: 0.11)
    /// Covered by the caption and the audio line.
    static let caption = CGRect(x: 0, y: 0.78, width: 1, height: 0.22)
    /// Covered by the like, comment and share buttons.
    static let actions = CGRect(x: 0.84, y: 0.42, width: 0.16, height: 0.36)
    /// S: clear on both platforms, so safe for text: x 0.04–0.82, y 0.14–0.76.
    static let safeForText = CGRect(x: 0.04, y: 0.14, width: 0.78, height: 0.62)

    // MARK: Text

    /// K: no text pixel goes below this line, in any animation state, on any plan. The band
    /// under it is kept for the watermark even on Pro, so a free clip and its Pro "Export
    /// again" place the text identically, and text can never touch the badge.
    static let keepOutY: CGFloat = 0.69
    /// The part of S below K: the guides' "WATERMARK AREA" (free) or "KEEP CLEAR" (Pro) band.
    static let keepOutBand = CGRect(x: 0.04, y: 0.69, width: 0.78, height: 0.07)
    /// T: where the resting layer may sit, x 0.07–0.79, y 0.165–0.67. It is S inset by the
    /// animation reserve: 0.03 W on each side and 0.025 H at the top for Pop's peak, and its
    /// bottom at K − `riseDrop`, where Rise starts.
    static let textArea = CGRect(x: 0.07, y: 0.165, width: 0.72, height: 0.505)

    /// The frame text is laid out in, in canonical units (1 unit is 1 px at 1080p). Layout
    /// happens once in these units, so line breaks are identical at every resolution.
    static let canonicalSize = CGSize(width: 1080, height: 1920)
    /// The largest text layer, normalized: 0.72 W × 0.30 H.
    static let maxLayerSize = CGSize(width: 0.72, height: 0.30)
    /// The largest text layer in canonical units: 0.72 × 1080 by 0.30 × 1920.
    static let maxCanonicalLayerSize = CGSize(width: 777.6, height: 576)

    /// Pop's peak scale about the layer center (see `TextAnimation`): at most +0.0194 W per
    /// side and 0.0081 H up and down for the largest layer.
    static let popPeakScale: CGFloat = 1.0538
    /// How far below its resting place Rise starts, as a fraction of H.
    static let riseDrop: CGFloat = 0.020

    /// The resting layer's top at Top.
    static let topAnchorY: CGFloat = 0.165
    /// The resting layer's center at Middle: the center of S.
    static let middleAnchorY: CGFloat = 0.45
    /// The resting layer's bottom at Bottom.
    static let bottomAnchorY: CGFloat = 0.670
    /// Where the layer's center sits horizontally, unless it's too wide (`layerRect`).
    static let centerX: CGFloat = 0.50

    /// The resting layer's rect, for a layer of `normalizedSize` (fractions of W and H) at
    /// `position`. Short text sits on the frame center; text wider than 0.58 W slides left
    /// just enough to keep its right edge at T's (0.79), clear of the action buttons. A size
    /// beyond the largest layer is clamped to it (the layer bitmap is this rect and clips any
    /// overflow), so the rect never leaves T.
    static func layerRect(normalizedSize: CGSize, position: TextPosition) -> CGRect {
        let w = min(max(normalizedSize.width, 0), maxLayerSize.width)
        let h = min(max(normalizedSize.height, 0), maxLayerSize.height)
        let cx = min(centerX, textArea.maxX - w / 2)
        let y: CGFloat
        switch position {
        case .top: y = topAnchorY
        case .middle: y = middleAnchorY - h / 2
        case .bottom: y = bottomAnchorY - h
        }
        return CGRect(x: cx - w / 2, y: y, width: w, height: h)
    }

    // MARK: Free placement (the user drags and pinches the text)

    /// Where a dragged layer may rest: the whole frame but a 0.03 margin, and never below the
    /// keep-out line less Rise's drop (so a free clip and its Pro export still match, and the
    /// text can never touch the watermark). x 0.03-0.97, y 0.03-0.67.
    static let freeArea = CGRect(x: 0.03, y: 0.03, width: 0.94, height: bottomAnchorY - 0.03)
    /// The pinch range: half to twice the size the style fitted to (the layer is also kept
    /// inside `freeArea`, which can cap it lower).
    static let minSizeScale = 0.5
    static let maxSizeScale = 2.0

    /// `scale` kept in the pinch range; a NaN or infinity becomes 1.
    static func clampedSizeScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1 }
        return min(max(scale, minSizeScale), maxSizeScale)
    }

    /// The scale a layer of `normalizedSize` is really drawn at for `sizeScale`: in the pinch
    /// range, and small enough that the layer fits `freeArea`. Exactly 1 for 1 (a layer is never
    /// larger than 0.72 W x 0.30 H).
    static func effectiveSizeScale(_ sizeScale: Double, normalizedSize: CGSize) -> Double {
        var scale = clampedSizeScale(sizeScale)
        if normalizedSize.width > 0 { scale = min(scale, Double(freeArea.width / normalizedSize.width)) }
        if normalizedSize.height > 0 { scale = min(scale, Double(freeArea.height / normalizedSize.height)) }
        return max(scale, minSizeScale)
    }

    /// The resting layer's rect for a layer of `normalizedSize` at `position`, moved to `anchor`
    /// (its center) when there is one and drawn at `sizeScale`. With neither, it is the preset
    /// rect exactly. Always inside `freeArea`.
    static func layerRect(normalizedSize: CGSize, position: TextPosition, anchor: TextAnchor?,
                          sizeScale: Double) -> CGRect {
        guard anchor != nil || sizeScale != 1 else { return layerRect(normalizedSize: normalizedSize, position: position) }
        let scale = CGFloat(effectiveSizeScale(sizeScale, normalizedSize: normalizedSize))
        let w = min(max(normalizedSize.width, 0), maxLayerSize.width) * scale
        let h = min(max(normalizedSize.height, 0), maxLayerSize.height) * scale
        var cx: CGFloat, cy: CGFloat
        if let anchor {
            cx = CGFloat(anchor.x)
            cy = CGFloat(anchor.y)
        } else {
            cx = min(centerX, textArea.maxX - w / 2)
            switch position {
            case .top: cy = topAnchorY + h / 2
            case .middle: cy = middleAnchorY
            case .bottom: cy = bottomAnchorY - h / 2
            }
        }
        cx = min(max(cx, freeArea.minX + w / 2), freeArea.maxX - w / 2)
        cy = min(max(cy, freeArea.minY + h / 2), freeArea.maxY - h / 2)
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    // MARK: Wide videos

    /// How large text is on a 16:9 frame, against a 9:16 one with the same short side.
    static let wideTextScale: CGFloat = 0.8

    /// Where a layer goes on a 16:9 frame: as large against the short side as on a 9:16 one times
    /// `wideTextScale`, in the middle (a wide video has no action buttons to clear) or centered on
    /// `anchor`, and inside `freeArea`. `map` takes its 9:16 rect there, and `scale` is what its
    /// drawing is scaled by, on top of short side / 1080.
    static func wide(normalizedSize: CGSize, position: TextPosition, anchor: TextAnchor?,
                     sizeScale: Double) -> (rect: CGRect, map: CGAffineTransform, scale: CGFloat) {
        let layer = layerRect(normalizedSize: normalizedSize, position: position, anchor: anchor, sizeScale: sizeScale)
        var scale = wideTextScale
        let across = canonicalSize.width / canonicalSize.height, down = canonicalSize.height / canonicalSize.width
        if layer.height > 0 { scale = min(scale, freeArea.height / (layer.height * down)) }
        let sx = across * scale, sy = down * scale
        let width = layer.width * sx, height = layer.height * sy
        var center = CGPoint(x: centerX, y: middleAnchorY)
        if let anchor {
            center = CGPoint(x: anchor.x, y: anchor.y)
        } else if position == .top {
            center.y = topAnchorY + height / 2
        } else if position == .bottom {
            center.y = bottomAnchorY - height / 2
        }
        let x = min(max(center.x - width / 2, freeArea.minX), freeArea.maxX - width)
        let y = min(max(center.y - height / 2, freeArea.minY), freeArea.maxY - height)
        return (CGRect(x: x, y: y, width: width, height: height),
                CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: x - layer.minX * sx, ty: y - layer.minY * sy), scale)
    }

    // MARK: Watermark

    /// The watermark badge's right edge.
    static let watermarkMaxX: CGFloat = 0.80
    /// The watermark badge's bottom edge.
    static let watermarkMaxY: CGFloat = 0.75
    /// The badge's size in canonical units: "▶ TrendFrame" at 38.88 (0.036 × 1080) with
    /// 0.5 em of padding, as `WatermarkBadge` lays it out. That is today's 296 × 85 px badge
    /// at 1080p, exactly 2× at 4K.
    static let watermarkCanonicalSize = CGSize(width: 296, height: 85)
    /// The badge, x 0.5259–0.8000, y 0.7057–0.7500 at every resolution: 0.0157 H (30 px at
    /// 1080p) below K.
    static let watermarkRect = CGRect(
        x: watermarkMaxX - watermarkCanonicalSize.width / canonicalSize.width,
        y: watermarkMaxY - watermarkCanonicalSize.height / canonicalSize.height,
        width: watermarkCanonicalSize.width / canonicalSize.width,
        height: watermarkCanonicalSize.height / canonicalSize.height
    )
}
