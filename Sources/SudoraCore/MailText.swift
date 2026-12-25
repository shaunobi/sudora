import Foundation

enum MailText {
    static func encoding(_ charset: String) -> String.Encoding {
        let name = charset.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
        if name.isEmpty || name == "us-ascii" || name == "utf8" { return .utf8 }
        let value = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard value != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(value))
    }

    static func string(_ data: Data, charset: String) -> String {
        let encoding = encoding(charset)
        if let text = String(data: data, encoding: encoding) { return text }
        if encoding == .utf8, let text = String(data: data, encoding: .windowsCP1252),
           !looksLikeUTF8(data) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    private static func looksLikeUTF8(_ data: Data) -> Bool {
        !String(decoding: data.dropLast(min(3, data.count)), as: UTF8.self).contains("\u{FFFD}")
    }

    static func decode(_ data: Data, transfer: String) -> Data {
        switch transfer.lowercased() {
        case "base64": base64(data)
        case "quoted-printable": quotedPrintable(data)
        default: data
        }
    }

    static func base64(_ data: Data) -> Data {
        var clean = data.filter { b in
            (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) || b == 43 || b == 47
        }
        clean.removeLast(clean.count % 4 == 1 ? 1 : 0)
        clean.append(Data(repeating: 61, count: (4 - clean.count % 4) % 4))
        return Data(base64Encoded: clean) ?? Data()
    }

    private static func hex(_ b: UInt8) -> UInt8? {
        switch b {
        case 48...57: b - 48
        case 65...70: b - 55
        case 97...102: b - 87
        default: nil
        }
    }

    static func quotedPrintable(_ data: Data, header: Bool = false) -> Data {
        let input = [UInt8](data)
        var result = Data(capacity: input.count)
        var i = 0
        while i < input.count {
            let b = input[i]
            if b == 61 {
                if i + 2 < input.count, let high = hex(input[i + 1]), let low = hex(input[i + 2]) {
                    result.append(high << 4 | low)
                    i += 3
                    continue
                }
                var j = i + 1
                while j < input.count, input[j] == 32 || input[j] == 9 { j += 1 }
                if j < input.count, input[j] == 13 { j += 1 }
                if j < input.count, input[j] == 10 { i = j + 1; continue }
                if j >= input.count { break }
            }
            result.append(header && b == 95 ? 32 : b)
            i += 1
        }
        return result
    }

    static func words(_ raw: String) -> String {
        guard raw.contains("=?") else { return raw }
        let pattern = /=\?([^?\s]+)\?([BbQq])\?([^?]*)\?=/
        var result = ""
        var cursor = raw.startIndex
        var pending: (charset: String, data: Data)?
        func flush() {
            if let word = pending { result += string(word.data, charset: word.charset) }
            pending = nil
        }
        for match in raw.matches(of: pattern) {
            let gap = raw[cursor..<match.range.lowerBound]
            let charset = String(match.1.split(separator: "*").first ?? "utf-8").lowercased()
            let bytes = Data(match.3.utf8)
            let data = match.2.lowercased() == "b" ? base64(bytes) : quotedPrintable(bytes, header: true)
            if pending == nil || !gap.allSatisfy(\.isWhitespace) {
                flush()
                result += gap
            }
            if let word = pending, word.charset == charset {
                pending = (charset, word.data + data)
            } else {
                flush()
                pending = (charset, data)
            }
            cursor = match.range.upperBound
        }
        flush()
        return result + raw[cursor...]
    }

    static func headers(_ data: Data) -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        let text = string(data, charset: "utf-8").replacingOccurrences(of: "\r\n", with: "\n")
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.first == " " || line.first == "\t" {
                if !result.isEmpty { result[result.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces) }
            } else if let colon = line.firstIndex(of: ":") {
                result.append((String(line[..<colon]).lowercased(),
                               line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
            }
        }
        return result
    }

    static func parameter(_ name: String, in list: [String: String]) -> String? {
        if let value = list[name] { return words(value) }
        var joined = ""
        var extended = false
        if let value = list[name + "*"] { joined = value; extended = true }
        else {
            var i = 0
            while true {
                if let value = list["\(name)*\(i)*"] { joined += value; extended = true }
                else if let value = list["\(name)*\(i)"] { joined += value }
                else { break }
                i += 1
            }
        }
        guard !joined.isEmpty else { return nil }
        guard extended else { return words(joined) }
        let fields = joined.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        let charset = fields.count == 3 ? String(fields[0]) : "utf-8"
        let encoded = fields.count == 3 ? String(fields[2]) : joined
        return string(quotedPrintable(Data(encoded.replacingOccurrences(of: "%", with: "=").utf8)), charset: charset)
    }

    static func date(_ raw: String) -> Date? {
        let text = raw.replacing(/\([^)]*\)/, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz",
                       "d MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm Z", "d-MMM-yyyy HH:mm:ss Z"] {
            if let date = formatter(format).date(from: text) { return date }
        }
        return nil
    }

    static func formatter(_ format: String) -> DateFormatter {
        let cache = Thread.current.threadDictionary
        if let formatter = cache["Sudora." + format] as? DateFormatter { return formatter }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        cache["Sudora." + format] = formatter
        return formatter
    }

    static func folderName(_ raw: String) -> String {
        var result = ""
        var rest = raw[...]
        while let start = rest.firstIndex(of: "&"), let end = rest[start...].firstIndex(of: "-") {
            result += rest[..<start]
            let code = rest[rest.index(after: start)..<end]
            if code.isEmpty { result += "&" } else {
                let data = base64(Data(code.replacingOccurrences(of: ",", with: "/").utf8))
                result += String(data: data.prefix(data.count & ~1), encoding: .utf16BigEndian) ?? ""
            }
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}
