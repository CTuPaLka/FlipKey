import Carbon
import Cocoa
import ServiceManagement

enum ReplacementOutcome {
  case cancelled, unconfirmed, confirmed
}

// The editor may apply a write even if its reply times out. Never retry it.
func replaceOnce(
  value: String, target: CFRange, original: String, result: String,
  stillSelected: () -> Bool, write: (String) -> Bool,
  readBack: () -> String?
) -> ReplacementOutcome {
  guard target.location >= 0, target.length > 0,
    target.length == original.utf16.count,
    target.location <= value.utf16.count - target.length,
    let span = Range(NSRange(location: target.location, length: target.length), in: value),
    String.Index(span.lowerBound, within: value) != nil,
    String.Index(span.upperBound, within: value) != nil,
    value[span].utf16.elementsEqual(original.utf16)
  else { return .cancelled }

  let expected = value.replacingCharacters(in: span, with: result)
  guard stillSelected() else { return .cancelled }
  guard write(result), let after = readBack(),
    after.utf16.elementsEqual(expected.utf16)
  else { return .unconfirmed }
  return .confirmed
}

func testReplacement() {
  let field = "🙂 Ghbdtn!"
  func check(
    _ outcome: ReplacementOutcome, target: CFRange = CFRange(location: 3, length: 6),
    current: Bool = true, accepted: Bool = true, after: String? = "🙂 Привет!"
  ) {
    var writes = [String]()
    let actual = replaceOnce(
      value: field, target: target, original: "Ghbdtn", result: "Привет",
      stillSelected: { current },
      write: {
        writes.append($0)
        return accepted
      },
      readBack: { after })
    precondition(actual == outcome)
    precondition(writes == (outcome == .cancelled ? [] : ["Привет"]))
  }
  check(.confirmed)
  check(.cancelled, current: false)
  check(.cancelled, target: CFRange(location: 2, length: 6))
  check(.cancelled, target: CFRange(location: Int.max, length: 6))
  check(.unconfirmed, accepted: false)
  check(.unconfirmed, after: nil)
  check(.unconfirmed, after: field)
  check(.unconfirmed, after: "🙂 Привет?")
  precondition(
    replaceOnce(
      value: "aßb", target: CFRange(location: 1, length: 1),
      original: "ß", result: "SS", stillSelected: { true },
      write: { $0 == "SS" }, readBack: { "aSSb" }) == .confirmed)
}

