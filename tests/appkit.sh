#!/bin/bash
# In-process AppKit smoke test. Does not focus windows, post keys or require AX trust.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import AppKit

final class Editor: NSTextView {
    let history = UndoManager()
    override var undoManager: UndoManager? { history }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
// Exercise the string-keyed AX bridge that external clients see.
func test(_ text: String, _ original: String, _ replacement: String, _ expected: String) {
    let editor = Editor(frame: NSRect(x: 0, y: 0, width: 500, height: 150))
    editor.isRichText = true
    editor.allowsUndo = true
    editor.string = text
    let target = (text as NSString).range(of: original)
    editor.textStorage!.addAttribute(.foregroundColor, value: NSColor.red, range: target)
    editor.setSelectedRange(target)
    precondition(editor.accessibilityIsAttributeSettable(.selectedText))
    precondition(editor.accessibilityAttributeValue(.selectedText) as? String == original)
    let range = editor.accessibilityAttributeValue(.selectedTextRange) as? NSValue
    precondition(range?.rangeValue == target)
    editor.history.removeAllActions()
    editor.history.groupsByEvent = false
    editor.history.beginUndoGrouping()
    editor.accessibilitySetValue(replacement, forAttribute: .selectedText)
    editor.history.endUndoGrouping()
    precondition(editor.string == expected)
    let end = target.location + replacement.utf16.count
    precondition(editor.selectedRange() == NSRange(location: end, length: 0))
    let color = editor.textStorage!.attribute(.foregroundColor, at: target.location, effectiveRange: nil) as? NSColor
    precondition(color == .red, "Foreground style was lost")
    precondition(editor.history.canUndo, "An edit must register Undo")
    editor.history.undo()
    precondition(editor.string == text, "One Undo must restore the original text")
}

test("🙂 Ghbdtn!", "Ghbdtn", "Привет", "🙂 Привет!")
test("a Ghbdtn\nvbh b", "Ghbdtn\nvbh", "Привет\nмир", "a Привет\nмир b")
test("abc ghbdtn  ", "ghbdtn  ", "привет  ", "abc привет  ")
test("aßb", "ß", "SS", "aSSb")
let entire = NSTextView(frame: NSRect(x:0,y:0,width:320,height:100))
entire.string = "Ghbdtn"
precondition(entire.accessibilityIsAttributeSettable(.value))
entire.accessibilitySetValue("Привет", forAttribute:.value)
precondition(entire.string == "Привет")
let secure = NSSecureTextField(frame: .zero)
// In-process AppKit may expose the secure subrole on the cell, not the view.
// Never read the contents to decide whether this is a protected field.
let subrole = secure.accessibilitySubrole() ?? secure.cell?.accessibilitySubrole()
precondition(subrole?.rawValue == "AXSecureTextField")
print("AppKit OK")
SWIFT
swift -suppress-warnings "$tmp/main.swift"
