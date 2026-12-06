import XCTest

/// The String Catalog (#70): every key has an Arabic value, counts have all six Arabic plural forms, and placeholders match English.
/// Reads `Quran/Localizable.xcstrings` from the source tree, so it needs no app code.
final class CatalogArabicTests: XCTestCase {
    private func catalog() throws -> [String: [String: Any]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Quran/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return (json?["strings"] as? [String: [String: Any]]) ?? [:]
    }

    private func values(_ x: Any) -> [String] {
        if let d = x as? [String: Any] { return (d["value"] as? String).map { [$0] } ?? d.values.flatMap(values) }
        if let a = x as? [Any] { return a.flatMap(values) }
        return []
    }

    /// `%lld`, `%@`, `%1$lld`… in order of appearance, positions dropped; `%arg` and `%#@x@` are catalog plumbing, not arguments.
    private func placeholders(_ s: String) -> [String] {
        let re = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?(lld|@)")
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range(at: 1), in: s)!]) }
    }

    func testEveryKeyHasTranslatedArabic() throws {
        let strings = try catalog()
        XCTAssertGreaterThan(strings.count, 100)
        for key in ["Words you miss most", "Times missed: %@", "word %@"] {
            XCTAssertNotNil(strings[key]?["localizations"].flatMap { ($0 as? [String: Any])?["en"] }, key)
        }
        for (key, entry) in strings {
            let loc = try XCTUnwrap(entry["localizations"] as? [String: Any], key)
            let ar = try XCTUnwrap(loc["ar"] as? [String: Any], "\(key) has no Arabic")
            let vs = values(ar)
            XCTAssertFalse(vs.isEmpty, "\(key) has an empty Arabic entry")
            XCTAssertTrue(vs.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, key)
            XCTAssertFalse(String(describing: ar).contains("needs_review") || String(describing: ar).contains("\"new\""), "\(key) is not marked translated")
            if let en = loc["en"] as? [String: Any], let e = en["stringUnit"] as? [String: Any], let a = ar["stringUnit"] as? [String: Any],
               let ev = e["value"] as? String, let av = a["value"] as? String, !ev.contains("%#@") {
                XCTAssertNotEqual(ev, av, "\(key): Arabic is the English text")
            }
        }
    }

    func testArabicCountsHaveAllSixPluralForms() throws {
        let need: Set<String> = ["zero", "one", "two", "few", "many", "other"]
        var checked = 0
        for (key, entry) in try catalog() {
            let ar = (entry["localizations"] as? [String: Any])?["ar"] as? [String: Any] ?? [:]
            for (_, sub) in (ar["substitutions"] as? [String: Any]) ?? [:] {
                let plural = ((sub as? [String: Any])?["variations"] as? [String: Any])?["plural"] as? [String: Any] ?? [:]
                XCTAssertEqual(Set(plural.keys), need, "\(key): Arabic plural forms")
                checked += 1
            }
            if let plural = (ar["variations"] as? [String: Any])?["plural"] as? [String: Any] { XCTAssertEqual(Set(plural.keys), need, key); checked += 1 }
        }
        XCTAssertGreaterThanOrEqual(checked, 4)
    }

    func testArabicKeepsTheEnglishPlaceholders() throws {
        for (key, entry) in try catalog() {
            let loc = entry["localizations"] as? [String: Any] ?? [:]
            guard let en = (loc["en"] as? [String: Any])?["stringUnit"] as? [String: Any], let ev = en["value"] as? String, !ev.contains("%#@"),
                  let ar = (loc["ar"] as? [String: Any])?["stringUnit"] as? [String: Any], let av = ar["value"] as? String, !av.contains("%#@") else { continue }
            XCTAssertEqual(placeholders(av).sorted(), placeholders(ev).sorted(), "\(key): Arabic changes the arguments")
        }
    }
}
