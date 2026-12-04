import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(PhotosUI)
import PhotosUI
#endif

struct InputBarView: View {
    @State private var inputText = ""
    @State private var isAttachmentMenuOpen = false
    @State private var attachmentUploads = AttachmentUploadController()
    @State private var trayEditing = false
    @State private var measuredInputBarWidth: CGFloat = 0
    @State private var frozenPreviewWidth: CGFloat?
    @State private var textInputFocused = false
    #if canImport(UIKit)
    @State private var showPhotoPicker = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var photoItemsByUploadID: [UUID: PhotosPickerItem] = [:]
    @State private var showFileImporter = false
    @State private var showCameraPicker = false
    #endif
    var morphNS: Namespace.ID    // 首页发送过渡：聊天输入栏作为 matchedGeometry 的落点
    var morphActive = false      // 仅过渡时与首页输入框配对变形，否则独立 id 不配对
    var onSubmit: (String, [ComposerAttachment]) -> Void = { _, _ in }
    var isSending = false
    var onStopGenerating: () -> Void = {}
    var editingText: String? = nil          // 非 nil：进入编辑模式，预填这条原文
    var editingAttachments: [URL] = []       // 编辑模式：把这条消息的附件预填进发送预览 strip
    var editingAttachmentIDsByURL: [URL: String] = [:]
    var onCancelEdit: () -> Void = {}        // 退出编辑（✕ 或发送完成）
    var droppedURLs: [URL] = []              // 外部拖拽投放进来的文件，注入发送预览 strip
    var onConsumeDrops: () -> Void = {}      // 投放处理完通知上层清空（好让下次投放再触发）
    var onInputModeChange: (Bool) -> Void = { _ in }
    /// roleplay 窗口专用：非 nil 时发送键左边出现「剧透字条」开关，开着时上方出现一条 SPOILER 玻璃条。
    var spoiler: Binding<RoleplaySpoilerDraft>? = nil
    /// roleplay 窗口专用（手机聊天页）：非 nil 时输入栏上方浮出叙述者模式键 / 面板。桌面永远不传。
    var narrator: NarratorController? = nil
    /// 当前叙述还在生成：发送键变灰失效，回车也不发。
    var sendLocked = false
    @FocusState private var spoilerFocused: Bool

    // 编辑 tag 的 square-pen 图标（和气泡操作栏 / 改名笔同一条 path）
    private static let editIconPath = "M12 3h-7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7m-2.625-9.375a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-0.853 0.505l-2.873 0.84a0.5 0.5 0 0 1-0.62-0.62l0.84-2.873a2 2 0 0 1 0.506-0.852z"

