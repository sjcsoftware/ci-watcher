import CoreGraphics

public enum CardPlacement {
    public static func frame(size: CGSize, anchor: CGRect, display: CGRect) -> CGRect {
        let inset: CGFloat = 8
        let gap: CGFloat = 5
        let left = display.minX + inset
        let right = max(left, display.maxX - size.width - inset)
        let bottom = display.minY + inset
        let top = max(bottom, display.maxY - size.height - inset)
        return CGRect(x: min(max(anchor.midX - size.width / 2, left), right),
                      y: min(max(anchor.minY - gap - size.height, bottom), top),
                      width: size.width, height: size.height)
    }
}
