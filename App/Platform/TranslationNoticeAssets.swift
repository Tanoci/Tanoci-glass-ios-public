import CryptoKit
import Foundation
import UIKit
import TanosiCore

enum TranslationNoticeAssets {
    static func load(_ notice: TranslationStartupNotice) throws -> Data {
        guard let asset = NSDataAsset(name: notice.rawValue) else { throw VoiceFailure.audioUnavailable }
        let expected: String
        let expectedBytes: Int
        switch notice {
        case .preparing:
            expected = "aa55aa4acef29eb2ba183097ba63a7db454ab716f88ab8d158ca256e1fc8f9f3"; expectedBytes = 96_000
        case .partnerGuide, .partnerStart:
            throw VoiceFailure.audioUnavailable
        case .ready:
            expected = "d7c0deeb9c9b1a1e30392475d956551bd781ea6e5e6390c8cee7ce6830aef445"; expectedBytes = 72_960
        }
        guard asset.data.count == expectedBytes,
              SHA256.hash(data: asset.data).map({ String(format: "%02x", $0) }).joined() == expected else { throw VoiceFailure.audioUnavailable }
        return asset.data
    }
}
