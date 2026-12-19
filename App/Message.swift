import CoreFoundation
import CryptoKit
import Foundation

struct MailError: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

struct Message: Identifiable, Sendable {
  let id = UUID()
  let uid, sender, address, subject, date, body: String
  let hasAttachment: Bool
  let timestamp: Date?
  var html: String?
  var internetID: String?
  var replyParent: String?
  var draftCopyOnly = false
  var draftSubject = ""
  var draftBody = ""
  var recipient: String?
  var recipients: [String] = []
  var copies: [String] = []
  var replyAddresses: [String] = []
  var unread = true
  var starred = false

  static func parse(_ raw: String) -> Message {
    parse(Data(raw.utf8), uid: nil)
  }

  static func parse(_ raw: Data, uid: String?) -> Message {
    let (headers, content) = split(raw)
    let from = headers["from"] ?? ""
    let date = headers["date"] ?? ""
    let subject = decode(headers["subject"] ?? "")
    var parts = Parts()
    parts.read(headers, content, depth: 0)
    let plain = parts.text ?? parts.html.flatMap(htmlText)
    let targets = addresses(headers["to"])
    let copies = addresses(headers["cc"])
    let replies = addresses(headers["reply-to"])
    return Message(
      uid: uid ?? "sha256:" + SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(),
      sender: from.isEmpty ? "未知发件人" : decode(from),
      address: replies.first ?? mailbox(from) ?? "",
      subject: subject.isEmpty ? "无主题" : subject,
      date: date,
      body: plain ?? "这封邮件没有可显示的纯文本内容。",
      hasAttachment: parts.hasAttachment, timestamp: parseDate(date), html: parts.html, internetID: headers["message-id"], replyParent: headers["in-reply-to"],
      draftCopyOnly: parts.hasAttachment || headers["bcc"] != nil ||
        (headers["cc"] != nil && copies.isEmpty) || parts.html != nil ||
        (headers["to"] != nil && targets.isEmpty),
      draftSubject: subject, draftBody: plain ?? "", recipient: targets.isEmpty ? nil : targets.joined(separator: ", "),
      recipients: targets, copies: copies, replyAddresses: replies)
  }

  // Split on commas outside quoted names and comments. Never infer an address from a display name.
  private static func addresses(_ header: String?) -> [String] {
    guard let header else { return [] }
    var quoted = false, escaped = false, depth = 0
    var field = ""
    var result = [String]()
    for c in header + "," {
      if escaped { escaped = false; if depth == 0 { field.append(c) }; continue }
      if c == "\\" && (quoted || depth > 0) { escaped = true; continue }
      if !quoted && c == "(" { depth += 1; continue }
      if depth > 0 { if c == ")" { depth -= 1 }; continue }
      if c == "\"" { quoted.toggle() }
      if !quoted && c == "," {
        guard let address = mailbox(field) else { return [] }
        result.append(address)
        field = ""
      } else { field.append(c) }
    }
    return quoted || depth != 0 ? [] : result
  }

  // Only use literal mailbox addresses. Encoded display names may themselves resemble addresses.
  private static func mailbox(_ input: String?) -> String? {
    guard let input else { return nil }
    var value = input
    if let start = input.lastIndex(of: "<"), let end = input.lastIndex(of: ">"), start < end {
      value = String(input[input.index(after: start)..<end])
    }
    value = value.trimmingCharacters(in: .whitespaces)
    return validAddress(value) ? value : nil
  }

  private static func parseDate(_ header: String) -> Date? {
    guard !header.isEmpty, header.utf8.count < 160 else { return nil }
    let date =
      header.components(separatedBy: ",").last?.components(separatedBy: "(").first?
      .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") ?? ""
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat =
      date.filter({ $0 == ":" }).count == 1 ? "d MMM yyyy HH:mm Z" : "d MMM yyyy HH:mm:ss Z"
    return formatter.date(from: date)
  }

