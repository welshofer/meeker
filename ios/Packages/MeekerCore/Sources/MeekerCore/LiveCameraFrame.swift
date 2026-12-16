import CoreImage

public enum LiveCameraFrame {
    /// Applies AVFoundation's clockwise capture angle to a native sensor frame.
    /// Mirror in the upright image's coordinates so the front camera always flips left to right.
    public static func oriented(_ image: CIImage, rotationAngle: CGFloat, mirrored: Bool) -> CIImage {
        let upright = switch rotationAngle {
        case 90: image.oriented(.right)
        case 180: image.oriented(.down)
        case 270: image.oriented(.left)
        default: image
        }
        return mirrored ? upright.oriented(.upMirrored) : upright
    }
}
