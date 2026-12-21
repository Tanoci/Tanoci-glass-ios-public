import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import TanosiCore
struct ProtectedLiveFrame {
    let image:CGImage;let plan:LivePrivacyPlan;let presentationTime:CMTime;let sourceReceivedAt:Double
}
enum LiveCPUBitmap {
    static var fail=false
    static func draw(_ image:CGImage?,into pixel:CVPixelBuffer) throws {
        if fail {throw NSError(domain:"pixels",code:1)}
        pixel.imageID=image?.id
    }
}
