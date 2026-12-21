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
    guard let value = fieldText(e)
    else { return EditResult("Нельзя проверить текст поля") }
    let prior = previous.flatMap { CFEqual(e, $0.0) && q.layout ? $0.1 : nil }
    let undo = prior.flatMap { q.remember && $0.matches(value, old) ? $0.original : nil }
    // A repeated correction still targets the whole former selection.
    let repeatSelection = prior.map { $0.boundary == nil && $0.matches(value, old) } ?? false
    guard
      var plan = selectionPlan(
        e, value: value, old: old, layout: q.layout,
        prior: prior, repeatPrior: undo != nil || repeatSelection),
      let part = Range(plan.document, in: value),
      String.Index(part.lowerBound, within: value) != nil,
      String.Index(part.upperBound, within: value) != nil
    else {
      return EditResult(old.length > 0 ? "Не удалось сверить выделение с текстом" : "Нет слова")
    }
    var target = plan.editor
    var s = String(value[part])
    if old.length == 0 && q.protect && undo == nil && needsExplicitSelection(s) {
      return EditResult("Выделите фрагмент кода вручную")
    }
    var result = undo ?? (q.layout ? flip(s) : change(s, q.mode))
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
    if old.length == 0 && route != .entireField {
      let nativeWord = route == .wordInput && WordInput.canSelectWord(value, target: plan.document)
      if nativeWord {
        guard let pair = WordInput.selectWordEvents(), q.pid > 0, sameField(), range(e) == old,
          CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty,
          !Task.isCancelled
        else { return cancelled }
        WordInput.send(pair, to: q.pid)
      } else {
        guard !Task.isCancelled, select(target) else { return EditResult("Слово не выделено") }
      }
      let (selection, reason) = await confirmWord(
        q, value: value, old: old, plan: plan,
        original: s, native: nativeWord && undo == nil && !repeatSelection)
      guard let selection else {
        if generation == q.generation, same(target, value), old.length == 0 { _ = select(old) }
        if generation == q.generation, !Task.isCancelled, let pos = range(e),
          pos != target,
          pos.length > 0, pos.upperBound == old.location,
          nativeWord || pos.location > target.location, same(pos, value)
        {
          _ = select(old)
        }
        return EditResult(reason)
      }
      target = selection.editor
      if plan.document != selection.document, let full = Range(selection.document, in: value) {
        plan = selection
        s = String(value[full])
        result = flip(s)
        guard result != s, WordInput.accepts(result) else {
          if same(target, value) { _ = select(old) }
          return EditResult("Нет изменений")
        }
      }
    }
    guard let finalSpan = Range(plan.document, in: value) else { return cancelled }
    let expected = value.replacingCharacters(in: finalSpan, with: result)
    var submitted = false
    var observed: String?
    var outcome = replaceOnce(
      value: value, target: CFRange(location: plan.document.location, length: plan.document.length),
      original: s,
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
      if outcome == .cancelled { return EditResult("Перед заменой изменились поле или выделение") }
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
          original: q.remember && target.length <= 4096 ? s : nil, boundary: marker,
          documentOffset: plan.document.location))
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
