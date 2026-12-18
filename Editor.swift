import Carbon
import Cocoa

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
    guard !IsSecureEventInputEnabled(),
      let role = readAX(e, kAXRoleAttribute) as? String,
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
  private func currentText(_ pid: pid_t) -> String? {
    guard let field = commandField, let current = focused(pid),
      CFEqual(field, current), permitted(field)
    else { return nil }
    return readAX(field, kAXValueAttribute) as? String
  }

  private func selectionMatches(
    _ pid: pid_t, _ target: NSRange, _ value: String, _ original: String
  ) -> Bool {
    guard !Task.isCancelled, let field = commandField, let text = currentText(pid),
      text.utf16.elementsEqual(value.utf16),
      let selected = readAX(field, kAXSelectedTextAttribute) as? String,
      selected.utf16.elementsEqual(original.utf16),
      range(field) == target, let current = focused(pid), CFEqual(field, current)
    else { return false }
    return !Task.isCancelled
  }

  // Keep AX handles actor-isolated even in synchronous verification callbacks.
  private func writeSelection(_ text: String) -> Bool {
    guard !Task.isCancelled, let field = commandField else { return false }
    return AXUIElementSetAttributeValue(
      field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
  }

  func run(_ q: EditRequest, repeatCommand: Bool) async -> EditResult {
    let cancelled = EditResult("Операция отменена")
    guard !Task.isCancelled, q.generation >= generation else { return cancelled }
    if q.generation != generation { forget(q.generation) }
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.18)
    guard let e = focused(q.pid), permitted(e), let old = range(e) else {
      return EditResult("Поле не поддерживается")
    }
    if repeatCommand {
      guard let commandField, CFEqual(commandField, e) else { return cancelled }
    }
    commandField = e
    if old.length == 0 && (!q.word || old.location == 0) { return EditResult("Нет выделения") }
    var writable = DarwinBoolean(false)
    guard
      AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &writable)
        == .success, writable.boolValue
    else { return EditResult("Редактор не разрешает замену через Accessibility") }
    guard let value = readAX(e, kAXValueAttribute) as? String, old.upperBound <= value.utf16.count,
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
      guard sameField(), let v = readAX(e, kAXValueAttribute) as? String,
        v.utf16.elementsEqual(text.utf16)
      else { return false }
      return range(e) == r
    }
    func select(_ r: NSRange) -> Bool {
      selectRange(e, CFRange(location: r.location, length: r.length))
    }
    guard !Task.isCancelled, same(old, value), !Task.isCancelled else { return cancelled }
    var expected: String?
    if old.length == 0 {
      guard !Task.isCancelled, select(target) else { return EditResult("Слово не выделено") }
    }
    let outcome = replaceOnce(
      value: value, target: CFRange(location: target.location, length: target.length), original: s,
      result: result,
      stillSelected: { selectionMatches(q.pid, target, value, s) },
      write: { writeSelection($0) },
      readBack: {
        expected = currentText(q.pid)
        return expected
      })
    previous = nil
    guard outcome == .confirmed, let expected else {
      if old.length == 0 && same(target, value) { _ = select(old) }
      return outcome == .cancelled
        ? cancelled : EditResult("Проверьте текст — замена не подтверждена")
    }
    let changed = NSRange(location: target.location, length: result.utf16.count)
    let caret = NSRange(location: changed.upperBound, length: 0)
    let desired = old.length == 0 ? caret : changed
    guard !Task.isCancelled, sameField(), let position = range(e),
      position == caret || position == changed
    else { return EditResult("Текст изменён, курсор перемещён", success: true) }
    if position != desired {
      guard same(position, expected), !Task.isCancelled, select(desired) else {
        return EditResult("Текст изменён, проверьте выделение", success: true)
      }
    }
    guard !Task.isCancelled, same(desired, expected) else { return cancelled }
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
