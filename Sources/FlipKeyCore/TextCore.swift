import Foundation

let en = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,./~QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>?")
let ru = Array("ёйцукенгшщзхъфывапролджэячсмитьбю.ЁЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,")
let forward = Dictionary(uniqueKeysWithValues: zip(en, ru))
let backward = Dictionary(uniqueKeysWithValues: zip(ru, en))
let smartKeys: [Character: Character] = ["’": "'", "‘": "'", "“": "\"", "”": "\""]

func letterKey(_ c: Character) -> Bool {
  !c.isLetter && forward[smartKeys[c] ?? c]?.isLetter == true
}

func wordKey(_ c: Character) -> Bool {
  c.isLetter || c.isNumber || c == "_" || letterKey(c)
}

// Automatic word expansion across a delimiter is ambiguous in code editors.
// Explicit selections always bypass this policy.
func needsExplicitSelection(_ fragment: String) -> Bool {
  fragment.contains { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }
}

private func direction(_ c: Character) -> Bool? {
  guard c.isLetter else { return nil }
  if backward[c] != nil { return true }
  if forward[c] != nil { return false }
  return nil
}

func englishTarget(_ s: String) -> Bool? {
  for c in s.reversed() {
    if let english = direction(c) { return english }
  }
  if let c = s.last(where: { !$0.isWhitespace }), forward[smartKeys[c] ?? c] != nil {
    return false
  }
  return nil
}

func flip(_ s: String) -> String {
  // Only a mapped letter can disambiguate a leading comma or period.
  var english = false
  for c in s {
    if let first = direction(c) {
      english = first
      break
    }
  }
  var text = ""
  text.reserveCapacity(s.utf8.count)
  for i in s.indices {
    let raw = s[i]
    let c = smartKeys[raw] ?? raw
    if let target = direction(c) { english = target }
    // Shift+7 on ABC and Russian PC. Keep literal ampersands outside Latin text.
    if c == "&", s.index(after: i) == s.endIndex, !english, text.last.flatMap(direction) == true {
      text.append("?")
      continue
    }
    let mapped = english ? (backward[c] ?? forward[c]) : (forward[c] ?? backward[c])
    text.append(mapped ?? c)
  }
  return text
}

func change(_ s: String, _ mode: Int) -> String {
  if mode == 1 { return s.uppercased() }
  if mode == 2 { return s.lowercased() }
  var text = ""
  text.reserveCapacity(s.utf8.count)
  for c in s {
    text += c.isUppercase ? c.lowercased() : c.uppercased()
  }
  return text
}

func last(_ s: String) -> NSRange? {
  var length = 0
  for c in s.reversed() {
    guard wordKey(c) else { break }
    length += c.utf16.count
  }
  guard length > 0 else { return nil }
  return NSRange(location: s.utf16.count - length, length: length)
}

struct Boundary {
  let end: Int
  let length: Int
  let fingerprint: Int

  init(_ word: String, _ end: Int) {
    self.end = end
    length = word.utf16.count
    fingerprint = word.hashValue
  }
}

func suffixRange(_ selected: String, _ cursor: Int, _ prior: Boundary?) -> NSRange? {
  let size = selected.utf16.count
  guard cursor >= size else { return nil }
  let word = last(selected)
  guard let marker = prior, marker.length > 0, marker.end <= cursor,
    marker.end >= cursor - size
  else { return word }
  let split = marker.end - (cursor - size)
  guard split >= marker.length else { return word }
  let previous = NSRange(location: split - marker.length, length: marker.length)
  // A newly entered combining mark may have merged into the previous grapheme.
  guard let span = Range(previous, in: selected),
    String.Index(span.lowerBound, within: selected) != nil,
    String.Index(span.upperBound, within: selected) != nil
  else { return nil }
  guard String(selected[span]).hashValue == marker.fingerprint else { return word }
  // A confirmed fragment may itself end with a separator (e.g. hello/).
  if split == size { return previous }
  guard let word, split > word.location else { return word }
  return NSRange(location: split, length: size - split)
}

func withoutSpaces(_ s: String) -> String {
  var end = s.endIndex
  while end > s.startIndex {
    let i = s.index(before: end)
    guard s[i] == " " || s[i] == "\u{00a0}" else { break }
    end = i
  }
  return end == s.endIndex ? s : String(s[..<end])
}

func correctionRange(_ s: String, _ cursor: Int, _ prior: Boundary?) -> NSRange? {
  guard cursor >= s.utf16.count else { return nil }
  let core = withoutSpaces(s)
  let spaces = s.utf16.count - core.utf16.count
  guard let r = suffixRange(core, cursor - spaces, prior) else { return nil }
  return NSRange(location: r.location, length: r.length + spaces)
}
