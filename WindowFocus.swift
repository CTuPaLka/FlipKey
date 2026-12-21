import Cocoa

// No AXValue, titles or selection contents are read during focus discovery.
enum WindowFocus {
  static let roles = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

  static func element(_ owner: AXUIElement, _ key: String) -> AXUIElement? {
    guard let object = readAX(owner, key), CFGetTypeID(object) == AXUIElementGetTypeID()
    else { return nil }
    return (object as! AXUIElement)
  }

  static func confirmed(_ field: AXUIElement, in window: AXUIElement) -> Bool {
    guard let parent = element(field, kAXWindowAttribute), CFEqual(parent, window)
    else { return false }
    return readAX(field, kAXFocusedAttribute) as? Bool == true
  }

  static func find(_ app: AXUIElement, known: AXUIElement?) -> AXUIElement? {
    guard let window = element(app, kAXFocusedWindowAttribute) else { return nil }
    if let known { return confirmed(known, in: window) ? known : nil }
    if let direct = element(window, kAXFocusedUIElementAttribute),
      confirmed(direct, in: window) { return direct }
    let deadline = ContinuousClock.now + .milliseconds(150)
    let candidate = search(
      root: window,
      valid: {
        !Task.isCancelled && ContinuousClock.now < deadline
      },
      focused: { node in
        guard readAX(node, kAXFocusedAttribute) as? Bool == true,
          let role = readAX(node, kAXRoleAttribute) as? String
        else { return false }
        return roles.contains(role)
      },
      children: { node in
        (readAX(node, kAXChildrenAttribute) as? [AXUIElement]) ?? []
      })
    guard let candidate, !Task.isCancelled,
      let current = element(app, kAXFocusedWindowAttribute), CFEqual(window, current),
      confirmed(candidate, in: current)
    else { return nil }
    return candidate
  }

  // Reject ambiguous, incomplete or stale results.
  static func search<Node>(
    root: Node, valid: () -> Bool, focused: (Node) -> Bool,
    children: (Node) -> [Node]
  ) -> Node? {
    var stack = [root]
    var remaining = 240
    var result: Node?
    while let next = stack.popLast() {
      guard remaining > 0, valid() else { return nil }
      remaining -= 1
      if focused(next) {
        guard result == nil else { return nil }
        result = next
      } else {
        let nodes = children(next)
        guard nodes.count <= remaining - stack.count else { return nil }
        stack.append(contentsOf: nodes)
      }
    }
    return valid() ? result : nil
  }
}
