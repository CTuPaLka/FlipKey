import Cocoa

func checkManualSelection() {
  let prefix = "qweqw\nйцуцйу\n"
  let value = prefix + "wqewq"
  for shift in [-2, -1, 0, 1, 2] {
    for (offset, selected, expected) in [
      (0, "wqe", "цйуwq"), (1, "qew", "wйуцq"), (2, "ewq", "wqуцй"),
    ] {
      let start = prefix.utf16.count + offset
      let editor = NSRange(location: start + shift, length: 3)
      let plan = WordSelection.manual(value, editor: editor, selected: selected)!
      precondition(plan.editor == editor && plan.document.location == start)
      let result = flip(selected)
      var written = ""
      let outcome = replaceOnce(
        value: value,
        target: CFRange(location: plan.document.location, length: plan.document.length),
        original: selected, result: result, stillSelected: { true },
        write: {
          written = $0
          return true
        }, readBack: { prefix + expected })
      precondition(outcome == .confirmed && written == result)
      precondition(
        replacementPosition(editor, changed: editor, collapse: true)?.location == editor.upperBound)
    }
  }
  let range = NSRange(location: 1, length: 3)
  precondition(WordSelection.manual("wqewq", editor: range, selected: "ewq") == nil)
  precondition(WordSelection.manual(value, editor: range, selected: "missing") == nil)
  precondition(
    WordSelection.manual("\n\naaaa", editor: NSRange(location: 1, length: 3), selected: "aaa")
      == nil)
  print("Manual selection and multiline offsets OK")
}