  private static func split(_ raw: Data) -> ([String: String], Data) {
    guard let boundary = raw.prefix(65536).range(of: Data("\r\n\r\n".utf8)) else {
      return ([:], raw)
    }
    var headers = [String: String]()
    let block = String(decoding: raw[..<boundary.lowerBound], as: UTF8.self)
      .replacingOccurrences(of: "\r\n[ \\t]+", with: " ", options: .regularExpression)
    for line in block.components(separatedBy: "\r\n") {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].lowercased()
      if headers[key] == nil {
        headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      }
    }
    return (headers, raw[boundary.upperBound...])
  }

  // Walk MIME containers without rendering remote HTML or decoding attachments.
  private struct Parts {
    var text: String?
    var html: String?
    var hasAttachment = false
    private var remaining = 128

    mutating func read(_ headers: [String: String], _ content: Data, depth: Int) {
      guard depth < 8, remaining > 0 else { return }
      remaining -= 1
      let type = headers["content-type"] ?? "text/plain"
      let disposition = headers["content-disposition"]?.lowercased() ?? ""
      if disposition.hasPrefix("attachment") || disposition.contains("filename=")
        || disposition.contains("filename*=") || parameter("name", in: type) != nil
      {
        hasAttachment = true
        return
      }
      if type.lowercased().hasPrefix("multipart/") {
        guard let token = parameter("boundary", in: type), !token.isEmpty, token.utf8.count <= 70
        else { return }
        let marker = Data(("--" + token).utf8)
        var start: Data.Index?
        var cursor = content.startIndex
        while remaining > 0, depth < 7,
          let found = content.range(of: marker, in: cursor..<content.endIndex)
        {
          cursor = found.upperBound
          guard
            found.lowerBound == content.startIndex
              || content[..<found.lowerBound].suffix(2).elementsEqual([13, 10])
          else { continue }
          let next = content[cursor...].drop(while: { $0 == 32 || $0 == 9 })
          let closing = next.starts(with: [45, 45])
          guard closing || next.starts(with: [13, 10]) else { continue }
          if let start, start <= found.lowerBound {
            let (h, b) = split(content[start..<found.lowerBound])
            read(h, b, depth: depth + 1)
          }
          if closing { return }
          start = next.startIndex + 2
        }
        return
      }
      let media = type.components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces)
        .lowercased()
      guard (media == "text/plain" && text == nil) || (media == "text/html" && html == nil) else {
        return
      }
      let bytes: Data
      switch headers["content-transfer-encoding"]?.lowercased() {
      case "base64":
        guard let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters) else {
          return
        }
        bytes = data
      case "quoted-printable": bytes = unquote(content)
      default: bytes = content
      }
      let decoded = string(bytes, charset: parameter("charset", in: type))
      guard !decoded.allSatisfy(\.isWhitespace) else { return }
      if media == "text/plain" { text = decoded } else { html = decoded }
    }
  }

  // Extract visible text only. No HTML importer, scripts, URL resolution or resource loading.
  private static let htmlToken = try! NSRegularExpression(
    pattern:
      #"(?is)<!--.*?(?:-->|\z)|<(head|style|script|iframe|object|template|svg)\b.*?(?:</\1\s*>|\z)|</?([a-z0-9:!-]++)(?:"[^"]*"|'[^']*'|[^<>"']++)*+>|&(#x[\da-f]{1,6}|#\d{1,7}|[a-z]{2,8});"#
  )

  private static func htmlText(_ html: String) -> String? {
    let entities = [
      "amp": "&", "lt": "<", "gt": ">", "nbsp": " ", "quot": "\"", "apos": "'", "copy": "©",
      "mdash": "—", "hellip": "…",
    ]
    let breaks: Set<String> = [
      "div", "br", "p", "hr", "li", "tr", "section", "h1", "h2", "h3", "h4", "h5", "h6",
    ]
    let source = html as NSString
    var result = ""
    var offset = 0
    htmlToken.enumerateMatches(in: html, range: NSRange(location: 0, length: source.length)) {
      match, _, _ in
      guard let match else { return }
      result += source.substring(
        with: NSRange(location: offset, length: match.range.location - offset))
      offset = NSMaxRange(match.range)
      if match.range(at: 2).location != NSNotFound {
        let tag = source.substring(with: match.range(at: 2)).lowercased()
        if breaks.contains(tag) { result += "\n" }
        if tag == "td" || tag == "th" { result += " " }
      } else if match.range(at: 3).location != NSNotFound {
        let code = source.substring(with: match.range(at: 3)).lowercased()
        let hex = code.hasPrefix("#x")
        if code.hasPrefix("#"), let n = UInt32(code.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
          let scalar = UnicodeScalar(n)
        {
          result.unicodeScalars.append(scalar)
        } else {
          result += entities[code] ?? source.substring(with: match.range)
        }
      }
    }
    result += source.substring(from: offset)
    let text = result.split(whereSeparator: \.isNewline).map {
      $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }.filter { !$0.isEmpty }.joined(separator: "\n")
    return text.isEmpty ? nil : text
  }

  private static func parameter(_ key: String, in header: String) -> String? {
    let pattern = #";\s*"# + key + #"\s*=\s*("[^"]*"|[^;\s]+)"#
    guard let range = header.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
      let eq = header[range].firstIndex(of: "=")
    else { return nil }
    return header[header.index(after: eq)..<range.upperBound]
      .trimmingCharacters(in: CharacterSet(charactersIn: " \"\t"))
  }

  private static func string(_ data: Data, charset: String?) -> String {
    if let charset, charset.lowercased() != "utf-8" {
      let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
      if encoding != kCFStringEncodingInvalidId,
        let value = String(
          data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        )
      {
        return value
      }
    }
    return String(decoding: data, as: UTF8.self)
  }

  private static func unquote(_ input: Data) -> Data {
    var output = Data(capacity: input.count)
    var i = input.startIndex
    while i < input.endIndex {
      if input[i] == 61, i + 2 < input.endIndex {
        if input[i + 1] == 13 && input[i + 2] == 10 {
          i += 3
          continue
        }
        if let byte = UInt8(String(decoding: input[i + 1...i + 2], as: UTF8.self), radix: 16) {
          output.append(byte)
          i += 3
          continue
        }
      }
      output.append(input[i])
      i += 1
    }
    return output
  }

  static func quoted(_ input: String) -> String {
    String(decoding: unquote(Data(input.utf8)), as: UTF8.self)
  }

  private static let encodedWord = try! NSRegularExpression(
    pattern: #"=\?([^?\s]{1,64})\?([bq])\?([^?]*)\?="#, options: .caseInsensitive)

  static func decode(_ input: String) -> String {
    var result = ""
    var cursor = input.startIndex
    for match in encodedWord.matches(in: input, range: NSRange(input.startIndex..., in: input)) {
      guard let whole = Range(match.range, in: input),
        let charset = Range(match.range(at: 1), in: input),
        let encoding = Range(match.range(at: 2), in: input),
        let value = Range(match.range(at: 3), in: input)
      else { continue }
      let gap = input[cursor..<whole.lowerBound]
      if cursor == input.startIndex || !gap.allSatisfy({ $0.isWhitespace }) { result += gap }
      cursor = whole.upperBound
      let data: Data?
      if input[encoding].lowercased() == "q" {
        data = unquote(Data(input[value].replacingOccurrences(of: "_", with: " ").utf8))
      } else {
        data = Data(base64Encoded: String(input[value]))
      }
      if let data {
        result += string(data, charset: String(input[charset]))
      } else {
        result += input[whole]
      }
    }
    result += input[cursor...]
    return result.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(
      of: "\n", with: " ")
  }
}

func validAddress(_ value: String) -> Bool {
  guard value.utf8.count <= 254, let at = value.lastIndex(of: "@") else { return false }
  let local = String(value[..<at])
  let domain = String(value[value.index(after: at)...])
  return local.utf8.count <= 64 && !local.hasPrefix(".") && !local.hasSuffix(".")
    && !local.contains("..") && domain.contains(".") && validHost(domain)
    && local.range(of: #"\A[A-Za-z0-9.!#$%&'*+/=?^_{}|`~-]+\z"#, options: .regularExpression) != nil
}

func validHost(_ host: String) -> Bool {
  host.utf8.count <= 253 && !host.isEmpty
    && host.split(separator: ".", omittingEmptySubsequences: false)
      .allSatisfy { label in
        !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
          && label.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
          }
      }
}

struct Recipients {
  let to: [String]
  let cc: [String]

  init?(_ input: String, cc: String = "", allowEmpty: Bool = false) {
    var seen = Set<String>()
    func parse(_ value: String) -> [String]? {
      if value.isEmpty { return [] }
      let fields = value.components(separatedBy: CharacterSet(charactersIn: ",，;；"))
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard fields.allSatisfy(validAddress) else { return nil }
      return fields.filter { seen.insert($0.lowercased()).inserted }
    }
    guard let primary = parse(input), allowEmpty || !primary.isEmpty,
      let copied = parse(cc) else { return nil }
    to = primary
    self.cc = copied
  }
}

func envelope(from: String, to: String, subject: String, body: String, messageID: UUID = UUID(), draft: Bool = false, replyParent: String? = nil, cc: String = "") throws -> String {
  guard validAddress(from), let group = Recipients(to, cc: cc, allowEmpty: draft), subject.utf8.count <= 600,
    !subject.contains(where: { $0.isNewline })
  else {
    throw MailError("请检查邮箱地址和主题（最多 600 字节）")
  }
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
  var words = [String]()
  var chunk = Data()
  func flush() {
    words.append("=?UTF-8?B?\(chunk.base64EncodedString())?=")
    chunk.removeAll()
  }
  for scalar in subject.unicodeScalars {
    if chunk.count + scalar.utf8.count > 42 { flush() }
    chunk.append(contentsOf: scalar.utf8)
  }
  if !chunk.isEmpty { flush() }
  let normalized = body.replacingOccurrences(of: "\r\n", with: "\n")
    .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
  let payload = Data(normalized.utf8).base64EncodedString(options: [
    .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
  ])
  func formatted(_ addresses: [String]) -> String {
    addresses.map { "<\($0)>" }.joined(separator: ",\r\n ")
  }
  var lines = [
    "Date: " + formatter.string(from: Date()), "From: <\(from)>", "To: " + formatted(group.to),
    "Subject: " + words.joined(separator: "\r\n "),
    "Message-ID: <\(messageID.uuidString)@\(from.split(separator:"@")[1])>", "MIME-Version: 1.0",
    "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", "", payload,
  ]
  // Only one literal Message-ID may be copied from the untrusted original headers.
  if let parent = replyParent, parent.utf8.count < 900,
    parent.range(of: #"\A<[^<>\s@]+@[^<>\s@]+>\z"#, options: .regularExpression) != nil,
    parent.utf8.allSatisfy({ (33...126).contains($0) }) {
    lines.insert(contentsOf: ["In-Reply-To: " + parent, "References: " + parent], at: 5)
  }
  if !group.cc.isEmpty { lines.insert("Cc: " + formatted(group.cc), at: 3) }
  if draft && to.isEmpty { lines.remove(at: 2) }
  return lines.joined(separator: "\r\n")
}
