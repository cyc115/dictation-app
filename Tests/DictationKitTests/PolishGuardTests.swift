import XCTest
@testable import DictationKit

/// A polish that translated mixed Chinese/English dictation (`PolishGuard`): your words are used.
final class PolishGuardTests: XCTestCase {
    private let raw = "我觉得这个 feature 的 UI 太 ugly 了，你帮我 redesign 一下。"
    private let translated = "我觉得这个功能的用户界面太糟糕了，你帮我重新设计一下。"

    func testTranslatedEnglishFires() {
        XCTAssertTrue(PolishGuard.translatedEnglish(raw: raw, polished: translated))
        XCTAssertEqual(PolishGuard.keptWords(raw: raw, polished: translated).total, 4, "feature, ui, ugly, redesign")
    }

    func testMixedSentenceKeptInEnglishDoesNotFire() {
        let polished = "我觉得这个 feature 的 UI 太 ugly 了，你帮我 redesign 一下。"
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: raw, polished: polished))
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: raw, polished: "我觉得这个 Feature 的 ui 太 Ugly 了，帮我 Redesign 一下。"),
                       "case doesn't matter")
    }

    func testFillerOnlyEnglishDoesNotFire() {
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: "um 我们 like 明天再说吧", polished: "我们明天再说吧。"))
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: "嗯 you know 就是 so 这样 okay", polished: "就是这样。"))
    }

    func testPureEnglishAndPureChineseNeverFire() {
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: "please redesign the login page", polished: "请重新设计登录页面"),
                       "no Chinese in the transcript: not this guard's case")
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: "我们明天开会讨论一下", polished: "我们明天开会讨论一下。"))
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: "我们明天开会", polished: "We meet tomorrow."))
    }

    func testFixingOneMisheardWordOfSeveralDoesNotFire() {
        let raw = "我们用 react 和 swift 写 frontend 跟 backand"
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: raw, polished: "我们用 React 和 Swift 写 frontend 跟 backend。"))
    }

    func testExactlyHalfKeptDoesNotFire() {
        let raw = "这个 feature 的 UI 太 ugly 要 redesign"
        XCTAssertEqual(PolishGuard.keptWords(raw: raw, polished: "这个 feature 的 UI 太丑要重新设计").kept, 2)
        XCTAssertFalse(PolishGuard.translatedEnglish(raw: raw, polished: "这个 feature 的 UI 太丑要重新设计"))
        XCTAssertTrue(PolishGuard.translatedEnglish(raw: raw, polished: "这个 feature 的界面太丑要重新设计"), "1 of 4")
    }

    func testRepeatedWordsCountAsAMultiset() {
        let raw = "这个 bug 那个 bug 还有 bug 和 crash"
        XCTAssertEqual(PolishGuard.keptWords(raw: raw, polished: "这个 bug 那个问题还有错误和崩溃").kept, 1)
        XCTAssertTrue(PolishGuard.translatedEnglish(raw: raw, polished: "这个 bug 那个问题还有错误和崩溃"))
    }

    func testWordsMatchTheMeasuredRegex() {
        XCTAssertEqual(PolishGuard.words("Don't use v2API, 3d a OK x1"), ["don't", "use", "v2api", "ok", "x1"])
    }

    // MARK: Through PolishService

    private final class Lines {
        var all: [(level: CloudLog.Level, text: String)] = []
        lazy var log = CloudLog { [unowned self] level, text in self.all.append((level, text)) }
    }

    /// A fake that answers like Apple's on-device model: its answers are checked.
    private func apple(_ output: String, delay: TimeInterval = 0) -> FakePolish {
        let fake = FakePolish(delay: delay, output: output)
        fake.name = "apple:on-device"
        fake.guardsTranslation = true
        return fake
    }

    func testOnlyApplesModelIsChecked() {
        XCTAssertTrue(OnDevicePolish().guardsTranslation)
        XCTAssertFalse(OpenRouterPolish(model: "m", apiKey: "k").guardsTranslation,
                       "cloud polish fixes misheard English the guard would undo")
    }

    func testServiceReturnsYourWordsWhenPolishTranslated() async throws {
        let lines = Lines()
        let service = PolishService(backend: apple(translated), log: lines.log)
        let result = await service.polishReporting(raw)
        XCTAssertEqual(result.text, raw, "the transcript, as if polish returned nothing")
        XCTAssertEqual(result.error, PolishGuard.message, "kept with the recording")
        XCTAssertEqual(result.by?.failed, true, "History: gave up, pasted unpolished")
        XCTAssertEqual(result.by?.failures, [.init(model: "apple:on-device", message: PolishGuard.message)])
        let benched = try await service.polished(raw)
        XCTAssertEqual(benched, raw, "benchmarks get the transcript, not an error")

        let notice = try XCTUnwrap(lines.all.first { $0.level == .notice }?.text)
        XCTAssertEqual(notice, "polish from apple:on-device kept 0 of 4 English words, the raw text is used")
        for word in ["feature", "ugly", "redesign", "觉得", "功能"] {
            XCTAssertFalse(lines.all.contains { $0.text.contains(word) }, "never the dictated words")
        }
    }

    func testServiceKeepsAPolishThatKeptTheEnglish() async {
        let polished = "我觉得这个 feature 的 UI 太 ugly 了，你帮我 redesign 一下吧。"
        let result = await PolishService(backend: apple(polished)).polishReporting(raw)
        XCTAssertEqual(result.text, polished)
        XCTAssertNil(result.error)
        XCTAssertNil(result.by?.failed)
        XCTAssertNil(result.by?.failures)
    }

    /// An empty reply is the old path (your words, nothing failed), not a translation.
    func testEmptyReplyOnMixedDictationIsNotATranslation() async {
        let result = await PolishService(backend: apple("  \n")).polishReporting(raw)
        XCTAssertEqual(result.text, raw)
        XCTAssertNil(result.error)
        XCTAssertNil(result.by?.failed)
        XCTAssertNil(result.by?.failures)
    }

    /// The measured rule's known cost: a short mixed dictation whose only English word polish fixed
    /// or joined counts as dropped, so the transcript is used. Measured neutral on real dictations.
    func testFixingTheOnlyEnglishWordFires() {
        XCTAssertTrue(PolishGuard.translatedEnglish(raw: "帮我 bild 一个", polished: "帮我 build 一个。"))
        XCTAssertTrue(PolishGuard.translatedEnglish(raw: "用 type script 写", polished: "用 TypeScript 写。"))
    }

    func testAppleBackupThatTranslatedIsNamed() async {
        let main = FakePolish(delay: 2, output: "main")
        main.name = "main"
        let result = await PolishService(backend: main, backup: apple(translated), backupAfter: 0.05).polishReporting(raw)
        XCTAssertEqual(result.text, raw)
        XCTAssertEqual(result.by?.failures?.map(\.model), ["apple:on-device"])
    }

    /// A cloud model's reply that looks translated is used: it may be a fix ("get hub" → GitHub).
    func testCloudReplyIsLeftAlone() async {
        let cloud = FakePolish(output: translated)
        cloud.name = "openrouter:m"
        let result = await PolishService(backend: cloud).polishReporting(raw)
        XCTAssertEqual(result.text, translated)
        XCTAssertNil(result.error)
        XCTAssertNil(result.by?.failed)
        XCTAssertNil(result.by?.failures)
    }

    /// Apple as the main model, but the cloud backup answered first: the backup's reply is used as is.
    func testCloudBackupAnsweringForAppleIsLeftAlone() async {
        let backup = FakePolish(output: translated)
        backup.name = "openrouter:m"
        let result = await PolishService(backend: apple("main", delay: 2), backup: backup, backupAfter: 0.05).polishReporting(raw)
        XCTAssertEqual(result.text, translated)
        XCTAssertNil(result.by?.failed)
    }
}
