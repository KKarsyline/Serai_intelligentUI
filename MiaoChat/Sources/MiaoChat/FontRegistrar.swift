import CoreText
import Foundation

enum FontRegistrar {
    static func registerBundledFonts() {
        // 递归扫:资源拍平(iOS 直编)和保留子目录(SPM copy)两种打包形态通吃。
        // 8/3 手机端上上谦没生效排查时加固的,顺带防以后字体挪目录
        guard let resourceURL = Bundle.module.resourceURL,
              let walker = FileManager.default.enumerator(
                at: resourceURL, includingPropertiesForKeys: nil) else {
            return
        }
        for case let url as URL in walker
        where ["ttf", "otf", "ttc"].contains(url.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
