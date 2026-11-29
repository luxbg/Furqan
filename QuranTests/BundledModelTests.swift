import XCTest
@testable import Quran

/// Model delivery (#56): only ep3 ships inside the app; the dev-only models stay in the source folder.
final class BundledModelTests: XCTestCase {
    /// The .bin files are gitignored, so a fresh clone has none: these checks need the real model.
    private func requireModel() throws {
        try XCTSkipIf(Bundle.main.url(forResource: "ggml-quran-ep3-q5_1", withExtension: "bin") == nil, "ggml-quran-ep3-q5_1.bin not in this checkout")
    }

    func testOnlyEp3IsInTheAppBundle() throws {
        try requireModel()
        XCTAssertNotNil(Bundle.main.url(forResource: "ggml-quran-ep3-q5_1", withExtension: "bin"))
        XCTAssertNotNil(Bundle.main.url(forResource: "mel_filters_128", withExtension: "f32"))
        XCTAssertNil(Bundle.main.url(forResource: "ggml-quran-ep2-q5_1", withExtension: "bin"), "ep2 must not ship")
        XCTAssertNil(Bundle.main.url(forResource: "ggml-quran-stream-q5_1", withExtension: "bin"), "stream must not ship")
        let bins = (Bundle.main.urls(forResourcesWithExtension: "bin", subdirectory: nil) ?? []).map(\.lastPathComponent)
        XCTAssertEqual(bins, ["ggml-quran-ep3-q5_1.bin"])
    }

    func testModelLoadsAndTheSessionResourcesHaveIt() throws {
        try requireModel()
        XCTAssertNotNil(RecitationResources.acquireModels())
        RecitationResources.releaseModels()
    }
}
