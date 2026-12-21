import Foundation
public enum UIUserInterfaceIdiom {case phone,pad,unspecified}
@MainActor public final class UIDevice {
    public static let current=UIDevice()
    public var systemVersion="26.1",userInterfaceIdiom=UIUserInterfaceIdiom.phone
    public var name="PRIVATE_DEVICE_NAME",identifierForVendor=UUID()
}
public enum ScopeProbe {
    private static let lock=NSLock()
    nonisolated(unsafe) private static var starts=0,stops=0
    public static func reset(){lock.lock();starts=0;stops=0;lock.unlock()}
    public static func count()->(Int,Int){lock.lock();defer{lock.unlock()};return(starts,stops)}
    public static func start(){lock.lock();starts+=1;lock.unlock()}
    public static func stop(){lock.lock();stops+=1;lock.unlock()}
}
public extension URL {
    func startAccessingSecurityScopedResource()->Bool {ScopeProbe.start();return true}
    func stopAccessingSecurityScopedResource(){ScopeProbe.stop()}
}
