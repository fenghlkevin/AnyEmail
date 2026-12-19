import Foundation

/// The document store and keychain have independent arrival times. Neither uses Apple services.
@MainActor
private final class TestCloud: AccountCloud {
  var owner = "synthetic-apple-account"
  var offline = false
  var nextConcurrentEdit: AccountDirectory?
  var saves = 0
  var payload: Data?
  var passwords = [String: String]()
  private var revision = 0

  var book: AccountDirectory { try! AccountDirectory.decode(payload) }
  private var version: String? { revision > 0 ? String(revision) : nil }

  func userID() async throws -> String {
    if offline { throw MailError("模拟离线") }
    return owner
  }

  func load(user: String) async throws -> CloudSnapshot {
    precondition(!offline && owner == user)
    return CloudSnapshot(data: payload, version: version)
  }

  func save(_ data: Data, replacing snapshot: CloudSnapshot, user: String) async throws -> Bool {
    precondition(!offline && owner == user)
    let json = String(decoding: data, as: UTF8.self)
    for marker in ["SECRET-", "DRAFT-", "hidden@example.org", "studio.example"] {
      precondition(!json.contains(marker), "CloudKit received a private field")
    }
    saves += 1
    if let edit = nextConcurrentEdit {
      nextConcurrentEdit = nil
      payload = try edit.encoded()
      revision += 1
    }
    guard version == snapshot.version else { return false }
    payload = data
    revision += 1
    return true
  }
}

@MainActor
private final class TestVault: SecretVault {
  let cloud: TestCloud
  var delay = false
  private var local = [String: String]()

  init(_ cloud: TestCloud) { self.cloud = cloud }
  func read(_ key: String, synced: Bool) throws -> String? {
    if synced { return delay ? nil : cloud.passwords[key] }
    return local[key]
  }

  func put(_ password: String, key: String, synced: Bool) throws {
    if synced { cloud.passwords[key] = password } else { local[key] = password }
  }

  func remove(_ key: String, synced: Bool) throws {
    if synced { cloud.passwords[key] = nil } else { local[key] = nil }
  }
}

@MainActor
private final class Device {
  let domain = "AnyEmailSyncTests." + UUID().uuidString
  let directory: URL
  let defaults: UserDefaults
  let vault: TestVault
  var store: MailStore

  init(_ cloud: TestCloud) {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      domain, isDirectory: true)
    defaults = UserDefaults(suiteName: domain)!
    vault = TestVault(cloud)
    store = MailStore(
      directory: directory, defaults: defaults, cloud: cloud, vault: vault, automatic: false)
    precondition(store.cloudEnabled)
  }

  func relaunch() {
    store.flush()
    store = MailStore(
      directory: directory, defaults: defaults, cloud: vault.cloud, vault: vault, automatic: false)
  }

  func checkStorage() throws {
    store.flush()
    let files = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    precondition(!files.isEmpty)
    let snapshots = try files.map {
      try PropertyListSerialization.propertyList(from: Data(contentsOf: $0), format: nil)
    }
    for object in snapshots + [defaults.persistentDomain(forName: domain) ?? [:]] {
      let xml = try PropertyListSerialization.data(
        fromPropertyList: object, format: .xml, options: 0)
      precondition(!String(decoding: xml, as: UTF8.self).contains("SECRET-"))
    }
  }

  func close() {
    store.flush()
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: directory)
  }
}

private actor FetchGate {
  private var pending: CheckedContinuation<Void, Never>?
  func pause() async { await withCheckedContinuation { pending = $0 } }
  func waiting() -> Bool { pending != nil }
  func release() { pending?.resume(); pending = nil }
}

