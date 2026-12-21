import Cocoa

extension Editor {
  func checkFocusRecovery() async {
    let pid = getpid()
    let own = AXUIElementCreateApplication(pid)
    let other = AXUIElementCreateApplication(1)
    let request = EditRequest(
      pid: pid, layout: true, word: true, protect: false,
      remember: false, mode: 0, generation: generation)
    var calls = 0
    let fallback = FocusLookup(pid: pid, active: { true }) { owner in
      calls += 1
      if CFEqual(owner, own) { return (.success, own) }
      return (.cannotComplete, nil)
    }
    guard case .found = fallback.resolve() else { fatalError("Missing per-app fallback") }
    precondition(calls == 2)
    calls = 0
    let delay = FocusLookup(pid: pid, active: { true }) { _ in
      calls += 1
      if calls < 3 { return (.noValue, nil) }
      return (.success, own)
    }
    guard
      case .found = await initialFocus(
        request, probe: delay, expose: { _ in .attributeUnsupported })
    else { fatalError("No retry") }
    precondition(calls == 3)
    calls = 0
    let mismatch = FocusLookup(pid: pid, active: { true }) { _ in
      calls += 1
      return (.success, other)
    }
    guard case .stop = await initialFocus(request, probe: mismatch) else {
      fatalError("Foreign PID")
    }
    precondition(calls == 1)
    let disabled = FocusLookup(pid: pid, active: { true }) { _ in (.apiDisabled, nil) }
    guard case .stop = disabled.resolve() else { fatalError("Access denied") }
    var active = true
    let moved = FocusLookup(pid: pid, active: { active }) { _ in
      active = false
      return (.cannotComplete, nil)
    }
    guard case .stop = moved.resolve() else { fatalError("Focus moved") }
    let missing = FocusLookup(pid: pid, active: { true }) { _ in (.noValue, nil) }
    var window = missing
    window.windowField = { _ in own }
    guard case .found = window.resolve() else { fatalError("Window focus") }
    window.windowField = { _ in other }
    guard case .stop = window.resolve() else { fatalError("Foreign window") }
    func find(_ matches: Set<Int>, valid: Bool = true) -> Int? {
      WindowFocus.search(
        root: 0, valid: { valid }, focused: matches.contains,
        children: { $0 == 0 ? [1, 2] : [] })
    }
    precondition(find([2]) == 2 && find([1, 2]) == nil)
    precondition(find([]) == nil && find([2], valid: false) == nil)
    var attempts = 0
    let blocked = await initialFocus(
      request, probe: missing,
      expose: { _ in
        attempts += 1
        return .attributeUnsupported
      })
    precondition(attempts == 1)
    guard case .retry = blocked else {
      fatalError("Missing AX error")
    }
    for code in [AXError.success, .apiDisabled, .cannotComplete, .failure] {
      var attributes = [String]()
      let result = FocusLookup.requestTree { name in
        attributes.append(name)
        return code
      }
      precondition(result == code && attributes == ["AXManualAccessibility"])
    }
    var requested = [String]()
    var exposed = false
    let hidden = FocusLookup(pid: pid, active: { true }) { _ in
      if exposed { return (.success, own) }
      return (.noValue, nil)
    }
    let recovered = await initialFocus(
      request, probe: hidden,
      expose: { app in
        precondition(CFEqual(own, app) && !exposed)
        return FocusLookup.requestTree { name in
          requested.append(name)
          if name == "AXManualAccessibility" { return .attributeUnsupported }
          exposed = name == "AXEnhancedUserInterface"
          return exposed ? .success : .failure
        }
      })
    guard case .found = recovered else { fatalError("Hidden AX tree") }
    precondition(requested == ["AXManualAccessibility", "AXEnhancedUserInterface"])
    print("AX -25212 / -25205 recovery OK")
    print("Focus fallback, retry, timeout and PID checks OK")
  }
}
