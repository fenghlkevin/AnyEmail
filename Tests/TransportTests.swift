import Foundation

private final class Script: MailChannel {
  private var replies: ArraySlice<String>
  private(set) var writes = [String]()

  init(_ replies: [String]) { self.replies = ArraySlice(replies) }

  func line() async throws -> Data {
    guard let next = replies.popFirst() else { throw MailError("连接已关闭 " + (writes.last ?? "")) }
    return Data(next.utf8)
  }

  func literal(_ count: Int) async throws -> Data {
    let bytes = try await line()
    guard bytes.count == count else { throw MailError("truncated") }
    return bytes
  }

  func write(_ value: String) async throws {
    writes.append(value)
  }

  func check(_ expected: [String]) {
    precondition(replies.isEmpty && writes == expected)
  }
}

@main
struct TransportTests {
  static let account = Account(
    email: "me@example.org", pop: "pop.example.org", smtp: "smtp.example.org")
  static let login = ["+OK ready", "+OK", "+OK"]
  static let credentials = ["USER me@example.org", "PASS test"]
  static let data = ["+OK", "From: sender@example.org", "Subject: Mail", "", "..dot", "..", "."]

  static func main() async throws {
    try await testProviders()
    try await testSync()
    try await testDrafts()
    var imap = account
    imap.imap = true
    precondition(imap.incomingPort == 993 && account.incomingPort == 995)
    let raw = "Subject: Hello\r\n\r\ntext\r\nA4 OK fake\r\n"
    let start = ["* OK ready", "A1 OK login", "* 23 EXISTS", "* OK [UIDVALIDITY 9] valid", "A2 OK ready"]
    let inbox = Script(start + [
      "* 21 FETCH (UID 31 RFC822.SIZE 2 FLAGS ())",
      "* 22 FETCH (UID 32 RFC822.SIZE 1048577 FLAGS ())",
      "* 23 FETCH (FLAGS (\\Seen \\Flagged) RFC822.SIZE \(raw.utf8.count) UID 33)",
      "A3 OK fetched", "* 23 FETCH (BODY[] {\(raw.utf8.count)}", raw, " UID 33)", "A4 OK done"
    ])
    let (mail, omitted) = try await Transport(channel: inbox).receive(
      imap, "test", knownUIDs: ["9:31", "8:33"])
    precondition(mail.count == 1 && omitted == 1 && mail[0].uid == "9:33")
    precondition(!mail[0].unread && mail[0].starred && mail[0].subject == "Hello")
    inbox.check(["A1 LOGIN \"me@example.org\" \"test\"", "A2 EXAMINE INBOX",
      "A3 FETCH 4:23 (UID RFC822.SIZE FLAGS)", "A4 UID FETCH 33 (UID BODY.PEEK[])", "A5 LOGOUT"])
    do {
      _ = try await Transport(channel: Script(["* OK ready", "A1 NO denied"])).receive(
        imap, "test", knownUIDs: [])
      preconditionFailure()
    } catch is MailError {}
    precondition(account.valid)
    precondition(
      !Account(email: "me@example.org", pop: "pop.example.org:995", smtp: "smtp.example.org").valid)
    let empty = Script(login + ["+OK 0 0"])
    let (results, _) = try await Transport(channel: empty).receive(account, "test", knownUIDs: [])
    precondition(results.isEmpty)
    empty.check(credentials + ["STAT", "QUIT"])

    let pop = Script(
      login + ["+OK 4 2000000", "+OK 4 new", "+OK 4 52"] + data + [
        "+OK 3 old", "+OK 2 large", "+OK 2 1048577", "+OK 1 new",
      ])
    let (messages, skipped) = try await Transport(channel: pop).receive(
      account, "test", knownUIDs: ["old"])
    precondition(messages.count == 1 && skipped == 1 && messages[0].uid == "new")
    precondition(messages[0].body == ".dot\r\n.\r\n")
    pop.check(
      credentials + [
        "STAT", "UIDL 4", "LIST 4", "RETR 4", "UIDL 3", "UIDL 2", "LIST 2", "UIDL 1", "QUIT",
      ])

    let fallback =
      login + ["+OK 2 104", "-ERR unsupported", "+OK 2 52"] + data + ["+OK 1 52"] + data
    let unsupported = Script(fallback)
    let (items, _) = try await Transport(channel: unsupported).receive(
      account, "test", knownUIDs: [])
    precondition(items.count == 1 && items[0].uid.hasPrefix("sha256:"))
    unsupported.check(
      credentials + ["STAT", "UIDL 2", "LIST 2", "RETR 2", "LIST 1", "RETR 1", "QUIT"])
    let (unchanged, _) = try await Transport(channel: Script(fallback)).receive(
      account, "test", knownUIDs: [items[0].uid])
    precondition(unchanged.isEmpty)

    let indices = (31...50).reversed()
    let batch = Script(login + ["+OK 50 9000"] + indices.map { "+OK \($0) item-\($0)" })
    let (known, _) = try await Transport(channel: batch).receive(
      account, "test", knownUIDs: Set(indices.map { "item-\($0)" }))
    precondition(known.isEmpty)
    batch.check(credentials + ["STAT"] + indices.map { "UIDL \($0)" } + ["QUIT"])

    let to = "friend@example.org"
    let sample = try envelope(from: account.email, to: to, subject: "你好", body: "一行\n.\n二行")
    let ehlo = ["220 ready", "250-example.org"]
    let accepted = ["235 ok", "250 ok", "251 ok", "354 data", "250 ok"]
    let sent = [
      "MAIL FROM:<me@example.org>", "RCPT TO:<friend@example.org>", "DATA", sample, ".", "QUIT",
    ]
    let smtp = Script(ehlo + ["250 AUTH LOGIN PLAIN", "334", "334"] + accepted)
    try await Transport(channel: smtp).submit(account, "test", to: to, data: sample)
    smtp.check(["EHLO [127.0.0.1]", "AUTH LOGIN", "bWVAZXhhbXBsZS5vcmc=", "dGVzdA=="] + sent)
    let original = Message.parse("""
    From: Sender <one@example.org>
    Reply-To: team@example.org
    To: "Last, First" <two@example.org>, ME@example.org
    Cc: three@example.org, TWO@example.org, team@example.org
    Bcc: secret@example.org
    Subject: Conversation
    Message-ID: <sample@example.org>

    Original body
    """.replacingOccurrences(of: "\n", with: "\r\n"))
    let incoming = Mail.received(original, accountID: UUID(), popHost: "test")
    let group = Draft.response(to: incoming, forward: false, all: true, own: [account.email])
    precondition(group.to == "team@example.org, two@example.org" && group.cc == "three@example.org")
    precondition(group.body.contains("> Original body") && group.replyParent == "<sample@example.org>")
    let multi = try envelope(from: account.email, to: group.to, subject: group.subject, body: group.body, cc: group.cc)
    let decoded = Message.parse(multi)
    precondition(decoded.recipients == ["team@example.org", "two@example.org"] && decoded.copies == ["three@example.org"])
    precondition(Recipients(to, cc: "a@example.org\r\nBcc: evil@example.org") == nil)
    let delivery = Script(ehlo + ["250 AUTH LOGIN", "334", "334", "235 ok", "250 ok", "250 ok", "250 ok", "250 ok", "354 data", "250 ok"])
    try await Transport(channel: delivery).submit(account, "test", to: group.to, data: multi, cc: group.cc)
    delivery.check(["EHLO [127.0.0.1]", "AUTH LOGIN", "bWVAZXhhbXBsZS5vcmc=", "dGVzdA==",
      "MAIL FROM:<me@example.org>", "RCPT TO:<team@example.org>", "RCPT TO:<two@example.org>",
      "RCPT TO:<three@example.org>", "DATA", multi, ".", "QUIT"])
    let plain = Script(ehlo + ["250 AUTH=PLAIN"] + accepted)
    try await Transport(channel: plain).submit(account, "test", to: to, data: sample)
    plain.check(
      [
        "EHLO [127.0.0.1]",
        "AUTH PLAIN " + Data("\0me@example.org\0test".utf8).base64EncodedString(),
      ] + sent)

    let reject = Script(ehlo + ["250 AUTH LOGIN", "334", "334", "535 private server error: test"])
    do {
      try await Transport(channel: reject).submit(account, "test", to: to, data: sample)
      preconditionFailure("Rejected SMTP credentials should fail")
    } catch {
      precondition(!error.localizedDescription.contains("test"))
      precondition(reject.writes.count == 4)
    }
    let interrupted = Script(ehlo + ["250 AUTH PLAIN"] + accepted.dropLast())
    do {
      try await Transport(channel: interrupted).submit(account, "test", to: to, data: sample)
      preconditionFailure("Delivery needs a final server acknowledgement")
    } catch {
      precondition(error.localizedDescription.contains("核实"))
    }
    print("Offline IMAP, POP3 and SMTP checks passed")
  }
}

