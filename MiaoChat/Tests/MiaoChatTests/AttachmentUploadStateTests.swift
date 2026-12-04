import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MiaoChat

final class AttachmentUploadStateTests: XCTestCase {
    func testComposerNeedsTextOrAReadyAttachmentBeforeSendEnables() throws {
        var state = AttachmentUploadState()

        XCTAssertFalse(state.canSubmit(message: ""))
        XCTAssertFalse(state.canSubmit(message: "   \n"))
        XCTAssertTrue(state.canSubmit(message: "hello"))

        let itemID = try XCTUnwrap(
            state.append(urls: [URL(fileURLWithPath: "/tmp/pure-image.png")]).first
        )
        XCTAssertFalse(state.canSubmit(message: "hello"))
        let attempt = try XCTUnwrap(state.beginAttempt(id: itemID))
        state.markUploaded(attempt, serverID: "att_pure_image")

        XCTAssertTrue(state.canSubmit(message: ""))
    }

    func testSendGatingRequiresEveryCurrentAttachmentToHaveServerID() throws {
        let firstURL = URL(fileURLWithPath: "/tmp/first.png")
        let secondURL = URL(fileURLWithPath: "/tmp/second.png")
        var state = AttachmentUploadState()
        let ids = state.append(urls: [firstURL, secondURL])

        XCTAssertEqual(ids.count, 2)
        XCTAssertFalse(state.canSubmit)
        XCTAssertNil(state.readyAttachments)

        let firstAttempt = try XCTUnwrap(state.beginAttempt(id: ids[0]))
        state.markUploading(firstAttempt)
        state.markUploaded(firstAttempt, serverID: "att_first")
        XCTAssertFalse(state.canSubmit)

        let secondAttempt = try XCTUnwrap(state.beginAttempt(id: ids[1]))
        state.markUploaded(secondAttempt, serverID: "att_second")
        XCTAssertTrue(state.canSubmit)
        XCTAssertEqual(state.readyAttachments?.map(\.serverID), ["att_first", "att_second"])
    }

    func testFailureKeepsPreviewAndBlocksTextOnlyFallbackUntilRetrySucceeds() throws {
        let sourceURL = URL(fileURLWithPath: "/tmp/failure.png")
        var state = AttachmentUploadState()
        let itemID = try XCTUnwrap(state.append(urls: [sourceURL]).first)
        let firstAttempt = try XCTUnwrap(state.beginAttempt(id: itemID))

        state.markFailed(firstAttempt, message: "上传失败，点按重试")

        XCTAssertEqual(state.items.count, 1)
        XCTAssertTrue(state.hasFailures)
        XCTAssertFalse(state.canSubmit)
        XCTAssertNil(state.readyAttachments)

        let retryAttempt = try XCTUnwrap(state.beginAttempt(id: itemID))
        state.markUploaded(retryAttempt, serverID: "att_retry")
        XCTAssertTrue(state.canSubmit)
        XCTAssertEqual(state.readyAttachments?.first?.serverID, "att_retry")
    }

    func testStaleCompletionCannotReplaceNewerRetryState() throws {
        var state = AttachmentUploadState()
        let itemID = try XCTUnwrap(
            state.append(urls: [URL(fileURLWithPath: "/tmp/retry.png")]).first
        )
        let firstAttempt = try XCTUnwrap(state.beginAttempt(id: itemID))
        let retryAttempt = try XCTUnwrap(state.beginAttempt(id: itemID))

        state.markUploaded(firstAttempt, serverID: "att_stale")
        XCTAssertNil(state.items.first?.phase.serverID)

        state.markUploaded(retryAttempt, serverID: "att_current")
        XCTAssertEqual(state.items.first?.phase.serverID, "att_current")
    }

    func testUploadProgressIsBoundedMonotonicAndDoesNotUnlockSendBeforeServerID() throws {
        var state = AttachmentUploadState()
        let itemID = try XCTUnwrap(
            state.append(urls: [URL(fileURLWithPath: "/tmp/progress.png")]).first
        )
        let attempt = try XCTUnwrap(state.beginAttempt(id: itemID))
        state.markUploading(attempt)

        state.markUploadProgress(attempt, progress: 0.42)
        XCTAssertEqual(try XCTUnwrap(state.items.first?.phase.uploadProgress), 0.42, accuracy: 0.0001)
        state.markUploadProgress(attempt, progress: 0.18)
        XCTAssertEqual(try XCTUnwrap(state.items.first?.phase.uploadProgress), 0.42, accuracy: 0.0001)
        state.markUploadProgress(attempt, progress: 4)
        XCTAssertEqual(try XCTUnwrap(state.items.first?.phase.uploadProgress), 1, accuracy: 0.0001)
        XCTAssertFalse(state.canSubmit)
        XCTAssertNil(state.readyAttachments)

        state.markUploaded(attempt, serverID: "att_confirmed")
        XCTAssertTrue(state.canSubmit)
    }

    func testStaleUploadProgressCannotCrossIntoRetryAttempt() throws {
        var state = AttachmentUploadState()
        let itemID = try XCTUnwrap(
            state.append(urls: [URL(fileURLWithPath: "/tmp/progress-retry.png")]).first
        )
        let firstAttempt = try XCTUnwrap(state.beginAttempt(id: itemID))
        state.markUploading(firstAttempt)
        let retryAttempt = try XCTUnwrap(state.beginAttempt(id: itemID))
        state.markUploading(retryAttempt)

        state.markUploadProgress(firstAttempt, progress: 0.95)
        XCTAssertEqual(try XCTUnwrap(state.items.first?.phase.uploadProgress), 0, accuracy: 0.0001)
        state.markUploadProgress(retryAttempt, progress: 0.31)
        XCTAssertEqual(try XCTUnwrap(state.items.first?.phase.uploadProgress), 0.31, accuracy: 0.0001)
    }

