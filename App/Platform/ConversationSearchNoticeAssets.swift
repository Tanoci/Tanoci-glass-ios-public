import CryptoKit
import Foundation
import UIKit
import TanosiCore

enum ConversationSearchNoticeAssets {
    static func load(_ notice:MainSearchProgressPolicy.Notice) throws->Data {
        guard let asset=NSDataAsset(name:"conversation_search_"+notice.rawValue) else{throw VoiceFailure.audioUnavailable}
        let expectedBytes:Int,expected:String
        switch notice {
        case .apiCostStart:expectedBytes=157440;expected="d4c4ea2b9cd542b518a743a5d1f552222899968e680f066715e1a3e4dfb03064"
        case .newsStart:expectedBytes=126720;expected="e9f316d4ee3609a5a6261183fb49bfa527963c6dda155358e27216765e752455"
        case .priceStart:expectedBytes=126720;expected="63358dc36261f015551d5db75ad0dabce08ef5c6c71664a9677801554e05d9e9"
        case .generalStart:expectedBytes=134400;expected="701cda4ed93f02d993c7a0f67e2b05dc501fcc9ecbcbde571d4250bca9966a27"
        case .searchWait:expectedBytes=165120;expected="b1fb62236f6cd15390578cdc3bf2175073a3291ada2b0ca8e4d1daaac5c43c85"
        case .searchContinues:expectedBytes=207360;expected="c3f7e56b16d0e35657d5154edca22ff3161c704eeaec41be4b0b87e9a6d8ba42"
        case .readingSources:expectedBytes=145920;expected="cc0163699aa8fa83bea0a90438e2ce1aee24d4e5a097f265d27348cd77869c93"
        case .checkingDetails:expectedBytes=145920;expected="fbd6964c3c2fd54b2c000750cc13e358ae5b06ef57fba9a619cf3a5414d343c3"
        case .preparingAnswer:expectedBytes=126720;expected="e93ff85d4c2f541e3c7aaad6cda509495c3537524fb3f7c0b54f77aadb6b8aa6"
        }
        guard asset.data.count==expectedBytes,SHA256.hash(data:asset.data).map({String(format:"%02x",$0)}).joined()==expected else{throw VoiceFailure.audioUnavailable}
        return asset.data
    }
}
