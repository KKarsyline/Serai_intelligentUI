import SwiftUI
import UniformTypeIdentifiers
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(AVKit)
import AVKit
#endif
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

@MainActor
enum ChatPhoto {
    #if canImport(AppKit)
    private static var appKitPreviewCache: [String: NSImage] = [:]
    #endif
    #if canImport(UIKit)
    private static var uiKitPreviewCache: [String: UIImage] = [:]
    #endif

    static func preview(_ name: String, maxPixelSize: CGFloat = 480) -> Image {
        let cacheKey = "\(name)#\(Int(maxPixelSize.rounded()))"
        let url = resourceURL(name) ?? FileManager.default.temporaryDirectory.appendingPathComponent(name)
        #if canImport(AppKit)
        if let cached = appKitPreviewCache[cacheKey] {
            return Image(nsImage: cached)
        }
        if isVideoFilename(name), let image = videoThumbnail(url: url) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            appKitPreviewCache[cacheKey] = previewImage
            return Image(nsImage: previewImage)
        }
        if let image = NSImage(contentsOf: url) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            appKitPreviewCache[cacheKey] = previewImage
            return Image(nsImage: previewImage)
        }
        #elseif canImport(UIKit)
        if let cached = uiKitPreviewCache[cacheKey] {
            return Image(uiImage: cached)
        }
        if isVideoFilename(name), let image = videoThumbnail(url: url) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            uiKitPreviewCache[cacheKey] = previewImage
            return Image(uiImage: previewImage)
        }
        if let image = UIImage(contentsOfFile: url.path) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            uiKitPreviewCache[cacheKey] = previewImage
            return Image(uiImage: previewImage)
        }
        #endif
        return Image(name, bundle: .module)
    }

    // 从任意文件 URL 载图（用于用户选中的待发图片），缩到缩略图尺寸并缓存。
    static func preview(url: URL, maxPixelSize: CGFloat = 320) -> Image {
        let cacheKey = "url:\(url.path)#\(Int(maxPixelSize.rounded()))"
        #if canImport(AppKit)
        if let cached = appKitPreviewCache[cacheKey] {
            return Image(nsImage: cached)
        }
        if isVideoURL(url), let image = videoThumbnail(url: url) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            appKitPreviewCache[cacheKey] = previewImage
            return Image(nsImage: previewImage)
        }
        if let image = NSImage(contentsOf: url) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            appKitPreviewCache[cacheKey] = previewImage
            return Image(nsImage: previewImage)
        }
        #elseif canImport(UIKit)
        if let cached = uiKitPreviewCache[cacheKey] {
            return Image(uiImage: cached)
        }
        if isVideoURL(url), let image = videoThumbnail(url: url) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            uiKitPreviewCache[cacheKey] = previewImage
            return Image(uiImage: previewImage)
        }
        if let image = UIImage(contentsOfFile: url.path) {
            let previewImage = resized(image, maxPixelSize: maxPixelSize)
            uiKitPreviewCache[cacheKey] = previewImage
            return Image(uiImage: previewImage)
        }
        #endif
        return Image(systemName: "photo")
    }

    // 读取任意文件 URL 图片的像素尺寸（算缩略图比例用），带缓存。
    static func dimensions(url: URL) -> CGSize? {
        let key = "urldim:\(url.path)"
        if let cached = dimensionCache[key] { return cached }
        #if canImport(AppKit)
        if isVideoURL(url), let image = videoThumbnail(url: url) {
            dimensionCache[key] = image.size
            return image.size
        }
        if let image = NSImage(contentsOf: url) {
            dimensionCache[key] = image.size
            return image.size
        }
        #elseif canImport(UIKit)
        if isVideoURL(url), let image = videoThumbnail(url: url) {
            dimensionCache[key] = image.size
            return image.size
        }
        if let image = UIImage(contentsOfFile: url.path) {
            dimensionCache[key] = image.size
            return image.size
        }
        #endif
        return nil
    }

    static func boundedPreviewSize(
        _ name: String,
        maxWidth: CGFloat,
        maxHeight: CGFloat,
        minAspect: CGFloat = 0.62,
        maxAspect: CGFloat = 1.78
    ) -> CGSize {
        let fallbackAspect = maxWidth / maxHeight
        let rawAspect = dimensions(name).map { $0.width / max($0.height, 1) } ?? fallbackAspect
        let aspect = min(max(rawAspect, minAspect), maxAspect)

        var width = maxWidth
        var height = width / aspect
        if height > maxHeight {
            height = maxHeight
            width = height * aspect
        }

        return CGSize(width: width.rounded(.down), height: height.rounded(.down))
    }

    private static func resourceURL(_ name: String) -> URL? {
        [
            Bundle.main.resourceURL?.appendingPathComponent("MiaoChat_MiaoChat.bundle/\(name)"),
            Bundle.module.resourceURL?.appendingPathComponent(name)
        ]
        .compactMap { $0 }
        .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // 编辑带附件消息时：把附件（资源名）转成发送预览 strip 认的 URL。
    // 图片 → bundle 资源真实 URL（缩略图能加载）；文件 → 临时目录占位 URL（预览只显示名 + 图标，不读内容）。
    static func attachmentURL(for item: AttachmentItem) -> URL {
        switch item {
        case .image(let name), .video(let name):
            return resourceURL(name) ?? FileManager.default.temporaryDirectory.appendingPathComponent(name)
        case .file(let name):
            return FileManager.default.temporaryDirectory.appendingPathComponent(name)
        }
    }

    static func attachmentURL(for attachment: ServerAttachment) -> URL {
        let rawName = attachment.filename?.isEmpty == false ? attachment.filename! : attachment.id
        let safeName = (rawName as NSString).lastPathComponent
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("server-\(attachment.id)-\(safeName)")
    }

    static func attachmentItem(from attachment: ServerAttachment) -> AttachmentItem {
        let url = attachmentURL(for: attachment)
        let kind = attachment.kind.lowercased()
        let mime = attachment.mimeType?.lowercased() ?? ""
        let ext = url.pathExtension.lowercased()
        let isImage = kind == "image" || mime.hasPrefix("image/") || ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff"].contains(ext)
        let isVideo = kind == "video" || mime.hasPrefix("video/") || videoExtensions.contains(ext)
        if isImage { return .image(url.lastPathComponent) }
        if isVideo { return .video(url.lastPathComponent) }
        return .file(url.lastPathComponent)
    }

    // 发送/投放进来的文件 URL（已在临时目录）→ AttachmentItem：按扩展名分图片 / 文件。
    static func attachmentItem(from url: URL) -> AttachmentItem {
        let ext = url.pathExtension.lowercased()
        let isImage = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff"].contains(ext)
        let isVideo = videoExtensions.contains(ext)
        if isImage { return .image(url.lastPathComponent) }
        if isVideo { return .video(url.lastPathComponent) }
        return .file(url.lastPathComponent)
    }

    // 外部选中/拖入的文件 → 拷进临时目录（图片气泡按文件名去临时目录取图），返回临时 URL。
    // 落地页 composer 与聊天输入栏统一走这条；命名与 InputBar 的拷贝保持一致（att-UUID-原名）。
    static func importToTemp(_ urls: [URL]) -> [URL] {
        var copied: [URL] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("att-\(UUID().uuidString)-\(url.lastPathComponent)")
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
            if FileManager.default.fileExists(atPath: dest.path) { copied.append(dest) }
        }
        return copied
    }

    private static var dimensionCache: [String: CGSize] = [:]
    static func dimensions(_ name: String) -> CGSize? {
        if let cached = dimensionCache[name] { return cached }
        let url = resourceURL(name) ?? FileManager.default.temporaryDirectory.appendingPathComponent(name)
        #if canImport(AppKit)
        if isVideoFilename(name), let image = videoThumbnail(url: url) {
            dimensionCache[name] = image.size
            return image.size
        }
        if let image = NSImage(contentsOf: url) {
            dimensionCache[name] = image.size
            return image.size
        }
        #elseif canImport(UIKit)
        if isVideoFilename(name), let image = videoThumbnail(url: url) {
            dimensionCache[name] = image.size
            return image.size
        }
        if let image = UIImage(contentsOfFile: url.path) {
            dimensionCache[name] = image.size
            return image.size
        }
        #endif
        return nil
    }

    private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "webm", "hevc"]

    static func isVideoFilename(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isVideoURL(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    #if canImport(AVFoundation) && canImport(AppKit)
    private static func videoThumbnail(url: URL) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
    #elseif canImport(AVFoundation) && canImport(UIKit)
    private static func videoThumbnail(url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
        return UIImage(cgImage: cgImage)
    }
    #endif

    #if canImport(AppKit)
    private static func resized(_ image: NSImage, maxPixelSize: CGFloat) -> NSImage {
        let size = image.size
        let largestSide = max(size.width, size.height)
        guard largestSide > maxPixelSize, largestSide > 0 else { return image }

        let scale = maxPixelSize / largestSide
        let targetSize = NSSize(width: size.width * scale, height: size.height * scale)
        let resizedImage = NSImage(size: targetSize)
        resizedImage.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1)
        resizedImage.unlockFocus()
        return resizedImage
    }
    #endif

    #if canImport(UIKit)
    private static func resized(_ image: UIImage, maxPixelSize: CGFloat) -> UIImage {
        let size = image.size
        let largestSide = max(size.width, size.height)
        guard largestSide > maxPixelSize, largestSide > 0 else { return image }

        let scale = maxPixelSize / largestSide
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
    #endif
}

enum ImagePreviewLayout {
    static let maxHeight: CGFloat = 172
}

private struct ImagePreviewHeightLimit: ViewModifier {
    let width: CGFloat
    let height: CGFloat
    let maxHeight: CGFloat
    let anchor: UnitPoint

    private var scale: CGFloat {
        guard height > 0 else { return 1 }
        return min(1, maxHeight / height)
    }

    func body(content: Content) -> some View {
        content
            .frame(width: width, height: height, alignment: .topTrailing)
            .scaleEffect(scale, anchor: anchor)
            .frame(width: width * scale, height: height * scale, alignment: .topTrailing)
    }
}

extension View {
    func imagePreviewHeightLimited(
        width: CGFloat,
        height: CGFloat,
        maxHeight: CGFloat = ImagePreviewLayout.maxHeight,
        anchor: UnitPoint = .topTrailing
    ) -> some View {
        modifier(ImagePreviewHeightLimit(width: width, height: height, maxHeight: maxHeight, anchor: anchor))
    }
}

struct ImageLightbox: View {
    let items: [AttachmentItem]
    @Binding var selectedIndex: Int
    var onClose: () -> Void
    @State private var dragOffset: CGFloat = 0
    @State private var videoFile: VideoPlaybackFile?
    #if canImport(UIKit)
    @State private var activityFile: ActivityFile?
    @State private var saveCandidate: AttachmentItem?   // 长按时锁定的那张,翻页不影响
    #endif

    var body: some View {
        GeometryReader { proxy in
            // 背景图中线离中心 0.4W：两侧图各自往外撑得更开，不挤压中心卡
            let sideOffset = proxy.size.width * 0.4

            ZStack {
                Theme.lightboxBg
                    .opacity(0.91)
                    .ignoresSafeArea()

                if !items.isEmpty {
                    ZStack {
                        ForEach(visibleIndices, id: \.self) { index in
                            let place = placement(for: index)
                            let cSize = cardSize(for: items[index], in: proxy.size, scale: place == .center ? 1 : 0.79)
                            lightboxCard(
                                item: items[index],
                                size: cSize,
                                opacity: place == .center ? 1 : 0.5,
                                cornerRadius: place == .center ? 16 : 14
                            )
                            .offset(
                                x: xOffset(for: place, sideOffset: sideOffset) + dragOffset * dragFactor(for: place),
                                y: 0
                            )
                            .scaleEffect(place == .center ? 1 : 0.98)
                            .zIndex(place == .center ? 3 : 1)
                            .contentShape(RoundedRectangle(cornerRadius: place == .center ? 16 : 14))
                            .onTapGesture {
                                if place == .center {
                                    if items[index].isFile {
                                        downloadFile(items[index].name)
                                    } else if items[index].isVideo {
                                        openVideo(items[index])
                                    }
                                }
                            }
                            #if canImport(UIKit)
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                                    if place == .center { requestSave(items[index]) }
                                }
                            )
                            #endif
                        }
                    }
                    .animation(.spring(response: 0.42, dampingFraction: 0.82), value: selectedIndex)

                    // 全屏点击/拖动热区：盖满整个 lightbox（不再受卡片尺寸限制），
                    // 用 SpatialTapGesture 按点击横坐标判断切左/右，中间不动；拖动也能切。
                    // 盖在卡片之上、close 按钮之下。
                    if items.count > 1 && !items[selectedIndex].isVideo {
                        Color.white.opacity(0.001)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .contentShape(Rectangle())
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 18)
                                    .onChanged { value in
                                        dragOffset = value.translation.width
                                    }
                                    .onEnded { value in
                                        let threshold: CGFloat = 70
                                        if value.translation.width < -threshold {
                                            showNext()
                                        } else if value.translation.width > threshold {
                                            showPrevious()
                                        }
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                            dragOffset = 0
                                        }
                                    }
                            )
                            #if canImport(UIKit)
                            // 长按存图排在点按前面:长按成立就不再触发左右翻页的点按
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.5)
                                    .onEnded { _ in requestSave(items[selectedIndex]) }
                                    .exclusively(before: SpatialTapGesture().onEnded { handleTap(at: $0.location.x, width: proxy.size.width) })
                            )
                            #else
                            .simultaneousGesture(
                                SpatialTapGesture()
                                    .onEnded { handleTap(at: $0.location.x, width: proxy.size.width) }
                            )
                            #endif
                    }

                    VStack {
                        Spacer()
                        Text("\(selectedIndex + 1) / \(items.count)")
                            .font(AppFont.arOne(13, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                            .tracking(2)
                            .padding(.bottom, max(52, proxy.size.height * 0.16))
                    }
                }

                VStack {
                    HStack {
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .padding(.top, 56)   // 手机：避开灵动岛/状态栏，往下挪
                        #else
                        .padding(.top, 12)
                        #endif
                        .padding(.trailing, 18)
                    }
                    Spacer()
                }
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $videoFile) { file in
            VideoPlaybackView(url: file.url)
        }
        #else
        .sheet(item: $videoFile) { file in
            VideoPlaybackView(url: file.url)
                .frame(minWidth: 720, minHeight: 460)
        }
        #endif
        #if canImport(UIKit)
        .sheet(item: $activityFile) { file in
            ActivityView(url: file.url)
        }
        #endif
    }

    private func handleTap(at x: CGFloat, width w: CGFloat) {
        if x < w * 0.4 {
            showPrevious()
        } else if x > w * 0.6 {
            showNext()
        } else if items[selectedIndex].isFile {
            downloadFile(items[selectedIndex].name)   // 中间点文件 → 弹下载窗
        }
    }

    #if canImport(UIKit)
    // 长按图片 → 系统 action sheet(存到相册 / 存储到文件)。文件、视频不提供。
    private func requestSave(_ item: AttachmentItem) {
        guard case .image = item else { return }
        saveCandidate = item
        MediaSaver.pressHaptic()
        MediaSaver.presentSaveSheet(onPhotos: saveCandidateToPhotos, onFiles: saveCandidateToFiles)
    }

    private func saveCandidateToPhotos() {
        guard let item = saveCandidate else { return }
        let url = ChatPhoto.attachmentURL(for: item)
        guard FileManager.default.fileExists(atPath: url.path) else { MediaSaver.failed(); return }
        Task {
            if await MediaSaver.saveToPhotos(fileURL: url, isVideo: false) {
                MediaSaver.saved("Saved to Photos")
            } else {
                MediaSaver.failed()
            }
        }
    }

    private func saveCandidateToFiles() {
        guard let item = saveCandidate else { return }
        let url = ChatPhoto.attachmentURL(for: item)
        guard let copy = MediaSaver.exportCopy(of: url, isVideo: false) else { MediaSaver.failed(); return }
        Task { await MediaSaver.exportToFiles(copy) }
    }
    #endif

    private enum Placement {
        case left
        case center
        case right
    }

    private var visibleIndices: [Int] {
        guard !items.isEmpty else { return [] }
        var indices: [Int] = []
        if items.count > 1 {
            indices.append(previousIndex)
            indices.append(nextIndex)
        }
        indices.append(selectedIndex)
        return indices.reduce(into: []) { result, index in
            if !result.contains(index) {
                result.append(index)
            }
        }
    }

    private var previousIndex: Int {
        guard !items.isEmpty else { return 0 }
        return (selectedIndex - 1 + items.count) % items.count
    }

    private var nextIndex: Int {
        guard !items.isEmpty else { return 0 }
        return (selectedIndex + 1) % items.count
    }

    private func placement(for index: Int) -> Placement {
        if index == selectedIndex {
            return .center
        }
        if index == previousIndex {
            return .left
        }
        return .right
    }

    private func xOffset(for placement: Placement, sideOffset: CGFloat) -> CGFloat {
        switch placement {
        case .left: return -sideOffset
        case .center: return 0
        case .right: return sideOffset
        }
    }

    private func dragFactor(for placement: Placement) -> CGFloat {
        switch placement {
        case .left: return 0.22
        case .center: return 0.36
        case .right: return 0.22
        }
    }

    private func showPrevious() {
        guard items.count > 1 else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
            selectedIndex = previousIndex
        }
    }

    private func showNext() {
        guard items.count > 1 else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
            selectedIndex = nextIndex
        }
    }

    private func cardSize(for item: AttachmentItem, in size: CGSize, scale: CGFloat) -> CGSize {
        // 文件：小小的固定卡（图标 + 文件名），不随屏幕放很大
        if item.isFile {
            return CGSize(width: 240 * scale, height: 260 * scale)
        }
        let maxWidth = min(size.width * 0.72, 900) * scale
        let maxHeight = min(size.height * 0.68, 660) * scale
        let rawSize = ChatPhoto.dimensions(item.name) ?? CGSize(width: 4, height: 3)
        let aspect = rawSize.width / max(rawSize.height, 1)

        var width = maxWidth
        var height = width / aspect
        if height > maxHeight {
            height = maxHeight
            width = height * aspect
        }
        return CGSize(width: width, height: height)
    }

    @ViewBuilder private func lightboxCard(item: AttachmentItem, size: CGSize, opacity: Double, cornerRadius: CGFloat) -> some View {
        if item.isFile {
            // 文件卡：小图标 + 完整文件名 + 「点击下载」提示
            VStack(spacing: 16) {
                ChatPhoto.preview(FileIconStyle.iconName, maxPixelSize: 520)
                    .resizable()
                    .scaledToFit()
                    .frame(height: size.height * 0.6)
                VStack(spacing: 6) {
                    Text(item.name)
                        .font(AppFont.noto(14))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                    Text("点击下载")
                        .font(AppFont.arOne(11))
                        .foregroundStyle(.white.opacity(0.5))
                        .tracking(1)
                }
                .frame(maxWidth: size.width)
            }
            .frame(width: size.width, height: size.height)
            .opacity(opacity)
        } else if item.isVideo {
            ChatPhoto.preview(item.name, maxPixelSize: 900)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay { VideoPlayBadge().scaleEffect(1.1) }
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(.white.opacity(0.2), lineWidth: 1)
                )
                .opacity(opacity)
        } else {
            ChatPhoto.preview(item.name, maxPixelSize: 900)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(.white.opacity(0.2), lineWidth: 1)
                )
                .opacity(opacity)
        }
    }

    private func openVideo(_ item: AttachmentItem) {
        let url = ChatPhoto.attachmentURL(for: item)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        videoFile = VideoPlaybackFile(url: url)
    }

    private func fileURLForDownload(_ filename: String) -> URL {
        let sourceURL = ChatPhoto.attachmentURL(for: .file(filename))
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            return sourceURL
        }

        let placeholderURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: placeholderURL.path) {
            try? Data().write(to: placeholderURL)
        }
        return placeholderURL
    }

    // 点击文件卡 → macOS 弹保存窗；iOS 弹系统分享/保存面板。
    private func downloadFile(_ filename: String) {
        let sourceURL = fileURLForDownload(filename)

        #if canImport(AppKit)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.canCreateDirectories = true
        panel.title = "下载文件"
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: sourceURL, to: dest)
            } catch {
                try? Data().write(to: dest)
            }
        }
        #elseif canImport(UIKit)
        activityFile = ActivityFile(url: sourceURL)
        #endif
    }
}

#if canImport(AVKit)
private struct VideoPlaybackFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct VideoPlaybackView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            PlatformVideoPlayer(url: url)
                .ignoresSafeArea()

            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
            .padding(.trailing, 18)
        }
    }
}

#if canImport(AppKit)
private struct PlatformVideoPlayer: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.player = AVPlayer(url: url)
        view.player?.play()
        context.coordinator.url = url
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard context.coordinator.url != url else { return }
        view.player?.pause()
        view.player = AVPlayer(url: url)
        view.player?.play()
        context.coordinator.url = url
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        view.player = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var url: URL?
    }
}
#elseif canImport(UIKit)
private struct PlatformVideoPlayer: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.player = AVPlayer(url: url)
        controller.player?.play()
        context.coordinator.url = url
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        guard context.coordinator.url != url else { return }
        controller.player?.pause()
        controller.player = AVPlayer(url: url)
        controller.player?.play()
        context.coordinator.url = url
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        controller.player?.pause()
        controller.player = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var url: URL?
    }
}
#endif
#endif

#if canImport(UIKit)
private struct ActivityFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