extension TransportTests {
  static func testSync() async throws {
    let a = MailAccount(name: "test", email: account.email, pop: "imap.example.org", smtp: account.smtp, imap: true)
    let start = ["* OK hi", "A1 OK login", "* CAPABILITY IMAP4rev1 MOVE IDLE", "A2 OK caps"]
    let listing = ["* LIST (\\HasNoChildren) \"/\" \"Work Projects\"",
      "* LIST (\\NoSelect) \"/\" \"Ignore\"", "A3 OK list"]
    func selected(_ tag: Int, _ size: Int, _ epoch: Int) -> [String] {
      ["* \(size) EXISTS", "* OK [UIDVALIDITY \(epoch)] valid", "A\(tag) OK selected"]
    }
    var cached = Mail(accountID: a.id, contact: "a", address: "b", subject: "c", body: "d", popHost: a.popSource)
    cached.checkedHTML = true
    cached.adopt(IMAPState(folder: .inbox, validity: 9, uid: 12, unread: true, starred: false))
    cached.unread = false
    cached.starred = true
    cached.customFolder = "Work Projects"
    var responses = start + listing + selected(4, 1, 9)
    responses += ["A5 OK stored", "A6 OK stored", "A7 OK [COPYUID 8 12 88] moved"]
    responses += selected(8, 0, 9)
    responses += selected(9, 1, 8)
    responses += ["* 1 FETCH (UID 88 FLAGS (\\Seen \\Flagged) RFC822.SIZE 80)", "A10 OK metadata"]
    let script = Script(responses)
    let result = try await IMAPSession(script).synchronize(a, "pw", [cached])
    precondition(result.messages.count == 1 && result.folders.count == 2)
    let moved = result.messages[0]
    precondition(moved.id == cached.id && moved.remote?.uid == 88 && !moved.needsUpload)
    precondition(moved.customFolder == "Work Projects" && !Mailbox().includes(moved))
    precondition(Array(script.writes[4...6]) == ["A5 UID STORE 12 +FLAGS.SILENT (\\Seen)",
      "A6 UID STORE 12 +FLAGS.SILENT (\\Flagged)", "A7 UID MOVE 12 \"Work Projects\""])
    var changed = start + listing + selected(4, 0, 9)
    changed += selected(5, 1, 8)
    changed += ["* 1 FETCH (UID 88 FLAGS () RFC822.SIZE 80)", "A6 OK metadata"]
    let updated = try await IMAPSession(Script(changed)).synchronize(a, "pw", [moved])
    precondition(updated.messages.first?.unread == true && updated.messages.first?.starred == false)
    var library = MailLibrary(accounts: [a], messages: [moved])
    library.messages[0].starred = false
    library.messages[0].customFolder = nil
    _ = library.reconcile(updated, account: a, snapshot: [moved])
    precondition(library.messages[0].needsUpload && library.messages[0].unread)
    let stale = Script(start + listing + selected(4, 1, 10) + selected(5, 0, 10) + selected(6, 0, 8))
    let reset = try await IMAPSession(stale).synchronize(a, "pw", [cached])
    precondition(!stale.writes.contains { $0.contains("UID STORE") || $0.contains("UID MOVE") })
    precondition(reset.messages.isEmpty && !reset.warnings.isEmpty)
    var denied = start + listing
    denied += ["A4 NO not permitted"] + selected(5, 1, 9)
    denied += ["* 1 FETCH (UID 12 FLAGS () RFC822.SIZE 80)", "A6 OK metadata"]
    denied += selected(7, 0, 8)
    let restored = try await IMAPSession(Script(denied)).synchronize(a, "pw", [cached])
    precondition(!restored.warnings.isEmpty && restored.messages.first?.needsUpload == false)
    precondition(restored.messages.first?.unread == true && restored.messages.first?.customFolder == nil)
    let polling = Script(["* OK hi", "A1 OK login", "* CAPABILITY IMAP4rev1", "A2 OK caps"])
    let supported = try await IMAPSession(polling).idle(a.server, "pw") { preconditionFailure() }
    precondition(!supported)
    for (old, command) in [(nil, "CREATE \"New\""), (IMAPFolder(name: "Work Projects"), "RENAME \"Work Projects\" \"New\"")] {
      let channel = Script(start + listing + ["A4 OK done"])
      let client = IMAPSession(channel)
      try await client.login(a.server, "pw")
      try await client.changeFolder(old, to: "New")
      precondition(channel.writes[3] == "A4 " + command)
    }
    let empty = Script(start + listing + selected(4, 0, 8) + selected(5, 0, 9) + ["A6 OK deleted"])
    let admin = IMAPSession(empty)
    try await admin.login(a.server, "pw")
    try await admin.changeFolder(IMAPFolder(name: "Work Projects"), to: nil)
    precondition(empty.writes[5] == "A6 DELETE \"Work Projects\"")
    let markup = "Content-Type: text/html\r\n\r\n<p>正文</p>"
    let plainText = "Subject: Plain\r\n\r\ntext"
    var old = cached
    old.adopt(IMAPState(folder: .inbox, validity: 9, uid: 12, unread: true, starred: false))
    old.checkedHTML = nil
    var other = old
    other.id = UUID()
    other.adopt(IMAPState(folder: .inbox, validity: 9, uid: 13, unread: false, starred: true))
    let meta = ["* 1 FETCH (UID 12 FLAGS () RFC822.SIZE 60)",
      "* 2 FETCH (UID 13 FLAGS (\\Seen \\Flagged) RFC822.SIZE 30)", "A5 OK metadata"]
    let initial = start + ["A3 OK list"] + selected(4, 2, 9) + meta
    let migration = Script(initial + ["* 1 FETCH (BODY[] {\(markup.utf8.count)}", markup, " UID 12)",
      "* 2 FETCH (UID 13 BODY[] {\(plainText.utf8.count)}", plainText, ")", "A6 OK done"])
    let migrated = try await IMAPSession(migration).synchronize(a, "pw", [old, other])
    precondition(migration.writes[5] == "A6 UID FETCH 13,12 (UID BODY.PEEK[])")
    precondition(migrated.messages.allSatisfy { $0.checkedHTML == true })
    precondition(migrated.messages.first { $0.id == old.id }?.html == "<p>正文</p>")
    precondition(migrated.messages.first { $0.id == other.id }?.html == nil)
    let warm = Script(initial)
    _ = try await IMAPSession(warm).synchronize(a, "pw", migrated.messages)
    precondition(!warm.writes.contains { $0.contains("BODY.PEEK") })
    print("Legacy HTML batch prefetch and cached refresh passed")
    let idle = Script(start + selected(3, 0, 9) + ["+ idling", "* OK alive", "* 1 EXISTS"])
    var ready = false
    let event = try await IMAPSession(idle).idle(a.server, "pw") { ready = true }
    precondition(ready && event && idle.writes.suffix(2) == ["A4 IDLE", "DONE"])
    let text = "项目 & 旅行"
    precondition(IMAPFolder(name: IMAPFolder.encode(text)).title == text)
    let nonempty = Script(start + listing + selected(4, 1, 8))
    let session = IMAPSession(nonempty)
    try await session.login(a.server, "pw")
    do {
      try await session.changeFolder(IMAPFolder(name: "Work Projects"), to: nil)
      preconditionFailure()
    } catch is MailError {}
    precondition(!nonempty.writes.contains { $0.contains("DELETE") })
    print("IMAP folders, MOVE, flags, UIDVALIDITY, reconciliation and IDLE passed")
  }
}

