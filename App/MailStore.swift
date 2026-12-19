import SwiftUI

struct MailNotice: Identifiable {
  let id = UUID()
  let text: String
  var undo: (() -> Void)?
}

// The two collections never share accounts or credentials.
private struct LocalMail: Codable {
  var real = MailLibrary()
  var examples = MailLibrary.examples()
  var showingExamples = true
  var ledger: SyncLedger?
  var savedDrafts: [String: [Mail]]?
}

@MainActor
final class MailStore: ObservableObject {
  @Published private var local = LocalMail()
  @Published var box = Mailbox()
  @Published private(set) var isSyncing = false
  @Published private(set) var sending = false
  @Published private var ledger = SyncLedger()
  @Published private(set) var cloudBusy = false
  @Published private(set) var cloudStatus = "仅本机"
  @Published private(set) var restoring = false
  @Published private(set) var keychainIssue: String?
  var composing = false
  private let cloud: (any AccountCloud)?
  private let vault: any SecretVault
  private let automatic: Bool
  typealias Fetch = @Sendable (Account, String, Set<String>) async throws -> ([Message], Int)
  private let fetch: Fetch
  private var queuedRefresh = Set<UUID>()
  private var drainTask: Task<Void, Never>?
  @Published var imapStatus = [UUID: String]()

  func folders(for id: UUID) -> [IMAPFolder] {
    guard account(id)?.imap == true else { return [] }
    return library.folders?[id] ?? []
  }

  private func enqueueIMAP(_ id: UUID) {
    guard automatic, account(id)?.imap == true, hasSecret(id) else { return }
    enqueueRefresh(id)
  }

