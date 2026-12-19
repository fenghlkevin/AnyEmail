import Foundation
import Network

struct Account: Codable, Equatable, Sendable {
  var email = "", pop = "", smtp = ""
  var popPort: Int?
  var smtpPort: Int?
  var imap: Bool?
  var incomingPort: Int { popPort ?? (imap == true ? 993 : 995) }
  var valid: Bool {
    validAddress(email) && validHost(pop) && validHost(smtp)
      && (1...65535).contains(incomingPort) && (1...65535).contains(smtpPort ?? 465)
  }
}

// The line-oriented transport also lets protocol tests run against scripted, offline responses.
protocol MailChannel {
  func write(_ value: String) async throws
  func line() async throws -> Data
  func literal(_ count: Int) async throws -> Data
}

// One sequential reader per transaction. NWConnection verifies the host using system TLS trust.
private final class TLSChannel: MailChannel, @unchecked Sendable {
  private let connection: NWConnection
  private var buffer = Data()
  private static let delimiter = Data([13, 10])
  private let deadline: DispatchWorkItem

  init(_ host: String, _ port: NWEndpoint.Port, timeout: Int = 60) {
    let link = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tls)
    connection = link
    deadline = DispatchWorkItem { [weak link] in link?.cancel() }
    link.stateUpdateHandler = { [weak link] state in
      switch state {
      case .waiting, .failed: link?.cancel()
      default: break
      }
    }
    link.start(queue: .global())
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: deadline)
  }

  func close() {
    deadline.cancel()
    connection.cancel()
  }

  func write(_ value: String) async throws {
    try Task.checkCancellation()
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
      connection.send(
        content: Data((value + "\r\n").utf8),
        completion: .contentProcessed { error in
          if let error { c.resume(throwing: error) } else { c.resume() }
        })
    }
  }

  func line() async throws -> Data {
    try Task.checkCancellation()
    while true {
      if let r = buffer.range(of: Self.delimiter) {
        let result = buffer[..<r.lowerBound]
        buffer = buffer[r.upperBound...]
        return result
      }
      guard buffer.count < 65536 else { throw MailError("服务器响应过长") }
      try await readMore()
    }
  }

  func literal(_ count: Int) async throws -> Data {
    while buffer.count < count { try await readMore() }
    let result = Data(buffer.prefix(count))
    buffer.removeFirst(count)
    return result
  }

  private func readMore() async throws {
      try Task.checkCancellation()
      let block: Data = try await withCheckedThrowingContinuation { c in
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { data, _, _, _ in
          if let data, !data.isEmpty {
            c.resume(returning: data)
          } else {
            c.resume(throwing: MailError("加密连接中断或超时，请检查网络和服务器地址"))
          }
        }
      }
      buffer.append(block)
  }
}

struct Transport {
  let channel: any MailChannel

  static func fetch(_ account: Account, _ password: String, knownUIDs: Set<String> = [])
    async throws -> ([Message], Int)
  {
    try validate(account, password)
    let stream = TLSChannel(account.pop, NWEndpoint.Port(rawValue: UInt16(account.incomingPort))!)
    defer { stream.close() }
    return try await Transport(channel: stream).receive(account, password, knownUIDs: knownUIDs)
  }

  static func send(
    _ account: Account, _ password: String, to: String, subject: String, body: String, messageID: UUID = UUID(), replyParent: String? = nil, cc: String = ""
  ) async throws {
    try validate(account, password)
    let data = try envelope(from: account.email, to: to, subject: subject, body: body, messageID: messageID, replyParent: replyParent, cc: cc)
    let stream = TLSChannel(
      account.smtp, NWEndpoint.Port(rawValue: UInt16(account.smtpPort ?? 465))!)
    defer { stream.close() }
    try await Transport(channel: stream).submit(account, password, to: to, data: data, cc: cc)
  }

  static func validate(_ account: Account, _ password: String) throws {
    guard account.valid, !password.isEmpty, !password.contains(where: { $0.isNewline }),
      !password.utf8.contains(0)
    else { throw MailError("请检查邮箱地址、服务器和授权码") }
  }

  private func reply() async throws -> String {
    String(decoding: try await channel.line(), as: UTF8.self)
  }

