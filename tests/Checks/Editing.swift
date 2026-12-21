import Cocoa

func testReplacement() {
  let field = "🙂 Ghbdtn!"
  func check(
    _ outcome: ReplacementOutcome, target: CFRange = CFRange(location: 3, length: 6),
    current: Bool = true, accepted: Bool = true, after: String? = "🙂 Привет!"
  ) {
    var writes = [String]()
    let actual = replaceOnce(
      value: field, target: target, original: "Ghbdtn", result: "Привет",
      stillSelected: { current },
      write: {
        writes.append($0)
        return accepted
      },
      readBack: { after })
    precondition(actual == outcome)
    precondition(writes == (outcome == .cancelled ? [] : ["Привет"]))
  }
  check(.confirmed)
  check(.cancelled, current: false)
  check(.cancelled, target: CFRange(location: 2, length: 6))
  check(.cancelled, target: CFRange(location: Int.max, length: 6))
  check(.unconfirmed, accepted: false)
  check(.unconfirmed, after: nil)
  check(.unconfirmed, after: field)
  check(.unconfirmed, after: "🙂 Привет?")
  precondition(
    replaceOnce(
      value: "aßb", target: CFRange(location: 1, length: 1),
      original: "ß", result: "SS", stillSelected: { true },
      write: { $0 == "SS" }, readBack: { "aSSb" }) == .confirmed)
}

