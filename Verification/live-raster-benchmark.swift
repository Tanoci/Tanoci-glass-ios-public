import Foundation
@main struct Benchmark {
    static func main() throws {
        let width = 1280, height = 720
        var input = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: input.count, by: 4) { input[i] = UInt8((i / 4) % 256) }
        var policy = LiveFacePrivacyPolicy(mode: .allFaces)
        let plan = policy.update([LiveDetectedFace(left: 0, top: 0, right: 1, bottom: 1)], observedAt: 1, now: 1)
        var checksum = 0
        _ = try LivePrivacyRaster.render(input, width: width, height: height, plan: plan)
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<10 {
            let output = try LivePrivacyRaster.render(input, width: width, height: height, plan: plan)
            checksum += Int(output[1000])
        }
        print("frames=10 millisecondsPerFrame=\((ProcessInfo.processInfo.systemUptime - start) * 100) checksum=\(checksum)")
    }
}
