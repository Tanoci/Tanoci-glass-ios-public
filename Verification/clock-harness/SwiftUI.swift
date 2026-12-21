public struct Color: Sendable { public init(red:Double,green:Double,blue:Double) {};public static let white = Color(red:1,green:1,blue:1) }
public struct LocalizedStringResource: ExpressibleByStringLiteral, Sendable, Equatable {
    public let value:String
    public init(stringLiteral value:String) {self.value=value}
}