    var body: some View {
        // 手机端：输入栏更矮、元素垂直居中、输入区左右更宽（贴合 390 竖屏）；桌面保持原值。
        #if os(iOS)
        // .bottom：和桌面一致——多行时按钮贴在输入栏底部不动、输入框往上长
        let barAlignment: VerticalAlignment = .bottom
        let barSpacing: CGFloat = 8
        // 胶囊形：上下左右同为 4，两头的附件键 / 发送键和胶囊两端同心
        let hPad: CGFloat = 4
        let vPad: CGFloat = 4
        let tfMinHeight: CGFloat = 42
        let tfLeading: CGFloat = 0   // 附件键占位变宽 6（36→42），这里减 6，文字位置不变
        let tfTrailing: CGFloat = 8
        let barCorner: CGFloat = (tfMinHeight + vPad * 2) / 2   // 两头半圆
        let barTint: Double = 0.16   // 比顶栏原值 0.05 更白一点
        let sendNudge: CGFloat = 4   // 发送键离右端多留一点
        #else
        let barAlignment: VerticalAlignment = .bottom
        let barSpacing: CGFloat = 12
        let hPad: CGFloat = 16
        let vPad: CGFloat = 12
        let tfMinHeight: CGFloat = 42
        let tfLeading: CGFloat = 14
        let tfTrailing: CGFloat = 28
        let barCorner: CGFloat = 24
        let barTint: Double = 0.05
        let sendNudge: CGFloat = 0
        #endif
        #if os(iOS)
        let isPhone = true
        #else
        let isPhone = false
        #endif
        return VStack(alignment: .leading, spacing: 8) {
            // 选好的待发附件（图片/文件）浮在输入栏上方，共用同一个预览栏
            if !attachmentUploads.items.isEmpty {
                ImagePreviewStrip(
                    items: attachmentUploads.items,
                    editing: $trayEditing,
                    growth: .up,
                    onDelete: removeAttachment,
                    onRetry: retryAttachment,
                    onAdd: addMoreLikeLast
                )
                    .frame(width: previewStripWidth, alignment: .leading)
                    // 柔和出现：淡入 + 从下方轻轻滑上来，不突兀
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if editingText == nil, let spoiler, spoiler.wrappedValue.isOn {
                SpoilerStrip(text: spoiler.text, focus: $spoilerFocused)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            VStack(alignment: .leading, spacing: editingText != nil ? 10 : 0) {
                // 编辑模式：顶部「编辑」tag 栏（square-pen icon + 编辑 + ✕）
                if editingText != nil {
                    HStack(spacing: 8) {
                        SVGPath(d: Self.editIconPath)
                            .stroke(Theme.headerModel, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                            .frame(width: 16, height: 16)
                        Text("编辑")
                            .font(AppFont.noto(14, weight: .semibold))
                            .foregroundStyle(Theme.headerName)
                        Spacer(minLength: 0)
                        Button(action: cancelEditing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.headerName)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.opacity)

                    // tag 与正文之间：两端渐隐的细线分隔
                    Rectangle()
                        .fill(LinearGradient(
                            colors: [.clear, Palette.gray343B43.opacity(0.14), .clear],
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .frame(height: 1)
                        .transition(.opacity)
                }

                HStack(alignment: barAlignment, spacing: barSpacing) {
                    // Attach
                    AttachmentMenuButton(
                        isOpen: $isAttachmentMenuOpen,
                        onPickImages: pickImages,
                        onPickCamera: pickCamera,
                        onPickFiles: pickFiles,
                        isDisabled: attachmentUploads.count >= AttachmentLimits.maxFiles,
                        onDisabledTap: { AttachmentLimits.showFullAlert() },
                        bareIcon: isPhone,
                        side: isPhone ? tfMinHeight : 36,              // 中心落在胶囊左端半圆圆心（vPad + 半个输入框高）
                        blobDiameter: isPhone ? tfMinHeight + vPad * 2 : 50   // 玻璃球 = 胶囊高度，和半圆重合
                    )
                    .zIndex(10)
                    #if os(iOS)
                    // 撑到与发送键同高再居中：单行时附件键回到中线，多行时随 .bottom 一起贴底
                    .frame(height: tfMinHeight, alignment: .center)
                    #endif

                    GrowingTextInput(
                        text: $inputText,
                        placeholder: "和我说话，[user name]……",
                        minHeight: tfMinHeight,
                        maxLines: 10,
                        leadingInset: tfLeading,
                        trailingInset: tfTrailing,
                        onFocusChange: { textInputFocused = $0 },
                        onSubmit: submitIfNeeded
                    )

                    // 剧透字条开关：只有字形，贴在发送键左边（不与发送键的命中区重叠，发送键的键盘豁免区原样）
                    if editingText == nil, let spoiler {
                        SpoilerToggleButton(isOn: spoiler.isOn) { on in
                            if on {
                                DispatchQueue.main.async { spoilerFocused = true }
                            } else {
                                spoilerFocused = false
                            }
                        }
                        #if os(iOS)
                        .frame(height: tfMinHeight, alignment: .center)
                        #endif
                    }

                    // Send
                    SendButton(
                        onSend: submitIfNeeded,
                        onCancel: onStopGenerating,
                        isLoading: isSending,
                        isDisabled: !attachmentUploads.canSubmit(message: inputText) || sendLocked
                    )
                    .padding(.trailing, sendNudge)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .frostedGlass(cornerRadius: barCorner, tintOpacity: barTint, blurOpacity: 0.85, borderOpacity: 0.35, shadowRadius: 10, shadowOpacity: 0.05)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { recordInputBarWidth(proxy.size.width) }
                        .onChange(of: proxy.size.width) { _, width in
                            recordInputBarWidth(width)
                        }
                }
            }
            .matchedGeometryEffect(id: morphActive ? "composer" : "inputBarSolo", in: morphNS)
        }
        // 叙述者模式键：38pt，右侧与发送键同轴（发送键中心距输入栏右缘 12 + 21 = 33pt），在输入栏（以及它上面的
        // 附件 / 剧透条）上方 8pt。浮在消息之上，不占布局。面板打开时由面板顶替它（和稿子一致）。
        // 锚点是一条贴在顶边的 0 高度占位，内容在它里面底对齐、向上溢出：位置确定，不依赖 alignmentGuide 的传递。
        .overlay(alignment: .top) {
            if let narrator, narrator.isAvailable {
                Color.clear
                    .frame(height: 0)
                    .overlay(alignment: .bottomTrailing) {
                        if narrator.panelOpen {
                            NarratorPanel(controller: narrator)
                                .fixedSize(horizontal: false, vertical: true)   // the 0 pt anchor proposes no height: take the ideal one
                                .padding(.bottom, 8)
                                .transition(NarratorPanelMotion.panelTransition)
                        } else {
                            NarratorModeButton(mode: narrator.mode) {
                                withAnimation(NarratorPanelMotion.toggle) { narrator.togglePanel() }
                            }
                            .padding(.trailing, hPad + sendNudge + 21 - 19)   // 和发送键同轴（发送键半径 21，叙述者键半径 19）
                            .padding(.bottom, 8)
                            .transition(NarratorPanelMotion.buttonTransition)
                        }
                    }
            }
        }
        .onChange(of: attachmentUploads.items) { _, items in
            if items.isEmpty {
                trayEditing = false
                frozenPreviewWidth = nil
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            injectAttachmentUploadPreviewIfRequested()
        }
        #endif
        .onChange(of: isInputModeActive, initial: true) { _, active in
            onInputModeChange(active)
            // 去输入框打字 = 离开面板（面板自己的方向输入框不算输入模式）
            if active, let narrator, narrator.panelOpen {
                withAnimation(NarratorPanelMotion.toggle) { narrator.closePanel() }
            }
        }
        .onChange(of: editingSeed, initial: true) { oldValue, newValue in
            // 进入编辑：把这条原文预填进输入框 + 附件预填进发送预览 strip（initial:true 保证重建后首次也执行）
            if let text = newValue.text {
                inputText = text
                let currentURLs = attachmentUploads.items.compactMap(\.sourceURL)
                guard oldValue != newValue || currentURLs != newValue.urls else { return }
                withAnimation(.easeOut(duration: 0.26)) {
                    attachmentUploads.replace(
                        urls: newValue.urls,
                        existingIDsByURL: newValue.serverIDsByURL
                    )
                }
            } else if oldValue.text != nil {
                inputText = ""
                attachmentUploads.reset()
            }
        }
        .onChange(of: droppedURLs) { _, urls in
            // 外部拖拽投放：拿到文件 URL → 进预览栏 → 通知上层清空
            guard !urls.isEmpty else { return }
            handleDroppedURLs(urls)
            onConsumeDrops()
        }
        #if canImport(UIKit)
        // 手机：图片走 PhotosPicker、文件走 fileImporter（替代桌面 NSOpenPanel），选中进发送预览栏
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $photoSelection,
            maxSelectionCount: max(1, AttachmentLimits.remainingSlots(currentCount: attachmentUploads.count)),
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            reserveAndLoadPickedPhotos(items)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handlePickedFiles(result)
        }
        .fullScreenCover(isPresented: $showCameraPicker) {
            CameraCapturePicker(isPresented: $showCameraPicker) { url in
                handleCameraCapture(url)
            }
        }
        #endif
    }

    // 续加卡：跟随最新一个附件的类型——最新是图片/视频就唤相册，是文件就唤文件选择器
    private func addMoreLikeLast() {
        if let last = attachmentUploads.items.last?.sourceURL,
           AttachmentPicking.isMediaURL(last) {
            pickImages()
        } else {
            pickFiles()
        }
    }

    // 真实文件选择器；选中的加进待发栏，不发到聊天里。
    private func pickImages() {
        #if canImport(UIKit)
        guard AttachmentLimits.remainingSlots(currentCount: attachmentUploads.count) > 0 else { return }
        showPhotoPicker = true
        #else
        runPicker(imagesOnly: true)
        #endif
    }
    private func pickCamera() {
        #if canImport(UIKit)
        guard AttachmentLimits.remainingSlots(currentCount: attachmentUploads.count) > 0 else { return }
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            showCameraPicker = true
        } else {
            showPhotoPicker = true
        }
        #else
        pickImages()
        #endif
    }
    private func pickFiles() {
        #if canImport(UIKit)
        guard AttachmentLimits.remainingSlots(currentCount: attachmentUploads.count) > 0 else { return }
        showFileImporter = true
        #else
        runPicker(imagesOnly: false)
        #endif
    }

    private func submitIfNeeded() -> Bool {
        guard !isSending, !sendLocked else { return false }
        let message = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !attachmentUploads.items.isEmpty else { return false }
        guard let outgoing = attachmentUploads.readyAttachments else { return false }
        inputText = ""
        let wasEditing = editingText != nil
        onSubmit(message, outgoing)
        withAnimation(.easeOut(duration: 0.2)) { attachmentUploads.reset() }
        if wasEditing { onCancelEdit() }
        return true
    }

    private func runPicker(imagesOnly: Bool) {
        #if canImport(AppKit)
        guard let result = AttachmentPicking.runOpenPanel(
            mediaOnly: imagesOnly,
            currentCount: attachmentUploads.count,
            onNoSlots: {
                isAttachmentMenuOpen = false
            }
        ) else {
            return
        }

        if attachmentUploads.items.isEmpty {
            freezePreviewWidth()
        }
        withAnimation(.easeOut(duration: 0.2)) { attachmentUploads.add(urls: result.urls) }
        AttachmentLimits.showTrimmedAlertIfNeeded(selectedCount: result.selectedCount, acceptedCount: result.acceptedCount)
        #endif
    }

    private var previewStripWidth: CGFloat {
        max(frozenPreviewWidth ?? measuredInputBarWidth, 1)
    }

    private var isInputModeActive: Bool {
        textInputFocused || spoilerFocused || !inputText.isEmpty || isAttachmentMenuOpen || !attachmentUploads.items.isEmpty || editingText != nil
    }

    private func recordInputBarWidth(_ width: CGFloat) {
        guard width > 0 else { return }
        if attachmentUploads.items.isEmpty {
            measuredInputBarWidth = width
        } else if frozenPreviewWidth == nil {
            frozenPreviewWidth = width
        }
    }

    private func freezePreviewWidth() {
        guard frozenPreviewWidth == nil else { return }
        frozenPreviewWidth = measuredInputBarWidth > 0 ? measuredInputBarWidth : 640
    }

    #if canImport(UIKit)
    // PhotosPicker 先占预览卡，再读取系统资源；因此 iCloud 下载、图片处理和上传全程都有可见状态。
    @MainActor
    private func reserveAndLoadPickedPhotos(_ items: [PhotosPickerItem]) {
        let ids = attachmentUploads.reserveImports(count: items.count)
        photoSelection = []
        guard !ids.isEmpty else { return }
        if attachmentUploads.count == ids.count { freezePreviewWidth() }
        for (id, item) in zip(ids, items) {
            photoItemsByUploadID[id] = item
            Task { await loadPickedPhoto(item, uploadID: id) }
        }
    }

    @MainActor
    private func loadPickedPhoto(_ item: PhotosPickerItem, uploadID: UUID) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw AttachmentUploadPreparationError.unreadableFile
            }
            let ext = mediaFilenameExtension(for: item)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("att-\(UUID().uuidString).\(ext)")
            try data.write(to: url, options: .atomic)
            if attachmentUploads.resolveImport(id: uploadID, sourceURL: url) {
                photoItemsByUploadID[uploadID] = nil
            } else {
                photoItemsByUploadID[uploadID] = nil
                try? FileManager.default.removeItem(at: url)
            }
        } catch {
            attachmentUploads.failImport(id: uploadID, error: error)
        }
    }

    #if canImport(PhotosUI)
    private func mediaFilenameExtension(for item: PhotosPickerItem) -> String {
        if let videoType = item.supportedContentTypes.first(where: { $0.conforms(to: .movie) }) {
            return videoType.preferredFilenameExtension ?? "mov"
        }
        if let imageType = item.supportedContentTypes.first(where: { $0.conforms(to: .image) }) {
            return imageType.preferredFilenameExtension ?? "jpg"
        }
        return "jpg"
    }
    #endif

    // fileImporter 选中的文件：拷进临时目录（脱离 security scope），URL 进预览栏
    private func handlePickedFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let picked = AttachmentPicking.importedAcceptedURLs(from: urls, currentCount: attachmentUploads.count)
        guard !picked.isEmpty else { return }
        if attachmentUploads.items.isEmpty { freezePreviewWidth() }
        withAnimation(.easeOut(duration: 0.2)) { attachmentUploads.add(urls: picked) }
    }

