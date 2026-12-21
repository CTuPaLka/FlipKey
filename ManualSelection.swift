import Cocoa

extension WordSelection {
  // A selection is authoritative only while its range, text and owning field
  // are unchanged. Never expand a manual range to surrounding word boundaries.
  static func manual(_ value: String, editor: NSRange, selected: String) -> Self? {
    guard editor.location >= 0, editor.length > 0, editor.length == selected.utf16.count,
      editor.length <= value.utf16.count
    else { return nil }

    func matches(_ offset: Int) -> Bool {
      guard offset >= 0, offset <= value.utf16.count - editor.length,
        let span = Range(NSRange(location: offset, length: editor.length), in: value),
        String.Index(span.lowerBound, within: value) != nil,
        String.Index(span.upperBound, within: value) != nil
      else { return false }
      return value[span].utf16.elementsEqual(selected.utf16)
    }
    if matches(editor.location) { return Self(document: editor, editor: editor) }

    // Only reconcile offsets explained by line separators before the selection.
    // Count CRLF in UTF-16. Refuse an ambiguous match rather than picking a copy.
    var offset = 0
    var breaks = 0
    var match: NSRange?
    for ch in value {
      let delta = abs(offset - editor.location)
      if delta <= breaks, matches(offset) {
        guard match == nil else { return nil }
        match = NSRange(location: offset, length: editor.length)
      }
      if offset > editor.location && delta > breaks { break }
      let width = ch.utf16.count
      if ch.isNewline { breaks += width }
      offset += width
    }
    guard let match else { return nil }
    return Self(document: match, editor: editor)
  }
}

extension Editor {
  func selectionPlan(
    _ field: AXUIElement, value: String, old: NSRange, layout: Bool,
    prior: LastEdit?, repeatPrior: Bool
  ) -> WordSelection? {
    if old.length > 0 {
      guard let actual = selectedText(field, old) else { return nil }
      return WordSelection.manual(value, editor: old, selected: actual)
    }
    if repeatPrior, let prior, let offset = prior.documentOffset {
      return WordSelection(
        document: NSRange(location: offset, length: prior.length),
        editor: NSRange(location: prior.location, length: prior.length))
    }
    guard old.location <= value.utf16.count, let span = Range(old, in: value) else { return nil }
    return WordSelection.plan(
      value, old: old, span: span, layout: layout,
      prior: prior, repeatPrior: repeatPrior,
      count: {
        readAX(field, kAXNumberOfCharactersAttribute) as? Int
      })
  }
}
