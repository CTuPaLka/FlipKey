import XCTest
@testable import FlipKeyCore

final class TextCoreTests: XCTestCase {
    func testGraphemeBoundary() {
        XCTAssertNil(suffixRange("qwe\u{301}", 4, Boundary("qwe", 3)))
        XCTAssertEqual(last("👨‍👩‍👦 abc"), NSRange(location: 9, length: 3))
    }
}

extension TextCoreTests {
    func testMixedLayout() {
        XCTAssertEqual(flip("🙂 Ghbdtn\nvbh"), "🙂 Привет\nмир")
        XCTAssertEqual(flip("йцqw"), "qwйц")
        XCTAssertEqual(flip("hf,jnf"), "работа")
        XCTAssertEqual(flip("“nj"), "Это")
        XCTAssertEqual(flip("Привет, мир."), "Ghbdtn? vbh/")
        XCTAssertEqual(englishTarget("йцqw"), false)
        XCTAssertEqual(englishTarget("qwйц"), true)
        XCTAssertNil(englishTarget("🙂 123"))
    }

    func testCodeDelimiters() {
        for sample in ["foo.bar", "a,b", "a:b", "a[b]", "foo_bar", "hf,jnf"] {
            XCTAssertTrue(needsExplicitSelection(sample))
        }
        XCTAssertFalse(needsExplicitSelection("Ghbdtn "))
    }

    func testContinuation() {
        let prior = Boundary("qweqwe", 9)
        XCTAssertEqual(correctionRange("🙂 qweqweйц ", 12, prior), NSRange(location: 9, length: 3))
        XCTAssertEqual(correctionRange("🙂 qweqwe\u{a0}", 10, prior), NSRange(location: 3, length: 7))
        XCTAssertEqual(correctionRange("hello/", 6, Boundary("hello/", 6)), NSRange(location: 0, length: 6))
        XCTAssertEqual(suffixRange("qwe", 3, Boundary("xyz", 3)), NSRange(location: 0, length: 3))
        XCTAssertNil(correctionRange("a\n ", 3, nil))
        XCTAssertNil(correctionRange("a\t", 2, nil))
        XCTAssertNil(correctionRange("abc", Int.min, nil))
    }

    func testCaseModes() {
        XCTAssertEqual(change("ß", 1), "SS")
        XCTAssertEqual(change("Яa", 0), "яA")
        XCTAssertEqual(change("AБ", 2), "aб")
    }

    func testRoundTripLettersAndKnownAmbiguity() {
        for a in Set(en + ru) where a.isLetter && (forward[a] ?? backward[a])?.isLetter == true {
            for b in Set(en + ru) where b.isLetter && (forward[b] ?? backward[b])?.isLetter == true {
                let input = String([a, b])
                XCTAssertEqual(flip(flip(input)), input)
            }
        }
        XCTAssertEqual(flip(flip("/")), "ю")
        XCTAssertEqual(flip(flip("?")), "б")
    }
}
