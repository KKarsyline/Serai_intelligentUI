#if canImport(UIKit)
import UIKit
import Photos
import SwiftUI

/// 长按保存的公共实现:存相册(add-only)、导出到「文件」、写临时文件、触感。
/// 聊天灯箱(ImageKit)和 Serai IntelligentUI 唤醒页的拍立得查看器共用。
@MainActor
enum MediaSaver {
    // MARK: 触感

    static func pressHaptic() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func successHaptic() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func failureHaptic() { UINotificationFeedbackGenerator().notificationOccurred(.error) }

    // MARK: 保存结果

    static func saved(_ text: String) { successHaptic(); toast(text) }
    static func failed() { failureHaptic(); toast("Couldn't save") }

    /// 屏幕下方一行小字,停一会儿自己淡掉。
    static func toast(_ text: String) {
        guard let window = keyWindow() else { return }
        window.viewWithTag(toastTag)?.removeFromSuperview()

        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .label
        let pill = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        pill.tag = toastTag
        pill.clipsToBounds = true
        pill.isUserInteractionEnabled = false
        pill.contentView.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(pill)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: pill.contentView.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor, constant: -7),
            pill.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -28),
        ])
        window.layoutIfNeeded()
        pill.layer.cornerRadius = pill.bounds.height / 2
        pill.alpha = 0
        pill.transform = CGAffineTransform(translationX: 0, y: 6)
        UIView.animate(withDuration: 0.25) { pill.alpha = 1; pill.transform = .identity }
        UIView.animate(withDuration: 0.35, delay: 1.6, options: [.beginFromCurrentState]) { pill.alpha = 0 } completion: { _ in
            pill.removeFromSuperview()
        }
    }
    private static let toastTag = 0x5A7E

    // MARK: 底部面板

    /// 从屏幕下方拉起的系统 sheet,里面三行:Save to Photos / Save to Files / Cancel。点哪行都先收起再执行。
    static func presentSaveSheet(onPhotos: @escaping () -> Void, onFiles: @escaping () -> Void) {
        guard let top = topViewController() else { return }
        weak var host: UIViewController?
        let finish: (@escaping () -> Void) -> Void = { action in host?.dismiss(animated: true, completion: action) }
        let controller = UIHostingController(rootView: SaveSheet(
            onPhotos: { finish(onPhotos) }, onFiles: { finish(onFiles) }, onCancel: { finish({}) }))
        host = controller
        controller.view.backgroundColor = .clear
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.custom { _ in SaveSheet.height }]
            sheet.prefersGrabberVisible = false
        }
        top.present(controller, animated: true)
    }

    // MARK: 相册

    /// 把文件(图片或视频)原样存进相册;只申请 add-only 权限。图片原格式相册不认时退回 UIImage 再存一次。
    static func saveToPhotos(fileURL: URL, isVideo: Bool) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: isVideo ? .video : .photo, fileURL: fileURL, options: nil)
            }
            return true
        } catch {
            guard !isVideo, let image = UIImage(contentsOfFile: fileURL.path) else { return false }
            return (try? await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) != nil
        }
    }

    // MARK: 文件

    /// 复制一份到独立的临时目录,文件名保留(缺扩展名时按内容补),给「存储到文件」用。
    static func exportCopy(of source: URL, isVideo: Bool) -> URL? {
        guard let data = try? Data(contentsOf: source, options: .mappedIfSafe), !data.isEmpty else { return nil }
        return writeTemp(data, baseName: source.deletingPathExtension().lastPathComponent,
                         preferredExtension: source.pathExtension, isVideo: isVideo)
    }

    /// 把下载好的数据写进独立临时目录,扩展名优先用 preferredExtension,没有就看文件头。
    static func writeTemp(_ data: Data, baseName: String, preferredExtension: String = "", isVideo: Bool) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("save-\(UUID().uuidString)", isDirectory: true)
        let ext = preferredExtension.isEmpty ? sniffExtension(data, isVideo: isVideo) : preferredExtension
        let safe = baseName.replacingOccurrences(of: "/", with: "_")
        let url = dir.appendingPathComponent(safe.isEmpty ? "Serai IntelligentUI" : safe).appendingPathExtension(ext)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// 临时文件用完清掉(连同它的独立目录)。
    static func discardTemp(_ url: URL) {
        let dir = url.deletingLastPathComponent()
        if dir.lastPathComponent.hasPrefix("save-") { try? FileManager.default.removeItem(at: dir) }
    }

    private static func sniffExtension(_ data: Data, isVideo: Bool) -> String {
        let b = [UInt8](data.prefix(16))
        func at(_ i: Int, _ s: String) -> Bool { b.count >= i + s.utf8.count && Array(b[i..<i + s.utf8.count]) == Array(s.utf8) }
        if b.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if at(0, "GIF8") { return "gif" }
        if at(0, "RIFF"), at(8, "WEBP") { return "webp" }
        if at(4, "ftyp") {
            if at(8, "qt") { return "mov" }
            if at(8, "heic") || at(8, "heix") || at(8, "mif1") || at(8, "heis") { return "heic" }
            return isVideo ? "mp4" : "heic"
        }
        return isVideo ? "mp4" : "jpg"
    }

    /// 弹系统的「存储到文件」选择器(拷贝一份,不动原文件),存好了冒一行小字。
    static func exportToFiles(_ url: URL) async {
        guard let top = topViewController() else { failed(); return }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = filesDelegate
        top.present(picker, animated: true)
    }
    private static let filesDelegate = FilesExportDelegate()

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { $0.isKeyWindow }
    }

    private static func topViewController() -> UIViewController? {
        var top = keyWindow()?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

private final class FilesExportDelegate: NSObject, UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Task { @MainActor in MediaSaver.saved("Saved to Files") }
    }
}

/// 底部面板里的三行,最普通的列表样式。
private struct SaveSheet: View {
    static let rowHeight: CGFloat = 54
    static let height: CGFloat = rowHeight * 3 + 16

    var onPhotos: () -> Void
    var onFiles: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            row("Save to Photos", action: onPhotos)
            Divider().padding(.horizontal, 20)
            row("Save to Files", action: onFiles)
            Divider().padding(.horizontal, 20)
            row("Cancel", weight: .semibold, color: .red, action: onCancel)
        }
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ title: String, weight: Font.Weight = .regular, color: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: weight))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
#endif
