import AppKit

// "Share RubberMAC…": the system's share menu for RubberMAC's page (Messages, Mail, AirDrop, Notes and the rest), with
// Copy Link put first, since the system offers no copy. It drops down from the menu-bar icon: the settings panel closes
// first, as it would anyway once a share window takes the focus.
final class ShareRubberMAC: NSObject, NSSharingServicePickerDelegate {
    static let page = URL(string: "https://glick.run/rubbermac.html")!
    static let text = "RubberMAC, a free macOS menu-bar app with Windows habits"
    static let shared = ShareRubberMAC()

    static var items: [Any] { [text, page] }

    // Main thread.
    func show(from view: NSView) {
        let picker = NSSharingServicePicker(items: Self.items)
        picker.delegate = self
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices proposedServices: [NSSharingService]) -> [NSSharingService] {
        [Self.copyLink(to: .general)] + proposedServices
    }

    static func copyLink(to pasteboard: NSPasteboard) -> NSSharingService {
        let image = NSImage(systemSymbolName: "link", accessibilityDescription: "Copy Link") ?? NSImage()
        return NSSharingService(title: "Copy Link", image: image, alternateImage: nil) {
            pasteboard.clearContents()
            pasteboard.setString(page.absoluteString, forType: .URL)
            pasteboard.setString(page.absoluteString, forType: .string)
        }
    }
}

extension AppDelegate {
    // The section after Ideas on the General page.
    func shareSections() -> [SettingsSection] {
        [SettingsSection(title: "Share", rows: [
            button("Share RubberMAC…", "Share", #selector(shareRubberMAC),
                   note: "Send a friend its page by Messages, Mail or AirDrop, or copy the link", closes: true),
        ])]
    }

    @objc func shareRubberMAC() {
        guard let button = statusItem?.button else { return }
        ShareRubberMAC.shared.show(from: button)
    }
}
