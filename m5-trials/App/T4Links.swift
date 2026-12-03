import MessageUI
import UIKit

/// T4: what the simulator says about text messages, tel: and https links. The app declares no
/// LSApplicationQueriesSchemes, as the real app would not. Numbers are the reserved fictional 555-01xx range.
/// One link per launch (T4tel, T4https, T4sms): iOS refuses open() from an app that is no longer in front.
enum T4 {
    static let tel = "tel:5555550100"
    static let sms = "sms:5555550100"
    static let whatsAppWeb = "https://wa.me/15555550100?text=Probe%20test%20message"
    static let whatsAppScheme = "whatsapp://send?text=Probe"

    static func start(_ trial: String) {
        Log.say("MFMessageComposeViewController.canSendText=\(MFMessageComposeViewController.canSendText()) canSendSubject=\(MFMessageComposeViewController.canSendSubject()) canSendAttachments=\(MFMessageComposeViewController.canSendAttachments())")
        for s in [tel, sms, whatsAppWeb, whatsAppScheme] {
            let url = URL(string: s)!
            Log.say("canOpenURL(\(url.scheme ?? "?"):)=\(UIApplication.shared.canOpenURL(url)) for \(s)")
        }
        let link: String
        switch trial {
        case "T4tel": link = tel
        case "T4sms": link = sms
        default: link = whatsAppWeb
        }
        after(2) {
            Log.say("applicationState before open=\(UIApplication.shared.applicationState.rawValue) (0=active)")
            open(link)
        }
        // An https link starts Safari (slow the first time); the app is then suspended until the script brings it back.
        after(trial == "T4https" ? 15 : 6) {
            Log.say("VERDICT \(trial) PASS calls returned; open results: \(results); canSendText=\(MFMessageComposeViewController.canSendText())")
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
