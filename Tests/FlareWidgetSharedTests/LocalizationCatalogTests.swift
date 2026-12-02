import Foundation
import Testing
@testable import FlareWidgetShared

struct LocalizationCatalogTests {
    private let zhHans = Locale(identifier: "zh-Hans")

    @Test func statusLabelsLookUpSimplifiedChinese() {
        #expect(WidgetDeploymentStatus.success.label(locale: zhHans) == "成功")
        #expect(WidgetDeploymentStatus.none.label(locale: zhHans) == "暂无生产部署")
    }
}
