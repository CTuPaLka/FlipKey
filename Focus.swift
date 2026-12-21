import Cocoa

// No field is cached here. Every verification before a write must read fresh focus.
enum FocusResult {
  case found(AXUIElement)
  case retry(String)
  case stop(String)
}

struct FocusLookup {
  let pid: pid_t
  let active: () -> Bool
  let read: (AXUIElement) -> (AXError, AXUIElement?)

  init(
    pid: pid_t, active: @escaping () -> Bool,
    read: @escaping (AXUIElement) -> (AXError, AXUIElement?) = FocusLookup.readField
  ) {
    self.pid = pid
    self.active = active
    self.read = read
  }

  static func readField(_ owner: AXUIElement) -> (AXError, AXUIElement?) {
    var object: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(
      owner, kAXFocusedUIElementAttribute as CFString, &object)
    guard error == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID()
    else { return (error, nil) }
    return (.success, (object as! AXUIElement))
  }

  func resolve() -> FocusResult {
    let moved = FocusResult.stop("Изменилось активное приложение")
    guard pid > 0, active() else { return moved }
    let system = AXUIElementCreateSystemWide()
    let (error, field) = read(system)
    if error == .apiDisabled { return .stop("Проверьте разрешение «Универсальный доступ»") }
    if let field { return validate(field) }
    // Ask only the original foreground application. Never search windows or editable children.
    guard active(), !Task.isCancelled else { return moved }
    let app = AXUIElementCreateApplication(pid)
    let (appError, local) = read(app)
    if appError == .apiDisabled { return .stop("Проверьте разрешение «Универсальный доступ»") }
    if let local { return validate(local) }
    guard active() else { return moved }
    return .retry("Поле недоступно · AX \(error.rawValue) / \(appError.rawValue)")
  }

  private func validate(_ field: AXUIElement) -> FocusResult {
    var owner: pid_t = 0
    let error = AXUIElementGetPid(field, &owner)
    guard error == .success else {
      return .retry("Не удалось проверить поле · AX \(error.rawValue)")
    }
    guard owner == pid, active() else { return .stop("Фокус в другом приложении") }
    return .found(field)
  }
}

extension Editor {
  private func lookup(_ pid: pid_t) -> FocusResult {
    guard !Task.isCancelled else { return .stop("Операция отменена") }
    return FocusLookup(
      pid: pid,
      active: {
        NSRunningApplication(processIdentifier: pid)?.isActive == true
      }
    ).resolve()
  }

  func focused(_ pid: pid_t) -> AXUIElement? {
    guard case .found(let field) = lookup(pid) else { return nil }
    return field
  }

  // Retry only before taking a text snapshot. No selection, typing or write is replayed.
  func initialFocus(_ request: EditRequest, probe: FocusLookup? = nil) async -> FocusResult {
    let deadline = ContinuousClock.now + .milliseconds(400)
    var last = FocusResult.stop("Операция отменена")
    for delay in [0, 40, 100] {
      if delay > 0 {
        do { try await Task.sleep(for: .milliseconds(delay)) } catch {
          return .stop("Операция отменена")
        }
      }
      guard !Task.isCancelled, generation == request.generation else {
        return .stop("Операция отменена")
      }
      if ContinuousClock.now >= deadline { break }
      if let probe { last = probe.resolve() } else { last = lookup(request.pid) }
      if case .retry = last { continue }
      return last
    }
    return last
  }
}
