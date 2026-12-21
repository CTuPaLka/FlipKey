import Cocoa

extension Editor {
  func run(_ q: EditRequest, repeatCommand: Bool) async -> EditResult {
    let cancelled = EditResult("Операция отменена")
    guard !Task.isCancelled, q.generation >= generation else { return cancelled }
    if q.generation != generation { forget(q.generation) }
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.18)
    let e: AXUIElement
    switch await initialFocus(q) {
    case .found(let field): e = field
    case .retry(let reason), .stop(let reason): return EditResult(reason)
    }
    guard !Task.isCancelled, generation == q.generation else { return cancelled }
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
    // A repeated correction still targets the whole former selection.
    let repeatSelection = prior.map { $0.boundary == nil && $0.matches(value, old) } ?? false
    let target: NSRange
    if old.length > 0 {
      target = old
    } else if undo != nil || repeatSelection, let prior {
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
    let canWriteValue = direct ? false : writable(e, kAXValueAttribute)
    guard
      let route = WriteRoute.route(
        result: result, target: target, length: value.utf16.count,
        selectedWritable: direct, valueWritable: canWriteValue)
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
      let nativeWord = route == .wordInput && WordInput.canSelectWord(value, target: target)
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
        if generation == q.generation, !Task.isCancelled, let pos = range(e),
          pos != target,
          pos.length > 0, pos.upperBound == old.location,
          nativeWord || pos.location > target.location, same(pos, value)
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
        guard current.utf16.elementsEqual(value.utf16), range(field) == old else { return false }
        return !Task.isCancelled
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
      if generation == q.generation, route != .entireField, old.length == 0, same(target, value) {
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
    guard
      let desired = replacementPosition(
        position, changed: changed, collapse: q.layout || old.length == 0)
    else {
      return EditResult("Текст изменён, курсор перемещён", language, success: true)
    }
    // The edit is confirmed. Keep the range for a delayed redraw even if AX lags.
    if q.layout {
      let core = withoutSpaces(result)
      let marker =
        old.length == 0 && !repeatSelection
        ? Boundary(core, target.location + core.utf16.count) : nil
      remember(
        e,
        LastEdit(
          location: target.location, length: changed.length, document: expected.hashValue,
          original: q.remember && target.length <= 4096 ? s : nil, boundary: marker))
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
    return EditResult(
      q.layout ? "Текст исправлен" : "Регистр изменён", q.layout ? englishTarget(s) : nil,
      success: true)
  }
}
