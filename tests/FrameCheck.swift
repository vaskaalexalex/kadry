import SwiftUI

// Measure the actual SwiftUI view that receives the badges and rounded corners.
@main struct FrameCheck {
    @MainActor static func main() {
        let space = CGColorSpaceCreateDeviceRGB()
        for (width, height) in [(180, 400), (400, 180), (320, 320), (720, 90)] {
            let context = CGContext(data: nil, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: 0, green: 0.6, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = Image(decorative: context.makeImage()!, scale: 1)
            for (w, h) in [(354.0, 440.0), (284.0, 210.0), (161.0, 290.0), (390.0, 844.0)] {
                let fit = min(w / Double(width), h / Double(height))
                let renderer = ImageRenderer(content: PhotoFrame(image: image))
                renderer.proposedSize = ProposedViewSize(width: w, height: h)
                let frame = renderer.cgImage!
                precondition(abs(Double(frame.width) - Double(width) * fit) <= 1)
                precondition(abs(Double(frame.height) - Double(height) * fit) <= 1)
            }
        }
        print("Photo frame checks passed for 16 combinations of aspect ratios and available space")
    }
}
