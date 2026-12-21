import Foundation

enum GemmaModelKind: String, CaseIterable, Sendable { case e4b, e2b }

/// Same artifacts as Android assets/gemma-model-manifest.json. A successful
/// download is not installation until byte count and SHA-256 both match.
struct GemmaModelArtifact: Sendable {
    let kind: GemmaModelKind
    let id: String
    let displayName: String
    let version: String
    let filename: String
    let downloadURL: URL
    let expectedBytes: Int64
    let sha256: String
    static func model(_ kind: GemmaModelKind) -> Self {
        switch kind {
        case .e4b:
            return Self(kind: kind, id: "gemma-4-e4b-it-litertlm", displayName: "Gemma 4 E4B", version: "f7ad3343",
                filename: "gemma-4-E4B-it.litertlm",
                downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it.litertlm?download=true")!,
                expectedBytes: 3_659_530_240, sha256: "0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0")
        case .e2b:
            return Self(kind: kind, id: "gemma-4-e2b-it-litertlm", displayName: "Gemma 4 E2B", version: "9262660a",
                filename: "gemma-4-E2B-it.litertlm",
                downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm?download=true")!,
                expectedBytes: 2_588_147_712, sha256: "181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c")
        }
    }
}

enum GemmaModelFailure: Error, Equatable {
    case busy, invalidFile, integrity, load, generation, invalidInput, invalidOutput
    var message: String {
        switch self {
        case .busy: return "개인 AI가 이전 작업을 마무리하고 있어요."
        case .invalidFile: return "설치된 모델 파일을 확인하지 못했어요."
        case .integrity: return "모델 무결성 검증에 실패했습니다."
        case .load: return "모델을 메모리에 불러오지 못했어요."
        case .generation: return "개인 AI가 답변을 생성하지 못했어요."
        case .invalidInput: return "분석할 사진이나 질문을 확인해 주세요."
        case .invalidOutput: return "개인 AI의 답변을 확인하지 못했어요."
        }
    }
}
