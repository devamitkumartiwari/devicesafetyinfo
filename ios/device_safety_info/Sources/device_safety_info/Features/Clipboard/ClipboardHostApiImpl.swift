import UIKit
import UniformTypeIdentifiers

final class ClipboardHostApiImpl: ClipboardHostApi {
    private var autoClear: DispatchWorkItem?

    /// `sensitive` keeps the item off Universal Clipboard (other Apple devices). `clearAfterMs`
    /// both sets the pasteboard expiration and schedules a clear. The scheduled clear only
    /// removes this copy: if anything was copied since (`changeCount` moved), it does nothing.
    func copySecure(text: String, sensitive: Bool, clearAfterMs: Int64?) throws {
        autoClear?.cancel()
        autoClear = nil
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if sensitive { options[.localOnly] = true }
        let millis = clearAfterMs.flatMap { $0 > 0 ? $0 : nil }
        if let millis {
            options[.expirationDate] = Date().addingTimeInterval(TimeInterval(millis) / 1000)
        }
        let pasteboard = UIPasteboard.general
        pasteboard.setItems([[UTType.plainText.identifier: text]], options: options)
        if let millis {
            let ownChange = pasteboard.changeCount
            let work = DispatchWorkItem { [weak self] in
                self?.autoClear = nil
                guard pasteboard.changeCount == ownChange else { return }
                pasteboard.items = []
            }
            autoClear = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(millis)), execute: work)
        }
    }

    /// Clears the pasteboard, whatever is on it.
    func clear() throws {
        autoClear?.cancel()
        autoClear = nil
        UIPasteboard.general.items = []
    }
}

final class ClipboardChangeMonitor: ClipboardChangedStreamHandler {
    private var observer: NSObjectProtocol?

    override func onListen(withArguments arguments: Any?, sink: PigeonEventSink<Int64>) {
        observer = NotificationCenter.default.addObserver(
            forName: UIPasteboard.changedNotification, object: nil, queue: .main
        ) { _ in sink.success(PluginSupport.nowMillis()) }
    }

    override func onCancel(withArguments arguments: Any?) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
