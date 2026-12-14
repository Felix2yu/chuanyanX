import XCTest

/// 应用名必须和中文本地化一致：Finder、Dock、通知设置显示的是包名 `传言.app`，
/// 菜单栏应用菜单与关于面板读 CFBundleDisplayName。两边任何一处回退到 chuanyanX，
/// 中文系统里就会出现两个名字。
final class AppNameTests: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/ChuanyanXCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repository root
    }

    private func text(_ relativePath: String) -> String {
        try! String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func localizedInfo(for language: String) -> [String: String]? {
        let url = repositoryRoot.appendingPathComponent("Resources/\(language).lproj/InfoPlist.strings")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        else { return nil }
        return plist
    }

    func testChineseNameIsChuanyan() {
        let zh = localizedInfo(for: "zh-Hans")
        XCTAssertEqual(zh?["CFBundleName"], "传言")
        XCTAssertEqual(zh?["CFBundleDisplayName"], "传言")
    }

    func testBundleDisplayNameFallsBackToTheSameChineseName() {
        let url = repositoryRoot.appendingPathComponent("Resources/Info.plist")
        let data = try! Data(contentsOf: url)
        let plist = try! PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        XCTAssertEqual(plist["CFBundleName"] as? String, "传言")
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "传言")
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "chuanyanX", "包内可执行文件保持 ASCII 名")
    }

    /// Finder 与 Dock 用的是包目录名，所以构建与安装都得以 `传言.app` 落地。
    func testBuildAndInstallUseTheChineseBundleName() {
        XCTAssertTrue(text("build-app.sh").contains(#"APP_BUNDLE="传言.app""#))
        XCTAssertTrue(text("install.sh").contains(#"APP_BUNDLE="传言.app""#))
    }
}
