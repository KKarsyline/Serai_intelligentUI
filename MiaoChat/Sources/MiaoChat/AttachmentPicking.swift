import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

struct AttachmentPickResult {
    let urls: [URL]
    let selectedCount: Int
    let acceptedCount: Int
}

@MainActor
enum AttachmentPicking {
    static func isMediaURL(_ url: URL) -> Bool {
        if ChatPhoto.isVideoURL(url) { return true }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            return true
        }
        return false
    }

    static func importedAcceptedURLs(from urls: [URL], currentCount: Int) -> [URL] {
        let accepted = AttachmentLimits.acceptedURLs(from: urls, currentCount: currentCount)
        return ChatPhoto.importToTemp(accepted)
    }

    #if canImport(AppKit)
    static func runOpenPanel(
        mediaOnly: Bool,
        currentCount: Int,
        onNoSlots: () -> Void = {}
    ) -> AttachmentPickResult? {
        let remainingSlots = AttachmentLimits.remainingSlots(currentCount: currentCount)
        guard remainingSlots > 0 else {
            onNoSlots()
            AttachmentLimits.showFullAlert()
            return nil
        }

        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = remainingSlots > 1
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "最多还可以选择 \(remainingSlots) 个文件"
        if mediaOnly { panel.allowedContentTypes = [.image, .movie] }

        guard panel.runModal() == .OK else { return nil }
        let selectedURLs = panel.urls
        let acceptedURLs = AttachmentLimits.acceptedURLs(from: selectedURLs, currentCount: currentCount)
        let tempURLs = ChatPhoto.importToTemp(acceptedURLs)
        guard !tempURLs.isEmpty else { return nil }

        return AttachmentPickResult(
            urls: tempURLs,
            selectedCount: selectedURLs.count,
            acceptedCount: acceptedURLs.count
        )
    }
    #endif
}
