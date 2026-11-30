import Foundation

enum AppDisplayTitle {
    static let appName = "李知本·授课"
    static let mainWindowBaseTitle = "李知本授课系统"

    static var defaultMainWindowTitle: String {
        mainWindowTitle(forPage: "授课", subpages: ["学生名单"])
    }

    static func mainWindowTitle(forPage pageTitle: String, subpages: [String] = []) -> String {
        ([mainWindowBaseTitle, pageTitle == "教学" ? "授课" : pageTitle] + subpages)
            .filter { !$0.isEmpty }
            .joined(separator: "·")
    }

    static func isMainWindowTitle(_ title: String) -> Bool {
        title == mainWindowBaseTitle || title.hasPrefix(mainWindowBaseTitle + "·")
            || title.hasPrefix("🏠·主窗口·") || title.hasSuffix("·" + mainWindowBaseTitle)
    }
}
