import Foundation
import os
import Testing
@testable import OpenNotchCore

@Suite("Grok sessions")
struct GrokSessionTests {
    private let cursorToken = jwt(exp: 1_800_000_000)
    private let grokToken = jwt(exp: 1_900_000_000)
    private let expiredToken = jwt(exp: 1_000)

    @Test func plaintextIdeTokenIsUsedAsIs() {
        let material = GrokSessions.material(
            ideValue: cursorToken,
            grokSecrets: nil,
            decryptCursor: { _ in nil },
            decryptGrok: { _ in nil }
        )
        #expect(material.tokens.map(\.source) == [GrokSessions.cursorSource])
        #expect(material.tokens.map(\.token) == [cursorToken])
        #expect(!material.lockedCursor)
    }

    @Test func sealedIdeTokenIsDecryptedAndCiphertextIsNeverSent() {
        let cipher = Data("cursor-cipher".utf8)
        let material = GrokSessions.material(
            ideValue: GrokSessions.safeStoragePrefix + cipher.base64EncodedString(),
            grokSecrets: nil,
            decryptCursor: { $0 == cipher ? cursorToken : nil },
            decryptGrok: { _ in Issue.record("Grok Bot key unused"); return nil }
        )
        #expect(material.tokens.map(\.token) == [cursorToken])
        #expect(material.tokens.map(\.source) == [GrokSessions.cursorSource])

        let locked = GrokSessions.material(
            ideValue: GrokSessions.safeStoragePrefix + cipher.base64EncodedString(),
            grokSecrets: nil,
            decryptCursor: { _ in nil },
            decryptGrok: { _ in nil }
        )
        #expect(locked.tokens.isEmpty)
        #expect(locked.lockedCursor)
        #expect(!locked.tokens.contains { $0.token.contains("cursor-safe-storage") })
    }

    @Test func grokBotActiveAccountComesBeforeOtherAccounts() throws {
        let inactive = jwt(exp: 1_800_000_000)
        let secrets = try JSON(string: """
        {"cursor-accounts":"{\\"active\\":\\"home\\",\\"accounts\\":{\\"other\\":{\\"cursor-access-token\\":\\"\(inactive)\\"},\\"home\\":{\\"cursor-access-token\\":\\"\(grokToken)\\"}}}"}
        """)
        let material = GrokSessions.material(
            ideValue: nil,
            grokSecrets: secrets,
            decryptCursor: { _ in nil },
            decryptGrok: { _ in nil }
        )
        #expect(material.tokens.map(\.rank) == [1, 101])
        #expect(material.tokens.map(\.token) == [grokToken, inactive])
        #expect(material.tokens.allSatisfy { $0.source == GrokSessions.grokSource })
    }

    @Test func grokBotPlaintextAndScopedCiphertextUnwrap() throws {
        let cipher = Data("grok-cipher".utf8)
        let plain = GrokSessions.plaintextPrefix + Data(cursorToken.utf8).base64EncodedString()
        let scope = String(repeating: "ab", count: 32)
        let scoped = GrokSessions.scopedPrefix + scope + ":" + cipher.base64EncodedString()
        let secrets = try JSON(string: """
        {"cursor-accounts":"{\\"active\\":\\"home\\",\\"accounts\\":{\\"home\\":{\\"cursor-access-token\\":\\"\(scoped)\\"}}}","cursor-access-token":"\(plain)"}
        """)
        let material = GrokSessions.material(
            ideValue: nil,
            grokSecrets: secrets,
            decryptCursor: { _ in nil },
            decryptGrok: { $0 == cipher ? grokToken : nil }
        )
        #expect(material.tokens.map(\.token) == [grokToken, cursorToken])
        #expect(!material.lockedGrok)
    }

    @Test func duplicateTokensAreReadOnce() throws {
        let secrets = try JSON(string: """
        {"cursor-accounts":"{\\"active\\":\\"home\\",\\"accounts\\":{\\"home\\":{\\"cursor-access-token\\":\\"\(cursorToken)\\"}}}"}
        """)
        let material = GrokSessions.material(
            ideValue: cursorToken,
            grokSecrets: secrets,
            decryptCursor: { _ in nil },
            decryptGrok: { _ in nil }
        )
        #expect(material.tokens.map(\.source) == [GrokSessions.cursorSource])
    }

    @Test func longestLivedTokenIsTriedFirstAndARejectionUsesTheNext() async throws {
        let shorter = GrokSessions.Candidate(token: cursorToken, source: GrokSessions.cursorSource, rank: 0, expiry: Date(timeIntervalSince1970: 1_800_000_000))
        let longer = GrokSessions.Candidate(token: grokToken, source: GrokSessions.grokSource, rank: 1, expiry: Date(timeIntervalSince1970: 1_900_000_000))
        #expect(GrokSessions.attemptOrder([shorter, longer]).map(\.token) == [grokToken, cursorToken])

        let tried = OSAllocatedUnfairLock<[String]>(initialState: [])
        let snapshot = try await GrokSessions.resolve(GrokSessions.Material(tokens: [shorter, longer], sawExpired: false, lockedCursor: false, lockedGrok: false)) { candidate in
            tried.withLock { $0.append(candidate.source) }
            if candidate.source == GrokSessions.grokSource { throw ProviderIssue.unauthorized }
            return ProviderSnapshot(provider: .grok, plan: "Ultra", metrics: [
                UsageMetric(id: "grok.weekly", title: "Weekly", usedPercent: 10, window: .weekly),
            ], credentialSource: candidate.source)
        }
        #expect(tried.withLock { $0 } == [GrokSessions.grokSource, GrokSessions.cursorSource])
        #expect(snapshot.credentialSource == GrokSessions.cursorSource)
        #expect(snapshot.metrics.map(\.title) == ["Weekly"])
    }

    @Test func equalExpiryPrefersTheCursorToken() {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let ordered = GrokSessions.attemptOrder([
            GrokSessions.Candidate(token: grokToken, source: GrokSessions.grokSource, rank: 1, expiry: expiry),
            GrokSessions.Candidate(token: cursorToken, source: GrokSessions.cursorSource, rank: 0, expiry: expiry),
        ])
        #expect(ordered.map(\.source) == [GrokSessions.cursorSource, GrokSessions.grokSource])
    }

    @Test func expiredOrMissingSessionsStayDistinctFromALockedKeychain() async {
        let expired = GrokSessions.material(
            ideValue: expiredToken,
            grokSecrets: nil,
            decryptCursor: { _ in nil },
            decryptGrok: { _ in nil }
        )
        await #expect(throws: ProviderIssue.expired) {
            try await GrokSessions.resolve(expired) { _ in
                Issue.record("Expired token must not be sent")
                throw ProviderIssue.unauthorized
            }
        }

        let missing = GrokSessions.Material(tokens: [], sawExpired: false, lockedCursor: false, lockedGrok: false)
        await #expect(throws: ProviderIssue.notConfigured) {
            try await GrokSessions.resolve(missing) { _ in throw ProviderIssue.unauthorized }
        }

        let locked = GrokSessions.Material(tokens: [], sawExpired: false, lockedCursor: true, lockedGrok: false)
        await #expect(throws: ProviderIssue.unexpected("Allow OpenNotch to read “Cursor Safe Storage” in Keychain, then refresh.")) {
            try await GrokSessions.resolve(locked) { _ in throw ProviderIssue.unauthorized }
        }
    }
}

private func jwt(exp: Int) -> String {
    func part(_ json: String) -> String {
        Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    return "\(part("{}")).\(part("{\"exp\":\(exp)}")).sig"
}
