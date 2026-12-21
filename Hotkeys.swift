import Carbon
import Cocoa

let mask: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
func chord(_ flags: CGEventFlags) -> String {
  (flags.contains(.maskControl) ? "⌃" : "") + (flags.contains(.maskAlternate) ? "⌥" : "")
    + (flags.contains(.maskShift) ? "⇧" : "") + (flags.contains(.maskCommand) ? "⌘" : "")
}
let keys: [Int: String] = [
  53: "Esc", 49: "Space", 36: "Return", 48: "Tab", 0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G",
  6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
  31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
]
extension Controller {
  func clearKeys() {
    pending = ""
    blocked = false
    swallowed.removeAll()
    reset()
  }
  func registerEscape() {
    shortcuts.removeAll()
    for key in actions { if let s = prefs.string(forKey: key), !reserved(s) { shortcuts[s] = key } }
    if let hot {
      UnregisterEventHotKey(hot)
      self.hot = nil
    }
    guard !paused, recording.isEmpty, tap != nil, handler != nil, shortcuts["⌃Esc"] == "layout"
    else { return }
    let result = RegisterEventHotKey(
      UInt32(kVK_Escape), UInt32(controlKey), EventHotKeyID(signature: 0x464C_4950, id: 1),
      GetApplicationEventTarget(), 0, &hot)
    if result != noErr { status = "Резерв Ctrl + Esc недоступен" }
  }
  func reserved(_ s: String) -> Bool {
    [
      "⌘C", "⌘V", "⌘X", "⌘Q", "⌘Z", "⌘A", "⌘S", "⌘W", "⌘Tab", "⌘Space", "⌃Space", "⌘⇧S", "⇧⌘S",
      "⇧⌘Z", "⌥⌘Esc",
    ].contains(s)
  }
  func event(_ t: CGEventType, _ e: CGEvent) -> Bool {
    if t == .tapDisabledByTimeout || t == .tapDisabledByUserInput {
      clearKeys()
      if t == .tapDisabledByUserInput {
        suspendedBySystem = true
        Task {
          self.disconnect()
          self.menu()
        }
      } else if let tap {
        CGEvent.tapEnable(tap: tap, enable: true)
      }
      return false
    }
    if e.getIntegerValueField(.eventSourceUserData) == WordInput.marker { return false }
    let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
    if t == .keyUp { return swallowed.remove(code) != nil }
    if paused && recording.isEmpty { return false }
    let f = chord(e.flags.intersection(mask))
    var s = ""
    if t == .flagsChanged {
      if f.isEmpty {
        if !blocked { s = pending }
        blocked = false
        pending = ""
      } else if f.count > pending.count {
        pending = f
      }
    } else {
      blocked = !f.isEmpty
      guard t == .keyDown else {
        reset()
        return false
      }
      // Esc-up can be lost. Only a system repeat belongs to the previous press.
      if swallowed.contains(code), e.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
        return true
      }
      swallowed.remove(code)
      caretCheck?.cancel()
      if !recording.isEmpty && code == 53 && f.isEmpty {
        cancel()
        swallowed.insert(code)
        return true
      }
      if !f.isEmpty, let key = keys[code] { s = f + key }
    }
    if !recording.isEmpty {
      guard s.count >= 2 else { return false }
      let action = recording
      let message: String
      if reserved(s) {
        message = "Сочетание занято стандартной командой"
      } else if actions.contains(where: { $0 != action && prefs.string(forKey: $0) == s }) {
        message = "Сочетание уже используется"
      } else {
        prefs.set(s, forKey: action)
        message = "Сохранено · " + s
      }
      cancel()
      shortcutFeedback(message)
    } else {
      guard !paused, let action = shortcuts[s] else {
        if t == .keyDown
          && (busy || (123...126).contains(code) || [48, 51, 53, 117].contains(code)
            || e.flags.contains(.maskCommand))
        {
          reset()
        }
        return false
      }
      submit(action)
    }
    if t == .keyDown {
      swallowed.insert(code)
      return true
    }
    return false
  }

  var shortcutsAvailable: Bool {
    guard let tap else { return false }
    return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
  }

  func shortcutFeedback(_ message: String) {
    recordingErrorLabel?.stringValue = message
    status = message
    menu()
  }

  func refreshShortcutButtons() {
    let available = shortcutsAvailable
    for key in actions {
      buttons[key]?.isEnabled = available
      if key != recording {
        buttons[key]?.title = prefs.string(forKey: key) ?? "—"
      }
    }
    buttons["access"]?.title =
      !AXIsProcessTrusted()
      ? "Разрешить доступ…" : available ? "Доступ разрешён" : "Проверить доступ…"
  }

  func cancel() {
    if !recording.isEmpty {
      recording = ""
      registerEscape()
    }
    refreshShortcutButtons()
  }

  @objc func record(_ b: NSButton) {
    guard let key = b.identifier?.rawValue, shortcutsAvailable else { return }
    cancel()
    recording = key
    registerEscape()
    b.title = "Нажмите клавиши…"
    recordingErrorLabel?.stringValue = "Нажмите сочетание. Esc отменяет запись."
  }

}
