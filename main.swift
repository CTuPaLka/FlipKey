import Carbon
import Cocoa

#if SELF_CHECKS
  if CommandLine.arguments.contains("--test") {
    await checkEditing()
    checkConversion()
    print("OK")
    exit(0)
  }
#endif

let prefs = UserDefaults.standard
prefs.register(defaults: [
  "layout": "⌃Esc", "source": "⇧⌘", "case": "⌃⇧Esc", "word": true, "sound": true,
  "protectCode": true, "switchAfter": true,
])
let actions = ["layout", "source", "case"]
let names = ["layout": "Исправить текст", "source": "Язык ввода", "case": "Регистр"]
if CommandLine.arguments.contains("--diagnose") {
  print("Accessibility:", AXIsProcessTrusted() ? "granted" : "unavailable")
  print("Sources:", sources().map(sourceID).filter { $0.contains("keylayout") })
  exit(0)
}
if CommandLine.arguments.contains("--sources") {
  print(sources().map(sourceID).filter { $0.contains("keylayout") })
  exit(0)
}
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
}

let control = Controller()
#if SELF_CHECKS
  if CommandLine.arguments.contains("--keys") { checkHotkeys() }
#else
  if CommandLine.arguments.contains("--test") || CommandLine.arguments.contains("--keys") {
    print("Use ./tests/run.sh to run self-checks.")
    exit(2)
  }
#endif
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.delegate = control
app.run()