if CommandLine.arguments.contains("--test") {
  testReplacement()
  let phrase = "'nj kbim lkz 'njuj ghbkj;tybz&"
  let line = flip(phrase)
  precondition(line == "это лишь для этого приложения?")
  precondition(flip("A&B") == "Ф&И")
  for offset in [0, 5] {
    precondition(
      WriteRoute.route(
        result: line, target: NSRange(location: offset, length: phrase.utf16.count),
        length: offset + phrase.utf16.count, selectedWritable: true, valueWritable: false)
        == .wordInput)
  }
  let sample = "qwewqe ewr qwewq"
  for field in ["qwewqe", sample] {
    let fullRange = NSRange(location: 0, length: field.utf16.count)
    precondition(
      WriteRoute.route(
        result: flip(field), target: fullRange, length: field.utf16.count, selectedWritable: false,
        valueWritable: true) == .entireField)
    precondition(
      WriteRoute.route(
        result: flip(field), target: fullRange, length: field.utf16.count, selectedWritable: true,
        valueWritable: true) == .wordInput)
  }
  for (offset, size, converted) in [(7, 3, "уцк"), (11, 5, "йцуцй")] {
    let left = (sample as NSString).substring(to: offset + size)
    let target = correctionRange(left, offset + size, Boundary("qwewqe", 6))!
    precondition(target == NSRange(location: offset, length: size))
    precondition(WordInput.followsSpace(sample, target: target))
    for direct in [false, true] {
      precondition(
        WriteRoute.route(
          result: converted, target: target, length: left.utf16.count, selectedWritable: direct,
          valueWritable: true) == .wordInput)
    }
    precondition(
      WriteRoute.route(
        result: "a\nb", target: target, length: left.utf16.count, selectedWritable: false,
        valueWritable: true) == nil)
    precondition(flip((sample as NSString).substring(with: target)) == converted)
  }
  precondition(!WordInput.followsSpace(sample, target: NSRange(location: 0, length: 6)))
  precondition(!WordInput.followsSpace(sample, target: NSRange(location: 8, length: 2)))
  let arrows = WordInput.selectWordEvents()!
  for event in [arrows.0, arrows.1] {
    precondition(
      event.flags == [.maskShift, .maskAlternate]
        && event.getIntegerValueField(.keyboardEventKeycode) == 123)
    precondition(event.getIntegerValueField(.eventSourceUserData) == WordInput.marker)
  }
  for prefix in ["", "🙂 "] {
    for separator in [" ", "  ", "\u{00a0}"] {
      let first = NSRange(location: prefix.utf16.count, length: 6)
      let start = NSRange(location: first.location, length: 0)
      let end = NSRange(location: first.upperBound, length: 0)
      precondition(replacementPosition(start, changed: first, automatic: true) == end)
      precondition(replacementPosition(start, changed: first, automatic: false) == nil)
      precondition(replacementPosition(end, changed: first, automatic: false) == first)
      precondition(
        replacementPosition(
          NSRange(location: first.location + 1, length: 0), changed: first, automatic: true) == nil)
      let text = prefix + flip("йцуйцу") + separator + "руддщ"
      let second = correctionRange(text, text.utf16.count, Boundary("qweqwe", end.location))!
      precondition(second == NSRange(location: end.location + separator.utf16.count, length: 5))
      let word = (text as NSString).substring(with: second)
      precondition(
        (text as NSString).replacingCharacters(in: second, with: flip(word)) == prefix + "qweqwe"
          + separator + "hello")
      precondition(
        replacementPosition(
          NSRange(location: second.location, length: 0), changed: second, automatic: true)?.location
          == text.utf16.count)
    }
  }
  precondition(flip("йцуйцу") == "qweqwe")
  precondition(WordInput.events("abc\n") == nil && WordInput.events("x\t") == nil)
  precondition(WordInput.events(String(repeating: "a", count: 21)) != nil)
  for text in ["qweqwe", "Привет", "йцуйцу ", line, phrase, String(repeating: line, count: 30)] {
    let (down, up) = WordInput.events(text)!
    precondition(down.type == .keyDown && up.type == .keyUp && down.flags.isEmpty)
    var buf = [UniChar](repeating: 0, count: text.utf16.count)
    var count = 0
    down.keyboardGetUnicodeString(
      maxStringLength: text.utf16.count, actualStringLength: &count, unicodeString: &buf)
    precondition(String(utf16CodeUnits: buf, count: count) == text)
  }
  var checks = 0
  let delayed = await waitForEditor {
    checks += 1
    return checks == 4 ? .ready : .pending
  }
  precondition(delayed && checks == 4)
  let moved = await waitForEditor {
    checks += 1
    return .changed
  }
  precondition(!moved && checks == 5)
  let expired = await waitForEditor { .pending }
  precondition(!expired)
  let full = NSRange(location: 0, length: 6)
  precondition(
    WriteRoute.choose(selectedWritable: true, valueWritable: true, target: full, length: 6)
      == .selection)
  precondition(
    WriteRoute.choose(selectedWritable: false, valueWritable: true, target: full, length: 6)
      == .entireField)
  precondition(
    WriteRoute.choose(selectedWritable: false, valueWritable: true, target: full, length: 7) == nil)
  precondition(
    WriteRoute.choose(selectedWritable: false, valueWritable: false, target: full, length: 6) == nil
  )
  let previous = LastEdit(
    location: 3, length: 2, document: "🙂 юю".hashValue, original: "..", boundary: nil)
  precondition(previous.matches("🙂 юю", NSRange(location: 5, length: 0)))
  precondition(previous.matches("🙂 юю", NSRange(location: 3, length: 2)))
  precondition(!previous.matches("🙂 юя", NSRange(location: 5, length: 0)))
  precondition(!previous.matches("🙂 юю", NSRange(location: 4, length: 0)))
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
  print("OK")
  exit(0)
}
let prefs = UserDefaults.standard
prefs.register(defaults: [
  "layout": "⌃Esc", "source": "⇧⌘", "case": "⌃⇧Esc", "word": true, "sound": true,
  "protectCode": true, "switchAfter": true,
])
let actions = ["layout", "source", "case"]
let names = ["layout": "Исправить текст", "source": "Язык ввода", "case": "Регистр"]
func sourceID(_ src: TISInputSource) -> String {
  guard let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return "" }
  return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
}
func sources() -> [TISInputSource] {
  (TISCreateInputSourceList(nil, false).takeRetainedValue() as NSArray as? [TISInputSource]) ?? []
}
if CommandLine.arguments.contains("--diagnose") {
  print("Accessibility:", AXIsProcessTrusted() ? "granted" : "unavailable")
  print("Sources:", sources().map(sourceID).filter { $0.contains("keylayout") })
  exit(0)
}
if CommandLine.arguments.contains("--sources") {
  print(sources().map(sourceID).filter { $0.contains("keylayout") })
  exit(0)
}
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
@MainActor
final class Controller: NSObject, NSApplicationDelegate {
  var item: NSStatusItem!
  var tap: CFMachPort?
  var hot: EventHotKeyRef?
  var handler: EventHandlerRef?
  var timer: Timer?
  var recordingErrorLabel: NSTextField?
  var paused = false, blocked = false
  var pending = "", recording = "", status = "Готово"
  var swallowed = Set<Int>()
  var window: NSWindow?
  var buttons = [String: NSButton]()
  var shortcuts = [String: String]()
  let editor = Editor()
  var active: Task<Void, Never>?
  var queued: String?
  var generation: UInt64 = 0
  var busy: Bool { active != nil }
  var secureInput = IsSecureEventInputEnabled()
  var received = 0
  var busyAction = ""
  var busyPID: pid_t?
  var suspendedBySystem = false
  var caretCheck: Task<Void, Never>?
  func reset() {
    caretCheck?.cancel()
    active?.cancel()
    active = nil
    queued = nil
    generation &+= 1
    Task { [generation, editor] in await editor.forget(generation) }
  }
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
  func applicationDidFinishLaunching(_ n: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let installed = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x464C_4950,
          id.id == 1
        else { return OSStatus(eventNotHandledErr) }
        MainActor.assumeIsolated { if control.hot != nil { control.submit("layout") } }
        return noErr
      }, 1, &spec, nil, &handler)
    if installed != noErr { status = "Резерв Ctrl + Esc недоступен" }
    let nc = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.didActivateApplicationNotification,
    ] {
      nc.addObserver(self, selector: #selector(contextChanged), name: name, object: nil)
    }
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      nc.addObserver(self, selector: #selector(wake), name: name, object: nil)
    }
    connect()
    menu()
    timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.connect() }
    }
    timer?.tolerance = 1
    if CommandLine.arguments.contains("--health") {
      let health =
        "Accessibility=\(AXIsProcessTrusted()) tap=\(tap.map {CGEvent.tapIsEnabled(tap:$0)} ?? false) backup=\(hot != nil)\n"
      FileHandle.standardOutput.write(Data(health.utf8))
    }
    if !AXIsProcessTrusted() { settings() }
  }
  @objc func contextChanged() { clearKeys() }
  @objc func wake() {
    disconnect()
    connect()
    menu()
  }
  func applicationDidBecomeActive(_ notification: Notification) { if item != nil { connect() } }
  func applicationWillTerminate(_ notification: Notification) {
    timer?.invalidate()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    disconnect()
    if let handler { RemoveEventHandler(handler) }
  }
  func disconnect() {
    clearKeys()
    if let tap { CFMachPortInvalidate(tap) }
    tap = nil
    registerEscape()
  }
  func connect() {
    let secure = IsSecureEventInputEnabled()
    if secureInput != secure {
      secureInput = secure
      menu()
    }
    guard !suspendedBySystem else { return }
    guard AXIsProcessTrusted() else {
      if tap != nil {
        disconnect()
        menu()
      }
      return
    }
    if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return }
    disconnect()
    tap = CGEvent.tapCreate(
      tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: (1 << 10) | (1 << 11) | (1 << 12) | (1 << 1) | (1 << 3),
      callback: { _, t, e, _ in
        let consume = MainActor.assumeIsolated { control.event(t, e) }
        return consume ? nil : Unmanaged.passUnretained(e)
      }, userInfo: nil)
    if let tap {
      CFRunLoopAddSource(
        CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }
    registerEscape()
    menu()
  }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func toggle() {
    paused.toggle()
    clearKeys()
    registerEscape()
    menu()
  }
  @objc func access() {
    suspendedBySystem = false
    connect()
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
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
      caretCheck?.cancel()
      if swallowed.contains(code) { return true }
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
  func currentID() -> String { sourceID(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) }
  func switchSource(_ requested: Bool? = nil) {
    let english = requested ?? (currentID() == "com.apple.keylayout.RussianWin")
    let id = english ? "com.apple.keylayout.ABC" : "com.apple.keylayout.RussianWin"
    guard let src = sources().first(where: { sourceID($0) == id }),
      TISSelectInputSource(src) == noErr, currentID() == id
    else { return fail(requested == nil ? "Язык недоступен" : "Текст исправлен, язык не изменён") }
    status = english ? "ABC" : "Русская — ПК"
    menu()
  }
  func fail(_ msg: String) {
    status = msg
    if prefs.bool(forKey: "sound") { NSSound.beep() }
    menu()
  }
  func submit(_ action: String, repeatCommand: Bool = false) {
    guard !paused, recording.isEmpty else { return }
    caretCheck?.cancel()
    if !repeatCommand && action == "layout" {
      received += 1
      if item != nil { Task { self.menu() } }
    }
    if action == "source" { reset() }
    if busy {
      if action == busyAction && queued == nil {
        queued = action
      } else {
        status = "Команда уже выполняется"
        Task { self.menu() }
      }
      return
    }
    busyAction = action
    let token = generation
    active = Task {
      guard !Task.isCancelled, token == generation else { return }
      var continued = false
      defer {
        if token == generation && !continued {
          active = nil
          queued = nil
        }
      }
      if action == "source" {
        switchSource()
        return
      }
      guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else {
        return
      }
      let pid = app.processIdentifier
      if repeatCommand && pid != busyPID { return }
      busyPID = pid
      let excluded = (prefs.string(forKey: "excluded") ?? "").split(separator: "\n")
      if excluded.contains(Substring(id))
        || ["com.apple.Terminal", "com.googlecode.iterm2"].contains(id)
      {
        return fail("Исправление отключено для приложения")
      }
      let code =
        [
          "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Xcode",
          "com.sublimetext.4",
        ].contains(id) || id.hasPrefix("com.jetbrains.")
      let q = EditRequest(
        pid: pid, layout: action == "layout", word: prefs.bool(forKey: "word"),
        protect: code && prefs.bool(forKey: "protectCode"),
        remember: prefs.bool(forKey: "rememberOriginal"), mode: prefs.integer(forKey: "mode"),
        generation: token)
      let before = currentID()
      let output = await editor.run(q, repeatCommand: repeatCommand)
      guard !Task.isCancelled, token == generation, !paused,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { return }
      if !output.success {
        fail(output.message)
        return
      }
      if let english = output.english, prefs.bool(forKey: "switchAfter"), before == currentID() {
        switchSource(english)
      } else {
        status = output.message
        menu()
      }
      if queued == nil && q.layout {
        caretCheck = Task { [editor] in await editor.settleCaret(q) }
      }
      if let next = queued {
        queued = nil
        active = nil
        continued = true
        submit(next, repeatCommand: true)
      }
    }
  }
}
let control = Controller()
if CommandLine.arguments.contains("--keys") {
  // Ignore remapped shortcuts without changing persistent user defaults.
  prefs.setVolatileDomain(
    ["layout": "⌃Esc", "source": "⇧⌘", "case": "⌃⇧Esc"], forName: UserDefaults.argumentDomain)
  control.registerEscape()
  func key(_ t: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags) -> Bool {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
    e.flags = flags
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
  control.paused = true
  precondition(!key(.keyDown, 53, .maskControl) && !control.busy)
  precondition(control.received == 4)
  print("Hotkeys, pause, timeout and queue OK")
  exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.delegate = control
app.run()
