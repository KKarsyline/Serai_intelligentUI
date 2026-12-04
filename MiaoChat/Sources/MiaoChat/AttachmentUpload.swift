import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

enum AttachmentUploadPhase: Equatable, Sendable {
    case importing
    case preparing
    case uploading(progress: Double)
    case uploaded(serverID: String)
    case failed(message: String)

    var isPending: Bool {
        switch self {
        case .importing, .preparing, .uploading:
            return true
        case .uploaded, .failed:
            return false
        }
    }

    var serverID: String? {
        guard case .uploaded(let serverID) = self else { return nil }
        return serverID
    }

    var failureMessage: String? {
        guard case .failed(let message) = self else { return nil }
        return message
    }

    var uploadProgress: Double? {
        guard case .uploading(let progress) = self else { return nil }
        return progress
    }
}

struct AttachmentUploadItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var sourceURL: URL?
    var displayName: String
    var phase: AttachmentUploadPhase
    var attempt: Int

    init(
        id: UUID = UUID(),
        sourceURL: URL?,
        displayName: String,
        phase: AttachmentUploadPhase,
        attempt: Int = 0
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.displayName = displayName
        self.phase = phase
        self.attempt = attempt
    }
}

struct AttachmentUploadAttempt: Equatable, Sendable {
    let itemID: UUID
    let number: Int
    let sourceURL: URL
}

struct AttachmentUploadState: Equatable, Sendable {
    private(set) var items: [AttachmentUploadItem] = []

    var canSubmit: Bool {
        items.allSatisfy { $0.phase.serverID != nil }
    }

    func canSubmit(message: String) -> Bool {
        guard canSubmit else { return false }
        let hasText = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasText || !items.isEmpty
    }

    var readyAttachments: [ComposerAttachment]? {
        guard canSubmit else { return nil }
        let ready: [ComposerAttachment] = items.compactMap { item in
            guard let localURL = item.sourceURL, let serverID = item.phase.serverID else { return nil }
            return ComposerAttachment(localURL: localURL, serverID: serverID)
        }
        return ready.count == items.count ? ready : nil
    }

    var hasFailures: Bool {
        items.contains { $0.phase.failureMessage != nil }
    }

    @discardableResult
    mutating func reserveImports(count: Int, displayName: String = "图片") -> [UUID] {
        guard count > 0 else { return [] }
        let acceptedCount = min(count, AttachmentLimits.remainingSlots(currentCount: items.count))
        let reserved = (0..<acceptedCount).map { _ in
            AttachmentUploadItem(sourceURL: nil, displayName: displayName, phase: .importing)
        }
        items.append(contentsOf: reserved)
        return reserved.map(\.id)
    }

    @discardableResult
    mutating func append(
        urls: [URL],
        existingIDsByURL: [URL: String] = [:]
    ) -> [UUID] {
        let accepted = AttachmentLimits.acceptedURLs(from: urls, currentCount: items.count)
        let added = accepted.map { url in
            AttachmentUploadItem(
                sourceURL: url,
                displayName: url.lastPathComponent,
                phase: existingIDsByURL[url].map(AttachmentUploadPhase.uploaded(serverID:)) ?? .preparing
            )
        }
        items.append(contentsOf: added)
        return added.compactMap { $0.phase.serverID == nil ? $0.id : nil }
    }

