import Foundation

/// Opaque, tightly packed BGRA with top-left normalized mask coordinates.
/// Three separable box passes approximate a Gaussian without a GPU. Rendering
/// is bounded to the publication resolution; invalid input never returns pixels.
public enum LivePrivacyRaster {
    public enum Failure: Error { case invalidRaster, invalidRegions }
    public static func render(_ bytes: [UInt8], width: Int, height: Int, plan: LivePrivacyPlan) throws -> [UInt8] {
        guard width > 0, height > 0, width <= 1280, height <= 1280,
              bytes.count == width * height * 4 else { throw Failure.invalidRaster }
        var output = bytes
        for index in stride(from: 3, to: output.count, by: 4) { output[index] = 255 }
        if plan.blockFrame {
            for index in stride(from: 0, to: output.count, by: 4) {
                output[index] = 0; output[index + 1] = 0; output[index + 2] = 0
            }
            return output
        }
        guard plan.blurred.count <= LiveFacePrivacyPolicy.maximumRegions,
              plan.blurred.allSatisfy(\.valid) else { throw Failure.invalidRegions }
        guard !plan.blurred.isEmpty else { return output }
        let radius = max(1, Int((14.0 * Double(width) / 1280).rounded()))
        var blurred = output
        var scratch = output
        for _ in 0..<3 {
            box(blurred, into: &scratch, width: width, height: height, radius: radius, horizontal: true)
            box(scratch, into: &blurred, width: width, height: height, radius: radius, horizontal: false)
        }
        // Floor/ceil include every touched pixel. Overlap copies the same blurred
        // image once; it cannot increase the blur or expose an unprocessed seam.
        for region in plan.blurred {
            let left = Int(floor(region.left * Double(width)))
            let right = min(width, Int(ceil(region.right * Double(width))))
            let top = Int(floor(region.top * Double(height)))
            let bottom = min(height, Int(ceil(region.bottom * Double(height))))
            for y in top..<bottom {
                let start = (y * width + left) * 4, end = (y * width + right) * 4
                output.replaceSubrange(start..<end, with: blurred[start..<end])
            }
        }
        return output
    }
    private static func box(_ input: [UInt8], into output: inout [UInt8], width: Int, height: Int,
                            radius: Int, horizontal: Bool) {
        if !horizontal {
            verticalBox(input, into: &output, width: width, height: height, radius: radius)
            return
        }
        let length = width, lines = height
        let step = 4, divisor = radius * 2 + 1
        // Dimensions/count were validated before entering this private kernel.
        // Process adjacent BGR channels together; clamp every source coordinate.
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                for line in 0..<lines {
                    let base = line * width * 4
                    var blue = 0, green = 0, red = 0
                    for offset in -radius...radius {
                        let index = base + min(length - 1, max(0, offset)) * step
                        blue += Int(source[index]); green += Int(source[index + 1]); red += Int(source[index + 2])
                    }
                    for position in 0..<length {
                        let target = base + position * step
                        destination[target] = UInt8((blue + divisor / 2) / divisor)
                        destination[target + 1] = UInt8((green + divisor / 2) / divisor)
                        destination[target + 2] = UInt8((red + divisor / 2) / divisor)
                        let removed = base + max(0, position - radius) * step
                        let added = base + min(length - 1, position + radius + 1) * step
                        blue += Int(source[added]) - Int(source[removed])
                        green += Int(source[added + 1]) - Int(source[removed + 1])
                        red += Int(source[added + 2]) - Int(source[removed + 2])
                    }
                }
            }
        }
    }
    /// Keep vertical window sums for a whole row so each read/write is contiguous.
    /// Column-first traversal at 720p otherwise repeatedly misses the CPU cache.
    private static func verticalBox(_ input: [UInt8], into output: inout [UInt8], width: Int, height: Int, radius: Int) {
        let rowBytes = width * 4, divisor = radius * 2 + 1
        var sums = [Int](repeating: 0, count: rowBytes)
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                sums.withUnsafeMutableBufferPointer { totals in
                    for offset in -radius...radius {
                        let row = min(height - 1, max(0, offset)) * rowBytes
                        for x in stride(from: 0, to: rowBytes, by: 4) {
                            totals[x] += Int(source[row + x])
                            totals[x + 1] += Int(source[row + x + 1])
                            totals[x + 2] += Int(source[row + x + 2])
                        }
                    }
                    for y in 0..<height {
                        let row = y * rowBytes
                        let removed = max(0, y - radius) * rowBytes
                        let added = min(height - 1, y + radius + 1) * rowBytes
                        for x in stride(from: 0, to: rowBytes, by: 4) {
                            destination[row + x] = UInt8((totals[x] + divisor / 2) / divisor)
                            destination[row + x + 1] = UInt8((totals[x + 1] + divisor / 2) / divisor)
                            destination[row + x + 2] = UInt8((totals[x + 2] + divisor / 2) / divisor)
                            totals[x] += Int(source[added + x]) - Int(source[removed + x])
                            totals[x + 1] += Int(source[added + x + 1]) - Int(source[removed + x + 1])
                            totals[x + 2] += Int(source[added + x + 2]) - Int(source[removed + x + 2])
                        }
                    }
                }
            }
        }
    }
}