    private func handleCameraCapture(_ url: URL) {
        let picked = AttachmentLimits.acceptedURLs(from: [url], currentCount: attachmentUploads.count)
        guard !picked.isEmpty else { return }
        if attachmentUploads.items.isEmpty { freezePreviewWidth() }
        withAnimation(.easeOut(duration: 0.2)) { attachmentUploads.add(urls: picked) }
    }
    #endif

    // 拖拽投放的文件 URL：拷临时目录（脱离 security scope）→ 过滤 → 进预览栏。双端通用。
    private func handleDroppedURLs(_ urls: [URL]) {
        let picked = AttachmentPicking.importedAcceptedURLs(from: urls, currentCount: attachmentUploads.count)
        guard !picked.isEmpty else { return }
        if attachmentUploads.items.isEmpty { freezePreviewWidth() }
        withAnimation(.easeOut(duration: 0.2)) { attachmentUploads.add(urls: picked) }
    }

    private var editingSeed: InputBarEditingSeed {
        InputBarEditingSeed(
            text: editingText,
            urls: editingAttachments,
            serverIDsByURL: editingAttachmentIDsByURL
        )
    }

    private func cancelEditing() {
        inputText = ""
        attachmentUploads.reset()
        onCancelEdit()
    }

    private func removeAttachment(_ id: UUID) {
        #if canImport(UIKit)
        photoItemsByUploadID[id] = nil
        #endif
        withAnimation(.easeOut(duration: 0.18)) {
            attachmentUploads.remove(id: id)
        }
    }