    @discardableResult
    mutating func resolveImport(id: UUID, sourceURL: URL) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        items[index].sourceURL = sourceURL
        items[index].displayName = sourceURL.lastPathComponent
        items[index].phase = .preparing
        return true
    }

    mutating func failImport(id: UUID, message: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].phase = .failed(message: message)
    }

    mutating func beginImport(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.sourceURL == nil }) else { return }
        items[index].phase = .importing
    }

    mutating func beginAttempt(id: UUID) -> AttachmentUploadAttempt? {
        guard let index = items.firstIndex(where: { $0.id == id }),
              let sourceURL = items[index].sourceURL
        else { return nil }
        items[index].attempt += 1
        items[index].phase = .preparing
        return AttachmentUploadAttempt(itemID: id, number: items[index].attempt, sourceURL: sourceURL)
    }

    mutating func markUploading(_ attempt: AttachmentUploadAttempt) {
        guard let index = matchingIndex(for: attempt) else { return }
        items[index].phase = .uploading(progress: 0)
    }

    mutating func markUploadProgress(_ attempt: AttachmentUploadAttempt, progress: Double) {
        guard let index = matchingIndex(for: attempt),
              case .uploading(let currentProgress) = items[index].phase
        else { return }
        let bounded = min(max(progress, 0), 1)
        guard bounded >= currentProgress else { return }
        items[index].phase = .uploading(progress: bounded)
    }

    mutating func markUploaded(_ attempt: AttachmentUploadAttempt, serverID: String) {
        guard let index = matchingIndex(for: attempt), !serverID.isEmpty else { return }
        items[index].phase = .uploaded(serverID: serverID)
    }

    mutating func markFailed(_ attempt: AttachmentUploadAttempt, message: String) {
        guard let index = matchingIndex(for: attempt) else { return }
        items[index].phase = .failed(message: message)
    }

    mutating func remove(id: UUID) {
        items.removeAll { $0.id == id }
    }

    mutating func removeAll() {
        items.removeAll()
    }

    mutating func injectUploadingPreview(sourceURL: URL) {
        guard items.isEmpty else { return }
        items = [AttachmentUploadItem(
            sourceURL: sourceURL,
            displayName: sourceURL.lastPathComponent,
            phase: .uploading(progress: 0.76),
            attempt: 1
        )]
    }

    func item(id: UUID) -> AttachmentUploadItem? {
        items.first { $0.id == id }
    }

    private func matchingIndex(for attempt: AttachmentUploadAttempt) -> Int? {
        items.firstIndex { $0.id == attempt.itemID && $0.attempt == attempt.number }
    }
}

struct PreparedAttachmentFile: Equatable, Sendable {
    let fileURL: URL
    let shouldDeleteAfterUpload: Bool
}

enum AttachmentUploadPreparationError: LocalizedError, Sendable {
    case unreadableFile
    case unreadableImage
    case couldNotFitImage

    var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "无法读取这个文件"
        case .unreadableImage:
            return "无法读取这张图片"
        case .couldNotFitImage:
            return "图片处理后仍然过大"
        }
    }
}

enum AttachmentUploadPreparation {
    static let gatewayImageByteLimit = 8 * 1_024 * 1_024
    static let uploadTargetByteLimit = gatewayImageByteLimit - 512 * 1_024
    static let maxPreparedImagePixelDimension = 4_096

    static func needsStillImagePreparation(
        fileSize: Int,
        isStillImage: Bool,
        requiresFormatNormalization: Bool
    ) -> Bool {
        isStillImage && (fileSize > uploadTargetByteLimit || requiresFormatNormalization)
    }

    static func initialPreparedPixelDimension(originalMaxPixelSize: Int) -> Int {
        min(max(originalMaxPixelSize, 1), maxPreparedImagePixelDimension)
    }

