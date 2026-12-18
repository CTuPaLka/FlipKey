import AppKit
import ServiceManagement

@MainActor
extension Controller: NSWindowDelegate {
  private var shortcutsAvailable: Bool {
    guard let tap else { return false }
    return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
  }

  func menu() {
    let available = shortcutsAvailable
    let state =
      paused
      ? "Пауза" : secureInput ? "Защищённый ввод macOS" : available ? status : "Клавиши недоступны"
    let symbol =
      paused
      ? "pause.circle" : available && !secureInput ? "character.bubble" : "exclamationmark.triangle"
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
      add("Выйдите из поля пароля. Повторная проверка автоматическая.")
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
  func shortcutFeedback(_ message: String) {
    recordingErrorLabel?.stringValue = message
    status = message
    menu()
  }

  private func refreshShortcutButtons() {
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

  private func refreshLogin() {
    let state = SMAppService.mainApp.status
    buttons["login"]?.state = state == .enabled ? .on : .off
    buttons["login"]?.title =
      state == .requiresApproval
      ? "Разрешить запуск в «Объектах входа»…" : "Запускать при входе в macOS"
  }

  @objc func check(_ b: NSButton) {
    guard let key = b.identifier?.rawValue else { return }
    guard key == "login" else {
      prefs.set(b.state == .on, forKey: key)
      reset()
      return
    }
    defer { refreshLogin() }
    do {
      if SMAppService.mainApp.status == .requiresApproval {
        SMAppService.openSystemSettingsLoginItems()
      } else if b.state == .on {
        try SMAppService.mainApp.register()
        if SMAppService.mainApp.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        }
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch { NSAlert(error: error).runModal() }
  }

  @objc func mode(_ p: NSPopUpButton) {
    prefs.set(p.indexOfSelectedItem, forKey: "mode")
  }

  @objc private func editExclusions() {
    guard let window else { return }
    let alert = NSAlert()
    alert.messageText = "Исключения"
    alert.informativeText =
      "Введите идентификаторы приложений по одному в строке. Например, com.apple.Terminal. Чтобы очистить список, удалите все строки."
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 130))
    scroll.borderType = .bezelBorder
    scroll.hasVerticalScroller = true
    let editor = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
    editor.isRichText = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    editor.string = prefs.string(forKey: "excluded") ?? ""
    editor.setAccessibilityLabel("Идентификаторы приложений")
    scroll.documentView = editor
    alert.accessoryView = scroll
    alert.addButton(withTitle: "Сохранить")
    alert.addButton(withTitle: "Отменить").keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = editor
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else { return }
      let ids = editor.string.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      self.reset()
      prefs.set(ids.joined(separator: "\n"), forKey: "excluded")
    }
  }

  func windowDidResignKey(_ notification: Notification) { cancel() }
  func windowDidBecomeKey(_ notification: Notification) {
    refreshLogin()
    refreshShortcutButtons()
  }

  @objc func settings() {
    if window == nil { window = makeSettingsWindow() }

    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  private func makeSettingsWindow() -> NSWindow {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 22, right: 24)
    let width: CGFloat = 430
    stack.widthAnchor.constraint(equalToConstant: width + 48).isActive = true
    func section(_ text: String) {
      if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(19, after: last) }
      let label = NSTextField(labelWithString: text)
      label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
      stack.addArrangedSubview(label)
    }
    func note(_ text: String) -> NSTextField {
      let label = NSTextField(wrappingLabelWithString: text)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      label.textColor = .secondaryLabelColor
      label.preferredMaxLayoutWidth = width
      label.widthAnchor.constraint(equalToConstant: width).isActive = true
      stack.addArrangedSubview(label)
      return label
    }
    func row(_ text: String, _ control: NSControl) {
      let label = NSTextField(labelWithString: text)
      control.setAccessibilityLabel(text)
      let row = NSStackView(views: [label, NSView(), control])
      row.alignment = .centerY
      row.widthAnchor.constraint(equalToConstant: width).isActive = true
      control.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
      stack.addArrangedSubview(row)
    }

    let accessButton = NSButton(title: "Разрешить доступ…", target: self, action: #selector(access))
    buttons["access"] = accessButton
    row("ABC  ↔  Русская — ПК", accessButton)
    _ = note(
      "Для исправления по команде нужен «Универсальный доступ». FlipKey читает текст активного поля и меняет выделение без буфера обмена."
    )
    section("Горячие клавиши")
    for key in actions {
      let b = NSButton(
        title: prefs.string(forKey: key) ?? "—", target: self, action: #selector(record))
      b.identifier = NSUserInterfaceItemIdentifier(key)
      buttons[key] = b
      row(names[key] ?? key, b)
    }
    recordingErrorLabel = note("Нажмите кнопку, затем сочетание клавиш. Esc отменяет запись.")
    section("Обработка текста")
    let popup = NSPopUpButton()
    popup.addItems(withTitles: ["Инвертировать", "ВСЕ ПРОПИСНЫЕ", "все строчные"])
    let selected = prefs.integer(forKey: "mode")
    popup.selectItem(at: (0...2).contains(selected) ? selected : 0)
    popup.target = self
    popup.action = #selector(mode)
    row("Режим регистра", popup)
    func option(_ key: String, _ title: String) {
      let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(check))
      b.identifier = NSUserInterfaceItemIdentifier(key)
      b.state = prefs.bool(forKey: key) ? .on : .off
      buttons[key] = b
      stack.addArrangedSubview(b)
    }
    option("word", "Без выделения менять последнее слово")
    option("switchAfter", "После исправления раскладки переключать язык ввода")
    option("protectCode", "Требовать выделение для фрагментов кода")
    option("rememberOriginal", "Для повтора хранить исходный фрагмент в памяти 30 с")
    buttons["rememberOriginal"]?.toolTip = "Только последняя правка до 4096 единиц UTF-16."
    stack.addArrangedSubview(
      NSButton(title: "Исключения для приложений…", target: self, action: #selector(editExclusions))
    )
    section("Приложение")
    option("sound", "Звуковой сигнал при ошибке")
    option("login", "Запускать при входе в macOS")
    let w = NSWindow(
      contentRect: NSRect(origin: .zero, size: stack.fittingSize),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "FlipKey — Настройки"
    w.contentView = stack
    w.delegate = self
    w.center()
    return w
  }
}