    private func retryAttachment(_ id: UUID) {
        if attachmentUploads.retry(id: id) { return }
        #if canImport(UIKit)
        if let item = photoItemsByUploadID[id] {
            attachmentUploads.beginImport(id: id)
            Task { await loadPickedPhoto(item, uploadID: id) }
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private func injectAttachmentUploadPreviewIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("--attachment-upload-preview"),
              attachmentUploads.items.isEmpty
        else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard attachmentUploads.items.isEmpty,
                  let previewURL = Bundle.module.url(forResource: "cat-pic1", withExtension: "jpg")
            else { return }
            freezePreviewWidth()
            inputText = "看看这张大图，爸比"
            attachmentUploads.injectUploadingPreview(sourceURL: previewURL)
        }
    }
    #endif
}

private struct InputBarEditingSeed: Equatable {
    let text: String?
    let urls: [URL]
    let serverIDsByURL: [URL: String]
}

#if canImport(UIKit)
private struct CameraCapturePicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onCapture: (URL) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = UIImagePickerController.availableMediaTypes(for: .camera)?
            .filter { $0 == UTType.image.identifier || $0 == UTType.movie.identifier }
            ?? [UTType.image.identifier]
        picker.videoQuality = .typeHigh
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onCapture: onCapture)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        @Binding private var isPresented: Bool
        private let onCapture: (URL) -> Void

        init(isPresented: Binding<Bool>, onCapture: @escaping (URL) -> Void) {
            _isPresented = isPresented
            self.onCapture = onCapture
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            defer { isPresented = false }

            if let mediaURL = info[.mediaURL] as? URL {
                let ext = mediaURL.pathExtension.isEmpty ? "mov" : mediaURL.pathExtension
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("att-\(UUID().uuidString).\(ext)")
                try? FileManager.default.removeItem(at: dest)
                do {
                    try FileManager.default.copyItem(at: mediaURL, to: dest)
                    onCapture(dest)
                } catch {
                    return
                }
                return
            }

            guard let image = info[.originalImage] as? UIImage,
                  let data = image.jpegData(compressionQuality: 0.92) else { return }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("att-\(UUID().uuidString).jpg")
            do {
                try data.write(to: dest)
                onCapture(dest)
            } catch {
                return
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            isPresented = false
        }
    }
}
#endif

