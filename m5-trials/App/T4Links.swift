import MessageUI
import UIKit

/// T4: what the simulator says about text messages, tel: and https links. The app declares no
/// LSApplicationQueriesSchemes, as the real app would not. Numbers are the reserved fictional 555-01xx range.
enum T4 {
    static let tel = "tel:5555550100"
    static let sms = "sms:5555550100"
    static let whatsAppWeb = "https://wa.me/15555550100?text=Probe%20test%20message"
    static let whatsAppScheme = "whatsapp://send?text=Probe"

    static func start() {
        Log.say("MFMessageComposeViewController.canSendText=\(MFMessageComposeViewController.canSendText()) canSendSubject=\(MFMessageComposeViewController.canSendSubject()) canSendAttachments=\(MFMessageComposeViewController.canSendAttachments())")
        for s in [tel, sms, whatsAppWeb, whatsAppScheme] {
            let url = URL(string: s)!
            Log.say("canOpenURL(\(url.scheme ?? "?"):)=\(UIApplication.shared.canOpenURL(url)) for \(s)")
        }
        after(1) { open(tel) }
        after(5) { open(sms) }
        after(9) { open(whatsAppWeb) }
        after(20) {
            Log.say("VERDICT T4 PASS calls returned; results: \(results)")
        }
    }

    static var results: [String: Bool] = [:]

    static func open(_ s: String) {
        let url = URL(string: s)!
        Log.say("open(\(s)) …")
        UIApplication.shared.open(url, options: [:]) { ok in
            results[url.scheme ?? s] = ok
            Log.say("open(\(s)) completion success=\(ok)")
        }
    }
}
