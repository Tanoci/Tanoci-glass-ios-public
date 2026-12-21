public enum AVAudioSessionRecordPermission {case granted,denied,undetermined}
@MainActor public final class AVAudioSession {
    private static let shared=AVAudioSession()
    public static func sharedInstance()->AVAudioSession {shared}
    public var recordPermission=AVAudioSessionRecordPermission.granted
}
public enum AVMediaType {case video}
public enum AVAuthorizationStatus {case authorized,denied,restricted,notDetermined}
@MainActor public enum AVCaptureDevice {
    public static var status=AVAuthorizationStatus.authorized
    public static func authorizationStatus(for type:AVMediaType)->AVAuthorizationStatus {status}
}
