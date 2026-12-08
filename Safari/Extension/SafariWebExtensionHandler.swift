import AppKit
import Foundation
import SafariServices

/// Relays the extension's messages to Timbre and Timbre's replies back
/// (`WebPlayerLink`). When Timbre isn't running the reply is `{"timbre": false}`.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey]
        nonisolated(unsafe) let context = context
        guard let message, JSONSerialization.isValidJSONObject(message),
              let json = try? JSONSerialization.data(withJSONObject: message) else {
            return Self.respond(context, with: ["timbre": false])
        }
        // Only while Timbre itself is running: when it isn't, nothing is sent, so another
        // program that took over the port in the meantime hears nothing from Safari.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "app.timbre.mac").isEmpty else {
            return Self.respond(context, with: ["timbre": false])
        }
        // A `wait` is held by Timbre for up to 20 s until there's a command.
        let isWait = (message as? [String: Any])?["kind"] as? String == "wait"
        WebPlayerLink.exchange(json, timeout: isWait ? 25 : 3) { reply in
            let object = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ["timbre": false]
            Self.respond(context, with: object)
        }
    }

    private static func respond(_ context: NSExtensionContext, with object: Any) {
        let item = NSExtensionItem()
        item.userInfo = [SFExtensionMessageKey: object]
        context.completeRequest(returningItems: [item], completionHandler: nil)
    }
}
