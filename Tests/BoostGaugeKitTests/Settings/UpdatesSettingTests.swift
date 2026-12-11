import Testing
@testable import BoostGaugeKit

@MainActor
struct UpdatesSettingTests {
    private func makeModel(updater: FakeUpdater?) -> SettingsModel {
        let ctx = AppContext(settings: AppSettings(defaults: TestDefaults().defaults),
                             powerSource: PowerSourceMonitor(initial: .adapter))
        ctx.updater = updater
        return SettingsModel(ctx, loginItem: .inert)
    }

    @Test func noUpdaterHidesTheToggle() {
        #expect(makeModel(updater: nil).automaticUpdates == nil)
    }

    @Test func toggleReadsAndWritesTheUpdater() throws {
        let updater = FakeUpdater(automatic: true)
        let model = makeModel(updater: updater)
        let toggle = try #require(model.automaticUpdates)
        #expect(toggle.wrappedValue)
        toggle.wrappedValue = false
        #expect(!updater.automaticallyChecksForUpdates)
        #expect(!toggle.wrappedValue)
        toggle.wrappedValue = true
        #expect(updater.automaticallyChecksForUpdates)
    }

    /// Sparkle's own alert can change the setting too, so the toggle re-reads it whenever General appears.
    @Test func refreshPicksUpAChangeMadeElsewhere() throws {
        let updater = FakeUpdater(automatic: true)
        let model = makeModel(updater: updater)
        updater.automaticallyChecksForUpdates = false
        model.refreshUpdates()
        #expect(try #require(model.automaticUpdates).wrappedValue == false)
    }
}