  @discardableResult
  private func pop(_ command: String? = nil) async throws -> [Substring] {
    if let command { try await channel.write(command) }
    let response = try await reply().split(separator: " ")
    guard response.first == "+OK" else {
      throw MailError("POP3 请求失败，请检查授权码和收信服务设置")
    }
    return response
  }

  func receive(_ account: Account, _ password: String, knownUIDs: Set<String>) async throws -> (
    [Message], Int
  ) {
    if account.imap == true {
      let session = IMAPSession(channel)
      try await session.login(account, password)
      let (count, validity) = try await session.select(.inbox, writable: false)
      let items = try await session.metadata(.inbox, count, validity, cached: [])
      var result = [Message](), skipped = 0
      for (state, size) in items.reversed() where !knownUIDs.contains(state.key) {
        if size > 1_048_576 { skipped += 1; continue }
        if let body = try await session.download(state) { result.append(body) }
      }
      await session.logout()
      return (result, skipped)
    }
    try await pop()
    try await pop("USER " + account.email)
    try await pop("PASS " + password)
    let stat = try await pop("STAT")
    guard stat.count >= 2, let count = Int(stat[1]), count >= 0 else { throw MailError("无法读取邮件数量") }
    var messages = [Message]()
    var skipped = 0
    var seen = knownUIDs
    var supportsUIDL = true
    // Message numbers are session-local. Query only the newest 20 instead of listing every UID.
    for n in stride(from: count, through: max(1, count - 19), by: -1) {
      var uid: String?
      if supportsUIDL {
        try await channel.write("UIDL \(n)")
        let info = try await reply().split(separator: " ")
        if info.first == "-ERR" {
          supportsUIDL = false
        } else {
          guard info.count >= 3, info[0] == "+OK", Int(info[1]) == n, info[2].utf8.count <= 70,
            info[2].utf8.allSatisfy({ (33...126).contains($0) })
          else { throw MailError("POP3 邮件标识无效") }
          let token = String(info[2])
          if seen.contains(token) { continue }
          uid = token
        }
      }
      let size = try await pop("LIST \(n)")
      guard size.count >= 3, Int(size[1]) == n, let bytes = Int(size[2]),
        (0...1_048_576).contains(bytes)
      else {
        skipped += 1
        continue
      }
      try await pop("RETR \(n)")
      var raw = Data(capacity: bytes)
      while true {
        let line = try await channel.line()
        if line.count == 1 && line.first == 46 { break }
        raw.append(line.starts(with: [46, 46]) ? line.dropFirst() : line)
        raw.append(contentsOf: [13, 10])
        guard raw.count <= 1_048_576 else { throw MailError("邮件超过下载限制") }
      }
      let message = Message.parse(raw, uid: uid)
      if seen.insert(message.uid).inserted { messages.append(message) }
    }
    try? await channel.write("QUIT")
    return (messages, skipped)
  }

  @discardableResult
  private func smtp(_ command: String?, _ expected: Int...) async throws -> [String] {
    if let command { try await channel.write(command) }
    var lines = [String]()
    while lines.count < 100 {
      let response = try await reply()
      guard response.utf8.count <= 2048, let code = Int(response.prefix(3)), expected.contains(code)
      else {
        let code = Int(response.prefix(3)) ?? 0
        if code == 534 || code == 535 { throw MailError("SMTP 身份验证失败，请检查授权码和发信服务设置") }
        throw MailError("SMTP 请求失败（\(code)）")
      }
      lines.append(String(response.dropFirst(4)))
      if !response.dropFirst(3).hasPrefix("-") { return lines }
    }
    throw MailError("SMTP 响应过长")
  }

