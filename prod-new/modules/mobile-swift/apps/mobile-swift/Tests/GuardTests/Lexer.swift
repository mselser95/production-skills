/// Blanks comments and the CONTENT of string literals (length and newlines preserved, so line numbers stay true) and keeps code,
/// including the code inside a string interpolation. The code rules run on this, so a rule never trips on prose or a message and
/// never misses code hidden in `"\( ... )"`. Handles nested block comments, multi-line strings and raw strings (`#"..."#`).
enum Lexer {
  private struct Frame {
    var hashes: Int
    var multiline: Bool
    var inCode: Bool
    var depth: Int
  }

  static func strip(_ text: String) -> String {
    let src = Array(text.utf8)
    var out = src
    var stack: [Frame] = []
    var i = 0
    let n = src.count
    func blank(_ at: Int) { if out[at] != 10 { out[at] = 32 } }
    func hashesThenQuote(_ from: Int) -> Int? {
      var j = from
      while j < n, src[j] == 35 { j += 1 }
      return (j < n && src[j] == 34) ? j - from : nil
    }
    while i < n {
      let c = src[i]
      let inString = stack.last.map { !$0.inCode } ?? false
      if inString, var frame = stack.last {
        // inside a string literal
        if c == 92 {  // backslash
          var j = i + 1
          var h = 0
          while j < n, src[j] == 35, h < frame.hashes { h += 1; j += 1 }
          if h == frame.hashes, j < n, src[j] == 40 {  // interpolation `\(`
            for k in i...j { blank(k) }
            frame.inCode = true
            frame.depth = 1
            stack[stack.count - 1] = frame
            i = j + 1
            continue
          }
          blank(i)
          if i + 1 < n { blank(i + 1) }
          i += 2
          continue
        }
        if c == 34 {
          let need = frame.multiline ? 3 : 1
          var q = 0
          while q < need, i + q < n, src[i + q] == 34 { q += 1 }
          var h = 0
          while q == need, h < frame.hashes, i + q + h < n, src[i + q + h] == 35 { h += 1 }
          if q == need, h == frame.hashes {
            stack.removeLast()
            i += need + h
            continue
          }
        }
        blank(i)
        i += 1
        continue
      }
      // code (top level or inside an interpolation)
      if c == 47, i + 1 < n, src[i + 1] == 47 {
        while i < n, src[i] != 10 { blank(i); i += 1 }
        continue
      }
      if c == 47, i + 1 < n, src[i + 1] == 42 {
        var depth = 0
        while i < n {
          if src[i] == 47, i + 1 < n, src[i + 1] == 42 { depth += 1; blank(i); blank(i + 1); i += 2; continue }
          if src[i] == 42, i + 1 < n, src[i + 1] == 47 {
            depth -= 1
            blank(i)
            blank(i + 1)
            i += 2
            if depth == 0 { break }
            continue
          }
          blank(i)
          i += 1
        }
        continue
      }
      if c == 35 || c == 34, let h = hashesThenQuote(i) {
        let q = i + h
        let multi = q + 2 < n && src[q + 1] == 34 && src[q + 2] == 34
        stack.append(Frame(hashes: h, multiline: multi, inCode: false, depth: 0))
        i = q + (multi ? 3 : 1)
        continue
      }
      if !stack.isEmpty {
        if c == 40 { stack[stack.count - 1].depth += 1 }
        if c == 41 {
          stack[stack.count - 1].depth -= 1
          if stack[stack.count - 1].depth == 0 {
            stack[stack.count - 1].inCode = false
            blank(i)
            i += 1
            continue
          }
        }
      }
      i += 1
    }
    return String(decoding: out, as: UTF8.self)
  }
}
