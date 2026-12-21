public enum CBManagerAuthorization {case allowedAlways,denied,restricted,notDetermined}
@MainActor public enum CBManager {public static var authorization=CBManagerAuthorization.allowedAlways}