  // Newly saved POP3 accounts also need a first fetch if another batch is active.
  private func enqueueRefresh(_ id: UUID) {
    queuedRefresh.insert(id)
    guard drainTask == nil else { return }
    drainTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard let self else { return }
      while self.isSyncing { try? await Task.sleep(for: .milliseconds(250)) }
      let batch = self.queuedRefresh
      self.queuedRefresh.removeAll()
      self.drainTask = nil
      if !self.showExamples { await self.refresh(nil, restored: batch, quiet: true) }
    }
  }

  func watchInbox(_ id: UUID) async {
    guard automatic, canSave, let a = account(id), a.imap == true, let password = secrets[id] else { return }
    var retry = 3
    defer { if !Task.isCancelled { imapStatus[id] = nil } }
    while !Task.isCancelled && account(id)?.server == a.server && secrets[id] == password {
      do {
        let changed = try await Transport.watchIMAP(a.server, password) { [weak self] in
          await self?.idleReady(id)
        }
        if !changed {
          enqueueIMAP(id)
          imapStatus[id] = "定时同步"
          try await Task.sleep(for: .seconds(90))
        } else {
          enqueueIMAP(id)
          retry = 3
          try await Task.sleep(for: .seconds(1))
        }
      } catch {
        if Task.isCancelled { return }
        enqueueIMAP(id)
        imapStatus[id] = "正在重连"
        try? await Task.sleep(for: .seconds(retry))
        retry = min(90, retry * 2)
      }
    }
  }

  private func idleReady(_ id: UUID) {
    imapStatus[id] = "实时收信"
    enqueueIMAP(id)
  }

  var watchKeys: [IMAPWatch] {
    accounts.filter { $0.imap == true && hasSecret($0.id) }.map {
      IMAPWatch(id: $0.id, server: $0.server, generation: ledger.generations[$0.id])
    }
  }

  struct IMAPWatch: Equatable, Identifiable {
    let id: UUID
    let server: Account
    let generation: UUID?
  }

  func monitorIMAP(_ keys: [IMAPWatch]) async {
    guard automatic, !keys.isEmpty else { return }
    for key in keys { enqueueIMAP(key.id) }
    await withTaskGroup(of: Void.self) { group in
      for key in keys {
        group.addTask { await self.watchInbox(key.id) }
      }
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(90)) } catch { break }
        for key in keys { enqueueIMAP(key.id) }
      }
      group.cancelAll()
    }
  }
  private var scheduled: Task<Void, Never>?
  var cloudAvailable: Bool { cloud != nil && canSave }
  var cloudEnabled: Bool { cloudAvailable && ledger.enabled }
  var cloudCount: Int { local.real.accounts.filter { wantsSync($0.id) && isShared($0.id) }.count }
  var hiddenCount: Int { ledger.hidden.count }
  @Published private(set) var lastCloudSync: Date?
  var waitingForCodes: Int {
    guard cloudEnabled else { return 0 }
    return local.real.accounts.filter {
      wantsSync($0.id) && isShared($0.id) && !hasSecret($0.id) && ledger.generations[$0.id] != nil
    }.count
  }
  var tags: [MailTag] { MailTag.builtIn + ledger.customTags }
  func isShared(_ id: UUID) -> Bool { ledger.base.profile(id) != nil }
  func wantsSync(_ id: UUID) -> Bool { !ledger.paused.contains(id) }
  @Published var notice: MailNotice?
  @Published var problem: String?
  @Published var showAvatars: Bool { didSet { defaults.set(!showAvatars, forKey: "hideAvatars") } }
  @Published var compact: Bool { didSet { defaults.set(compact, forKey: "compact") } }
  @Published var largeText: Bool { didSet { defaults.set(largeText, forKey: "largeText") } }

  private let defaults: UserDefaults
  private let file: URL
  @Published private var secrets = [UUID: String]()
  private var canSave = true
  private let writer = DispatchQueue(label: "AnyEmail.local-storage", qos: .utility)

  var library: MailLibrary {
    get { showExamples ? local.examples : local.real }
    set {
      if showExamples { local.examples = newValue } else { local.real = newValue }
    }
  }
  var accounts: [MailAccount] { library.accounts }
  var defaultID: UUID? { library.primary ?? accounts.first?.id }
  var showExamples: Bool { local.showingExamples }
  func account(_ id: UUID?) -> MailAccount? { accounts.first { $0.id == id } }
  func hasSecret(_ id: UUID) -> Bool { secrets[id]?.isEmpty == false }
  func mail(_ id: UUID?) -> Mail? { library.messages.first { $0.id == id } }

  convenience init() {
    self.init(cloud: AppleCloud.configured(), vault: AppleVault())
  }

  init(
    directory: URL = URL.applicationSupportDirectory.appendingPathComponent(
      "AnyEmail", isDirectory: true),
    defaults: UserDefaults = .standard, cloud: (any AccountCloud)? = nil,
    vault: (any SecretVault)? = nil, automatic: Bool = true,
    fetch: @escaping Fetch = { try await Transport.fetch($0, $1, knownUIDs: $2) }
  ) {
    self.fetch = fetch
    self.cloud = cloud
    self.vault = vault ?? AppleVault()
    self.automatic = automatic
    self.defaults = defaults
    file = directory.appendingPathComponent("Mail-v1.plist")
    showAvatars = !defaults.bool(forKey: "hideAvatars")
    compact = defaults.bool(forKey: "compact")
    largeText = defaults.bool(forKey: "largeText")
    #if DEBUG && targetEnvironment(simulator)
      if ProcessInfo.processInfo.environment["ANYEMAIL_UI_TEST"] == "1" {
        canSave = false
        return
      }
    #endif
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: file.path) {
        local = try PropertyListDecoder().decode(LocalMail.self, from: Data(contentsOf: file))
      } else if let data = defaults.data(forKey: "account"),
        let previous = try? JSONDecoder().decode(Account.self, from: data), previous.valid
      {
        let a = MailAccount(
          name: previous.email, email: previous.email, pop: previous.pop, smtp: previous.smtp)
        local.real = MailLibrary(accounts: [a], primary: a.id)
        local.showingExamples = false
      }
      if let saved = local.ledger {
        ledger = saved
      } else {
        // A fresh signed installation restores automatically. Upgraded installations
        // containing real accounts require an explicit opt-in before first upload.
        ledger.enabled = cloud != nil && local.real.accounts.isEmpty
        persist()
      }
      lastCloudSync = defaults.object(forKey: "lastAccountSync") as? Date
      restoring =
        cloudEnabled && lastCloudSync == nil && local.real.accounts.isEmpty
        && !ledger.keepExamples
      if cloudAvailable { cloudStatus = cloudEnabled ? "等待同步" : "已关闭" }
      readLocalCodes()
    } catch {
      canSave = false
      problem = "无法打开本机邮件库，已暂停写入，原文件保留在 \(file.path)。\n\(error.localizedDescription)"
    }
  }

  // Queue snapshots in mutation order. Only opaque keychain references are persisted.
  private func persist() {
    guard canSave else { return }
    var data = local
    data.ledger = ledger
    let snapshot = data
    let destination = file
    writer.async { [weak self] in
      do {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(snapshot)
        try bytes.write(to: destination, options: .atomic)
      } catch {
        let reason = error.localizedDescription
        DispatchQueue.main.async { [weak self] in self?.problem = "无法保存到本机。\n" + reason }
      }
    }
  }

  func flush() { writer.sync {} }

  func setExamples(_ enabled: Bool) {
    guard !isSyncing, !sending, showExamples != enabled else { return }
    local.showingExamples = enabled
    ledger.keepExamples = enabled
    box = Mailbox()
    notice = nil
    persist()
  }

  func saveAccount(_ value: MailAccount, password: String, makeDefault: Bool, sync: Bool = true)
    throws
  {
    let adding = !value.demo && !local.real.accounts.contains { $0.id == value.id }
    guard canSave, (!isSyncing || adding), !sending, !cloudBusy else { throw MailError("目前无法更改账号，请稍后重试。") }
    var a = value
    a.name = a.name.trimmingCharacters(in: .whitespacesAndNewlines)
    a.email = a.email.trimmingCharacters(in: .whitespacesAndNewlines)
    a.pop = a.pop.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    a.smtp = a.smtp.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !a.name.isEmpty else { throw MailError("请输入邮箱名称。") }
    guard a.name.count <= 100 else { throw MailError("邮箱名称请控制在 100 个字符以内。") }
    var target = a.demo ? local.examples : local.real
    let index = target.accounts.firstIndex { $0.id == a.id }
    if target.accounts.contains(where: {
      $0.id != a.id
        && ($0.email.caseInsensitiveCompare(a.email) == .orderedSame
          || $0.label.caseInsensitiveCompare(a.label) == .orderedSame)
    }) {
      throw MailError("邮箱名称或地址已使用。")
    }
    if a.demo {
      guard let index, target.accounts[index].email == a.email else { throw MailError("示例地址不可修改。") }
    } else {
      guard a.server.valid, (0..<6).contains(a.tone), a.icon.map(MailAccount.icons.contains) ?? true
      else { throw MailError("请检查邮箱地址、收发服务器主机名和端口。") }
      if let index, target.accounts[index].email != a.email {
        throw MailError("更换地址请添加新邮箱。")
      }
      let hostChanged = index.map { target.accounts[$0].server != a.server } ?? true
      guard !password.contains(where: { $0.isNewline }), !password.utf8.contains(0),
        !password.isEmpty || !hostChanged
      else { throw MailError("请为这个账号和服务器输入授权码。") }
      if let hidden = ledger.base.profiles.first(where: {
        ledger.hidden.contains($0.account.id)
          && $0.account.email.lowercased() == a.email.lowercased()
      }) {
        a.id = hidden.account.id
        ledger.hidden.remove(a.id)
      }
      if sync { ledger.paused.remove(a.id) } else { ledger.paused.insert(a.id) }
      if !password.isEmpty {
        remember(password, for: a, replacing: index.map { target.accounts[$0] })
      }
      ledger.keepExamples = false
      if makeDefault { ledger.primaryEdited = true }
    }
    if let index {
      #if os(iOS)
        if target.accounts[index].popSource != a.popSource { PushService.shared.disableRemoved(a.id) }
      #endif
      target.accounts[index] = a
    } else {
      target.accounts.append(a)
      recoverDrafts(for: a, in: &target)
    }
    if makeDefault || target.primary == nil { target.primary = a.id }
    local.showingExamples = a.demo
    library = target
    if index == nil {
      box = Mailbox(accountID: a.id)
      notice = nil
    }
    persist()
    if !a.demo {
      if automatic && (index == nil || !password.isEmpty) { startRefresh(a.id) }
      scheduleSync()
    }
  }

  func removeAccount(_ id: UUID, everywhere: Bool = false) {
    guard !isSyncing, !sending, !cloudBusy, !showExamples, let old = account(id) else { return }
    if isShared(id) {
      if everywhere && cloudEnabled {
        ledger.deleteEverywhere.insert(id)
      } else {
        ledger.hidden.insert(id)
      }
    }
    detach(old)
    local.real.sentDrafts?[id] = nil
    local.real.folders?[id] = nil
    local.real.accounts.removeAll { $0.id == id }
    local.real.messages.removeAll { $0.accountID == id }
    if local.real.primary == id { local.real.primary = local.real.accounts.first?.id }
    if box.accountID == id { box = Mailbox() }
    if local.real.accounts.isEmpty { local.showingExamples = true }
    notice = nil
    persist()
    defaults.removeObject(forKey: "account")
    scheduleSync()
  }

  func update(_ id: UUID, _ change: (inout Mail) -> Void) {
    guard let index = library.messages.firstIndex(where: { $0.id == id }) else { return }
    var edited = library.messages[index]
    change(&edited)
    guard edited != library.messages[index] else { return }
    let prior = library.messages[index]
    library.messages[index] = edited
    if (edited.remote != nil || edited.draftRevision != nil) && (edited.unread != prior.unread || edited.starred != prior.starred ||
      edited.folder != prior.folder || edited.customFolder != prior.customFolder) {
      enqueueIMAP(edited.accountID)
    }
    persist()
  }

  func move(_ item: Mail, to destination: MailFolder, custom: String? = nil) {
    let previous = item.folder
    let before = item.originalFolder
    let target = custom ?? (previous == .trash && destination == .inbox ? item.previousCustom : nil)
    guard previous != destination || item.customFolder != target else { return }
    update(item.id) { mail in
      mail.originalFolder = destination == .trash ? previous : nil
      mail.previousCustom = destination == .trash ? item.customFolder : nil
      mail.customFolder = target
      mail.folder = destination
    }
    let message = "已移到" + (target.map { IMAPFolder(name: $0).title } ?? destination.rawValue)
    notice = MailNotice(text: message) { [weak self] in
      guard let self, self.mail(item.id)?.folder == destination else { return }
      self.update(item.id) {
        $0.customFolder = item.customFolder
        $0.previousCustom = item.previousCustom
        $0.folder = previous
        $0.originalFolder = before
      }
    }
  }

  var signatures: [MailSignature] { library.signatures ?? [] }

  func signature(for accountID: UUID) -> MailSignature? {
    signatures.first { $0.accounts.contains(accountID) }
  }

  func assignSignature(_ id: UUID?, to accountID: UUID) {
    guard account(accountID) != nil, signature(for: accountID)?.id != id else { return }
    var items = signatures
    for i in items.indices {
      items[i].accounts.remove(accountID)
      if items[i].id == id { items[i].accounts.insert(accountID) }
    }
    library.signatures = items
    persist()
  }

  func saveSignature(_ value: MailSignature) throws {
    var item = value
    item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !item.name.isEmpty, !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw MailError("请填写签名名称和内容。") }
    var items = signatures
    guard !items.contains(where: { $0.id != item.id && $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame })
    else { throw MailError("签名名称已使用。") }
    if let index = items.firstIndex(where: { $0.id == item.id }) {
      items[index].name = item.name
      items[index].text = item.text
    } else {
      item.accounts = []
      items.append(item)
    }
    library.signatures = items
    persist()
  }

  func removeSignature(_ id: UUID) {
    library.signatures = signatures.filter { $0.id != id }
    persist()
  }

  func saveDraft(_ draft: Draft) {
    guard let a = account(draft.accountID) else { return }
    var copy = draft
    if let old = mail(draft.id), old.accountID != a.id, old.remote != nil { copy.id = UUID() }
    library.put(copy, in: .drafts)
    persist()
    if a.imap == true { enqueueIMAP(a.id) }
    notice = MailNotice(text: a.label + (a.imap == true ? " · 草稿已存本机，等待同步" : " · 草稿已保存在本机"))
  }

  func send(_ draft: Draft, password: String) async throws {
    guard !sending, let a = account(draft.accountID) else { throw MailError("请重新选择发件账号。") }
    guard Recipients(draft.to, cc: draft.cc) != nil,
      !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw MailError("请检查收件人地址和正文。") }
    let outgoing = draft.signed(with: signature(for: a.id))
    sending = true
    defer { sending = false }
    let messageID = UUID()
    if !a.demo {
      guard let secret = password.isEmpty ? secrets[a.id] : password, !secret.isEmpty else {
        throw MailError("请输入发件账号的授权码。")
      }
      try await Transport.send(
        a.server, secret, to: draft.to, subject: draft.subject, body: outgoing.body, messageID: messageID,
        replyParent: draft.replyParent, cc: draft.cc)
      if !password.isEmpty {
        remember(secret, for: a, replacing: a)
        scheduleSync()
      }
    }
    if let old = mail(draft.id), let state = old.remote, state.folder.role == .drafts,
      let source = old.popHost, old.accountID == a.id, a.popSource == source {
      if library.sentDrafts == nil { library.sentDrafts = [:] }
      library.sentDrafts?[a.id, default: []].append(DraftCleanup(source: source, state: state))
    }
    var sent = outgoing
    if let old = mail(draft.id), old.accountID != a.id, old.remote != nil { sent.id = UUID() }
    library.put(sent, in: .sent)
    if a.imap == true, let domain = a.email.split(separator: "@").last {
      library.messages[0].internetID = "<\(messageID.uuidString)@\(domain)>"
      enqueueIMAP(a.id)
    }
    persist()
    if a.demo {
      notice = MailNotice(text: "\(a.label) · 已模拟发送") { [weak self] in
        guard let self, self.mail(draft.id)?.folder == .sent else { return }
        self.saveDraft(draft)
      }
    } else {
      notice = MailNotice(text: "\(a.label) · 发信服务器已接收")
    }
  }

  func startRefresh(_ id: UUID?) {
    Task {
      if isSyncing, let id, account(id)?.demo == false {
        enqueueRefresh(id)
      } else {
        await refresh(id)
      }
    }
  }

  func refresh(_ id: UUID?, restored: Set<UUID>? = nil, quiet: Bool = false) async {
    guard !isSyncing else { return }
    if showExamples {
      guard restored == nil else { return }
      let count = library.deliverExamples(in: id)
      persist()
      notice = MailNotice(text: count == 0 ? "示例邮件已是最新" : "已收取 \(count) 封示例邮件")
      return
    }
    isSyncing = true
    defer { isSyncing = false }
    var total = 0
    var skipped = 0
    var issues = [String]()
    let targets = accounts.filter { a in
      (id == nil || a.id == id) && (restored?.contains(a.id) ?? true)
    }
    let snapshots = library.messages
    await withTaskGroup(of: (UUID, [Message], Int, String?, IMAPResult?).self) { group in
      for a in targets {
        guard let secret = secrets[a.id] else {
          issues.append("\(a.label) 需要授权码，请在「管理账号」中填写。")
          continue
        }
        if a.imap == true {
          let cache = snapshots.filter { $0.accountID == a.id && $0.popHost == a.popSource }
          let cleanup = library.sentDrafts?[a.id]?.filter { $0.source == a.popSource } ?? []
          group.addTask {
            do {
              let result = try await Transport.syncIMAP(a, secret, cache, cleanup)
              return (a.id, [], result.skipped, nil, result)
            } catch { return (a.id, [], 0, "\(a.label) · \(error.localizedDescription)", nil) }
          }
          continue
        }
        let known = library.knownUIDs(for: a)
        group.addTask { [fetch] in
          do {
            let (mail, skipped) = try await fetch(a.server, secret, known)
            return (a.id, mail, skipped, nil, nil)
          } catch { return (a.id, [], 0, "\(a.label) · \(error.localizedDescription)", nil) }
        }
      }
      for await (owner, incoming, omitted, issue, result) in group {
        if let result, let a = targets.first(where: { $0.id == owner }), account(owner)?.server == a.server {
          // SMTP may have completed while APPEND was in flight.
          for item in result.messages where item.folder == .drafts {
            if let state = item.remote, mail(item.id)?.folder == .sent {
              let job = DraftCleanup(source: a.popSource, state: state)
              if library.sentDrafts == nil { library.sentDrafts = [:] }
              if library.sentDrafts?[owner]?.contains(job) != true {
                library.sentDrafts?[owner, default: []].append(job)
                enqueueIMAP(owner)
              }
            }
          }
          library.sentDrafts?[owner]?.removeAll { result.cleaned.contains($0) }
          total += library.reconcile(result, account: a, snapshot: snapshots)
          if box.accountID == owner, let folder = box.custom, !result.folders.contains(folder) {
            box = Mailbox(accountID: owner)
          }
          issues += result.warnings
          persist()
        }
        if quiet, let issue { imapStatus[owner] = issue }
        if let issue { issues.append(issue) }
        total += library.merge(incoming, for: owner)
        skipped += omitted
      }
    }
    if total > 0 { persist() }
    let result = "新增 \(total) 封邮件" + (skipped > 0 ? "，跳过 \(skipped) 封过大邮件" : "")
    if quiet {
      if total > 0 { notice = MailNotice(text: result) }
      if let first = issues.first { notice = MailNotice(text: first) }
      return
    }
    if issues.isEmpty {
      notice = MailNotice(text: result)
    } else {
      problem = ([result] + issues).joined(separator: "\n")
    }
  }
}
// MARK: - Device settings, recovery and keychain

