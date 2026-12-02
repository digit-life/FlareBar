import Foundation
import Testing
@testable import FlareCore

struct LocalizationCatalogTests {
    private let zhHans = Locale(identifier: "zh-Hans")

    @Test func notificationBlockedCaptionLooksUpSimplifiedChinese() {
        let bundle = ErrorPresentation.localizationBundle
        #expect(
            bundle.localized(
                "Notifications for FlareBar are turned off in System Settings, so none will be delivered.",
                locale: zhHans
            ) == "系统设置里已关闭 FlareBar 的通知，所以不会收到任何通知。"
        )
        #expect(bundle.localized("Open Notification Settings", locale: zhHans) == "打开通知设置")
    }

    @Test func unknownErrorLooksUpSimplifiedChinese() {
        #expect(
            ErrorPresentation.localizationBundle.localized("Unknown error", locale: zhHans)
                == "未知错误"
        )
    }

    @Test func englishPluralVariantsResolve() {
        let en = Locale(identifier: "en")
        let bundle = ErrorPresentation.localizationBundle
        #expect(bundle.localized("Connected to \(1) accounts: \("One")", locale: en) == "Connected to 1 account: One")
        #expect(bundle.localized("Connected to \(2) accounts: \("One, Two")", locale: en) == "Connected to 2 accounts: One, Two")
        #expect(bundle.localized("FlareBar direct upload, \(1) files", locale: en) == "FlareBar direct upload, 1 file")
        #expect(bundle.localized("FlareBar direct upload, \(3) files", locale: en) == "FlareBar direct upload, 3 files")
        // 中文不分单复数，原有翻译不变
        #expect(bundle.localized("Connected to \(1) accounts: \("One")", locale: zhHans) == "已接入 1 个账号：One")
    }

    @Test func projectNameLengthLooksUpSimplifiedChineseWithInterpolation() {
        #expect(
            ErrorPresentation.localizationBundle.localized(
                "The project name is at most \(63) characters.",
                locale: zhHans
            )
                == "项目名最长 63 个字符。"
        )
        let path = "a.bin", used = "21 MB"
        #expect(
            ErrorPresentation.localizationBundle.localized(
                "Close to the per-file limit (80% of 25 MiB): \(path) (\(used))",
                locale: zhHans
            )
                == "接近单文件上限（80%/25 MiB）：a.bin（21 MB）"
        )
    }

    @Test func quitWarningLooksUpSimplifiedChinese() {
        let bundle = ErrorPresentation.localizationBundle
        #expect(bundle.localized("An upload is still in progress", locale: zhHans) == "上传仍在进行")
        let project = "site"
        #expect(
            bundle.localized(
                "Quitting now interrupts the upload to \(project). You would have to start it again.",
                locale: zhHans
            ) == "现在退出会中断到 site 的上传，需要重新开始。"
        )
        #expect(bundle.localized("Keep uploading", locale: zhHans) == "继续上传")
        #expect(bundle.localized("Quit anyway", locale: zhHans) == "仍要退出")
    }

    @Test func loadFailedGuidanceLooksUpSimplifiedChinese() {
        #expect(
            ErrorPresentation.localizationBundle.localized(
                "Projects could not be loaded yet; retrying automatically.", locale: zhHans
            ) == "项目还没有加载成功，正在自动重试。"
        )
    }
    @Test func scanningTitleLooksUpSimplifiedChinese() {
        #expect(
            ErrorPresentation.localizationBundle.localized("Scanning the dropped files…", locale: zhHans)
                == "正在扫描拖入的文件…"
        )
    }

    @Test func changedDuringUploadLooksUpSimplifiedChinese() {
        let path = "index.html"
        #expect(
            ErrorPresentation.localizationBundle.localized(
                "The file changed while it was being uploaded; drop the folder again: \(path)",
                locale: zhHans
            ) == "文件在上传过程中被修改，请重新拖入：index.html"
        )
    }

    @Test func top5NewStringsLookUpSimplifiedChinese() {
        let bundle = ErrorPresentation.localizationBundle
        #expect(
            bundle.localized(
                "No Cloudflare token yet. Create one with either link below and paste it — for monitoring only choose Pages Read + Account Settings Read; for deploy / roll back / retry choose Pages Edit. Stored only in this Mac's Keychain and sent only to api.cloudflare.com.",
                locale: zhHans
            ) == "尚未录入 Cloudflare token。用下方任一链接创建后粘贴——只看状态选 Pages Read + Account Settings Read，要部署 / 回滚 / 重试选 Pages Edit。仅保存在本机 Keychain，只发往 api.cloudflare.com。"
        )
        #expect(bundle.localized("Uploading…", locale: zhHans) == "正在上传…")
        #expect(bundle.localized("Uploading \("4.2 MB")…", locale: zhHans) == "正在上传 4.2 MB…")
        #expect(bundle.localized("\("index.html") and \(2) more", locale: zhHans) == "index.html 及另外 2 项")
    }

    @Test func revokeKeychainFailureLooksUpSimplifiedChinese() {
        // 撤销时 Keychain 删除失败的红字（review M2）：账号行已从列表消失，
        // 文案不再叫用户「再点一次撤销」（revoke again / 再次撤销），改成等账号回来再处理或去钥匙串手动删除；
        // OSStatus 数值随 locale 分组格式化，断言不含数字的前后段
        let bundle = ErrorPresentation.localizationBundle
        let enWithoutStatus = bundle.localized(
            "Could not delete the token from the Keychain. The account is removed for now, but it may come back the next time FlareBar starts; if it does, revoke it then, or delete the entry in Keychain Access.",
            locale: Locale(identifier: "en")
        )
        #expect(!enWithoutStatus.contains("revoke again"))
        #expect(enWithoutStatus.contains("delete the entry in Keychain Access"))
        let withStatus = bundle.localized(
            "Could not delete the token from the Keychain (OSStatus \(-25291)). The account is removed for now, but it may come back the next time FlareBar starts; if it does, revoke it then, or delete the entry in Keychain Access.",
            locale: zhHans
        )
        #expect(withStatus.contains("无法从 Keychain 删除 token（OSStatus"))
        #expect(withStatus.contains("钥匙串访问」里删除该条目"))
        #expect(!withStatus.contains("再次撤销"))
        #expect(
            bundle.localized(
                "Could not delete the token from the Keychain. The account is removed for now, but it may come back the next time FlareBar starts; if it does, revoke it then, or delete the entry in Keychain Access.",
                locale: zhHans
            )
                == "无法从 Keychain 删除 token。账号现已移除，但可能在下次启动 FlareBar 时回来；届时再撤销即可，或到「钥匙串访问」里删除该条目。"
        )
    }
}
