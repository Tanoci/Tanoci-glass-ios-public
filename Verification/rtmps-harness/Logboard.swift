public final class NullAppender {public static let shared=NullAppender()}
public final class LBLogger {
    public enum Level {case error}
    public var level=Level.error
    public var appender=NullAppender.shared
    public static var names:[String]=[]
    public static func with(_ name:String)->LBLogger {names.append(name);return LBLogger()}
}