extension MailStore {
  func moveAccount(_ id: UUID, by offset: Int) {
    guard !cloudBusy, let index = accounts.firstIndex(where: { $0.id == id }),
      accounts.indices.contains(index + offset)
    else { return }
    library.accounts.swapAt(index, index + offset)
    if !showExamples {
      ledger.orderEdited = true
      scheduleSync()
    }
    persist()
  }

  func addTag(_ name: String) throws {
    let tag = MailTag(rawValue: name.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !cloudBusy, tag.validCustom, !tags.contains(tag) else {
      throw MailError("请输入一个未使用的标签名称，长度为 1 至 24 个字符。")
    }
    ledger.customTags.append(tag)
    persist()
    scheduleSync()
  }

  func removeTag(_ tag: MailTag) {
    guard !cloudBusy, ledger.customTags.contains(tag) else { return }
    ledger.customTags.removeAll { $0 == tag }
    clearTags([tag])
    persist()
    scheduleSync()
  }

  private func clearTags(_ deleted: Set<MailTag>) {
    guard !deleted.isEmpty else { return }
    if let tag = box.tag, deleted.contains(tag) { box = Mailbox(accountID: box.accountID) }
    func clear(_ list: inout [Mail]) {
      for i in list.indices where list[i].tag.map(deleted.contains) == true { list[i].tag = nil }
    }
    clear(&local.examples.messages)
    clear(&local.real.messages)
  }

  var recoverableDrafts: [String: [Mail]] { local.savedDrafts ?? [:] }

  private func detach(_ account: MailAccount) {
    let id = account.id
    #if os(iOS)
      PushService.shared.disableRemoved(id)
    #endif
    let drafts = local.real.messages.filter { $0.accountID == id && $0.folder == .drafts }
    if !drafts.isEmpty {
      if local.savedDrafts == nil { local.savedDrafts = [:] }
      local.savedDrafts?[account.email.lowercased(), default: []].append(contentsOf: drafts)
    }
    forgetLocal(account)
    ledger.paused.remove(id)
    ledger.autoFetch.remove(id)
  }

  private func recoverDrafts(for account: MailAccount, in target: inout MailLibrary) {
    guard !account.demo,
      let drafts = local.savedDrafts?.removeValue(forKey: account.email.lowercased())
    else { return }
    for var draft in drafts {
      draft.accountID = account.id
      if let label = draft.tag, !tags.contains(label) { draft.tag = nil }
      target.messages.append(draft)
    }
    target.messages.sort { $0.date > $1.date }
  }

  private func readLocalCodes() {
    for account in local.real.accounts where !hasSecret(account.id) {
      guard let key = ledger.profile(account).key() else { continue }
      do { secrets[account.id] = try vault.read(key, synced: false) } catch {
        keychainIssue = error.localizedDescription
      }
    }
  }

  private func cacheCode(_ code: String, for account: MailAccount) {
    secrets[account.id] = code
    guard let key = ledger.profile(account).key() else { return }
    do {
      try vault.put(code, key: key, synced: false)
      keychainIssue = nil
    } catch {
      keychainIssue = error.localizedDescription + " 本机只能在本次运行中记住授权码。"
      notice = MailNotice(text: keychainIssue!)
    }
  }

  private func forgetLocal(_ old: MailAccount) {
    if let key = ledger.profile(old).key() {
      do { try vault.remove(key, synced: false) } catch {
        keychainIssue = error.localizedDescription
      }
    }
    secrets[old.id] = nil
    ledger.generations[old.id] = nil
    ledger.publish.remove(old.id)
  }

  private func remember(_ code: String, for account: MailAccount, replacing old: MailAccount?) {
    let previous = old.flatMap { ledger.profile($0).key() }
    ledger.generations[account.id] = UUID()
    ledger.publish.insert(account.id)
    cacheCode(code, for: account)
    if let previous { try? vault.remove(previous, synced: false) }
  }

  func setCloudEnabled(_ enabled: Bool) {
    guard cloudAvailable, !cloudBusy else { return }
    ledger.enabled = enabled
    cloudStatus = enabled ? "等待同步" : "已关闭"
    restoring = false
    persist()
    if enabled { scheduleSync() } else { scheduled?.cancel() }
  }

  func restoreHiddenAccounts() {
    guard !cloudBusy, cloudEnabled else { return }
    ledger.hidden.removeAll()
    ledger.keepExamples = false
    persist()
    scheduleSync()
  }

  func syncNow() { Task { await synchronizeAccounts() } }

  private func scheduleSync() {
    guard automatic, cloudEnabled else { return }
    cloudStatus = "等待同步"
    scheduled?.cancel()
    scheduled = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(450))
        while let self, self.isSyncing || self.sending || self.cloudBusy || self.composing {
          try await Task.sleep(for: .seconds(1))
        }
        await self?.synchronizeAccounts()
      } catch { return }
    }
  }

  func monitorAccounts() async {
    guard automatic, canSave else { return }
    readLocalCodes()
    guard cloudAvailable else { return }
    while !Task.isCancelled {
      if cloudEnabled { await synchronizeAccounts() }
      let waiting = waitingForCodes > 0 || !ledger.retireKeys.isEmpty
      do { try await Task.sleep(for: .seconds(waiting ? 15 : 90)) } catch { return }
    }
  }

  func skipRestore() { restoring = false }

  func synchronizeAccounts() async {
    guard cloudEnabled, let cloud, !cloudBusy else { return }
    guard !isSyncing, !sending, !composing else {
      scheduleSync()
      return
    }
    cloudBusy = true
    cloudStatus = "正在同步…"
    defer {
      cloudBusy = false
      restoring = false
    }
    do {
      let owner = try await cloud.userID()
      guard !owner.isEmpty, ledger.owner == nil || ledger.owner == owner else {
        throw MailError("Apple 账号已更改，已暂停同步。请切回原 Apple 账号。")
      }
      if ledger.owner == nil {
        ledger.owner = owner
        persist()
      }
      for _ in 0..<3 {
        let snapshot = try await cloud.load(user: owner)
        try Task.checkCancellation()
        guard !isSyncing, !sending, !composing else {
          scheduleSync()
          return
        }
        let remote = try AccountDirectory.decode(snapshot.data)
        // An empty or rolled-back record is not a request to erase local accounts.
        guard ledger.base.removed.isSubset(of: remote.removed),
          ledger.base.profiles.allSatisfy({ p in
            remote.removed.contains(p.account.id)
              || remote.profile(p.account.id)?.account.email == p.account.email
          })
        else { throw MailError("iCloud 配置不完整，已暂停合并并保留本机数据。") }
        let plan = MergePlan(remote: remote, local: local.real, ledger: ledger, owner: owner)
        if plan.book != remote {
          let bytes = try plan.book.encoded()
          guard try await cloud.save(bytes, replacing: snapshot, user: owner) else { continue }
        }
        guard !isSyncing, !sending, !composing else {
          scheduleSync()
          return
        }
        let before = ledger
        let previousIDs = local.real.accounts.map(\.id)
        let wasDemo = showExamples
        defer {
          if ledger != before || previousIDs != local.real.accounts.map(\.id)
            || showExamples != wasDemo
          {
            persist()
          }
        }
        apply(plan, owner: owner)
        try exchangeCodes(owner: owner)
        lastCloudSync = Date()
        defaults.set(lastCloudSync, forKey: "lastAccountSync")
        if plan.conflicts {
          cloudStatus = "有冲突的设置已采用云端版本"
          notice = MailNotice(text: cloudStatus)
        } else {
          let waiting = local.real.accounts.filter {
            isShared($0.id) && wantsSync($0.id) && !hasSecret($0.id)
          }
          if waiting.isEmpty {
            cloudStatus = "已同步"
          } else if waiting.contains(where: { ledger.generations[$0.id] == nil }) {
            cloudStatus = "配置已同步，请补充授权码"
          } else {
            cloudStatus = "配置已同步，等待 \(waiting.count) 个邮箱的钥匙串"
          }
        }
        restoring = false
        if automatic && !showExamples {
          let ready = ledger.autoFetch.filter { hasSecret($0) && wantsSync($0) }
          if !ready.isEmpty {
            ledger.autoFetch.subtract(ready)
            // Keep the network work independent of the foreground polling task.
            Task { await self.refresh(nil, restored: ready) }
          }
        }
        return
      }
      throw MailError("其他设备正在更新账号，稍后将自动重试。")
    } catch is CancellationError {
      cloudStatus = "等待同步"
    } catch {
      cloudStatus = error.localizedDescription
    }
  }

  private func apply(_ plan: MergePlan, owner: String) {
    let book = plan.book
    var real = local.real
    let oldTags = Set(ledger.customTags)
    var nextBase = book
    var newAccounts = [MailAccount]()
    let oldAccounts = real.accounts
    for (id, canonical) in plan.aliases {
      if let old = oldAccounts.first(where: { $0.id == id }) { forgetLocal(old) }
      for i in real.messages.indices where real.messages[i].accountID == id {
        real.messages[i].accountID = canonical
      }
      if box.accountID == id { box.accountID = canonical }
      if real.primary == id { real.primary = canonical }
      ledger.hidden.remove(canonical)
      ledger.autoFetch.remove(id)
    }
    for old in oldAccounts where book.removed.contains(old.id) && wantsSync(old.id) {
      detach(old)
      real.messages.removeAll { $0.accountID == old.id }
      if box.accountID == old.id { box = Mailbox() }
    }
    ledger.hidden.subtract(book.removed)
    let localOnly = oldAccounts.filter { !wantsSync($0.id) }
    for (i, p) in book.profiles.enumerated() {
      let a = p.account
      if localOnly.contains(where: {
        $0.id == a.id || $0.email.caseInsensitiveCompare(a.email) == .orderedSame
      }) {
        // Keep the last shared version for a paused mailbox. Resuming will
        // compare both sets of edits to that version.
        if let previous = ledger.base.profile(a.id) { nextBase.profiles[i] = previous }
        continue
      }
      guard !ledger.hidden.contains(a.id) else { continue }
      let old = oldAccounts.first { $0.id == a.id }
      if let old, ledger.profile(old).key() != p.key() || old.server != a.server {
        forgetLocal(old)
        ledger.autoFetch.insert(a.id)
      }
      if old == nil {
        recoverDrafts(for: a, in: &real)
        ledger.autoFetch.insert(a.id)
      }
      ledger.generations[a.id] = p.generation
      newAccounts.append(a)
    }
    for (i, old) in oldAccounts.enumerated() where !wantsSync(old.id) {
      newAccounts.insert(old, at: min(i, newAccounts.count))
    }
    real.accounts = newAccounts
    let ids = Set(newAccounts.map(\.id))
    if let preferred = real.primary, !wantsSync(preferred), ids.contains(preferred) {
      real.primary = preferred
    } else if let shared = book.primary, ids.contains(shared) {
      real.primary = shared
    } else if real.primary.map(ids.contains) != true {
      real.primary = real.accounts.first?.id
    }
    local.real = real
    if !newAccounts.isEmpty && !ledger.keepExamples { local.showingExamples = false }
    if let id = box.accountID, account(id) == nil { box = Mailbox() }
    for p in ledger.base.profiles where book.removed.contains(p.account.id) {
      if let key = p.key(owner: owner) { ledger.retireKeys.insert(key) }
    }
    ledger.retireKeys.formUnion(plan.retireKeys)
    ledger.base = nextBase
    ledger.deleteEverywhere.removeAll()
    ledger.customTags = book.tags
    clearTags(oldTags.subtracting(book.tags))
    ledger.orderEdited = false
    ledger.primaryEdited = false
  }

  // CloudKit and Keychain deliver independently. A missing item is a pending
  // delivery, never permission to send an older code to a new server.
  private func exchangeCodes(owner: String) throws {
    var failures = [String]()
    for p in ledger.base.profiles {
      let a = p.account
      guard wantsSync(a.id), !ledger.hidden.contains(a.id),
        local.real.accounts.contains(a), let key = p.key(owner: owner)
      else { continue }
      do {
        if ledger.publish.contains(a.id), let code = secrets[a.id] {
          try vault.put(code, key: key, synced: true)
          ledger.publish.remove(a.id)
        } else if !hasSecret(a.id), let code = try vault.read(key, synced: true) {
          cacheCode(code, for: a)
          ledger.autoFetch.insert(a.id)
          ledger.publish.remove(a.id)
        }
      } catch { failures.append(error.localizedDescription) }
    }
    if failures.isEmpty {
      for key in ledger.retireKeys {
        do {
          try vault.remove(key, synced: true)
          ledger.retireKeys.remove(key)
        } catch { failures.append(error.localizedDescription) }
      }
    }
    if let first = failures.first { throw MailError("钥匙串尚未完成同步。\(first)") }
  }
}

