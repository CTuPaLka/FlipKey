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
  var windowField: ((AXUIElement) -> AXUIElement?)?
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

  // Electron exposes its accessibility tree on request. Only ask the
  // foreground process, never change system settings or disable other clients.
  static func exposeTree(_ app: AXUIElement) -> AXError {
    return requestTree { attribute in
      AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanTrue)
    }
  }

  // Some Chromium hosts implement only AXEnhancedUserInterface.
  // Never retry permission errors, timeouts or successful requests.
  static func requestTree(_ enable: (String) -> AXError) -> AXError {
    let result = enable("AXManualAccessibility")
    guard result == .attributeUnsupported, !Task.isCancelled else { return result }
    return enable("AXEnhancedUserInterface")
  }

  func resolve(onMissing: ((AXUIElement) -> Void)? = nil) -> FocusResult {
    let moved = FocusResult.stop("Изменилось активное приложение")
    guard pid > 0, active() else { return moved }
    let system = AXUIElementCreateSystemWide()
    let (error, field) = read(system)
    if error == .apiDisabled { return .stop("Проверьте разрешение «Универсальный доступ»") }
    if let field { return validate(field) }
    // Only the foreground process may supply the field.
    guard active(), !Task.isCancelled else { return moved }
    let app = AXUIElementCreateApplication(pid)
    let (appError, local) = read(app)
    if appError == .apiDisabled { return .stop("Проверьте разрешение «Универсальный доступ»") }
    if let local { return validate(local) }
    guard active() else { return moved }
    if error == .noValue, appError == .noValue {
      guard !Task.isCancelled else { return .stop("Операция отменена") }
      if let candidate = windowField?(app) { return validate(candidate) }
      guard active(), !Task.isCancelled else { return moved }
      onMissing?(app)
      return .retry("Редактор не сообщил активное поле")
    }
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
  private func lookup(_ pid: pid_t, known: AXUIElement? = nil) -> FocusLookup {
    var result = FocusLookup(
      pid: pid,
      active: {
        NSRunningApplication(processIdentifier: pid)?.isActive == true
      }
    )
    result.windowField = { WindowFocus.find($0, known: known) }
    return result
  }

  func focused(_ pid: pid_t) -> AXUIElement? {
    guard !Task.isCancelled, let known = commandField,
      case .found(let field) = lookup(pid, known: known).resolve()
    else { return nil }
    return field
  }

  // Retry only before taking a text snapshot. No selection, typing or write is replayed.
  func initialFocus(
    _ request: EditRequest, probe: FocusLookup? = nil,
    expose: @escaping (AXUIElement) -> AXError = FocusLookup.exposeTree
  ) async -> FocusResult {
    let deadline = ContinuousClock.now + .milliseconds(800)
    var last = FocusResult.stop("Операция отменена")
    let source = probe ?? lookup(request.pid)
    var activation: AXError?
    var missing = false
    for delay in [0, 50, 120, 220] {
      if delay > 0 {
        do { try await Task.sleep(for: .milliseconds(delay)) } catch {
          return .stop("Операция отменена")
        }
      }
      guard !Task.isCancelled, generation == request.generation else {
        return .stop("Операция отменена")
      }
      if ContinuousClock.now >= deadline { break }
      missing = false
      last = source.resolve { app in
        missing = true
        if activation == nil { activation = expose(app) }
      }
      if activation == .apiDisabled {
        return .stop("Проверьте разрешение «Универсальный доступ»")
      }
      if case .retry = last { continue }
      return last
    }
    if let activation, missing {
      if activation == .success {
        return .retry("Запрос принят, поле не найдено · AX -25212")
      }
      if activation == .notImplemented || activation == .attributeUnsupported {
        return .retry("Редактор не показывает фокус · AX -25212 / \(activation.rawValue)")
      }
      return .retry("Нет фокуса · AX -25212 / запрос \(activation.rawValue)")
    }
    return last
  }
}