extension TransportTests {
  static func testDrafts() async throws {
    let a = MailAccount(name: "test", email: account.email, pop: "imap.example.org", smtp: account.smtp, imap: true)
    let folder = IMAPFolder(name: "Drafts", role: .drafts)
    let opening = ["* OK hi", "A1 OK login", "* CAPABILITY IMAP4rev1 UIDPLUS", "A2 OK caps",
      "* LIST (\\Drafts) \"/\" \"Drafts\"", "A3 OK list",
      "* 1 EXISTS", "* OK [UIDVALIDITY 7] ok", "A4 OK writable"]
    func refresh(_ tag: Int, count: Int = 1) -> [String] {
      var lines = ["* 0 EXISTS", "* OK [UIDVALIDITY 1] ok", "A\(tag) OK inbox",
        "* \(count) EXISTS", "* OK [UIDVALIDITY 7] ok", "A\(tag+1) OK drafts"]
      if count > 0 {
        lines += ["* 1 FETCH (UID 43 FLAGS (\\Seen \\Draft) RFC822.SIZE 42)", "A\(tag+2) OK fetched"]
      }
      return lines
    }
    var library = MailLibrary(accounts: [a])
    let draft = Draft(accountID: a.id, body: "不填收件人\r\n.\r\n")
    library.put(draft, in: .drafts)
    let pending = library.messages[0]
    let script = Script(opening + ["* SEARCH", "A5 OK found", "+ continue", "A6 OK [APPENDUID 7 43] saved"] + refresh(7))
    let result = try await IMAPSession(script).synchronize(a, "pw", [pending])
    let saved = result.messages[0]
    precondition(saved.id == draft.id && saved.remote?.uid == 43 && saved.draftRevision == nil)
    let raw = script.writes[6]
    precondition(script.writes[5] == "A6 APPEND \"Drafts\" (\\Draft \\Seen) {\(raw.utf8.count)}")
    precondition(!raw.contains("\r\nTo:") && Message.parse(raw).body == draft.body)
    let retry = Script(opening + ["* SEARCH 43", "A5 OK found"] + refresh(6))
    let again = try await IMAPSession(retry).synchronize(a, "pw", [pending])
    precondition(again.messages.count == 1 && !retry.writes.contains { $0.contains("APPEND") })
    var edited = Draft.editing(saved)
    edited.subject = "保留最新修改"
    library.put(edited, in: .drafts)
    _ = library.reconcile(result, account: a, snapshot: [pending])
    precondition(library.messages[0].subject == edited.subject && library.messages[0].draftRevision != nil)
    var revision = library.messages[0]
    revision.remote?.uid = 42
    var responses = opening + ["* SEARCH", "A5 OK found", "+ continue", "A6 OK [APPENDUID 7 43] saved",
      "A7 OK marked", "A8 OK removed"]
    responses += refresh(9)
    let update = Script(responses)
    _ = try await IMAPSession(update).synchronize(a, "pw", [revision])
    precondition(update.writes[7] == "A7 UID STORE 42 +FLAGS.SILENT (\\Deleted)")
    precondition(update.writes[8] == "A8 UID EXPUNGE 42")
    let failedCleanup = Script(opening + ["* SEARCH 43", "A5 OK found", "A6 NO denied"] + refresh(7))
    let replacement = try await IMAPSession(failedCleanup).synchronize(a, "pw", [revision])
    precondition(replacement.messages.first?.remote?.uid == 43 &&
      replacement.messages.first?.draftRevision == nil && !replacement.warnings.isEmpty)
    precondition(!failedCleanup.writes.contains { $0.contains("EXPUNGE") })
    let denied = Script(opening + ["* SEARCH", "A5 OK found", "A6 NO quota"] + refresh(7, count: 0))
    let offline = try await IMAPSession(denied).synchronize(a, "pw", [revision])
    precondition(offline.messages.first?.draftRevision != nil && !offline.warnings.isEmpty)
    precondition(!denied.writes.contains { $0.contains("EXPUNGE") })
    let job = DraftCleanup(source: a.popSource, state: saved.remote!)
    let sent = Script(opening + ["A5 OK marked", "A6 OK removed"] + refresh(7, count: 0))
    let completed = try await IMAPSession(sent).synchronize(a, "pw", [], [job])
    precondition(completed.cleaned == [job] && completed.messages.isEmpty)
    let inbound = Script(Array(opening.prefix(6)) + refresh(4) +
      ["* 1 FETCH (UID 43 BODY[] {\(raw.utf8.count)}", raw, ")", "A7 OK downloaded"])
    let fetched = try await IMAPSession(inbound).synchronize(a, "pw", [])
    precondition(fetched.messages.first?.subject == "" && fetched.messages.first?.body == draft.body)
    precondition(fetched.messages.first?.remote?.folder == folder)
    print("IMAP draft append, replacement, retry, cleanup and download passed")
  }
}