  func submit(_ account: Account, _ password: String, to: String, data: String, cc: String = "") async throws {
    guard let group = Recipients(to, cc: cc) else { throw MailError("请检查收件人及抄送地址") }
    try await smtp(nil, 220)
    let capabilities = try await smtp("EHLO [127.0.0.1]", 250)
    let mechanisms = capabilities.flatMap { line -> [Substring] in
      let fields = line.uppercased().split(whereSeparator: { $0 == "=" || $0 == " " })
      return fields.first == "AUTH" ? Array(fields.dropFirst()) : []
    }
    if mechanisms.contains("LOGIN") || mechanisms.isEmpty {
      try await smtp("AUTH LOGIN", 334)
      try await smtp(Data(account.email.utf8).base64EncodedString(), 334)
      try await smtp(Data(password.utf8).base64EncodedString(), 235)
    } else if mechanisms.contains("PLAIN") {
      let token = Data(("\0" + account.email + "\0" + password).utf8).base64EncodedString()
      try await smtp("AUTH PLAIN " + token, 235)
    } else {
      throw MailError("该 SMTP 服务器未提供 LOGIN 或 PLAIN 认证")
    }
    try await smtp("MAIL FROM:<\(account.email)>", 250)
    for address in group.to + group.cc {
      try await smtp("RCPT TO:<\(address)>", 250, 251)
    }
    try await smtp("DATA", 354)
    // The body is always Base64-encoded and cannot contain an SMTP end-of-data marker.
    try await channel.write(data)
    do {
      try await smtp(".", 250)
    } catch {
      throw MailError("未收到 SMTP 投递成功确认，请核实后再重发。\(error.localizedDescription)")
    }
    try? await channel.write("QUIT")
  }
}

struct IMAPResult {
  var folders = [IMAPFolder]()
  var messages = [Mail]()
  var skipped = 0
  var warnings = [String]()
  var cleaned = [DraftCleanup]()
}