extension MailStore {
  func changeFolder(_ id: UUID, _ old: IMAPFolder?, to title: String?) async {
    guard !isSyncing, !cloudBusy, let a = account(id), a.imap == true, let password = secrets[id]
    else { problem = "请在同步完成并填写授权码后重试"; return }
    let clean = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean?.isEmpty != true, clean?.unicodeScalars.contains(where: { $0.value < 32 }) != true
    else { problem = "请输入有效的文件夹名称"; return }
    let name = clean.map(IMAPFolder.encode)
    isSyncing = true
    defer { isSyncing = false }
    do {
      try await Transport.changeFolder(a.server, password, old, to: name)
      if let old {
        var data = library
        for i in data.messages.indices where data.messages[i].accountID == id {
          if data.messages[i].customFolder == old.name { data.messages[i].customFolder = name }
          if data.messages[i].previousCustom == old.name { data.messages[i].previousCustom = name }
          if let name, data.messages[i].remote?.folder == old {
            data.messages[i].remote?.folder.name = name
          }
        }
        data.folders?[id]?.removeAll { $0 == old }
        library = data
        if box.accountID == id && box.custom == old { box = Mailbox(accountID: id, custom: name.map { IMAPFolder(name: $0) }) }
      }
      if let name {
        if library.folders == nil { library.folders = [:] }
        library.folders?[id, default: []].append(IMAPFolder(name: name))
      }
      persist()
      enqueueIMAP(id)
    } catch { problem = error.localizedDescription }
  }
}