    func testExistingEditAttachmentsReuseIDsWithoutAnotherUploadAttempt() {
        let originalURL = URL(fileURLWithPath: "/tmp/original.png")
        var state = AttachmentUploadState()
        let uploadIDs = state.append(
            urls: [originalURL],
            existingIDsByURL: [originalURL: "att_existing"]
        )

        XCTAssertTrue(uploadIDs.isEmpty)
        XCTAssertTrue(state.canSubmit)
        XCTAssertEqual(state.readyAttachments, [
            ComposerAttachment(localURL: originalURL, serverID: "att_existing")
        ])
    }

    func testNineFileLimitIncludesImportsThatAreStillLoading() {
        var state = AttachmentUploadState()
        let reserved = state.reserveImports(count: 8)
        let accepted = state.append(urls: [
            URL(fileURLWithPath: "/tmp/a.txt"),
            URL(fileURLWithPath: "/tmp/b.txt"),
        ])

        XCTAssertEqual(reserved.count, 8)
        XCTAssertEqual(accepted.count, 1)
        XCTAssertEqual(state.items.count, AttachmentLimits.maxFiles)
    }

    func testPreparationPolicyUsesHeadroomBelowGatewayLimit() {
        XCTAssertLessThan(
            AttachmentUploadPreparation.uploadTargetByteLimit,
            AttachmentUploadPreparation.gatewayImageByteLimit
        )
        XCTAssertFalse(AttachmentUploadPreparation.needsStillImagePreparation(
            fileSize: AttachmentUploadPreparation.uploadTargetByteLimit,
            isStillImage: true,
            requiresFormatNormalization: false
        ))
        XCTAssertTrue(AttachmentUploadPreparation.needsStillImagePreparation(
            fileSize: AttachmentUploadPreparation.uploadTargetByteLimit + 1,
            isStillImage: true,
            requiresFormatNormalization: false
        ))
        XCTAssertFalse(AttachmentUploadPreparation.needsStillImagePreparation(
            fileSize: AttachmentUploadPreparation.gatewayImageByteLimit + 1,
            isStillImage: false,
            requiresFormatNormalization: false
        ))
        XCTAssertEqual(
            AttachmentUploadPreparation.initialPreparedPixelDimension(originalMaxPixelSize: 20_000),
            AttachmentUploadPreparation.maxPreparedImagePixelDimension
        )
        XCTAssertEqual(
            AttachmentUploadPreparation.initialPreparedPixelDimension(originalMaxPixelSize: 2_048),
            2_048
        )
    }

    func testJPEGFlatteningUsesOpaqueWhiteBackgroundForTransparency() throws {
        let transparentImage = try makeCGImage(alpha: 0)
        let flattened = try XCTUnwrap(AttachmentUploadPreparation.flattenedForJPEG(transparentImage))
        let pixel = try XCTUnwrap(sampleCenterPixel(flattened))

        XCTAssertGreaterThanOrEqual(pixel[0], 250)
        XCTAssertGreaterThanOrEqual(pixel[1], 250)
        XCTAssertGreaterThanOrEqual(pixel[2], 250)
        XCTAssertEqual(pixel[3], 255)
    }

    func testOversizedStillImageIsPreparedAsBoundedJPEG() throws {
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparation-\(UUID().uuidString).png")
        try makePNG().write(to: sourceURL, options: .atomic)
        var oversized = try Data(contentsOf: sourceURL)
        oversized.append(Data(
            repeating: 0,
            count: AttachmentUploadPreparation.uploadTargetByteLimit + 1 - oversized.count
        ))
        try oversized.write(to: sourceURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let prepared = try AttachmentUploadPreparation.prepare(sourceURL)
        defer {
            if prepared.shouldDeleteAfterUpload {
                try? FileManager.default.removeItem(at: prepared.fileURL)
            }
        }

        XCTAssertTrue(prepared.shouldDeleteAfterUpload)
        XCTAssertEqual(prepared.fileURL.pathExtension.lowercased(), "jpg")
        let preparedSize = try XCTUnwrap(
            prepared.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        )
        XCTAssertLessThanOrEqual(preparedSize, AttachmentUploadPreparation.uploadTargetByteLimit)
        XCTAssertLessThan(preparedSize, AttachmentUploadPreparation.gatewayImageByteLimit)
        XCTAssertNotNil(CGImageSourceCreateWithURL(prepared.fileURL as CFURL, nil))
    }

    private func makePNG() throws -> Data {
        let image = try makeCGImage(alpha: 255)
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func makeCGImage(alpha: UInt8) throws -> CGImage {
        let width = 24
        let height = 24
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = alpha == 0 ? 0 : UInt8((x * 11) % 255)
                pixels[offset + 1] = alpha == 0 ? 0 : UInt8((y * 13) % 255)
                pixels[offset + 2] = alpha == 0 ? 0 : UInt8(((x + y) * 7) % 255)
                pixels[offset + 3] = alpha
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    private func sampleCenterPixel(_ image: CGImage) -> [UInt8]? {
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let drew = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return drew ? pixel : nil
    }
}