extension TransportTests {
  static func testProviders() async throws {
    let entries: [(MailProvider, String, String, String)] = [
      (.gmail, "imap.gmail.com", "pop.gmail.com", "smtp.gmail.com"),
      (.netease163, "imap.163.com", "pop.163.com", "smtp.163.com"),
      (.netease126, "imap.126.com", "pop.126.com", "smtp.126.com"),
      (.aliyun, "imap.aliyun.com", "pop3.aliyun.com", "smtp.aliyun.com"),
      (.aliBusiness, "imap.qiye.aliyun.com", "pop.qiye.aliyun.com", "smtp.qiye.aliyun.com"),
      (.qq, "imap.qq.com", "pop.qq.com", "smtp.qq.com"),
      (.tencentBusiness, "imap.exmail.qq.com", "pop.exmail.qq.com", "smtp.exmail.qq.com"),
      (.yahoo, "imap.mail.yahoo.com", "pop.mail.yahoo.com", "smtp.mail.yahoo.com")
    ]
    for (provider, imap, pop, smtp) in entries {
      if let domain = provider.domain {
        precondition(MailProvider.detect(" a@" + domain.uppercased() + " ") == provider)
      }
      for useIMAP in [true, false] {
        let a = MailAccount(email: "a@example.org", pop: provider.incoming(imap: useIMAP)!,
          smtp: provider.smtp!, imap: useIMAP ? true : nil)
        precondition(a.server.valid && a.incomingPort == (useIMAP ? 993 : 995))
        precondition(a.pop == (useIMAP ? imap : pop) && a.smtp == smtp && a.server.smtpPort == 465)
        precondition(MailProvider.matching(a) == provider)
        if useIMAP && [.netease163, .netease126].contains(provider) {
          let script = Script(["* OK hello", "A1 OK logged in", "* ID NIL", "A2 OK client"])
          try await IMAPSession(script).login(a.server, "pw")
          precondition(script.writes.last?.hasPrefix("A2 ID ") == true)
        }
      }
    }
    precondition(MailProvider.detect("a@163.com.example.com") == nil)
    precondition(MailProvider.detect("a@foxmail.com") == .qq)
    precondition(MailProvider.matching(MailAccount(pop: "custom.example.com")) == .custom)
    print("Eight providers, IMAP/POP3, SMTP, domain matching and NetEase ID passed")
  }
}
