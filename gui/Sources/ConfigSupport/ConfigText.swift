import Foundation

/// The file's lines, split at `\n`, `\r\n` or `\r` (the same characters the
/// server splits at), without a leading byte-order mark.
func configLines(_ text: String) -> [String] {
    let text = text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
    return text.split(omittingEmptySubsequences: false,
                      whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
        .map(String.init)
}

/// A setting line's key and raw value; nil for blank and comment lines.
func configKeyValue(_ raw: String) -> (String, String)? {
    var line = raw.trimmingCharacters(in: .whitespaces)
    if line.isEmpty || line.hasPrefix("#") { return nil }
    if line.hasPrefix("export"), line.dropFirst(6).first?.isWhitespace == true {
        line = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
    }
    guard let eq = line.firstIndex(of: "=") else { return nil }
    let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
    return (key, String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
}

/// An on/off value as the server reads it (`src/config_bool.rs`): true for
/// 1/true/yes/on, false for 0/false/no/off (any case), nil for anything else,
/// which the server treats as not set.
public func parseConfigBool(_ value: String) -> Bool? {
    switch value.trimmingCharacters(in: .whitespaces).lowercased() {
    case "1", "true", "yes", "on": return true
    case "0", "false", "no", "off": return false
    default: return nil
    }
}

/// Match the server: remove one pair of outer quotes and strip a trailing
/// comment, preserving quotes and escapes in individual EXTRA_FLAGS words.
func configTextValue(_ raw: String) -> String {
    var quote: Character?
    var outer = true
    var escaped = false
    var previousWasSpace = false
    for i in raw.indices {
        let c = raw[i]
        if escaped {
            escaped = false
        } else if c == "\\" && quote != "'" {
            escaped = true
        } else if let q = quote {
            if c == q {
                if outer && raw.first == q {
                    let tail = raw[raw.index(after: i)...].trimmingCharacters(in: .whitespaces)
                    if tail.isEmpty || tail.hasPrefix("#") { return String(raw[raw.index(after: raw.startIndex)..<i]) }
                }
                outer = false
                quote = nil
            }
        } else if c == "\"" || c == "'" {
            quote = c
        } else if c == "#" && previousWasSpace {
            return String(raw[..<i]).trimmingCharacters(in: .whitespaces)
        }
        previousWasSpace = c.isWhitespace
    }
    return raw
}
