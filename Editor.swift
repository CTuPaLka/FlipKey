import Carbon
import Cocoa

func readAX(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
  var v: CFTypeRef?
  AXUIElementCopyAttributeValue(e, k as CFString, &v)
  return v
}
func selectRange(_ e: AXUIElement, _ r: CFRange) -> Bool {
  var x = r
  return AXUIElementSetAttributeValue(
    e, "AXSelectedTextRange" as CFString, AXValueCreate(.cfRange, &x)!) == .success
}
// Only this actor owns AX handles. A cancelled operation may finish cleanup,
// but may never start an additional text write.
actor Editor {
  var previous: (AXUIElement, LastEdit)?
  private var serial: UInt64 = 0
  private var expiry: Task<Void, Never>?
  private(set) var generation: UInt64 = 0
  var commandField: AXUIElement?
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
  func remember(_ e: AXUIElement, _ edit: LastEdit) {
    serial &+= 1
    previous = (e, edit)
    expiry?.cancel()
    expiry = Task { [weak self, token = serial] in
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      await self?.expire(token)
    }
  }
  func focused(_ pid: pid_t) -> AXUIElement? {
    let system = AXUIElementCreateSystemWide()
    guard let obj = readAX(system, kAXFocusedUIElementAttribute),
      CFGetTypeID(obj) == AXUIElementGetTypeID()
    else { return nil }
    let e = obj as! AXUIElement
    var actual: pid_t = 0
    guard AXUIElementGetPid(e, &actual) == .success, actual == pid else { return nil }
    return e
  }
  func permitted(_ e: AXUIElement) -> Bool {
    guard let role = readAX(e, kAXRoleAttribute) as? String,
      ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
    else { return false }
    var sub: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(e, kAXSubroleAttribute as CFString, &sub)
    if error == .attributeUnsupported || error == .noValue { return true }
    guard error == .success, let name = sub as? String else { return false }
    return name != kAXSecureTextFieldSubrole
  }
  func range(_ e: AXUIElement) -> NSRange? {
    var r = CFRange()
    guard let v = readAX(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID(),
      AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0,
      r.location <= Int.max - r.length
    else { return nil }
    return NSRange(location: r.location, length: r.length)
  }
  func writable(_ e: AXUIElement, _ key: String) -> Bool {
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
  func fieldText(_ e: AXUIElement) -> String? {
    if let value = readAX(e, kAXValueAttribute) as? String { return value }
    guard let length = readAX(e, kAXNumberOfCharactersAttribute) as? Int,
      (1...1_000_000).contains(length)
    else { return nil }
    return string(e, range: NSRange(location: 0, length: length))
  }

  func currentText(_ pid: pid_t) -> String? {
    guard let field = commandField, let current = focused(pid),
      CFEqual(field, current), permitted(field)
    else { return nil }
    return fieldText(field)
  }

  func selectionMatches(
    _ pid: pid_t, _ target: NSRange, _ value: String, _ original: String
  ) -> Bool {
    guard !Task.isCancelled, let field = commandField, let text = currentText(pid),
      text.utf16.elementsEqual(value.utf16)
    else { return false }
    var selected = readAX(field, kAXSelectedTextAttribute) as? String
    if selected == nil { selected = string(field, range: target) }
    guard let selected, selected.utf16.elementsEqual(original.utf16),
      range(field) == target, let current = focused(pid), CFEqual(field, current)
    else { return false }
    return !Task.isCancelled
  }

  // Keep AX handles actor-isolated even in synchronous verification callbacks.
  func writeSelection(_ text: String, route: WriteRoute, pid: pid_t, target: NSRange)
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

}
