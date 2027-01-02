import XCTest
@testable import TaskMenu

/// Checks the App Intents metadata Xcode extracts for the widget extension.
/// Edit Widget is built from this file, not from the code: a value Xcode could
/// not extract leaves the settings saying "Unable to Load".
final class TaskWidgetIntentMetadataTests: XCTestCase {
    private func configurationIntent() throws -> [String: Any] {
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL, "the test host embeds the widget")
        #if os(macOS)
        let metadata = "TaskMenuWidget.appex/Contents/Resources/Metadata.appintents"
        #else
        let metadata = "TaskMenuiOSWidget.appex/Metadata.appintents"
        #endif
        let data = try Data(contentsOf: plugIns.appendingPathComponent("\(metadata)/extract.actionsdata"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let actions = try XCTUnwrap(json["actions"] as? [String: Any])
        return try XCTUnwrap(actions["TaskListWidgetConfigurationIntent"] as? [String: Any])
    }

    /// The settings leave out the sort options for a view by comparing Show's
    /// identifier with "view:". That text must be in the metadata.
    func testTheShowRuleKeepsItsViewPrefix() throws {
        let configuration = try XCTUnwrap(configurationIntent()["actionConfiguration"])
        let json = String(decoding: try JSONSerialization.data(withJSONObject: configuration), as: UTF8.self)
        XCTAssertTrue(json.contains("\"parameterIdentifier\":\"show\""), json)
        XCTAssertTrue(json.contains(TaskWidgetSource.viewPrefix), "the rule lost its comparison text: \(json)")
    }

    func testShowIsTheFirstSetting() throws {
        let parameters = try XCTUnwrap(configurationIntent()["parameters"] as? [[String: Any]])
        XCTAssertEqual(parameters.first?["name"] as? String, "show")
    }

    #if os(macOS)
    /// Only the small sizes leave Second List out. Naming a large one could
    /// hide it there: iPadOS 26.4 calls Extra Large `systemLarge` in this rule.
    /// The sort settings stay for a view beside a list.
    func testSecondListIsOfferedForTheLargeSizes() throws {
        let configuration = try XCTUnwrap(configurationIntent()["actionConfiguration"] as? [String: Any])
        func text(_ value: Any?) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: XCTUnwrap(value)), as: UTF8.self)
        }
        XCTAssertTrue(try text(configuration).contains(TaskWidgetSource.list("").identifier), "the rule lost its comparison text")
        let rule = try XCTUnwrap(configuration["whenClause"] as? [String: Any])
        let wrapper = try XCTUnwrap(rule["wrapper"] as? [String: Any])
        let sizes = try text(wrapper["condition"])
        XCTAssertTrue(sizes.contains("widgetFamily"), "the size rule is gone: \(sizes)")
        for size in ["systemSmall", "systemMedium"] { XCTAssertTrue(sizes.contains(size), sizes) }
        XCTAssertFalse(sizes.contains("Large"), sizes)
        XCTAssertFalse(try text(wrapper["when"]).contains("\"second\""), "the small sizes ask for a second list")
        XCTAssertTrue(try text(wrapper["otherwise"]).contains("\"second\""), "Extra Large does not ask for a second list")
    }

    /// Medium is the size widgets had before the setting: they must get it.
    func testTextSizeIsASettingOfEverySizeThatStartsAtMedium() throws {
        let intent = try configurationIntent()
        func text(_ value: Any?) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: XCTUnwrap(value)), as: UTF8.self)
        }
        let parameters = try XCTUnwrap(intent["parameters"] as? [[String: Any]])
        let parameter = try text(parameters.first { $0["name"] as? String == "textSize" })
        XCTAssertTrue(parameter.contains("medium"), "its default is not Medium: \(parameter)")
        let configuration = try XCTUnwrap(intent["actionConfiguration"] as? [String: Any])
        let rule = try XCTUnwrap(configuration["whenClause"] as? [String: Any])
        let wrapper = try XCTUnwrap(rule["wrapper"] as? [String: Any])
        XCTAssertTrue(try text(wrapper["when"]).contains("\"textSize\""), "small and medium don't offer it")
        XCTAssertTrue(try text(wrapper["otherwise"]).contains("\"textSize\""), "the large sizes don't offer it")
    }
    #endif

    #if os(iOS)
    func testTextSizeIsASettingThatFollowsTheDevice() throws {
        let intent = try configurationIntent()
        let parameters = try XCTUnwrap(intent["parameters"] as? [[String: Any]])
        let textSize = try XCTUnwrap(parameters.first { $0["name"] as? String == "textSize" })
        let parameter = String(decoding: try JSONSerialization.data(withJSONObject: textSize), as: UTF8.self)
        XCTAssertTrue(parameter.contains("device"), "its default is not the device's size: \(parameter)")
        let rule = String(
            decoding: try JSONSerialization.data(withJSONObject: XCTUnwrap(intent["actionConfiguration"])), as: UTF8.self
        )
        XCTAssertTrue(rule.contains("textSize"), "Edit Widget does not show it: \(rule)")
    }
    #endif
}
