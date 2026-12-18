import Carbon
import Cocoa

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
  static func followsSpace(_ value: String, target: NSRange) -> Bool {
    guard let span = Range(target, in: value), span.lowerBound > value.startIndex,
      !span.isEmpty, value[span].allSatisfy({ $0.isLetter || $0.isNumber })
    else { return false }
    let separator = value[value.index(before: span.lowerBound)]
    return separator == " " || separator == "\u{00a0}"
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

  static func choose(selectedWritable: Bool, valueWritable: Bool, target: NSRange, length: Int)
    -> Self?
  {
    if selectedWritable { return .selection }
    guard valueWritable, length > 0, target == NSRange(location: 0, length: length) else {
      return nil
    }
    return .entireField
  }

  static func route(
    result: String, target: NSRange, length: Int, selectedWritable: Bool, valueWritable: Bool
  ) -> WriteRoute? {
    let full = target == NSRange(location: 0, length: length)
    if full && !selectedWritable && valueWritable { return .entireField }
    if WordInput.accepts(result) {
      return .wordInput
    }
    return WriteRoute.choose(
      selectedWritable: selectedWritable, valueWritable: valueWritable, target: target,
      length: length)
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
func replacementPosition(_ position: NSRange, changed: NSRange, automatic: Bool) -> NSRange? {
  let end = NSRange(location: changed.upperBound, length: 0)
  if position == end || position == changed { return automatic ? end : changed }
  if automatic && position == NSRange(location: changed.location, length: 0) { return end }
  return nil
}

struct LastEdit {
  let location: Int
  let length: Int
  let document: Int
  let original: String?
  let boundary: Boundary?
  func matches(_ value: String, _ selection: NSRange) -> Bool {
    guard value.utf16.count >= location + length, value.hashValue == document else { return false }
    return selection == NSRange(location: location, length: length)
      || (selection.length == 0 && selection.location == location + length)
  }
}

// Only this actor owns AX handles. A cancelled operation may finish cleanup,
// but may never start an additional text write.
actor Editor {
  private var previous: (AXUIElement, LastEdit)?
  private var serial: UInt64 = 0
  private var expiry: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var commandField: AXUIElement?
  func forget(_ version: UInt64) {
    guard version >= generation else { return }
    generation = version
    previous = nil
    commandField = nil
    expiry?.cancel()
  }
  private func expire(_ token: UInt64) {
    if serial == token { previous = nil }
  }
  private func remember(_ e: AXUIElement, _ edit: LastEdit) {
    serial &+= 1
    previous = (e, edit)
    expiry?.cancel()
    expiry = Task { [weak self, token = serial] in
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      await self?.expire(token)
    }
  }
  private func focused(_ pid: pid_t) -> AXUIElement? {
    let system = AXUIElementCreateSystemWide()
    guard let obj = readAX(system, kAXFocusedUIElementAttribute),
      CFGetTypeID(obj) == AXUIElementGetTypeID()
    else { return nil }
    let e = obj as! AXUIElement
    var actual: pid_t = 0
    guard AXUIElementGetPid(e, &actual) == .success, actual == pid else { return nil }
    return e
  }
  private func permitted(_ e: AXUIElement) -> Bool {
    guard let role = readAX(e, kAXRoleAttribute) as? String,
      ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
    else { return false }
    var sub: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(e, kAXSubroleAttribute as CFString, &sub)
    if error == .attributeUnsupported || error == .noValue { return true }
    guard error == .success, let name = sub as? String else { return false }
    return name != kAXSecureTextFieldSubrole
  }
  private func range(_ e: AXUIElement) -> NSRange? {
    var r = CFRange()
    guard let v = readAX(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID(),
      AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0,
      r.location <= Int.max - r.length
    else { return nil }
    return NSRange(location: r.location, length: r.length)
  }
  private func writable(_ e: AXUIElement, _ key: String) -> Bool {
    var allowed = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(e, key as CFString, &allowed) == .success
      && allowed.boolValue
  }
  private func string(_ e: AXUIElement, range: NSRange) -> String? {
    var span = CFRange(location: range.location, length: range.length)
    var v: CFTypeRef?
    guard let parameter = AXValueCreate(.cfRange, &span),
      AXUIElementCopyParameterizedAttributeValue(
        e, kAXStringForRangeParameterizedAttribute as CFString, parameter, &v) == .success,
      let text = v as? String, text.utf16.count == range.length
    else { return nil }
    return text
  }
  private func fieldText(_ e: AXUIElement) -> String? {
    if let value = readAX(e, kAXValueAttribute) as? String { return value }
    guard let length = readAX(e, kAXNumberOfCharactersAttribute) as? Int,
      (1...1_000_000).contains(length)
    else { return nil }
    return string(e, range: NSRange(location: 0, length: length))
  }

  private func currentText(_ pid: pid_t) -> String? {
    guard let field = commandField, let current = focused(pid),
      CFEqual(field, current), permitted(field)
    else { return nil }
    return fieldText(field)
  }

  private func selectionMatches(
    _ pid: pid_t, _ target: NSRange, _ value: String, _ original: String
  ) -> Bool {
    guard !Task.isCancelled, let field = commandField, let text = currentText(pid),
      text.utf16.elementsEqual(value.utf16),
      let selected = (readAX(field, kAXSelectedTextAttribute) as? String)
        ?? string(field, range: target),
      selected.utf16.elementsEqual(original.utf16),
      range(field) == target, let current = focused(pid), CFEqual(field, current)
    else { return false }
    return !Task.isCancelled
  }

  // Keep AX handles actor-isolated even in synchronous verification callbacks.
  private func writeSelection(_ text: String, route: WriteRoute, pid: pid_t, target: NSRange)
    -> Bool
  {
    guard !Task.isCancelled, let field = commandField, permitted(field), !Task.isCancelled else {
      return false
    }
    if route == .wordInput {
      guard let (down, up) = WordInput.events(text), pid > 0, let now = focused(pid),
        CFEqual(field, now),
        range(field) == target,
        CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty,
        !Task.isCancelled
      else { return false }
      WordInput.send((down, up), to: pid)
      return true
    }
    return AXUIElementSetAttributeValue(
      field, (route != .entireField ? kAXSelectedTextAttribute : kAXValueAttribute) as CFString,
      text as CFString) == .success
  }

  // A Chromium re-render can collapse the selection after the source changes.
  // Re-check once, only while this same command still owns the field.
  func settleCaret(_ q: EditRequest) async {
    guard q.layout, !Task.isCancelled, let (field, edit) = previous,
      edit.boundary != nil, let commandField, CFEqual(field, commandField)
    else { return }
    do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
    guard !Task.isCancelled, generation == q.generation,
      let text = currentText(q.pid), text.hashValue == edit.document,
      let pos = range(field),
      let desired = replacementPosition(
        pos, changed: NSRange(location: edit.location, length: edit.length), automatic: true),
      pos != desired, !Task.isCancelled
    else { return }
    _ = selectRange(field, CFRange(location: desired.location, length: 0))
  }

  func run(_ q: EditRequest, repeatCommand: Bool) async -> EditResult {
    let cancelled = EditResult("Операция отменена")
    guard !Task.isCancelled, q.generation >= generation else { return cancelled }
    if q.generation != generation { forget(q.generation) }
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.18)
    guard let e = focused(q.pid) else { return EditResult("Не найдено активное поле") }
    guard permitted(e) else { return EditResult("Поле защищено или имеет неподдерживаемую роль") }
    guard let old = range(e) else { return EditResult("Редактор не показывает позицию курсора") }
    if repeatCommand {
      guard let commandField, CFEqual(commandField, e) else { return cancelled }
    }
    commandField = e
    if old.length == 0 && (!q.word || old.location == 0) { return EditResult("Нет выделения") }
    guard let value = fieldText(e), old.upperBound <= value.utf16.count,
      let span = Range(old, in: value)
    else { return EditResult("Нельзя проверить текст поля") }
    let prior = previous.flatMap { CFEqual(e, $0.0) && q.layout ? $0.1 : nil }
    let undo = prior.flatMap { q.remember && $0.matches(value, old) ? $0.original : nil }
    let target: NSRange
    if old.length > 0 {
      target = old
    } else if undo != nil, let prior {
      target = NSRange(location: prior.location, length: prior.length)
    } else {
      let left = String(value[..<span.lowerBound])
      guard
        let r = q.layout
          ? correctionRange(left, old.location, prior?.boundary)
          : suffixRange(left, old.location, nil)
      else { return EditResult("Нет слова") }
      target = r
    }
    guard let part = Range(target, in: value), String.Index(part.lowerBound, within: value) != nil,
      String.Index(part.upperBound, within: value) != nil
    else { return cancelled }
    let s = String(value[part])
    if old.length == 0 && q.protect && undo == nil && needsExplicitSelection(s) {
      return EditResult("Выделите фрагмент кода вручную")
    }
    let result = undo ?? (q.layout ? flip(s) : change(s, q.mode))
    guard result != s else { return EditResult("Нет изменений") }
    let direct = writable(e, kAXSelectedTextAttribute)
    guard
      let route = WriteRoute.route(
        result: result, target: target, length: value.utf16.count,
        selectedWritable: direct, valueWritable: !direct && writable(e, kAXValueAttribute))
    else { return EditResult("Недоступна частичная замена. Выделите весь текст") }
    for _ in 0..<80 {
      if CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty { break }
      do { try await Task.sleep(for: .milliseconds(25)) } catch { return cancelled }
    }
    guard CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty else {
      return EditResult("Отпустите клавиши")
    }
    func sameField() -> Bool {
      guard let now = focused(q.pid), CFEqual(e, now), permitted(e) else { return false }
      return true
    }
    func same(_ r: NSRange, _ text: String) -> Bool {
      guard sameField(), let v = fieldText(e),
        v.utf16.elementsEqual(text.utf16)
      else { return false }
      return range(e) == r
    }
    func select(_ r: NSRange) -> Bool {
      selectRange(e, CFRange(location: r.location, length: r.length))
    }
    guard !Task.isCancelled, same(old, value), !Task.isCancelled else { return cancelled }
    let expected = value.replacingCharacters(in: part, with: result)
    if old.length == 0 && route != .entireField {
      let nativeWord = route == .wordInput && WordInput.followsSpace(value, target: target)
      if nativeWord {
        guard let pair = WordInput.selectWordEvents(), q.pid > 0, sameField(), range(e) == old,
          CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty,
          !Task.isCancelled
        else { return cancelled }
        WordInput.send(pair, to: q.pid)
      } else {
        guard !Task.isCancelled, select(target) else { return EditResult("Слово не выделено") }
      }
      let selected = await waitForEditor {
        guard let current = self.currentText(q.pid), current.utf16.elementsEqual(value.utf16),
          let field = self.commandField, let pos = self.range(field)
        else { return .changed }
        if pos == old || (pos.length == 0 && pos.location == target.location) { return .pending }
        guard pos == target else { return .changed }
        return self.selectionMatches(q.pid, target, value, s) ? .ready : .pending
      }
      guard selected else {
        if generation == q.generation, same(target, value), old.length == 0 { _ = select(old) }
        if nativeWord, generation == q.generation, !Task.isCancelled, let pos = range(e),
          pos != target,
          pos.length > 0, pos.upperBound == old.location, same(pos, value)
        {
          _ = select(old)
        }
        return EditResult(
          nativeWord ? "Редактор не подтвердил границы слова" : "Редактор не подтвердил выделение")
      }
    }
    var submitted = false
    var observed: String?
    var outcome = replaceOnce(
      value: value, target: CFRange(location: target.location, length: target.length), original: s,
      result: result,
      stillSelected: {
        if route != .entireField { return selectionMatches(q.pid, target, value, s) }
        guard let field = commandField, let current = currentText(q.pid) else { return false }
        return current.utf16.elementsEqual(value.utf16) && range(field) == old && !Task.isCancelled
      },
      write: {
        submitted = writeSelection($0, route: route, pid: q.pid, target: target)
        return submitted
      },
      readBack: {
        observed = currentText(q.pid)
        return observed
      })
    if submitted, outcome == .unconfirmed, observed?.utf16.elementsEqual(value.utf16) == true {
      let confirmed = await waitForEditor {
        guard let now = self.currentText(q.pid) else { return .changed }
        if now.utf16.elementsEqual(expected.utf16) { return .ready }
        return now.utf16.elementsEqual(value.utf16) ? .pending : .changed
      }
      if confirmed { outcome = .confirmed }
    }
    if generation == q.generation { previous = nil }
    guard outcome == .confirmed else {
      if generation == q.generation && route != .entireField && old.length == 0
        && same(target, value)
      {
        _ = select(old)
      }
      if outcome == .cancelled { return cancelled }
      if !submitted { return EditResult("Редактор отклонил запись") }
      if observed?.utf16.elementsEqual(value.utf16) == true {
        return EditResult(
          route == .wordInput
            ? "Редактор не подтвердил ввод слова" : "Редактор не подтвердил запись AX")
      }
      return EditResult("Проверьте текст — ответ редактора отличается")
    }
    let changed = NSRange(location: target.location, length: result.utf16.count)
    let language = q.layout ? englishTarget(s) : nil
    guard !Task.isCancelled, sameField(), let position = range(e) else { return cancelled }
    guard let desired = replacementPosition(position, changed: changed, automatic: old.length == 0)
    else {
      return EditResult("Текст изменён, курсор перемещён", language, success: true)
    }
    if position != desired {
      guard same(position, expected), !Task.isCancelled, select(desired) else {
        return EditResult("Текст изменён, проверьте выделение", language, success: true)
      }
    }
    let positioned = await waitForEditor {
      guard let current = self.currentText(q.pid), current.utf16.elementsEqual(expected.utf16),
        let field = self.commandField, let pos = self.range(field)
      else { return .changed }
      if pos == desired { return .ready }
      return pos == position ? .pending : .changed
    }
    guard positioned else {
      guard !Task.isCancelled, sameField() else { return cancelled }
      return EditResult("Текст изменён, проверьте выделение", language, success: true)
    }
    if q.layout {
      let core = withoutSpaces(result)
      let marker = old.length == 0 ? Boundary(core, target.location + core.utf16.count) : nil
      remember(
        e,
        LastEdit(
          location: target.location, length: changed.length, document: expected.hashValue,
          original: q.remember && target.length <= 4096 ? s : nil, boundary: marker))
    }
    return EditResult(
      q.layout ? "Текст исправлен" : "Регистр изменён", q.layout ? englishTarget(s) : nil,
      success: true)
  }
}