enum AttachmentLimits {
    static let maxFiles = 9

    static func remainingSlots(currentCount: Int) -> Int {
        max(maxFiles - currentCount, 0)
    }

    static func acceptedURLs(from urls: [URL], currentCount: Int) -> [URL] {
        Array(urls.prefix(remainingSlots(currentCount: currentCount)))
    }

    @MainActor
    static func showFullAlert() {
        #if canImport(AppKit)
        let alert = NSAlert()
        alert.messageText = "最多只能添加 \(maxFiles) 个文件"
        alert.informativeText = "先删掉一个预览，再继续添加。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "知道了")
        alert.runModal()
        #endif
    }

    @MainActor
    static func showTrimmedAlertIfNeeded(selectedCount: Int, acceptedCount: Int) {
        guard selectedCount > acceptedCount else { return }
        #if canImport(AppKit)
        let alert = NSAlert()
        alert.messageText = "最多只能添加 \(maxFiles) 个文件"
        alert.informativeText = "这次选择了 \(selectedCount) 个，只加入前 \(acceptedCount) 个。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "知道了")
        alert.runModal()
        #endif
    }
}

// 输入栏上方/下方的待发图片预览栏：常态一排缩略图；长按进入编辑态（删除角标 + 续加卡）。
enum PreviewStripGrowthDirection {
    case up
    case down
}

