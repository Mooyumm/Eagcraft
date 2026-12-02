import XCTest
@testable import EagleReplica

@MainActor
final class AISettingsMigrationTests: XCTestCase {
    func testLegacyAndEmptyPromptsMigrateButCustomInstructionsSurvive() {
        let suite = "eagle-prompt-migration-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for oldPrompt in [nil, "", " \n", AISettingsStore.legacyDefaultPrompt] as [String?] {
            defaults.set(oldPrompt, forKey: "EagleReplica.ai.prompt")
            let store = AISettingsStore(defaults: defaults, readsKeychain: false)
            XCTAssertEqual(store.configuration.prompt, AISettingsStore.defaultPrompt)
            XCTAssertEqual(defaults.string(forKey: "EagleReplica.ai.prompt"), AISettingsStore.defaultPrompt)
        }
        let custom = "只描述海报的字体布局，保留我的自定义要求。"
        defaults.set(custom, forKey: "EagleReplica.ai.prompt")
        XCTAssertEqual(AISettingsStore(defaults: defaults, readsKeychain: false).configuration.prompt, custom)
    }
}
