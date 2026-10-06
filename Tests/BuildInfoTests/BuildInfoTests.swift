import Testing
@testable import BuildInfo

struct BuildInfoTests {
    @Test func formatMatchesTheSharedLine() {
        #expect(BuildInfo.format(appName: "SigmaTracker", version: "1.8.0", build: "836", revision: "3c973eb-dirty")
                == "SigmaTracker 1.8.0 (build 836) · 3c973eb-dirty")
    }

    @Test func readsBothInfoPlistKeys() {
        let info = BuildInfo(
            appName: "Finsumo",
            infoDictionary: ["CFBundleShortVersionString": "1.7.0", "CFBundleVersion": "181"],
            gitRevision: "abc1234"
        )
        #expect(info.marketingVersion == "1.7.0")
        #expect(info.buildNumber == "181")
        #expect(info.displayString == "Finsumo 1.7.0 (build 181) · abc1234")
    }

    @Test func missingKeysShowQuestionMark() {
        let info = BuildInfo(appName: "App", infoDictionary: nil, gitRevision: "dev")
        #expect(info.displayString == "App ? (build ?) · dev")
    }

    @Test func wrongTypedKeysShowQuestionMark() {
        let info = BuildInfo(appName: "App", infoDictionary: ["CFBundleVersion": 5], gitRevision: "dev")
        #expect(info.buildNumber == "?")
    }
}

struct TapCounterTests {
    @Test func unlocksOnTheSeventhTapAndResets() {
        var counter = TapCounter()
        var results: [Bool] = []
        for _ in 1...8 { results.append(counter.registerTap()) }
        #expect(results == [false, false, false, false, false, false, true, false])
        #expect(counter.count == 1)
    }

    @Test func customThresholdAndClamp() {
        var three = TapCounter(threshold: 3)
        let r = [three.registerTap(), three.registerTap(), three.registerTap()]
        #expect(r == [false, false, true])
        var zero = TapCounter(threshold: 0)
        let z = zero.registerTap()
        #expect(z)
    }
}