struct ImagePreviewStrip: View {
    let items: [AttachmentUploadItem]
    @Binding var editing: Bool
    var growth: PreviewStripGrowthDirection = .down
    var onDelete: (UUID) -> Void
    var onRetry: (UUID) -> Void
    var onAdd: () -> Void

    var body: some View {
        AttachmentPreviewFlow(spacing: 8, rowSpacing: 8, growth: growth) {
            ForEach(items) { item in
                thumb(item)
            }
            if editing && items.count < AttachmentLimits.maxFiles {
                addCard
            }
        }
        .padding(.leading, 8)
        .padding(.top, 6)
        .padding(.trailing, 14)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 不能 .clipped()：删除角标探出缩略图右上角，裁剪会切掉角标并连带裁掉它的点击命中区
        .animation(.easeOut(duration: 0.18), value: items)
        .animation(.easeOut(duration: 0.18), value: editing)
    }

    private func thumb(_ item: AttachmentUploadItem) -> some View {
        PreviewThumb(
            item: item,
            editing: $editing,
            onDelete: { onDelete(item.id) },
            onRetry: { onRetry(item.id) }
        )
    }

    // 续加卡：磨砂玻璃 + 偏白的奶白纱
    private var addCard: some View {
        Button(action: onAdd) {
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.5)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.8), lineWidth: 1))
                .overlay(
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(Theme.addCardPlusIcon)
                )
                .frame(width: 54, height: 66)
                .shadow(color: Theme.attachCardShadow.opacity(0.12), radius: 7, y: 4)
        }
        .buttonStyle(SubtleScaleButtonStyle())
        .transition(.scale.combined(with: .opacity))
    }
}

