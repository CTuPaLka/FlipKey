import Carbon
import Cocoa

func sourceID(_ src: TISInputSource) -> String {
  guard let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return "" }
  return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
}
func sources() -> [TISInputSource] {
  (TISCreateInputSourceList(nil, false).takeRetainedValue() as NSArray as? [TISInputSource]) ?? []
}
extension Controller {
  func reset() {
    caretCheck?.cancel()
    active?.cancel()
    active = nil
    queued = nil
    generation &+= 1
    Task { [generation, editor] in await editor.forget(generation) }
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

  func menu() {
    let available = shortcutsAvailable
    let state =
      paused
      ? "Пауза" : available ? status : "Клавиши недоступны"
    let symbol =
      paused
      ? "pause.circle" : available ? "character.bubble" : "exclamationmark.triangle"
    let title = "FlipKey · " + state
    let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    icon?.isTemplate = true
    item.length = NSStatusItem.squareLength
    item.button?.title = icon == nil ? "Я" : ""
    item.button?.image = icon
    item.button?.toolTip = title
    item.button?.setAccessibilityLabel(title)

    let m = NSMenu()
    func add(_ label: String, _ action: Selector? = nil, key: String = "") {
      m.addItem(withTitle: label, action: action, keyEquivalent: key).target = self
    }
    add(title)
    if secureInput {
      add("Secure Input активен. macOS может не передать сочетание.")
    }
    add("Получено команд исправления: " + String(received))
    add("Проверить состояние", #selector(refreshState))
    if !available && !paused { add("Проверить доступ…", #selector(settings)) }
    m.addItem(.separator())
    for k in actions {
      add((names[k] ?? k) + "    " + (prefs.string(forKey: k) ?? "—"))
    }
    m.addItem(.separator())
    add(paused ? "Продолжить" : "Приостановить", #selector(toggle))
    add("Настройки…", #selector(settings), key: ",")
    add("Завершить FlipKey", #selector(quit), key: "q")
    item.menu = m
    if window?.isVisible == true { refreshShortcutButtons() }
  }

  @objc func refreshState() {
    connect()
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
}
