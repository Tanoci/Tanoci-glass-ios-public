import Foundation
// The runtime harness injects its verifier. Real model files/CryptoKit are not
// tested here; a default call must fail rather than invent successful validation.
enum GemmaModelFileVerifier {
    static func verify(_ artifact:GemmaModelArtifact,file:URL)throws{throw GemmaModelFailure.invalidFile}
}
