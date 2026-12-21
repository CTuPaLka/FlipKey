#!/bin/bash
# In-process AppKit smoke test. Does not focus windows, post keys or require AX trust.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$(dirname "$0")/.."
cat Sources/FlipKeyCore/TextCore.swift EditPlan.swift > "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'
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
test("qweqw\nйцуцйу\nwqewq", "ewq", "уцй", "qweqw\nйцуцйу\nwqуцй")
// Exercise word selection at nonzero offsets and continue typing in the same editor.
for separator in [" ", "  ", "\u{00a0}", "\n", "\n\n"] {
    let input = Editor(frame: NSRect(x: 0, y: 0, width: 500, height: 150))
    var expected = ""
    for (word, replacement) in [("qwewqe","йцуцйу"), ("ewr","уцк"), ("qwewq","йцуцй")] {
        let gap = expected.isEmpty ? "" : separator
        input.insertText(gap + word, replacementRange: input.selectedRange())
        expected += gap
        input.moveWordLeftAndModifySelection(nil)
        let target = NSRange(location:expected.utf16.count,length:word.utf16.count)
        precondition(input.selectedRange() == target)
        precondition(input.accessibilityAttributeValue(.selectedText) as? String == word)
        input.insertText(replacement,replacementRange:target)
        expected += replacement
        precondition(input.string == expected)
        precondition(input.selectedRange() == NSRange(location:expected.utf16.count,length:0))
    }
}
// Simulate editors that reselect the result or move the caret to its start.
for (prefix, result, suffix) in [("", "Привет мир", ""), ("🙂 ", "Привет", " дальше"), ("", "один\nдва", "")] {
    let changed = NSRange(location: prefix.utf16.count, length: result.utf16.count)
    for position in [changed, NSRange(location: changed.location, length: 0)] {
        let view = NSTextView(frame: NSRect(x:0,y:0,width:320,height:100))
        view.string = prefix + result + suffix
        view.setSelectedRange(position)
        let desired = replacementPosition(view.selectedRange(), changed: changed, collapse: true)!
        view.accessibilitySetValue(NSValue(range: desired), forAttribute: .selectedTextRange)
        precondition(view.selectedRange() == NSRange(location: changed.upperBound, length: 0))
        view.insertText("!", replacementRange: view.selectedRange())
        precondition(view.string == prefix + result + "!" + suffix)
    }
}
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
