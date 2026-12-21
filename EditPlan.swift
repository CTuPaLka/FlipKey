import Cocoa

// Chromium editors can expose a writable AXSelectedText yet ignore the setter.
// Never split a replacement across events or send shortcuts / Return.
enum WordInput {
  static let marker: Int64 = 0x464C_4950_574F_5244
  static func accepts(_ text: String) -> Bool {
    !text.isEmpty
      && text.allSatisfy {
        forward[$0] != nil || backward[$0] != nil || $0.isNumber || $0 == " " || $0 == "\u{00a0}"
          || ($0.isASCII && ($0.isPunctuation || $0.isSymbol))
      }
  }
  // For a whole word after whitespace, let the editor resolve its own offset.
  // The expected AX range and original text still have to match before writing.
  static func canSelectWord(_ value: String, target: NSRange) -> Bool {
    guard let span = Range(target, in: value),
      !span.isEmpty, value[span].allSatisfy({ $0.isLetter || $0.isNumber })
    else { return false }
    if span.lowerBound == value.startIndex { return true }
    let separator = value[value.index(before: span.lowerBound)]
    return separator.isWhitespace
  }
  static func selectWordEvents() -> (CGEvent, CGEvent)? {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: false)
    else { return nil }
    for event in [down, up] {
      event.flags = [.maskShift, .maskAlternate]
      event.setIntegerValueField(.eventSourceUserData, value: marker)
    }
    return (down, up)
  }
  static func send(_ pair: (CGEvent, CGEvent), to pid: pid_t) {
    let (down, up) = pair
    down.postToPid(pid)
    up.postToPid(pid)
  }
  static func events(_ text: String) -> (CGEvent, CGEvent)? {
    guard accepts(text),
      let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
    else { return nil }
    let units = Array(text.utf16)
    for event in [down, up] {
      event.flags = []
      event.setIntegerValueField(.eventSourceUserData, value: marker)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    // Reject truncation before touching the selection. Never split an edit.
    var payload = [UniChar](repeating: 0, count: units.count)
    var count = 0
    down.keyboardGetUnicodeString(
      maxStringLength: units.count, actualStringLength: &count, unicodeString: &payload)
    guard count == units.count, payload == units else { return nil }
    return (down, up)
  }
}

enum WriteRoute: Equatable {
  case selection, entireField, wordInput

  static func route(
    result: String, target: NSRange, length: Int, selectedWritable: Bool, valueWritable: Bool
  ) -> WriteRoute? {
    let full = target == NSRange(location: 0, length: length)
    if full && !selectedWritable && valueWritable { return .entireField }
    if WordInput.accepts(result) {
      return .wordInput
    }
    return selectedWritable ? .selection : nil
  }
}

struct EditRequest: Sendable {
  let pid: pid_t
  let layout: Bool
  let word: Bool
  let protect: Bool
  let remember: Bool
  let mode: Int
  let generation: UInt64
}

struct EditResult: Sendable {
  var message: String
  var english: Bool?
  var success: Bool = false
  init(_ message: String, _ english: Bool? = nil, success: Bool = false) {
    self.message = message
    self.english = english
    self.success = success
  }
}

// A collapsed caret at the start of our own replacement is a known editor
// response. Never move a caret elsewhere or override a different selection.
func replacementPosition(_ position: NSRange, changed: NSRange, collapse: Bool) -> NSRange? {
  let end = NSRange(location: changed.upperBound, length: 0)
  if position == end || position == changed { return collapse ? end : changed }
  if collapse && position == NSRange(location: changed.location, length: 0) { return end }
  return nil
}

struct LastEdit {
  let location: Int
  let length: Int
  let document: Int
  let original: String?
  let boundary: Boundary?
  var documentOffset: Int? = nil
  func matches(_ value: String, _ selection: NSRange) -> Bool {
    guard value.utf16.count >= (documentOffset ?? location) + length, value.hashValue == document else { return false }
    return selection == NSRange(location: location, length: length)
      || (selection.length == 0 && selection.location == location + length)
  }
}

enum ReplacementOutcome {
  case cancelled, unconfirmed, confirmed
}

// The editor may apply a write even if its reply times out. Never retry it.
func replaceOnce(
  value: String, target: CFRange, original: String, result: String,
  stillSelected: () -> Bool, write: (String) -> Bool,
  readBack: () -> String?
) -> ReplacementOutcome {
  guard target.location >= 0, target.length > 0,
    target.length == original.utf16.count,
    target.location <= value.utf16.count - target.length,
    let span = Range(NSRange(location: target.location, length: target.length), in: value),
    String.Index(span.lowerBound, within: value) != nil,
    String.Index(span.upperBound, within: value) != nil,
    value[span].utf16.elementsEqual(original.utf16)
  else { return .cancelled }

  let expected = value.replacingCharacters(in: span, with: result)
  guard stillSelected() else { return .cancelled }
  guard write(result), let after = readBack(),
    after.utf16.elementsEqual(expected.utf16)
  else { return .unconfirmed }
  return .confirmed
}

enum EditorUpdate { case ready, pending, changed }

// AX requests can finish before an editor refreshes its accessibility tree.
// Poll only for the old -> expected transition, never resend an edit.
func waitForEditor(
  isolation: isolated (any Actor)? = #isolation,
  inspect: () -> EditorUpdate
) async -> Bool {
  let deadline = ContinuousClock.now + .milliseconds(320)
  while !Task.isCancelled {
    switch inspect() {
    case .ready: return !Task.isCancelled
    case .changed: return false
    case .pending:
      guard ContinuousClock.now < deadline else { return false }
      do { try await Task.sleep(for: .milliseconds(15)) } catch { return false }
    }
  }
  return false
}