@MainActor
func checkEditing() async {
  await Editor().checkFocusRecovery()
  testReplacement()
  checkManualSelection()
  checkMultilineOffsets()
  let phrase = "'nj kbim lkz 'njuj ghbkj;tybz&"
  let line = flip(phrase)
  precondition(line == "это лишь для этого приложения?")
  precondition(flip("A&B") == "Ф&И")
  for offset in [0, 5] {
    precondition(
      WriteRoute.route(
        result: line, target: NSRange(location: offset, length: phrase.utf16.count),
        length: offset + phrase.utf16.count, selectedWritable: true, valueWritable: false)
        == .wordInput)
  }
  let sample = "qwewqe ewr qwewq"
  for field in ["qwewqe", sample] {
    let fullRange = NSRange(location: 0, length: field.utf16.count)
    precondition(
      WriteRoute.route(
        result: flip(field), target: fullRange, length: field.utf16.count, selectedWritable: false,
        valueWritable: true) == .entireField)
    precondition(
      WriteRoute.route(
        result: flip(field), target: fullRange, length: field.utf16.count, selectedWritable: true,
        valueWritable: true) == .wordInput)
  }
  for (offset, size, converted) in [(7, 3, "уцк"), (11, 5, "йцуцй")] {
    let left = (sample as NSString).substring(to: offset + size)
    let target = correctionRange(left, offset + size, Boundary("qwewqe", 6))!
    precondition(target == NSRange(location: offset, length: size))
    precondition(WordInput.canSelectWord(sample, target: target))
    for direct in [false, true] {
      precondition(
        WriteRoute.route(
          result: converted, target: target, length: left.utf16.count, selectedWritable: direct,
          valueWritable: true) == .wordInput)
    }
    precondition(
      WriteRoute.route(
        result: "a\nb", target: target, length: left.utf16.count, selectedWritable: false,
        valueWritable: true) == nil)
    precondition(flip((sample as NSString).substring(with: target)) == converted)
  }
  precondition(WordInput.canSelectWord(sample, target: NSRange(location: 0, length: 6)))
  precondition(!WordInput.canSelectWord(sample, target: NSRange(location: 8, length: 2)))
  for prefix in ["", "wqewq\n", "wqewq\nqwe\n", "🙂\r\nqwe\r\n"] {
    let line = prefix + "wqewqrweq"
    let span = correctionRange(line, line.utf16.count, nil)!
    precondition(span == NSRange(location: prefix.utf16.count, length: 9))
    precondition(WordInput.canSelectWord(line, target: span))
  }
  let arrows = WordInput.selectWordEvents()!
  for event in [arrows.0, arrows.1] {
    precondition(
      event.flags == [.maskShift, .maskAlternate]
        && event.getIntegerValueField(.keyboardEventKeycode) == 123)
    precondition(event.getIntegerValueField(.eventSourceUserData) == WordInput.marker)
  }
  for prefix in ["", "🙂 "] {
    for separator in [" ", "  ", "\u{00a0}"] {
      let first = NSRange(location: prefix.utf16.count, length: 6)
      let start = NSRange(location: first.location, length: 0)
      let end = NSRange(location: first.upperBound, length: 0)
      precondition(replacementPosition(start, changed: first, collapse: true) == end)
      precondition(replacementPosition(first, changed: first, collapse: true) == end)
      precondition(replacementPosition(end, changed: first, collapse: true) == end)
      let other = NSRange(location: first.location, length: 1)
      precondition(replacementPosition(other, changed: first, collapse: true) == nil)
      precondition(replacementPosition(start, changed: first, collapse: false) == nil)
      precondition(replacementPosition(end, changed: first, collapse: false) == first)
      precondition(
        replacementPosition(
          NSRange(location: first.location + 1, length: 0), changed: first, collapse: true) == nil)
      let text = prefix + flip("йцуйцу") + separator + "руддщ"
      let second = correctionRange(text, text.utf16.count, Boundary("qweqwe", end.location))!
      precondition(second == NSRange(location: end.location + separator.utf16.count, length: 5))
      let word = (text as NSString).substring(with: second)
      precondition(
        (text as NSString).replacingCharacters(in: second, with: flip(word)) == prefix + "qweqwe"
          + separator + "hello")
      precondition(
        replacementPosition(
          NSRange(location: second.location, length: 0), changed: second, collapse: true)?.location
          == text.utf16.count)
    }
  }
  precondition(WordInput.events("abc\n") == nil && WordInput.events("x\t") == nil)
  precondition(WordInput.events(String(repeating: "a", count: 21)) != nil)
  for text in ["qweqwe", "Привет", "йцуйцу ", line, phrase, String(repeating: line, count: 30)] {
    let (down, up) = WordInput.events(text)!
    precondition(down.type == .keyDown && up.type == .keyUp && down.flags.isEmpty)
    var buf = [UniChar](repeating: 0, count: text.utf16.count)
    var count = 0
    down.keyboardGetUnicodeString(
      maxStringLength: text.utf16.count, actualStringLength: &count, unicodeString: &buf)
    precondition(String(utf16CodeUnits: buf, count: count) == text)
  }
  var checks = 0
  let delayed = await waitForEditor {
    checks += 1
    return checks == 4 ? .ready : .pending
  }
  precondition(delayed && checks == 4)
  let moved = await waitForEditor {
    checks += 1
    return .changed
  }
  precondition(!moved && checks == 5)
  let expired = await waitForEditor { .pending }
  precondition(!expired)
  let full = NSRange(location: 0, length: 6)
  precondition(
    WriteRoute.route(
      result: "a\nb", target: full, length: 6, selectedWritable: true, valueWritable: true)
      == .selection)
  precondition(
    WriteRoute.route(
      result: "a\nb", target: full, length: 6, selectedWritable: false, valueWritable: true)
      == .entireField)
  precondition(
    WriteRoute.route(
      result: "a\nb", target: full, length: 7, selectedWritable: false, valueWritable: true) == nil)
  precondition(
    WriteRoute.route(
      result: "a\nb", target: full, length: 6, selectedWritable: false, valueWritable: false) == nil
  )
  let previous = LastEdit(
    location: 3, length: 2, document: "🙂 юю".hashValue, original: "..", boundary: nil)
  precondition(previous.matches("🙂 юю", NSRange(location: 5, length: 0)))
  precondition(previous.matches("🙂 юю", NSRange(location: 3, length: 2)))
  precondition(!previous.matches("🙂 юя", NSRange(location: 5, length: 0)))
  precondition(!previous.matches("🙂 юю", NSRange(location: 4, length: 0)))
}

func checkMultilineOffsets() {
  for (prefix, word, expected, missing) in [
    ("qweqw\n", "йцу", "qwe", 1),
    ("qweqw\nйцу\n", "йцуцйу", "qwewqe", 2),
    ("🙂\r\nйцу\r\n", "йцуцйу", "qwewqe", 2),
  ] {
    let value = prefix + word
    let caret = value.utf16.count - missing
    let old = NSRange(location: caret, length: 0)
    let pos = NSRange(location: caret - word.utf16.count, length: word.utf16.count)
    let plan = WordSelection.plan(
      value, old: old, span: Range(old, in: value)!, layout: true,
      prior: nil, repeatPrior: false, count: { caret })!
    let verified = WordSelection.verifiedTail(value, caret: caret, actual: pos, selected: word)!
    precondition(verified.editor == pos && verified.document == plan.document)
    precondition(
      value.replacingCharacters(in: Range(plan.document, in: value)!, with: flip(word)) == prefix
        + expected)
    precondition(
      WordSelection.verifiedTail(value, caret: caret, actual: pos, selected: "xxx") == nil)
    precondition(WordSelection.verifiedTail(value, caret: caret, actual: pos, selected: nil) == nil)
  }
}