@main
@MainActor
struct SyncTests {
  static func main() async throws {
    let cloud = TestCloud()
    let mac = Device(cloud)
    let phone = Device(cloud)
    let tablet = Device(cloud)
    defer {
      mac.close()
      phone.close()
      tablet.close()
    }
    let a = MailAccount(
      name: "工作", email: "a@example.org", pop: "pop.example.org",
      smtp: "smtp.example.org", popPort: 1995, smtpPort: 1465, icon: "briefcase")
    let b = MailAccount(
      name: "个人", email: "b@example.org", pop: "pop.example.org", smtp: "smtp.example.org")
    let hidden = MailAccount(
      name: "仅本机", email: "hidden@example.org", pop: "pop.example.org", smtp: "smtp.example.org")
    let gate = FetchGate()
    let receivingDevice = Device(TestCloud())
    defer { receivingDevice.close() }
    receivingDevice.store.flush()
    receivingDevice.store = MailStore(directory: receivingDevice.directory, defaults: receivingDevice.defaults,
      vault: receivingDevice.vault, automatic: true, fetch: { account, _, _ in
        if account == a.server { await gate.pause() }
        return ([Message.parse("Subject: test\r\n\r\nDelivered")], 0)
      })
    try receivingDevice.store.saveAccount(a, password: "SECRET-A", makeDefault: true)
    for _ in 0..<200 {
      if await gate.waiting() { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    precondition(receivingDevice.store.isSyncing)
    try receivingDevice.store.saveAccount(b, password: "SECRET-B", makeDefault: false)
    precondition(receivingDevice.store.accounts.count == 2 && receivingDevice.store.hasSecret(b.id))
    do {
      try receivingDevice.store.saveAccount(a, password: "SECRET-C", makeDefault: false)
      preconditionFailure("Editing the active account should remain locked")
    } catch is MailError {}
    try await Task.sleep(for: .milliseconds(500))
    await gate.release()
    for _ in 0..<300 where receivingDevice.store.library.messages.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    precondition(Set(receivingDevice.store.library.messages.map(\.accountID)) == [a.id, b.id])
    receivingDevice.relaunch()
    precondition(receivingDevice.store.accounts.count == 2 && receivingDevice.store.hasSecret(b.id))
    precondition(receivingDevice.store.defaultID == a.id)
    print("Adding and fetching a second mailbox during active delivery passed")

    let tag = MailTag(rawValue: "设计稿")
    await mac.store.synchronizeAccounts()
    try mac.store.saveAccount(a, password: "SECRET-A", makeDefault: true)
    try mac.store.saveAccount(b, password: "SECRET-B", makeDefault: false)
    try mac.store.saveAccount(hidden, password: "SECRET-HIDDEN", makeDefault: false, sync: false)
    mac.store.saveDraft(Draft(accountID: a.id, subject: "DRAFT-MAC", body: "DRAFT-BODY"))
    try mac.store.addTag(tag.rawValue)
    await mac.store.synchronizeAccounts()
    precondition(cloud.book.profiles.map(\.account.id) == [a.id, b.id])
    precondition(cloud.book.primary == a.id && cloud.book.tags.contains(tag))
    let oldKey = cloud.book.profile(a.id)!.key(owner: cloud.owner)!
    precondition(cloud.passwords[oldKey] == "SECRET-A")
    precondition(!cloud.passwords.values.contains("SECRET-HIDDEN"))

    // Use the same automatic restore path as a fresh install. Replace POP3
    // with a deterministic in-memory delivery so that no account is contacted.
    let fresh = Device(cloud)
    defer { fresh.close() }
    fresh.store.flush()
    fresh.store = MailStore(
      directory: fresh.directory, defaults: fresh.defaults, cloud: cloud, vault: fresh.vault,
      automatic: true,
      fetch: { account, code, _ in
        precondition(account == a.server || account == b.server)
        precondition(code == (account == a.server ? "SECRET-A" : "SECRET-B"))
        return ([Message.parse("From: test@example.org\r\nSubject: Synced\r\n\r\nDelivery")], 0)
      })
    fresh.vault.delay = true
    await fresh.store.synchronizeAccounts()
    precondition(fresh.store.waitingForCodes == 2 && fresh.store.library.messages.isEmpty)
    fresh.vault.delay = false
    await fresh.store.synchronizeAccounts()
    for _ in 0..<100 where fresh.store.library.messages.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    precondition(Set(fresh.store.library.messages.map(\.accountID)) == [a.id, b.id])
    precondition(!fresh.store.showExamples && fresh.store.waitingForCodes == 0)
    fresh.relaunch()
    precondition(fresh.store.hasSecret(a.id) && fresh.store.hasSecret(b.id))

    // A new device can see the account before the corresponding keychain item arrives.
    phone.vault.delay = true
    await phone.store.synchronizeAccounts()
    precondition(!phone.store.showExamples && phone.store.accounts.map(\.id) == [a.id, b.id])
    precondition(phone.store.defaultID == a.id && phone.store.tags.contains(tag))
    precondition(
      phone.store.account(a.id)?.server == a.server && phone.store.library.messages.isEmpty)
    precondition(!phone.store.hasSecret(a.id) && !phone.store.hasSecret(b.id))
    phone.vault.delay = false
    await phone.store.synchronizeAccounts()
    precondition(phone.store.hasSecret(a.id) && phone.store.hasSecret(b.id))

    var edited = phone.store.account(a.id)!
    edited.smtp = "mail.example.org"
    edited.name = "新公司"
    edited.tone = 3
    edited.icon = "newspaper"
    do {
      try phone.store.saveAccount(edited, password: "", makeDefault: false)
      preconditionFailure("A different endpoint must never receive the previous password")
    } catch {}
    try phone.store.saveAccount(edited, password: "SECRET-NEW", makeDefault: false)
    try phone.store.saveAccount(phone.store.account(b.id)!, password: "", makeDefault: true)
    phone.store.moveAccount(b.id, by: -1)
    phone.store.removeTag(tag)
    await phone.store.synchronizeAccounts()
    let newKey = cloud.book.profile(a.id)!.key(owner: cloud.owner)!
    precondition(newKey != oldKey && cloud.passwords[newKey] == "SECRET-NEW")
    precondition(cloud.passwords[oldKey] == nil)
    mac.vault.delay = true
    await mac.store.synchronizeAccounts()
    precondition(!mac.store.hasSecret(a.id))
    precondition(mac.store.account(hidden.id) != nil && mac.store.hasSecret(hidden.id))
    mac.vault.delay = false
    await mac.store.synchronizeAccounts()
    await tablet.store.synchronizeAccounts()
    for store in [mac.store, tablet.store] {
      precondition(store.hasSecret(a.id) && store.defaultID == b.id)
      precondition(store.accounts.filter { $0.id != hidden.id }.map(\.id) == [b.id, a.id])
      precondition(store.account(a.id) == edited && !store.tags.contains(tag))
    }

    // A pending edit survives termination. A third writer changes the server between load and save.
    cloud.offline = true
    var local = phone.store.account(b.id)!
    local.name = "离线编辑"
    try phone.store.saveAccount(local, password: "", makeDefault: false)
    await phone.store.synchronizeAccounts()
    phone.relaunch()
    precondition(phone.store.account(b.id)?.name == local.name)
    cloud.offline = false
    var other = tablet.store.account(b.id)!
    other.icon = "cart"
    try tablet.store.saveAccount(other, password: "", makeDefault: false)
    await tablet.store.synchronizeAccounts()
    var concurrent = cloud.book
    concurrent.tags.append(tag)
    cloud.nextConcurrentEdit = concurrent
    let before = cloud.saves
    await phone.store.synchronizeAccounts()
    precondition(cloud.saves == before + 2 && cloud.book.tags.contains(tag))
    precondition(cloud.book.profile(b.id)?.account.name == local.name)
    precondition(cloud.book.profile(b.id)?.account.icon == other.icon)

    // Pause this device only. A local opt-out must stay private through subsequent pulls.
    mac.store.setCloudEnabled(false)
    await mac.store.synchronizeAccounts()
    precondition(!mac.store.cloudEnabled && mac.store.account(b.id)?.name != local.name)
    mac.store.setCloudEnabled(true)
    await mac.store.synchronizeAccounts()
    precondition(mac.store.account(b.id)?.name == local.name)
    var paused = mac.store.account(a.id)!
    paused.name = "仅本机显示"
    try mac.store.saveAccount(paused, password: "", makeDefault: false, sync: false)
    await mac.store.synchronizeAccounts()
    precondition(mac.store.account(a.id)?.name == paused.name)
    precondition(cloud.book.profile(a.id)?.account.name == edited.name)

    // A local removal must not delete a synchronized credential or reappear on restart.
    phone.store.removeAccount(a.id)
    await phone.store.synchronizeAccounts()
    phone.relaunch()
    await phone.store.synchronizeAccounts()
    precondition(phone.store.account(a.id) == nil && cloud.book.profile(a.id) != nil)
    precondition(cloud.passwords[newKey] == "SECRET-NEW")
    phone.store.restoreHiddenAccounts()
    await phone.store.synchronizeAccounts()
    precondition(phone.store.account(a.id) != nil && phone.store.hasSecret(a.id))

    // A remote deletion wins over a stale device. Preserve its unsent local draft for re-adding.
    let draft = Draft(accountID: b.id, subject: "DRAFT-TABLET", body: "DRAFT-UNSENT")
    tablet.store.saveDraft(draft)
    phone.store.removeAccount(b.id, everywhere: true)
    await phone.store.synchronizeAccounts()
    await tablet.store.synchronizeAccounts()
    precondition(cloud.book.removed.contains(b.id) && cloud.book.profile(b.id) == nil)
    precondition(tablet.store.account(b.id) == nil && !tablet.store.hasSecret(b.id))
    precondition(!cloud.passwords.values.contains("SECRET-B"))
    tablet.relaunch()
    var again = b
    again.id = UUID()
    try tablet.store.saveAccount(again, password: "SECRET-REPLACEMENT", makeDefault: true)
    await tablet.store.synchronizeAccounts()
    precondition(
      tablet.store.library.list(Mailbox(accountID: again.id, folder: .drafts)).contains {
        $0.body == draft.body
      })
    await phone.store.synchronizeAccounts()
    precondition(phone.store.account(again.id) != nil && phone.store.library.messages.isEmpty)

    // A missing server record must not silently destroy local data.
    let intact = cloud.payload
    cloud.payload = nil
    await phone.store.synchronizeAccounts()
    precondition(phone.store.account(again.id) != nil && cloud.payload == nil)
    cloud.payload = intact
    let previous = cloud.book.profile(again.id)!.key(owner: cloud.owner)!
    try phone.store.saveAccount(again, password: "SECRET-ROTATED", makeDefault: true)
    await phone.store.synchronizeAccounts()
    let rotated = cloud.book.profile(again.id)!.key(owner: cloud.owner)!
    precondition(rotated != previous && cloud.passwords[previous] == nil)
    precondition(cloud.passwords[rotated] == "SECRET-ROTATED")
    tablet.vault.delay = true
    await tablet.store.synchronizeAccounts()
    precondition(!tablet.store.hasSecret(again.id))
    tablet.vault.delay = false
    await tablet.store.synchronizeAccounts()
    precondition(tablet.store.hasSecret(again.id))

    // Switching Apple accounts must never publish the existing local book to a different owner.
    let saved = cloud.payload
    let secrets = cloud.passwords
    cloud.owner = "different-apple-account"
    try phone.store.addTag("禁止上传")
    await phone.store.synchronizeAccounts()
    precondition(cloud.payload == saved && cloud.passwords == secrets)
    for device in [mac, phone, tablet] { try device.checkStorage() }
    print("Offline account sync, delayed Keychain, conflict, deletion and isolation checks passed")
  }
}
