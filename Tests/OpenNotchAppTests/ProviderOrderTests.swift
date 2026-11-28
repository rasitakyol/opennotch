import Foundation
import Testing
@testable import OpenNotch
import OpenNotchCore

@Suite("Provider order and grid cells")
@MainActor
struct ProviderOrderTests {
    @Test func defaultsToTheBuiltInOrderAndPersistsMoves() {
        let domain = "app.opennotch.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.providerOrder == ProviderID.allCases)
        settings.providerOrder = [.gemini] + ProviderID.allCases.filter { $0 != .gemini }
        #expect(AppSettings(defaults: defaults).providerOrder.first == .gemini)
    }

    @Test func draggingOntoARowTakesItsPlace() {
        let domain = "app.opennotch.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }

        let settings = AppSettings(defaults: defaults)
        settings.moveProvider(.claude, to: .antigravity)
        #expect(settings.providerOrder == [.chatgpt, .grok, .antigravity, .claude, .gemini])
        settings.moveProvider(.gemini, to: .chatgpt)
        #expect(settings.providerOrder == [.gemini, .chatgpt, .grok, .antigravity, .claude])
        settings.moveProvider(.gemini, to: .gemini)
        #expect(settings.providerOrder.first == .gemini)
    }

    @Test func providersMissingFromASavedOrderKeepTheirDefaultNeighbour() {
        // Saved before Antigravity existed, with Gemini moved to the top.
        let order = AppSettings.completeOrder([.gemini, .claude, .chatgpt, .grok])
        #expect(order == [.antigravity, .gemini, .claude, .chatgpt, .grok])
        #expect(AppSettings.completeOrder([.grok, .grok]) == ProviderID.allCases)
    }

    @Test func legacySavedPreferencesMigrateCursorToGrokAndDropRemovedProviders() {
        let domain = "app.opennotch.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }

        defaults.set(["amp", "cursor", "claude", "devin", "chatgpt", "antigravity", "gemini"], forKey: "providerOrder")
        defaults.set(["cursor", "amp", "devin"], forKey: "disabledProviders")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.providerOrder == [.grok, .claude, .chatgpt, .antigravity, .gemini])
        #expect(settings.disabledProviders == [.grok])
    }

    @Test func limitsOfOnePoolShareACell() {
        let snapshot = ProviderSnapshot(provider: .antigravity, plan: nil, metrics: [
            UsageMetric(id: "g5", title: "Gemini 5-hour", usedPercent: 10, window: .fiveHour),
            UsageMetric(id: "gw", title: "Gemini weekly", usedPercent: 20, window: .weekly),
            UsageMetric(id: "o5", title: "Other models 5-hour", usedPercent: 30, window: .fiveHour, group: "Other models"),
            UsageMetric(id: "ow", title: "Other models weekly", usedPercent: 40, window: .weekly, group: "Other models"),
        ])
        let cells = GridCell.cells(for: snapshot)
        #expect(cells.map(\.id) == ["g5", "gw", "group.Other models"])
        guard case .group(_, let members) = cells.last else {
            Issue.record("Expected the pool to be one cell")
            return
        }
        #expect(members.map(\.id) == ["o5", "ow"])
    }

    @Test func allProviderLogosLoad() {
        for provider in ProviderID.allCases {
            #expect(LogoLibrary.image(for: provider) != nil)
        }
    }
}
