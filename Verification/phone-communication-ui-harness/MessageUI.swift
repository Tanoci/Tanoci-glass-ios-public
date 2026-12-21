@_exported import UIKit
public enum MessageComposeResult { case cancelled, sent, failed }
@MainActor public protocol MFMessageComposeViewControllerDelegate: AnyObject {
    func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult)
}
@MainActor public final class MFMessageComposeViewController: UIViewController {
    public static var available = true
    public static func canSendText() -> Bool { available }
    public var recipients: [String]?, body: String?
    public weak var messageComposeDelegate: (any MFMessageComposeViewControllerDelegate)?
}
