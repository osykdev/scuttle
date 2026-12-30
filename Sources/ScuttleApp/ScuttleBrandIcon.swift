import AppKit

public enum ScuttleBrandIcon {
    // Waterline uses a wider gap between the ship and wave at menu bar size.
    public static func menuBarTemplateImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 17, height: 16), flipped: true) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.setFillColor(NSColor.black.cgColor)
            cg.move(to: CGPoint(x: 0.5, y: 9.75))
            cg.addLine(to: CGPoint(x: 4.85, y: 8))
            cg.addLine(to: CGPoint(x: 4.02, y: 5.9))
            cg.addQuadCurve(to: CGPoint(x: 4.43, y: 4.92), control: CGPoint(x: 3.76, y: 5.18))
            cg.addLine(to: CGPoint(x: 5.39, y: 4.53))
            cg.addLine(to: CGPoint(x: 4.8, y: 3))
            cg.addQuadCurve(to: CGPoint(x: 5.11, y: 2.26), control: CGPoint(x: 4.6, y: 2.46))
            cg.addLine(to: CGPoint(x: 7.04, y: 1.46))
            cg.addQuadCurve(to: CGPoint(x: 7.81, y: 1.79), control: CGPoint(x: 7.59, y: 1.23))
            cg.addLine(to: CGPoint(x: 8.41, y: 3.32))
            cg.addLine(to: CGPoint(x: 9.43, y: 2.91))
            cg.addQuadCurve(to: CGPoint(x: 10.41, y: 3.31), control: CGPoint(x: 10.13, y: 2.62))
            cg.addLine(to: CGPoint(x: 11.26, y: 5.44))
            cg.addLine(to: CGPoint(x: 16.01, y: 3.52))
            cg.addQuadCurve(to: CGPoint(x: 16.44, y: 3.91), control: CGPoint(x: 16.56, y: 3.3))
            cg.addLine(to: CGPoint(x: 15.5, y: 8.29))
            cg.addQuadCurve(to: CGPoint(x: 14.71, y: 9.2), control: CGPoint(x: 15.35, y: 8.96))
            cg.addLine(to: CGPoint(x: 11.69, y: 10.41))
            cg.addCurve(to: CGPoint(x: 1.7, y: 11.07),
                        control1: CGPoint(x: 8.7, y: 11.6), control2: CGPoint(x: 5.54, y: 8.9))
            cg.closePath()
            cg.fillPath()

            cg.setStrokeColor(NSColor.black.cgColor)
            cg.setLineWidth(1.85)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 1.35, y: 13.54))
            cg.addCurve(to: CGPoint(x: 15.6, y: 11.85),
                        control1: CGPoint(x: 5.7, y: 10.8), control2: CGPoint(x: 8.8, y: 15.67))
            cg.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }
}
