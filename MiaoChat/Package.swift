// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "IntelligentUI",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "IntelligentUI", targets: ["IntelligentUI"]),
        .executable(name: "IntelligentUIDemo", targets: ["IntelligentUIDemo"])
    ],
    dependencies: [
        .package(url: "https://github.com/swhitty/SwiftDraw.git", exact: "0.30.0"),
        .package(url: "https://github.com/a2ui-project/a2ui.git", revision: "36725eee042da90c526f469f94246f96e16fdc35")
    ],
    targets: [
        .target(
            name: "CQuickJS",
            path: "Vendor/CardScript/Sources/CQuickJS",
            exclude: ["LICENSE"],
            publicHeadersPath: "include",
            cSettings: [.define("CONFIG_VERSION", to: "\"2026-06-04\"")]
        ),
        .target(
            name: "IntelligentUI",
            dependencies: [
                "CQuickJS",
                .product(name: "SwiftDraw", package: "SwiftDraw"),
                .product(name: "A2UISwiftUI", package: "a2ui"),
                .product(name: "BasicCatalogSwiftUI", package: "a2ui"),
                .product(name: "A2UISwiftCore", package: "a2ui"),
                .product(name: "BasicCatalog", package: "a2ui")
            ],
            path: "Sources/MiaoChat",
            exclude: [
                "APIConfig.swift",
                "AppFont.swift",
                "AssistantTextPacer.swift",
                "AttachmentMenu.swift",
                "AttachmentPicking.swift",
                "AttachmentUpload.swift",
                "BackgroundWorkStore.swift",
                "Bubbles.swift",
                "ChatInlineHistory.swift",
                "ChatLayoutTimelineView.swift",
                "ChatParentRule.swift",
                "FontRegistrar.swift",
                "ImageKit.swift",
                "ImageMessages.swift",
                "InlineCardGallery.swift",
                "InlineCardPage.swift",
                "InlineCardPaintQueue.swift",
                "InlineCardStreamInbox.swift",
                "InputBar.swift",
                "MediaSaving.swift",
                "MessageActions.swift",
                "MessageSendFlow.swift",
                "MiaoChatApp.swift",
                "Palette.swift",
                "ScrollKit.swift",
                "SendButton.swift",
                "StreamKeepAlive.swift",
                "ThemeRuntime.swift",
                "UIHelpers.swift"
            ],
            sources: [
                "InlineCardAppearance.swift",
                "InlineCardCanvas.swift",
                "InlineCardContainers.swift",
                "InlineCardExport.swift",
                "InlineCardImage.swift",
                "InlineCardLayoutPlan.swift",
                "InlineCardProgram.swift",
                "InlineCardSVG.swift",
                "InlineCardSpeech.swift",
                "InlineCardTable.swift",
                "InlineCardTokens.swift",
                "InlinePageGraphics.swift",
                "InlineSVGDocument.swift",
                "InlineSVGImageRenderer.swift",
                "InlineSVGPlayback.swift",
                "InlineUICard.swift",
                "InlineUIMessageUI.swift",
                "SVGPath.swift",
                "CardJSONValue.swift",
                "IntelligentCardView.swift"
            ]
        ),
        .executableTarget(name: "IntelligentUIDemo", dependencies: ["IntelligentUI"], path: "Examples/IntelligentUIDemo"),
        .testTarget(name: "IntelligentUITests", dependencies: ["IntelligentUI"])
    ]
)
