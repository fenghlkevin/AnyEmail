import Foundation

// These checks are isolated from both the app's support directory and the standard defaults domain.
@main
@MainActor
struct MailStoreTests {
  static func main() async throws {
    let domain = "AnyEmailTests." + UUID().uuidString
    let settings = UserDefaults(suiteName: domain)!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      domain, isDirectory: true)
    defer {
      settings.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: directory)
    }

    let store = MailStore(directory: directory, defaults: settings)
    precondition(store.problem == nil && store.showExamples && store.accounts.count == 3)
    let office = store.accounts[0]
    let home = store.accounts[1]
    let news = store.accounts[2]
    precondition(store.defaultID == home.id)

    checkFolders(store.library)
    checkMerge(office, home)
    // v0.1 serialized the three built-in labels as single string values.
    let originalTag = try JSONDecoder().decode(MailTag.self, from: Data("\"工作\"".utf8))
    precondition(originalTag == .work)
    let marker = "test-only-" + UUID().uuidString
    try await checkDemo(store, office: office, home: home, password: marker)
    // The demo path is local by construction. Do not call refresh for non-demo accounts.
    precondition(store.showExamples && store.accounts.allSatisfy(\.demo))
    await store.refresh(news.id)
    precondition(store.library.messages.filter { $0.uid == "example" }.count == 1)
    await store.refresh(nil)
    await store.refresh(nil)
    precondition(store.library.messages.filter { $0.uid == "example" }.count == 3)
    let work = MailSignature(name: "工作", text: "张三\n技术部")
    let personal = MailSignature(name: "个人", text: "小张")
    try store.saveSignature(work)
    try store.saveSignature(personal)
    store.assignSignature(work.id, to: office.id)
    store.assignSignature(work.id, to: home.id)
    store.assignSignature(personal.id, to: home.id)
    var letter = Draft(accountID: office.id, to: home.email, body: "你好")
    store.saveDraft(letter)
    precondition(store.mail(letter.id)?.body == "你好")
    letter.accountID = home.id
    try await store.send(letter, password: "")
    precondition(store.mail(letter.id)?.body == "你好\n\n小张")
    store.notice?.undo?()
    precondition(store.mail(letter.id)?.body == "你好")
    letter.body += "\n\n—— 转发邮件 ——\n原文"
    precondition(letter.signed(with: work).body == "你好\n\n张三\n技术部\n\n—— 转发邮件 ——\n原文")
    store.compact = true
    store.largeText = true
    store.showAvatars = false
    store.flush()

    let recovered = MailStore(directory: directory, defaults: settings)
    precondition(recovered.problem == nil && recovered.showExamples)
    precondition(
      recovered.accounts == store.accounts && recovered.library.messages == store.library.messages)
    precondition(recovered.compact && recovered.largeText && !recovered.showAvatars)
    precondition(!recovered.hasSecret(office.id))

    precondition(recovered.signature(for: office.id)?.text == work.text)
    recovered.removeSignature(personal.id)
    precondition(recovered.signature(for: home.id) == nil)
    // Add synthetic accounts directly. Saving server credentials would trigger live POP3.
    recovered.setExamples(false)
    precondition(
      !recovered.showExamples && recovered.accounts.isEmpty && recovered.library.messages.isEmpty)
    precondition(recovered.signatures.isEmpty)
    let first = MailAccount(
      name: "A", email: "first@example.org", pop: "pop.example.org", smtp: "smtp.example.org")
    let invalidPort = Account(email: first.email, pop: first.pop, smtp: first.smtp, popPort: 0)
    precondition(!invalidPort.valid)
    let second = MailAccount(
      name: "B", email: "second@example.org", pop: "pop.example.org", smtp: "smtp.example.org")
    recovered.library = MailLibrary(accounts: [first, second], primary: first.id)
    let draft = Draft(
      accountID: first.id, to: "draft@example.org", subject: "local one", body: "first")
    let other = Draft(
      accountID: second.id, to: "draft@example.org", subject: "local two", body: "second")
    recovered.saveDraft(draft)
    recovered.saveDraft(other)
    recovered.box = Mailbox(accountID: first.id, folder: .drafts)
    recovered.setExamples(true)
    precondition(recovered.box == Mailbox() && recovered.mail(draft.id) == nil)
    precondition(recovered.library.messages == store.library.messages)
    recovered.setExamples(false)
    precondition(recovered.library.count(Mailbox(folder: .drafts)) == 2)
    recovered.box = Mailbox(accountID: first.id)
    recovered.removeAccount(first.id)
    precondition(recovered.box == Mailbox() && recovered.defaultID == second.id)
    precondition(recovered.mail(draft.id) == nil && recovered.mail(other.id)?.body == "second")
    recovered.flush()
    let reopened = MailStore(directory: directory, defaults: settings)
    precondition(!reopened.showExamples && reopened.accounts == [second])
    precondition(
      reopened.library.messages == recovered.library.messages && reopened.defaultID == second.id)
    reopened.removeAccount(second.id)
    precondition(reopened.showExamples && reopened.library.messages == store.library.messages)
    reopened.flush()

    let files = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    precondition(!files.isEmpty)
    let snapshots = try files.map {
      try PropertyListSerialization.propertyList(from: Data(contentsOf: $0), format: nil)
    }
    let persisted = snapshots + [settings.persistentDomain(forName: domain) ?? [:]]
    for snapshot in persisted {
      let xml = try PropertyListSerialization.data(
        fromPropertyList: snapshot, format: .xml, options: 0)
      let text = String(decoding: xml, as: UTF8.self)
      precondition(
        !text.contains(marker) && !text.lowercased().contains("<key>password")
          && !text.lowercased().contains("<key>secret"))
    }
    print("Offline mailbox, account and storage checks passed")
  }

  static func checkFolders(_ library: MailLibrary) {
    let inbox = Mailbox()
    precondition(library.list(inbox).count == 7 && library.count(inbox) == 4)
    precondition(library.list(inbox, filter: .unread).count == library.count(inbox))
    precondition(library.list(inbox, filter: .attachments).map(\.avatar) == ["xia"])
    precondition(library.list(inbox, filter: .starred).count == 2)
    precondition(library.list(inbox, query: "  FiGma ").count == 1)
    precondition(library.list(inbox, query: "竹影").first?.avatar == "zhou")
    let drafts = Mailbox(folder: .drafts)
    precondition(library.count(drafts) == 2)
    precondition(library.count(Mailbox(accountID: library.accounts[0].id, folder: .drafts)) == 1)
    precondition(
      library.list(Mailbox(tag: .travel)).allSatisfy { $0.tag == .travel && $0.folder != .trash })
    for folder in MailFolder.allCases {
      let combined = Mailbox(folder: folder)
      let rows = library.list(combined)
      let singles = library.accounts.map { Mailbox(accountID: $0.id, folder: folder) }
      let separate = singles.flatMap { box -> [Mail] in
        let scoped = library.list(box)
        precondition(scoped.allSatisfy { $0.accountID == box.accountID })
        return scoped
      }
      precondition(!rows.isEmpty && Set(rows.map(\.id)) == Set(separate.map(\.id)))
      precondition(library.count(combined) == singles.map { library.count($0) }.reduce(0, +))
    }
  }

  static func checkMerge(_ a: MailAccount, _ b: MailAccount) {
    var library = MailLibrary(accounts: [a, b], primary: a.id)
    let raw = "From: Alice <alice@example.org>\r\nSubject: report\r\n\r\nhello"
    let item = Message.parse(Data(raw.utf8), uid: "same-uid")
    precondition(library.merge([item, item], for: a.id) == 1)
    precondition(library.merge([item], for: b.id) == 1)
    precondition(library.merge([item], for: UUID()) == 0)
    let index = library.messages.firstIndex { $0.accountID == a.id }!
    library.messages[index].unread = false
    library.messages[index].starred = true
    library.messages[index].tag = .life
    library.messages[index].folder = .archive
    let saved = library.messages[index]
    precondition(library.merge([item], for: a.id) == 0)
    precondition(library.list(Mailbox(folder: .archive)) == [saved])
    precondition(library.list(Mailbox(folder: .starred)) == [saved])
    precondition(library.list(Mailbox(tag: .life)) == [saved])
    precondition(library.list(Mailbox(), filter: .unread).map(\.accountID) == [b.id])
    library.messages[library.messages.firstIndex { $0.id == saved.id }!].folder = .trash
    precondition(library.merge([item], for: a.id) == 0)
    precondition(
      library.list(Mailbox(folder: .starred)).isEmpty && library.list(Mailbox(tag: .life)).isEmpty)
    precondition(library.list(Mailbox(folder: .trash)).map(\.id) == [saved.id])
    library.accounts[0].pop = "new.example.com"
    precondition(library.knownUIDs(for: library.accounts[0]).isEmpty)
    precondition(library.merge([item], for: a.id) == 1)
    library.accounts[0].pop = a.pop
    precondition(library.merge([item], for: a.id) == 0)
  }

  static func checkDemo(
    _ store: MailStore, office: MailAccount, home: MailAccount, password: String
  ) async throws {
    precondition(office.demo && home.demo)
    let received = store.library.list(Mailbox(accountID: office.id)).first!
    let reply = Draft.response(to: received, forward: false)
    let forward = Draft.response(to: received, forward: true)
    precondition(reply.accountID == office.id && reply.originalAccountID == office.id)
    precondition(reply.accountID != store.defaultID && reply.to == received.address)
    precondition(
      forward.accountID == office.id && forward.to.isEmpty && forward.body.contains(received.body))
    store.move(received, to: .trash)
    precondition(store.mail(received.id)?.originalFolder == .inbox)
    store.notice?.undo?()
    precondition(store.mail(received.id) == received)
    var draft = reply
    draft.body = "谢谢，已收到。"
    store.saveDraft(draft)
    draft = Draft.editing(store.mail(draft.id)!)
    draft.accountID = home.id
    draft.body += "明天见。"
    store.saveDraft(draft)
    precondition(store.library.messages.filter { $0.id == draft.id }.count == 1)
    precondition(store.mail(draft.id)?.accountID == home.id)
    precondition(store.account(draft.accountID)?.demo == true)
    try await store.send(draft, password: password)
    precondition(store.mail(draft.id)?.folder == .sent && !store.sending)
    precondition(!store.hasSecret(home.id))
    store.notice?.undo?()
    precondition(
      store.mail(draft.id)?.folder == .drafts && store.mail(draft.id)?.body == draft.body)
  }
}