private struct AttachmentPreviewFlow: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 8
    var growth: PreviewStripGrowthDirection = .down

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(proposal.width ?? intrinsicWidth(for: subviews), 1)
        let placements = placements(for: subviews, in: width)
        let height = placements.map { $0.frame.maxY }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rawPlacements = placements(for: subviews, in: bounds.width)
        let height = rawPlacements.map { $0.frame.maxY }.max() ?? 0

        for placement in rawPlacements {
            let y = growth == .up
                ? height - placement.frame.maxY
                : placement.frame.minY
            subviews[placement.index].place(
                at: CGPoint(x: bounds.minX + placement.frame.minX, y: bounds.minY + y),
                proposal: ProposedViewSize(placement.frame.size)
            )
        }
    }

    private func intrinsicWidth(for subviews: Subviews) -> CGFloat {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        return widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
    }

    private func placements(for subviews: Subviews, in width: CGFloat) -> [Placement] {
        var result: [Placement] = []
        var cursor = CGPoint.zero
        var rowHeight: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if cursor.x > 0, cursor.x + size.width > width {
                cursor.x = 0
                cursor.y += rowHeight + rowSpacing
                rowHeight = 0
            }

            result.append(Placement(index: index, frame: CGRect(origin: cursor, size: size)))
            cursor.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        return result
    }

    private struct Placement {
        let index: Int
        let frame: CGRect
    }
}

// 单张待发缩略图：高固定 66、宽随原图比例（限最小/最大宽，超出截断）；
// 点击弹一下、长按进入编辑并抖一下。
private struct PreviewThumb: View {
    let item: AttachmentUploadItem
    @Binding var editing: Bool
    var onDelete: () -> Void
    var onRetry: () -> Void
    @State private var popTrigger = 0
    @State private var shakeTrigger = 0

    private var isImage: Bool {
        guard let url = item.sourceURL else { return false }
        if let type = UTType(filenameExtension: url.pathExtension) {
            return type.conforms(to: .image)
        }
        return false
    }

    private var isVideo: Bool {
        item.sourceURL.map(ChatPhoto.isVideoURL) ?? false
    }

    private var thumbWidth: CGFloat {
        let minW: CGFloat = 46, maxW: CGFloat = 104, h: CGFloat = 66
        guard let url = item.sourceURL,
              let dim = ChatPhoto.dimensions(url: url),
              dim.height > 0
        else { return 88 }
        return min(max(h * (dim.width / dim.height), minW), maxW)
    }

