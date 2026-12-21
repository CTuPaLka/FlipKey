import Cocoa

func checkConversion() {
  precondition(flip("Ghbdtn") == "Привет" && flip("руддщ") == "hello")
  precondition(flip("Привет, мир.") == "Ghbdtn? vbh/")
  precondition(last("🙂 abc  ") == nil && last("abc\n") == nil && last("abc\t") == nil)
  for prefix in ["", "🙂 ", "строка\n", "строка\nещё\n"] {
    let a = "йцуйуц"
    let b = flip(a)
    let end = prefix.utf16.count + a.utf16.count
    precondition(b == "qweqew" && suffixRange(a, end, nil) == NSRange(location: 0, length: 6))
    let marker = Boundary(b, end)
    precondition(suffixRange(b, end, marker) == NSRange(location: 0, length: 6))
    for tail in [" ", "   ", "\u{00a0}"] {
      let n = tail.utf16.count
      precondition(
        correctionRange(b + tail, end + n, marker) == NSRange(location: 0, length: 6 + n))
      precondition(
        correctionRange(b + "й" + tail, end + 1 + n, marker) == NSRange(location: 6, length: 1 + n))
      precondition(correctionRange("й" + tail, 1 + n, nil) == NSRange(location: 0, length: 1 + n))
      precondition(flip("Ghbdtn" + tail) == "Привет" + tail)
      precondition(correctionRange("abc\n" + tail, 4 + n, nil) == nil)
      precondition(correctionRange(tail, n, nil) == nil)
    }
    precondition(suffixRange(b + "йц", end + 2, marker) == NSRange(location: 6, length: 2))
    precondition(suffixRange(b + "й", end + 1, marker) == NSRange(location: 6, length: 1))
    precondition(suffixRange("другое", end, marker) == NSRange(location: 0, length: 6))
  }
  precondition(change("Яa", 0) == "яA")
  precondition(flip("qweqw") == "йцуйц" && flip("Привет мир") == "Ghbdtn vbh")
  precondition(flip("Ghbdtn vbh") == "Привет мир")
  for sample in ["йцуйцу", "йцуйцуqweqweйцуйцйу", "йцqw", "ЯaБb"] {
    precondition(flip(flip(sample)) == sample)
  }
  precondition(flip("йцуйцуqweqweйцуйцйу") == "qweqweйцуйцуqweqwqe")
  precondition(englishTarget("йцqw") == false && englishTarget("qwйц") == true)
  precondition(suffixRange("qweqweйц", 8, Boundary("йц", 8)) == NSRange(location: 6, length: 2))
  for (input, output) in [
    (",", "б"), ("<", "Б"), ("hf,jnf", "работа"), (",fyfy", "банан"), ("rhf, ", "краб "),
    ("hf,,b", "рабби"),
  ] {
    precondition(flip(input) == output && flip(output) == input)
  }
  precondition(englishTarget(", ") == false && englishTarget("б") == true)
  for (key, letter) in zip(en, ru) where !key.isLetter && letter.isLetter {
    let a = String(key)
    let b = String(letter)
    precondition(flip(a) == b && flip(b) == a && englishTarget(a) == false)
    for input in [a + "nj", "rh" + a + "v", "nf" + a] {
      precondition(last(input) == NSRange(location: 0, length: input.utf16.count))
      precondition(flip(flip(input)) == input)
    }
  }
  precondition(flip("'nj") == "это" && flip("’nj") == "это" && flip("“nj") == "Это")
  precondition(flip("gj'v") == "поэм" && flip("эЭ") == "'\"")
}

@MainActor
func checkHotkeys() {
  // Ignore remapped shortcuts without changing persistent user defaults.
  prefs.setVolatileDomain(
    ["layout": "⌃Esc", "source": "⇧⌘", "case": "⌃⇧Esc"], forName: UserDefaults.argumentDomain)
  control.registerEscape()
  func key(_ t: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags, repeatKey: Bool = false)
    -> Bool
  {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
    e.flags = flags
    e.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
    return control.event(t, e)
  }
  precondition(key(.keyDown, 53, .maskControl) && control.busy)
  precondition(key(.keyUp, 53, []))
  precondition(!key(.keyDown, 53, []))
  precondition(!key(.keyDown, 0, .maskControl))
  precondition(control.reserved("⌘V") && control.reserved("⌘Q") && !control.reserved("⌃Esc"))
  precondition(key(.keyDown, 53, .maskControl) && control.busy)
  precondition(key(.keyUp, 53, []))
  precondition(key(.keyDown, 53, .maskControl) && control.queued == "layout")
  precondition(
    !key(.tapDisabledByTimeout, 53, []) && !control.busy && control.queued == nil
      && control.swallowed.isEmpty)
  precondition(key(.keyDown, 53, .maskControl) && control.busy)
  control.clearKeys()
  precondition(!key(.flagsChanged, 56, [.maskShift, .maskCommand]))
  precondition(!key(.keyDown, 1, [.maskShift, .maskCommand]))
  precondition(!key(.flagsChanged, 56, []) && !control.busy)
  precondition(!key(.flagsChanged, 56, [.maskShift, .maskCommand]))
  precondition(!key(.flagsChanged, 56, []) && control.busyAction == "source" && control.busy)
  control.clearKeys()
  // Lose Esc-up, then release Control and use the modifier-only shortcut.
  precondition(key(.keyDown, 53, .maskControl))
  precondition(key(.keyDown, 53, .maskControl, repeatKey: true))
  precondition(control.received == 5 && control.queued == nil)
  precondition(!key(.flagsChanged, 59, []))
  precondition(!key(.flagsChanged, 56, [.maskShift, .maskCommand]))
  precondition(!key(.flagsChanged, 56, []) && control.busyAction == "source")
  control.reset()
  precondition(!key(.flagsChanged, 59, .maskControl))
  precondition(key(.keyDown, 53, .maskControl))
  guard control.received == 6 && control.busyAction == "layout" else {
    print("FAIL: Ctrl+Esc lost after missing keyUp, received", control.received)
    exit(1)
  }
  precondition(key(.keyUp, 53, []))
  control.clearKeys()
  precondition(key(.keyDown, 53, .maskControl))
  precondition(!key(.keyDown, 53, []))
  precondition(!key(.keyUp, 53, []))
  control.clearKeys()
  control.paused = true
  precondition(!key(.keyDown, 53, .maskControl) && !control.busy)
  precondition(control.received == 7)
  print("Hotkeys, pause, timeout and queue OK")
  exit(0)
}
