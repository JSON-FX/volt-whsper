import AppKit

protocol PasteboardWriting {
    func write(_ string: String)
}

struct SystemPasteboard: PasteboardWriting {
    func write(_ string: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
    }
}
