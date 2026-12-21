import Cocoa

// AXValue can contain paragraph separators that are absent from AX text offsets.
// Keep document coordinates for read-back and AX coordinates for selection/caret.
struct WordSelection {
  let document: NSRange
  let editor: NSRange

  static func plan(
    _ value: String, old: NSRange, span: Range<String.Index>, layout: Bool,
    prior: LastEdit?, repeatPrior: Bool, count: () -> Int?
  ) -> Self? {
    if old.length > 0 { return Self(document: old, editor: old) }
    if layout, old.location != value.utf16.count,
      let tail = trailing(value, caret: old.location),
      count() == old.location, !repeatPrior || prior?.length == tail.editor.length
    {
      return tail
    }
    if repeatPrior, let prior {
      let target = NSRange(location: prior.location, length: prior.length)
      return Self(document: target, editor: target)
    }
    let left = String(value[..<span.lowerBound])
    let target =
      layout
      ? correctionRange(left, old.location, prior?.boundary)
      : suffixRange(left, old.location, nil)
    guard let target else { return nil }
    return Self(document: target, editor: target)
  }

  static func trailing(_ value: String, caret: Int) -> Self? {
    guard caret > 0, caret < value.utf16.count, let word = last(value), word.length <= caret,
      WordInput.canSelectWord(value, target: word),
      let span = Range(word, in: value)
    else { return nil }
    let prefix = value[..<span.lowerBound]
    let breaks = prefix.reduce(0) { $0 + ($1.isNewline ? String($1).utf16.count : 0) }
    guard breaks > 0, abs(value.utf16.count - caret) <= breaks else { return nil }
    return Self(document: word, editor: NSRange(location: caret - word.length, length: word.length))
  }

  // Never infer a different target from a partial selection or the offset alone.
  static func verifiedTail(
    _ value: String, caret: Int, actual: NSRange,
    selected: String?
  ) -> Self? {
    guard let selected, actual.upperBound == caret, actual.length == selected.utf16.count,
      let tail = trailing(value, caret: caret), actual == tail.editor,
      let span = Range(tail.document, in: value),
      selected.utf16.elementsEqual(value[span].utf16)
    else { return nil }
    return tail
  }
}

extension Editor {
  func confirmWord(
    _ q: EditRequest, value: String, old: NSRange, plan: WordSelection,
    original: String, native: Bool
  ) async -> (WordSelection?, String) {
    let target = plan.editor
    var matched: WordSelection?
    var reason = "Редактор не выделил слово"
    let ready = await waitForEditor {
      guard let field = self.commandField, let current = self.currentText(q.pid),
        current.utf16.elementsEqual(value.utf16), let pos = self.range(field)
      else {
        reason = "Изменилось поле или содержимое"
        return .changed
      }
      if pos.length == 0 { return .pending }
      if pos == target, self.selectionMatches(q.pid, target, value, original) {
        matched = plan
        return .ready
      }
      if native, q.layout, pos.upperBound == old.location,
        let tail = WordSelection.verifiedTail(
          value, caret: old.location, actual: pos,
          selected: readAX(field, kAXSelectedTextAttribute) as? String)
      {
        matched = tail
        return .ready
      }
      reason =
        pos == target
        ? "Текст выделения не совпал · длина \(pos.length)"
        : "Границы слова · ожидалось \(target.location)+\(target.length), получено \(pos.location)+\(pos.length)"
      return .pending
    }
    return (ready ? matched : nil, reason)
  }
}
