import Core
import Foundation

/// A parsed JSON document, before any schema is applied. Numbers keep integer-ness: only a number written WITHOUT a fraction and
/// an exponent is `.int`; `1.0` and `1e0` are `.double`, so a schema that wants an integer refuses them.
enum JSONValue: Equatable, Sendable {
  case null
  case bool(Bool)
  case int(Int)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])
}

/// A strict RFC 8259 parser over bytes. It refuses what `JSONDecoder` would accept or flatten: a DUPLICATE object key (the last one
/// would silently win), trailing bytes, a leading BOM, an unescaped control character, a lone surrogate, nesting deeper than
/// `maxDepth`. It returns `nil` for anything it refuses: the caller reports one typed `invalidJson`, never a position or a value.
enum JSONParser {
  static let maxDepth = 32

  static func parse(_ bytes: [UInt8]) -> JSONValue? {
    var reader = Reader(bytes: bytes)
    reader.skipSpace()
    guard let value = reader.value(depth: 0) else { return nil }
    reader.skipSpace()
    return reader.index == bytes.count ? value : nil
  }

  private struct Reader {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func skipSpace() {
      while let b = peek, b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { index += 1 }
    }

    mutating func literal(_ text: String, _ value: JSONValue) -> JSONValue? {
      let expected = Array(text.utf8)
      guard index + expected.count <= bytes.count, Array(bytes[index..<(index + expected.count)]) == expected else { return nil }
      index += expected.count
      return value
    }

    mutating func value(depth: Int) -> JSONValue? {
      guard depth < JSONParser.maxDepth, let b = peek else { return nil }
      switch b {
      case UInt8(ascii: "{"): return object(depth: depth)
      case UInt8(ascii: "["): return array(depth: depth)
      case UInt8(ascii: "\""): return string().map(JSONValue.string)
      case UInt8(ascii: "t"): return literal("true", .bool(true))
      case UInt8(ascii: "f"): return literal("false", .bool(false))
      case UInt8(ascii: "n"): return literal("null", .null)
      default: return number()
      }
    }

    mutating func object(depth: Int) -> JSONValue? {
      index += 1
      var out: [String: JSONValue] = [:]
      skipSpace()
      if peek == UInt8(ascii: "}") {
        index += 1
        return .object(out)
      }
      while true {
        skipSpace()
        guard peek == UInt8(ascii: "\""), let key = string() else { return nil }
        guard out[key] == nil else { return nil }
        skipSpace()
        guard peek == UInt8(ascii: ":") else { return nil }
        index += 1
        skipSpace()
        guard let v = value(depth: depth + 1) else { return nil }
        out[key] = v
        skipSpace()
        if peek == UInt8(ascii: ",") {
          index += 1
          continue
        }
        guard peek == UInt8(ascii: "}") else { return nil }
        index += 1
        return .object(out)
      }
    }

    mutating func array(depth: Int) -> JSONValue? {
      index += 1
      var out: [JSONValue] = []
      skipSpace()
      if peek == UInt8(ascii: "]") {
        index += 1
        return .array(out)
      }
      while true {
        skipSpace()
        guard let v = value(depth: depth + 1) else { return nil }
        out.append(v)
        skipSpace()
        if peek == UInt8(ascii: ",") {
          index += 1
          continue
        }
        guard peek == UInt8(ascii: "]") else { return nil }
        index += 1
        return .array(out)
      }
    }

    mutating func hex4() -> UInt32? {
      guard index + 4 <= bytes.count else { return nil }
      var n: UInt32 = 0
      for i in 0..<4 {
        let b = bytes[index + i]
        let d: UInt32
        switch b {
        case 0x30...0x39: d = UInt32(b - 0x30)
        case 0x41...0x46: d = UInt32(b - 0x41 + 10)
        case 0x61...0x66: d = UInt32(b - 0x61 + 10)
        default: return nil
        }
        n = n * 16 + d
      }
      index += 4
      return n
    }

    mutating func string() -> String? {
      index += 1
      var out: [UInt8] = []
      while let b = peek {
        index += 1
        switch b {
        case UInt8(ascii: "\""):
          // `String(decoding:)` repairs invalid UTF-8, so the round trip differs exactly when the input was invalid
          // (`String(validating:)` would be shorter but needs iOS 18 / macOS 15; the package declares iOS 17 / macOS 14).
          let text = String(decoding: out, as: UTF8.self)
          return Array(text.utf8) == out ? text : nil
        case 0x00..<0x20:
          return nil
        case UInt8(ascii: "\\"):
          guard let e = peek else { return nil }
          index += 1
          switch e {
          case UInt8(ascii: "\""): out.append(0x22)
          case UInt8(ascii: "\\"): out.append(0x5C)
          case UInt8(ascii: "/"): out.append(0x2F)
          case UInt8(ascii: "b"): out.append(0x08)
          case UInt8(ascii: "f"): out.append(0x0C)
          case UInt8(ascii: "n"): out.append(0x0A)
          case UInt8(ascii: "r"): out.append(0x0D)
          case UInt8(ascii: "t"): out.append(0x09)
          case UInt8(ascii: "u"):
            guard var scalar = hex4() else { return nil }
            if (0xD800...0xDBFF).contains(scalar) {
              guard peek == UInt8(ascii: "\\"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "u") else { return nil }
              index += 2
              guard let low = hex4(), (0xDC00...0xDFFF).contains(low) else { return nil }
              scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
            } else if (0xDC00...0xDFFF).contains(scalar) {
              return nil
            }
            guard let u = Unicode.Scalar(scalar) else { return nil }
            out.append(contentsOf: Array(String(Character(u)).utf8))
          default: return nil
          }
        default:
          out.append(b)
        }
      }
      return nil
    }

    mutating func number() -> JSONValue? {
      let start = index
      if peek == UInt8(ascii: "-") { index += 1 }
      guard let first = peek, DecimalGrammar.isDigit(first) else { return nil }
      if first == UInt8(ascii: "0") {
        index += 1
      } else {
        while let b = peek, DecimalGrammar.isDigit(b) { index += 1 }
      }
      var integral = true
      if peek == UInt8(ascii: ".") {
        integral = false
        index += 1
        guard let d = peek, DecimalGrammar.isDigit(d) else { return nil }
        while let b = peek, DecimalGrammar.isDigit(b) { index += 1 }
      }
      if peek == UInt8(ascii: "e") || peek == UInt8(ascii: "E") {
        integral = false
        index += 1
        if peek == UInt8(ascii: "+") || peek == UInt8(ascii: "-") { index += 1 }
        guard let d = peek, DecimalGrammar.isDigit(d) else { return nil }
        while let b = peek, DecimalGrammar.isDigit(b) { index += 1 }
      }
      let text = String(decoding: bytes[start..<index], as: UTF8.self)
      if integral, let n = Int(text) { return .int(n) }
      guard let d = Double(text), d.isFinite else { return nil }
      return .double(d)
    }
  }
}