// A session is sequential. IDLE always has a separate socket from the writer.
final class IMAPSession {
  private let channel: any MailChannel
  private var serial = 0
  private struct Rejected: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
  }
  private let malformed = MailError("IMAP 服务器响应无效")
  private var capabilities = Set<String>()
  init(_ channel: any MailChannel) { self.channel = channel }

  private func quote(_ value: String) throws -> String {
    guard !value.utf8.contains(where: { $0 < 32 || $0 == 127 }) else { throw malformed }
    return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  private func line() async throws -> String {
    String(decoding: try await channel.line(), as: UTF8.self)
  }

  @discardableResult
  private func command(_ request: String, literal: String? = nil, onLine: (String) async throws -> Void = { _ in }) async throws -> String {
    serial += 1
    let tag = "A\(serial)"
    try await channel.write(tag + " " + request)
    var pending = literal
    for _ in 0..<8192 {
      let raw = try await line()
      if raw.first == "+", let data = pending {
        pending = nil
        try await channel.write(data)
        continue
      }
      let fields = raw.split(separator: " ", maxSplits: 2)
      guard fields.count >= 2 else { throw malformed }
      if fields[0] == tag {
        guard fields[1].uppercased() == "OK" else {
          if serial == 1 { throw MailError("IMAP 登录失败，请检查邮箱地址和应用专用密码") }
          throw Rejected("IMAP \(request.prefix(while: { $0 != " " })) 请求被拒绝，请检查文件夹权限")
        }
        guard pending == nil else { throw malformed }
        return raw
      }
      guard fields[0] == "*", fields[1].uppercased() != "BYE" else { throw malformed }
      try await onLine(raw)
    }
    throw malformed
  }

  func login(_ account: Account, _ password: String) async throws {
    guard try await line().uppercased().hasPrefix("* OK") else { throw malformed }
    try await command("LOGIN \(quote(account.email)) \(quote(password))")
    if ["imap.163.com", "imap.126.com"].contains(account.pop.lowercased()) {
      // NetEase may reject SELECT from clients that do not identify themselves.
      do { try await command(#"ID ("name" "AnyEmail" "version" "0.2")"#) }
      catch is Rejected { /* ID is optional on some endpoints. */ }
    }
  }

  func logout() async { try? await channel.write("A\(serial + 1) LOGOUT") }

  private func discover() async throws {
    try await command("CAPABILITY") { raw in
      if raw.uppercased().hasPrefix("* CAPABILITY ") {
        self.capabilities.formUnion(raw.uppercased().split(separator: " ").dropFirst(2).map(String.init))
      }
    }
  }

  private func list() async throws -> [IMAPFolder] {
    var folders = [IMAPFolder.inbox]
    try await command("LIST \"\" \"*\"") { raw in
      guard raw.uppercased().hasPrefix("* LIST ("), let end = raw.firstIndex(of: ")") else { return }
      let flags = raw[..<end].uppercased().split { " (".contains($0) }
      let parts = raw[raw.index(after: end)...].split(separator: " ", maxSplits: 1)
      guard parts.count == 2 else { throw self.malformed }
      var name = String(parts[1])
      if name.first == "{", name.last == "}", let length = Int(name.dropFirst().dropLast()),
        (0...4096).contains(length) {
        name = String(decoding: try await self.channel.literal(length), as: UTF8.self)
        _ = try await self.line()
      } else if name.first == "\"", name.last == "\"" {
        name = name.dropFirst().dropLast().replacingOccurrences(of: "\\\"", with: "\"")
          .replacingOccurrences(of: "\\\\", with: "\\")
      }
      guard !flags.contains("\\NOSELECT"), !flags.contains("\\NONEXISTENT"),
        !flags.contains("\\FLAGGED"), !flags.contains("\\IMPORTANT"),
        name.uppercased() != "INBOX", !folders.contains(where: { $0.name == name }) else { return }
      var role: MailFolder?
      let all = flags.contains("\\ALL") && self.capabilities.contains("X-GM-EXT-1")
      if flags.contains("\\TRASH") { role = .trash }
      else if flags.contains("\\SENT") { role = .sent }
      else if flags.contains("\\DRAFTS") { role = .drafts }
      else if flags.contains("\\ARCHIVE") || all { role = .archive }
      else {
        switch name.lowercased() {
        case "sent", "sent items", "sent messages": role = .sent
        case "drafts": role = .drafts
        case "archive": role = .archive
        case "trash", "deleted items", "deleted messages": role = .trash
        default: break
        }
      }
      folders.append(IMAPFolder(name: name, role: role, allMail: all))
    }
    return folders
  }

  func select(_ folder: IMAPFolder, writable: Bool) async throws -> (Int, UInt32) {
    var count: Int?
    var validity: UInt32?
    let name = folder == .inbox ? "INBOX" : try quote(folder.name)
    let response = try await command((writable ? "SELECT " : "EXAMINE ") + name) { raw in
      let line = raw.uppercased()
      let fields = line.split(separator: " ")
      if fields.count == 3, fields[2] == "EXISTS" { count = Int(fields[1]) }
      if line.hasPrefix("* OK [UIDVALIDITY "), fields.count >= 4 {
        validity = UInt32(fields[3].dropLast())
      }
    }
    if writable && response.uppercased().contains("[READ-ONLY]") { throw Rejected("IMAP 文件夹只读") }
    guard let count, count >= 0, let validity, validity > 0 else { throw malformed }
    return (count, validity)
  }

  func metadata(_ folder: IMAPFolder, _ count: Int, _ validity: UInt32, cached: [UInt32])
    async throws -> [(IMAPState, UInt64)]
  {
    guard count > 0 else { return [] }
    var results = [(IMAPState, UInt64)](), seen = Set<UInt32>()
    let attrs = folder.allMail ? "(UID RFC822.SIZE FLAGS X-GM-LABELS)" : "(UID RFC822.SIZE FLAGS)"
    func consume(_ raw: String) throws {
      let fields = raw.uppercased().split { " ()".contains($0) }
      guard fields.count > 3, fields[2] == "FETCH",
        let sizeIndex = fields.firstIndex(of: "RFC822.SIZE") else { return }
      guard let index = fields.firstIndex(of: "UID"), index + 1 < fields.count,
        sizeIndex + 1 < fields.count, let uid = UInt32(fields[index + 1]), uid > 0,
        let size = UInt64(fields[sizeIndex + 1]) else { throw malformed }
      if fields.contains("\\DELETED") { return }
      if folder.allMail && (fields.contains("\\INBOX") || fields.contains("\\SENT") || fields.contains("\\DRAFT")) { return }
      guard seen.insert(uid).inserted else { return }
      results.append((IMAPState(folder: folder, validity: validity, uid: uid,
        unread: !fields.contains("\\SEEN"), starred: fields.contains("\\FLAGGED")), size))
    }
    try await command("FETCH \(max(1, count - 19)):\(count) \(attrs)", onLine: consume)
    let older = cached.filter { !seen.contains($0) }
    for offset in stride(from: 0, to: older.count, by: 200) {
      let ids = older.dropFirst(offset).prefix(200).map(String.init).joined(separator: ",")
      try await command("UID FETCH \(ids) \(attrs)", onLine: consume)
    }
    return results
  }

  func download(_ state: IMAPState) async throws -> Message? {
    try await downloadBatch([state])[state.uid]
  }

  // IMAP may return FETCH records out of order, with UID before or after the literal.
  private func downloadBatch(_ states: [IMAPState]) async throws -> [UInt32: Message] {
    guard !states.isEmpty else { return [:] }
    let ids = states.map { String($0.uid) }.joined(separator: ",")
    var result = [UInt32: Message]()
    try await command("UID FETCH \(ids) (UID BODY.PEEK[])") { raw in
      let line = raw.uppercased()
      guard line.contains(" FETCH "), let marker = line.range(of: "BODY[] {") else { return }
      guard line.last == "}", let length = Int(line[marker.upperBound...].dropLast()),
        (0...1_048_576).contains(length) else { throw self.malformed }
      let data = try await self.channel.literal(length)
      let tail = try await self.line().uppercased()
      let fields = (line + " " + tail).split { " ()".contains($0) }
      guard tail.last == ")", let index = fields.firstIndex(of: "UID"),
        index + 1 < fields.count, let uid = UInt32(fields[index + 1]), result[uid] == nil,
        let state = states.first(where: { $0.uid == uid }) else { throw self.malformed }
      var message = Message.parse(data, uid: state.key)
      message.unread = state.unread
      message.starred = state.starred
      result[uid] = message
    }
    return result
  }

  private func upload(_ mail: Mail, _ old: IMAPState, folders: [IMAPFolder]) async throws -> IMAPState? {
    var state = old
    let prefix = "UID STORE \(old.uid) "
    if mail.unread != old.unread {
      try await command(prefix + (mail.unread ? "-" : "+") + "FLAGS.SILENT (\\Seen)")
      state.unread = mail.unread
    }
    if mail.starred != old.starred {
      try await command(prefix + (mail.starred ? "+" : "-") + "FLAGS.SILENT (\\Flagged)")
      state.starred = mail.starred
    }
    guard mail.folder != (old.folder.role ?? .inbox) ||
      mail.customFolder != (old.folder.role == nil ? old.folder.name : nil) else { return state }
    guard let target = folders.first(where: {
      if let name = mail.customFolder { return $0.name == name }
      return $0.role == mail.folder
    }) else { throw Rejected("服务器没有对应的目标文件夹") }
    if target.allMail && old.folder == .inbox {
      try await command(prefix + "-X-GM-LABELS (\\Inbox)")
      return nil
    }
    if old.folder.allMail && target == .inbox {
      try await command(prefix + "+X-GM-LABELS (\\Inbox)")
      return nil
    }
    // Never use a mailbox-wide EXPUNGE. It can purge another client's deletions.
    guard capabilities.contains("MOVE"), !target.allMail else {
      throw Rejected("该服务器或目标文件夹不支持安全移动，邮件仍在原文件夹")
    }
    let reply = try await command("UID MOVE \(old.uid) \(quote(target.name))")
    let fields = reply.uppercased().split { " []".contains($0) }
    guard let i = fields.firstIndex(of: "COPYUID"), i + 3 < fields.count,
      let validity = UInt32(fields[i + 1]), validity > 0, UInt32(fields[i + 2]) == old.uid,
      let uid = UInt32(fields[i + 3]), uid > 0 else { return nil }
    state.folder = target
    state.uid = uid
    state.validity = validity
    return state
  }

  func synchronize(_ account: MailAccount, _ password: String, _ snapshot: [Mail], _ cleanup: [DraftCleanup] = []) async throws -> IMAPResult {
    try await login(account.server, password)
    try await discover()
    let folders = try await list()
    var result = IMAPResult(folders: folders)
    var cached = snapshot
    for i in cached.indices where cached[i].remote == nil {
      // Upgrade the original inbox-only cache without pushing stale local flags.
      guard let parts = cached[i].uid?.split(separator: ":"), parts.count == 2,
        let epoch = UInt32(parts[0]), let uid = UInt32(parts[1]) else { continue }
      cached[i].adopt(IMAPState(folder: .inbox, validity: epoch, uid: uid,
        unread: cached[i].unread, starred: cached[i].starred))
    }
    if !cleanup.isEmpty || cached.contains(where: { $0.draftRevision != nil && $0.folder == .drafts }) {
      try await syncDrafts(account, folders, &cached, cleanup, &result)
    }
    // A discarded local revision must never be appended on a later refresh.
    for i in cached.indices where cached[i].folder != .drafts && cached[i].remote != nil {
      cached[i].draftRevision = nil
    }
    let sources = cached.map { $0.remote?.folder.name }
    let edits = cached.indices.filter { cached[$0].needsUpload && cached[$0].draftRevision == nil }
    for folder in folders {
      let indices = edits.filter { sources[$0] == folder.name }
      guard !indices.isEmpty else { continue }
      let epoch: UInt32
      do { (_, epoch) = try await select(folder, writable: true) }
      catch let error as Rejected {
        result.warnings.append(folder.title + " · " + error.localizedDescription)
        continue
      }
      for i in indices {
        guard let old = cached[i].remote, old.validity == epoch else {
          result.warnings.append("文件夹标识已更新，未写入旧邮件")
          continue
        }
        do {
          if let updated = try await upload(cached[i], old, folders: folders) {
            cached[i].adopt(updated)
          } else { cached[i].remote = nil }
        } catch let error as Rejected {
          result.warnings.append(error.localizedDescription)
          cached[i].adopt(old)
        }
      }
    }
    // Backfill legacy messages in bounded batches over the already selected connection.
    var remaining = 20
    var bytesLeft: UInt64 = 5 * 1_048_576
    for folder in folders {
      let count: Int, epoch: UInt32
      do { (count, epoch) = try await select(folder, writable: false) }
      catch let error as Rejected {
        result.warnings.append(folder.title + " · " + error.localizedDescription)
        result.messages += cached.filter { $0.remote?.folder.name == folder.name }
        continue
      }
      var existing = [UInt32: Mail]()
      for mail in cached {
        if let state = mail.remote, state.folder.name == folder.name, state.validity == epoch {
          existing[state.uid] = mail
        }
      }
      let items: [(IMAPState, UInt64)]
      do { items = try await metadata(folder, count, epoch, cached: existing.keys.sorted()) }
      catch let error as Rejected {
        result.warnings.append(folder.title + " · " + error.localizedDescription)
        result.messages += existing.values
        continue
      }
      if remaining > 0 && folder.role != .drafts {
        var batch = [IMAPState]()
        for (state, size) in items.sorted(by: { $0.0.uid > $1.0.uid }) {
          guard remaining > 0, size <= min(1_048_576, bytesLeft),
            let saved = existing[state.uid], saved.checkedHTML != true,
            saved.html == nil, saved.draftRevision == nil else { continue }
          batch.append(state)
          remaining -= 1
          bytesLeft -= size
        }
        do {
          for (uid, message) in try await downloadBatch(batch) {
            guard let saved = existing[uid],
              saved.internetID == nil || saved.internetID == message.internetID else { continue }
            existing[uid]?.html = message.html
            existing[uid]?.checkedHTML = true
          }
        } catch is Rejected {
          // An individual read on open remains available on servers rejecting UID sets.
          remaining = 0
        }
      }
      for (state, size) in items.reversed() {
        var mail: Mail
        if let saved = existing[state.uid] {
          mail = saved
        } else {
          if size > 1_048_576 { result.skipped += 1; continue }
          let message: Message
          do {
            guard let fetched = try await download(state) else { continue }
            message = fetched
          } catch let error as Rejected {
            result.warnings.append(folder.title + " · " + error.localizedDescription)
            continue
          }
          mail = Mail.received(message, accountID: account.id, popHost: account.popSource)
          if folder.role == .drafts {
            mail.subject = message.draftSubject
            mail.body = message.draftBody
            mail.draftCopyOnly = message.draftCopyOnly
          }
          if folder.role == .sent || folder.role == .drafts {
            mail.address = message.recipient ?? ""
            mail.contact = mail.address
          }
        }
        mail.adopt(state)
        result.messages.append(mail)
      }
    }
    for draft in cached where draft.draftRevision != nil {
      result.messages.removeAll { $0.id == draft.id }
      result.messages.append(draft)
    }
    await logout()
    return result
  }

  func idle(_ account: Account, _ password: String, ready: () async -> Void) async throws -> Bool {
    try await login(account, password)
    try await discover()
    guard capabilities.contains("IDLE") else { return false }
    _ = try await select(.inbox, writable: false)
    serial += 1
    let tag = "A\(serial)"
    try await channel.write(tag + " IDLE")
    guard try await line().hasPrefix("+") else { throw malformed }
    await ready()
    while !Task.isCancelled {
      let event = try await line().uppercased()
      guard event.hasPrefix("* "), !event.hasPrefix("* BYE") else { throw malformed }
      if event.hasSuffix(" EXISTS") || event.hasSuffix(" EXPUNGE") ||
        event.contains(" FETCH ") || event.hasSuffix(" RECENT") {
        try await channel.write("DONE")
        return true
      }
    }
    throw CancellationError()
  }
}

extension Transport {
  static func syncIMAP(_ account: MailAccount, _ password: String, _ snapshot: [Mail], _ cleanup: [DraftCleanup] = []) async throws -> IMAPResult {
    try validate(account.server, password)
    let stream = TLSChannel(account.pop, NWEndpoint.Port(rawValue: UInt16(account.incomingPort))!, timeout: 180)
    defer { stream.close() }
    return try await withTaskCancellationHandler {
      try await IMAPSession(stream).synchronize(account, password, snapshot, cleanup)
    } onCancel: { stream.close() }
  }

  static func watchIMAP(_ account: Account, _ password: String, ready: @Sendable () async -> Void) async throws -> Bool {
    try validate(account, password)
    let stream = TLSChannel(account.pop, NWEndpoint.Port(rawValue: UInt16(account.incomingPort))!, timeout: 25 * 60)
    defer { stream.close() }
    return try await withTaskCancellationHandler {
      try await IMAPSession(stream).idle(account, password, ready: ready)
    } onCancel: { stream.close() }
  }
}

extension IMAPSession {
  func changeFolder(_ old: IMAPFolder?, to name: String?) async throws {
    try await discover()
    let folders = try await list()
    if let old {
      guard old.role == nil, folders.contains(old) else { throw MailError("文件夹已更改，请刷新后重试") }
    }
    if let name {
      guard !name.isEmpty, name.utf8.count <= 512, name.uppercased() != "INBOX",
        !folders.contains(where: { $0.name == name }) else { throw MailError("文件夹名称重复或无效") }
      if let old { try await command("RENAME \(quote(old.name)) \(quote(name))") }
      else { try await command("CREATE \(quote(name))") }
    } else if let old {
      let (count, _) = try await select(old, writable: false)
      guard count == 0 else { throw MailError("只能删除空文件夹，请先移走其中的邮件") }
      _ = try await select(.inbox, writable: false)
      try await command("DELETE \(quote(old.name))")
    }
    await logout()
  }
}

extension Transport {
  static func changeFolder(_ account: Account, _ password: String, _ old: IMAPFolder?, to name: String?) async throws {
    try validate(account, password)
    let stream = TLSChannel(account.pop, NWEndpoint.Port(rawValue: UInt16(account.incomingPort))!)
    defer { stream.close() }
    let session = IMAPSession(stream)
    try await session.login(account, password)
    try await session.changeFolder(old, to: name)
  }
}

private extension IMAPSession {
  // A stable Message-ID makes a lost APPEND acknowledgement safe to retry.
  func findDraft(_ id: String) async throws -> UInt32? {
    var match: UInt32?
    try await command("UID SEARCH UNDELETED HEADER Message-ID \(quote(id))") { raw in
      let tokens = raw.uppercased().split(separator: " ")
      if tokens.prefix(2) == ["*", "SEARCH"], tokens.count > 2 {
        guard let uid = UInt32(tokens[2]), uid > 0 else { throw self.malformed }
        match = uid
      }
    }
    return match
  }

  func retireDraft(_ state: IMAPState, _ folders: [IMAPFolder]) async throws {
    guard state.folder.role == .drafts, state.uid > 0 else { throw malformed }
    if capabilities.contains("UIDPLUS") {
      try await command("UID STORE \(state.uid) +FLAGS.SILENT (\\Deleted)")
      try await command("UID EXPUNGE \(state.uid)")
    } else if capabilities.contains("MOVE"), let trash = folders.first(where: { $0.role == .trash }) {
      try await command("UID MOVE \(state.uid) \(quote(trash.name))")
    } else { throw Rejected("服务器不支持单封清理，已保留旧草稿") }
  }

  func syncDrafts(_ account: MailAccount, _ folders: [IMAPFolder], _ cached: inout [Mail],
    _ cleanup: [DraftCleanup], _ result: inout IMAPResult) async throws {
    guard let folder = folders.first(where: { $0.role == .drafts }) else {
      result.warnings.append("未找到服务器草稿箱，草稿已保存在本机")
      return
    }
    let epoch: UInt32
    do { (_, epoch) = try await select(folder, writable: true) }
    catch let error as Rejected { result.warnings.append(error.localizedDescription); return }

    for job in cleanup where job.source == account.popSource {
      do {
        if job.state.folder == folder && job.state.validity == epoch {
          try await retireDraft(job.state, folders)
        }
        result.cleaned.append(job)
      } catch let error as Rejected { result.warnings.append(error.localizedDescription) }
    }
    for i in cached.indices {
      let mail = cached[i]
      guard mail.folder == .drafts, let revision = mail.draftRevision else { continue }
      let to = mail.address.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let raw = try? envelope(from: account.email, to: to, subject: mail.subject,
        body: mail.body, messageID: revision, draft: true, replyParent: mail.replyParent, cc: mail.copies?.joined(separator: ", ") ?? ""), raw.utf8.count <= 1_048_576 else {
        result.warnings.append("草稿地址、主题或大小不符合上传要求，已保留本机副本")
        continue
      }
      let messageID = "<\(revision.uuidString)@\(account.email.split(separator: "@").last!)>"
      do {
        var uid = try await findDraft(messageID)
        if uid == nil {
          let flags = mail.starred ? "\\Draft \\Seen \\Flagged" : "\\Draft \\Seen"
          let response = try await command("APPEND \(quote(folder.name)) (\(flags)) {\(raw.utf8.count)}", literal: raw)
          let fields = response.uppercased().split { " []".contains($0) }
          if let pos = fields.firstIndex(of: "APPENDUID"), pos + 2 < fields.count {
            guard UInt32(fields[pos + 1]) == epoch else { throw malformed }
            uid = UInt32(fields[pos + 2])
          } else { uid = try await findDraft(messageID) }
        }
        guard let uid, uid > 0 else { throw Rejected("草稿上传尚未确认，保留本机副本") }
        if let old = mail.remote, old.folder == folder, old.validity == epoch, old.uid != uid {
          do { try await retireDraft(old, folders) }
          catch let error as Rejected {
            result.warnings.append("新版已保存，旧版未清理 · " + error.localizedDescription)
          }
        }
        cached[i].adopt(IMAPState(folder: folder, validity: epoch, uid: uid, unread: false, starred: mail.starred))
        cached[i].internetID = messageID
        cached[i].draftRevision = nil
      } catch let error as Rejected {
        result.warnings.append("草稿同步 · " + error.localizedDescription)
      }
    }
  }
}

#if os(iOS)
extension Transport {
  static func pushInbox(_ a: Account, _ password: String, _ known: Set<String>) async throws -> [Message] {
    try validate(a, password)
    let stream = TLSChannel(a.pop, NWEndpoint.Port(rawValue: UInt16(a.incomingPort))!, timeout: 18)
    defer { stream.close() }
    return try await Transport(channel: stream).receive(a, password, knownUIDs: known).0
  }
}
#endif

extension Transport {
  static func originalMessage(_ account: Account, _ password: String, _ state: IMAPState) async throws -> Message {
    try validate(account, password)
    let stream = TLSChannel(account.pop, NWEndpoint.Port(rawValue: UInt16(account.incomingPort))!, timeout: 30)
    defer { stream.close() }
    return try await withTaskCancellationHandler {
      let session = IMAPSession(stream)
      try await session.login(account, password)
      let (_, epoch) = try await session.select(state.folder, writable: false)
      guard epoch == state.validity, let message = try await session.download(state) else {
        throw MailError("邮件位置已变化，请刷新后重试")
      }
      await session.logout()
      return message
    } onCancel: { stream.close() }
  }
}