#if os(iOS)
extension MailStore {
  // Keep APNs work bounded. Full reconciliation runs again when the app becomes active.
  func backgroundInbox(_ id: UUID) async throws -> Bool {
    guard canSave, !showExamples, let a = account(id), a.imap == true else { return false }
    guard !isSyncing else { enqueueIMAP(id); return false }
    if secrets[id] == nil { readLocalCodes() }
    guard let password = secrets[id] else { return false }
    isSyncing = true
    defer { isSyncing = false }
    let known = Set(library.messages.compactMap { mail -> String? in
      guard mail.accountID == id, mail.popHost == a.popSource, mail.remote?.folder == .inbox else { return nil }
      return mail.uid
    })
    let incoming = try await Transport.pushInbox(a.server, password, known)
    var additions = [Mail]()
    for message in incoming {
      let fields = message.uid.split(separator: ":")
      guard fields.count == 2, let epoch = UInt32(fields[0]), let uid = UInt32(fields[1]) else { continue }
      var mail = Mail.received(message, accountID: id, popHost: a.popSource)
      mail.adopt(IMAPState(folder: .inbox, validity: epoch, uid: uid,
        unread: message.unread, starred: message.starred))
      additions.append(mail)
    }
    guard !additions.isEmpty else { return false }
    library.messages.insert(contentsOf: additions, at: 0)
    persist()
    flush()
    return true
  }
}
#endif

extension MailStore {
  // Upgrade legacy text-only IMAP caches when opened, without marking the server copy read.
  func restoreHTML(_ item: Mail) async throws {
    guard let a = account(item.accountID), a.imap == true, item.popHost == a.popSource,
      let state = item.remote, (item.checkedHTML != true || item.recipients == nil), item.draftRevision == nil else { return }
    guard let password = secrets[a.id] else { throw MailError("请检查邮箱授权码") }
    let message = try await Transport.originalMessage(a.server, password, state)
    try Task.checkCancellation()
    guard account(a.id)?.server == a.server, let current = mail(item.id),
      current.remote?.folder == state.folder, current.uid == state.key,
      current.draftRevision == nil, item.internetID == nil || item.internetID == message.internetID
    else { return }
    update(item.id) {
      $0.recipients = message.recipients
      $0.copies = message.copies
      $0.replyAddresses = message.replyAddresses
      $0.html = message.html
      $0.checkedHTML = true
    }
  }
}
