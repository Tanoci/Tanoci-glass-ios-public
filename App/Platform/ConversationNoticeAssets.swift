import CryptoKit
import Foundation
import UIKit
import TanosiCore

enum ConversationNoticeAssets {
    static func loadWalkingWaiting() throws -> Data {
        guard let asset = NSDataAsset(name: "walking_waiting"),
              asset.data.count == 115200,
              SHA256.hash(data: asset.data).map({ String(format: "%02x", $0) }).joined() == "bd932c65d481b29fb9a3de8acdf68ea4fbd9fa61a15eab86332a28a49364aa5e"
        else { throw VoiceFailure.audioUnavailable }
        return asset.data
    }

    static func loadWalkingOpening() throws -> Data {
        guard let asset = NSDataAsset(name: "walking_opening"),
              asset.data.count == 76800,
              SHA256.hash(data: asset.data).map({ String(format: "%02x", $0) }).joined() == "2d71b276e622da96b2c9f270b4a6eff50fe12598c669c113415695a8e4b8d9f7"
        else { throw VoiceFailure.audioUnavailable }
        return asset.data
    }

    static func loadWalkingPreparing() throws -> Data {
        guard let asset = NSDataAsset(name: "walking_preparing"),
              asset.data.count == 122880,
              SHA256.hash(data: asset.data).map({ String(format: "%02x", $0) }).joined() == "5dcec0358ee17bb46d917c417dca6a0038cb1457221c23fe99ef02fadb00a03c"
        else { throw VoiceFailure.audioUnavailable }
        return asset.data
    }

    static func load(_ notice: ConversationNotice) throws -> Data {
        guard let asset = NSDataAsset(name:notice.rawValue) else { throw VoiceFailure.audioUnavailable }
        let expectedBytes: Int, expected: String
        switch notice {
        case .preparing: expectedBytes = 88320; expected = "6bd8e4ff871a81d6ab8d35adc18736404e86d691a83f9cc9d17cfda8d7eca79c"
        case .greeting: expectedBytes = 218880; expected = "1aefc5ee8ddb48ede2d12c958297c075ff9f2485829ed48c04a51b361326c0c1"
        }
        guard asset.data.count == expectedBytes,
              SHA256.hash(data:asset.data).map({String(format:"%02x",$0)}).joined() == expected else { throw VoiceFailure.audioUnavailable }
        return asset.data
    }
}
