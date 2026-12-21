public struct UTType {
    public let identifier:String
    public init?(filenameExtension:String){identifier="mock."+filenameExtension}
}