    // 图片/视频：缩略图按比例；文件：猫耳图标 + 文件名（中间省略保留尾标），整体高 66
    @ViewBuilder private var content: some View {
        if isImage || isVideo {
            ChatPhoto.preview(url: item.sourceURL!, maxPixelSize: 320)
                .resizable()
                .scaledToFill()
                .frame(width: thumbWidth, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                // 命中区钉成裁剪后的缩略图本身：scaledToFill 会让原图溢出框，clipShape 只裁视觉、不裁命中区
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.55), lineWidth: 1))
                .overlay { if isVideo { VideoPlayBadge().scaleEffect(0.62) } }
                .shadow(color: Theme.attachCardShadow.opacity(editing ? 0.25 : 0), radius: 8, y: 5)
        } else if item.sourceURL != nil {
            VStack(spacing: 2) {
                ChatPhoto.preview("file-icon.png", maxPixelSize: 160)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 54)
                Text(item.displayName)
                    .font(AppFont.notoLight(9))
                    .foregroundStyle(Theme.attachFileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .frame(width: 54)
            }
            .frame(width: 54, height: 66, alignment: .top)
            .shadow(color: Theme.attachCardShadow.opacity(editing ? 0.18 : 0), radius: 8, y: 5)
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.36)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.55), lineWidth: 1))
                .frame(width: 54, height: 66)
        }
    }

    var body: some View {
        content
            .overlay {
                uploadStatusOverlay
            }
            .overlay(alignment: .topTrailing) {
                if editing {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Theme.attachDeleteBadge))
                        .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
                        .contentShape(Circle())
                        // 高优先级：压过缩略图自身的 onTapGesture / onLongPressGesture，点角标必定删除
                        .highPriorityGesture(TapGesture().onEnded { onDelete() })
                        .offset(x: 7, y: -7)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .keyframeAnimator(initialValue: 1.0, trigger: popTrigger) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(1.13, duration: 0.12, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.32, spring: .bouncy)
                }
            }
            .keyframeAnimator(initialValue: 0.0, trigger: shakeTrigger) { view, angle in
                view.rotationEffect(.degrees(angle))
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(-6, duration: 0.06)
                    CubicKeyframe(6, duration: 0.06)
                    CubicKeyframe(-4, duration: 0.05)
                    CubicKeyframe(3, duration: 0.05)
                    CubicKeyframe(0, duration: 0.05)
                }
            }
            .onTapGesture {
                popTrigger += 1
                if editing {
                    withAnimation(.easeOut(duration: 0.18)) { editing = false }
                }
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                if !editing {
                    withAnimation(.easeOut(duration: 0.18)) { editing = true }
                }
            }
            .onChange(of: editing) { _, isEditing in
                if isEditing { shakeTrigger += 1 }
            }
    }

    @ViewBuilder
    private var uploadStatusOverlay: some View {
        switch item.phase {
        case .importing, .preparing:
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.black.opacity(0.24))
                AttachmentUploadProgressDisc(progress: nil)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("附件正在准备")
        case .uploading(let progress):
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.black.opacity(0.24))
                AttachmentUploadProgressDisc(progress: progress)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("附件正在上传")
            .accessibilityValue("\(Int((progress * 100).rounded()))%")
        case .failed(let message):
            Button(action: onRetry) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.black.opacity(0.48))
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                        Text("重试")
                            .font(AppFont.noto(9, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(message)
        case .uploaded:
            EmptyView()
        }
    }
}

private struct AttachmentUploadProgressDisc: View {
    let progress: Double?

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = min(rect.width, rect.height) / 2

            // One solid gray base disc. There is deliberately no stroked circle here.
            context.fill(
                Path(ellipseIn: rect),
                with: .color(Color.gray.opacity(0.82))
            )

            guard let progress else { return }
            let uploaded = min(max(progress, 0), 1)
            guard uploaded > 0 else { return }

            let uploadedSector: Path
            if uploaded >= 1 {
                uploadedSector = Path(ellipseIn: rect)
            } else {
                var path = Path()
                path.move(to: center)
                path.addLine(to: CGPoint(x: center.x, y: center.y - radius))
                path.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(-90),
                    endAngle: .degrees(-90 + 360 * uploaded),
                    clockwise: false
                )
                path.closeSubpath()
                uploadedSector = path
            }

            // White filled area is the portion already uploaded.
            context.fill(uploadedSector, with: .color(.white.opacity(0.96)))
        }
        .frame(width: 24, height: 24)
        .animation(.linear(duration: 0.12), value: progress)
    }
}

// 非常轻微的按压缩放反馈（续加卡用）
private struct SubtleScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
