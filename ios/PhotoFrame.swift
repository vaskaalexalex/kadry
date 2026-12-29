import SwiftUI

/// Keep the photo's own bounds for corner rounding, badges and shadows.
/// The parent reserves the swipe area, even for a very narrow panorama.
struct PhotoFrame: View {
    let image: Image
    var thumbnail = false

    var body: some View {
        if thumbnail {
            GeometryReader { bounds in
                image.resizable().scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
            }
        } else {
            image.resizable().scaledToFit()
        }
    }
}