    static func prepare(_ sourceURL: URL) throws -> PreparedAttachmentFile {
        guard let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey]),
              let fileSize = values.fileSize
        else {
            throw AttachmentUploadPreparationError.unreadableFile
        }

        let type = values.contentType
            ?? UTType(filenameExtension: sourceURL.pathExtension)
        guard type?.conforms(to: .image) == true else {
            return PreparedAttachmentFile(fileURL: sourceURL, shouldDeleteAfterUpload: false)
        }

        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw AttachmentUploadPreparationError.unreadableImage
        }

        // Animated images keep their original representation. If the gateway rejects one,
        // the composer retains it in an explicit retry/error state.
        let isStillImage = CGImageSourceGetCount(imageSource) == 1
        let ext = sourceURL.pathExtension.lowercased()
        let requiresFormatNormalization = ext == "heic" || ext == "heif"
        guard needsStillImagePreparation(
            fileSize: fileSize,
            isStillImage: isStillImage,
            requiresFormatNormalization: requiresFormatNormalization
        ) else {
            return PreparedAttachmentFile(fileURL: sourceURL, shouldDeleteAfterUpload: false)
        }

        guard let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0,
              height > 0
        else {
            throw AttachmentUploadPreparationError.unreadableImage
        }

        let data = try boundedJPEG(
            from: imageSource,
            originalMaxPixelSize: max(width, height),
            targetBytes: uploadTargetByteLimit
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("att-prepared-\(UUID().uuidString).jpg")
        try data.write(to: destination, options: .atomic)
        return PreparedAttachmentFile(fileURL: destination, shouldDeleteAfterUpload: true)
    }

    private static func boundedJPEG(
        from source: CGImageSource,
        originalMaxPixelSize: Int,
        targetBytes: Int
    ) throws -> Data {
        let qualities: [Double] = [0.92, 0.84, 0.74, 0.64, 0.54, 0.44, 0.34]
        var maxPixelSize = initialPreparedPixelDimension(originalMaxPixelSize: originalMaxPixelSize)

        for _ in 0..<9 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let image = flattenedForJPEG(thumbnail)
            else {
                throw AttachmentUploadPreparationError.unreadableImage
            }

            var smallestAttemptSize = Int.max
            for quality in qualities {
                guard let encoded = encodeJPEG(image, quality: quality) else { continue }
                smallestAttemptSize = min(smallestAttemptSize, encoded.count)
                if encoded.count <= targetBytes {
                    return encoded
                }
            }

            guard maxPixelSize > 512, smallestAttemptSize < Int.max else { break }
            let ratio = sqrt(Double(targetBytes) / Double(smallestAttemptSize)) * 0.92
            let scale = min(max(ratio, 0.55), 0.88)
            maxPixelSize = max(512, Int(Double(maxPixelSize) * scale))
        }

        throw AttachmentUploadPreparationError.couldNotFitImage
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func flattenedForJPEG(_ image: CGImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

@MainActor
@Observable
final class AttachmentUploadController {
    private(set) var state = AttachmentUploadState()
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    var items: [AttachmentUploadItem] { state.items }
    var count: Int { state.items.count }
    var canSubmit: Bool { state.canSubmit }
    var readyAttachments: [ComposerAttachment]? { state.readyAttachments }

    func canSubmit(message: String) -> Bool {
        state.canSubmit(message: message)
    }

    @discardableResult
    func reserveImports(count: Int, displayName: String = "图片") -> [UUID] {
        state.reserveImports(count: count, displayName: displayName)
    }

    @discardableResult
    func resolveImport(id: UUID, sourceURL: URL) -> Bool {
        guard state.resolveImport(id: id, sourceURL: sourceURL) else { return false }
        startUpload(id: id)
        return true
    }

    func failImport(id: UUID, error: Error) {
        state.failImport(id: id, message: failureMessage(for: error, prefix: "读取失败"))
    }

    func beginImport(id: UUID) {
        state.beginImport(id: id)
    }

    func add(urls: [URL], existingIDsByURL: [URL: String] = [:]) {
        let uploadIDs = state.append(urls: urls, existingIDsByURL: existingIDsByURL)
        for id in uploadIDs {
            startUpload(id: id)
        }
    }

    func replace(urls: [URL], existingIDsByURL: [URL: String] = [:]) {
        cancelAll()
        state.removeAll()
        add(urls: urls, existingIDsByURL: existingIDsByURL)
    }

    func remove(id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        state.remove(id: id)
    }

    @discardableResult
    func retry(id: UUID) -> Bool {
        guard state.item(id: id)?.sourceURL != nil else { return false }
        startUpload(id: id)
        return true
    }

    func reset() {
        cancelAll()
        state.removeAll()
    }

    func injectUploadingPreview(sourceURL: URL) {
        state.injectUploadingPreview(sourceURL: sourceURL)
    }

    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
    }

    private func startUpload(id: UUID) {
        tasks[id]?.cancel()
        guard let attempt = state.beginAttempt(id: id) else { return }

        tasks[id] = Task { @MainActor [weak self] in
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try AttachmentUploadPreparation.prepare(attempt.sourceURL)
                }.value
                defer {
                    if prepared.shouldDeleteAfterUpload {
                        try? FileManager.default.removeItem(at: prepared.fileURL)
                    }
                }
                try Task.checkCancellation()
                self?.state.markUploading(attempt)
                let attachment = try await APIClient.uploadAttachment(
                    fileURL: prepared.fileURL,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.state.markUploadProgress(attempt, progress: progress)
                        }
                    }
                )
                try Task.checkCancellation()
                self?.state.markUploaded(attempt, serverID: attachment.id)
            } catch is CancellationError {
                // Removal, replacement, or a newer retry owns the visible state.
            } catch {
                self?.state.markFailed(
                    attempt,
                    message: self?.failureMessage(for: error, prefix: "上传失败")
                        ?? "上传失败，点按重试"
                )
            }

            if self?.state.item(id: id)?.attempt == attempt.number {
                self?.tasks[id] = nil
            }
        }
    }

    private func failureMessage(for error: Error, prefix: String) -> String {
        let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "\(prefix)，点按重试"
        }
        return "\(prefix)：\(trimmed)；点按重试"
    }
}
