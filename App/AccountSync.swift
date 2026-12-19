import CryptoKit
import Foundation

struct CloudSnapshot {
  let data: Data?
  let version: String?
}

@MainActor protocol AccountCloud {
  func userID() async throws -> String
  func load(user: String) async throws -> CloudSnapshot
  func save(_ data: Data, replacing snapshot: CloudSnapshot, user: String) async throws -> Bool
}

@MainActor protocol SecretVault {
  func read(_ key: String, synced: Bool) throws -> String?
  func put(_ password: String, key: String, synced: Bool) throws
  func remove(_ key: String, synced: Bool) throws
}

// A configuration is the only payload that ever enters CloudKit. Message state,
// local opt-outs and authorization codes are deliberately absent.
struct CloudProfile: Codable, Equatable {
  var account: MailAccount
  var generation: UUID?

  func key(owner: String? = nil) -> String? {
    guard let generation else { return nil }
    let parts = [
      owner ?? "device", account.id.uuidString, generation.uuidString, account.email,
      (account.imap == true ? "imap://" : "") + account.pop, String(account.incomingPort), account.smtp, String(account.smtpPort ?? 465),
    ]
    return SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8))
      .map { String(format: "%02x", $0) }.joined()
  }
}

struct AccountDirectory: Codable, Equatable {
  var format = 1
  var profiles: [CloudProfile] = []
  var primary: UUID?
  var tags: [MailTag] = []
  var removed: Set<UUID> = []

  func profile(_ id: UUID) -> CloudProfile? { profiles.first { $0.account.id == id } }
  static func decode(_ data: Data?) throws -> Self {
    guard let data else { return Self() }
    let value = try JSONDecoder().decode(Self.self, from: data)
    try value.validate()
    return value
  }
  func encoded() throws -> Data {
    try validate()
    let data = try JSONEncoder().encode(self)
    guard data.count < 900_000 else { throw MailError("账号配置超过同步大小限制。") }
    return data
  }

  private func validate() throws {
    var ids = Set<UUID>()
    var addresses = Set<String>()
    guard format == 1 else { throw MailError("请升级 AnyEmail 后再同步此版本的账号。") }
    for p in profiles {
      let a = p.account
      guard !a.demo, a.server.valid, !a.name.isEmpty, a.name.count <= 100,
        a.icon.map(MailAccount.icons.contains) ?? true, (0..<6).contains(a.tone),
        ids.insert(a.id).inserted, !removed.contains(a.id),
        addresses.insert(a.email.lowercased()).inserted
      else { throw MailError("iCloud 中的邮箱配置无效，已停止合并。") }
    }
    guard primary.map(ids.contains) ?? true, Set(tags).count == tags.count,
      tags.allSatisfy(\.validCustom)
    else { throw MailError("默认账号或标签配置无效。") }
  }
}

// Persisted alongside Mail-v1.plist in the same atomic snapshot as the library.
// base is the last acknowledged server state. Local edits are replayed against
// the newest cloud snapshot on every retry, including after offline restarts.
struct SyncLedger: Codable, Equatable {
  var enabled = false
  var owner: String?
  var base = AccountDirectory()
  var paused = Set<UUID>()
  var hidden = Set<UUID>()
  var deleteEverywhere = Set<UUID>()
  var generations = [UUID: UUID]()
  var publish = Set<UUID>()
  var retireKeys = Set<String>()
  var orderEdited = false
  var primaryEdited = false
  var customTags: [MailTag] = []
  var autoFetch = Set<UUID>()
  var keepExamples = false

  func profile(_ a: MailAccount) -> CloudProfile {
    CloudProfile(account: a, generation: generations[a.id])
  }
}

struct MergePlan {
  var book: AccountDirectory
  var aliases: [UUID: UUID] = [:]
  var conflicts = false
  var retireKeys = Set<String>()

  init(remote: AccountDirectory, local: MailLibrary, ledger: SyncLedger, owner: String) {
    book = remote
    book.removed.formUnion(ledger.deleteEverywhere)
    for p in remote.profiles where ledger.deleteEverywhere.contains(p.account.id) {
      if let key = p.key(owner: owner) { retireKeys.insert(key) }
    }
    book.profiles.removeAll { ledger.deleteEverywhere.contains($0.account.id) }
    let active = local.accounts.filter { !$0.demo && !ledger.paused.contains($0.id) }
    for a in active {
      guard !book.removed.contains(a.id) else { continue }
      let current = ledger.profile(a)
      let prior = ledger.base.profile(a.id)
      if let i = book.profiles.firstIndex(where: { $0.account.id == a.id }) {
        let other = book.profiles[i]
        guard let prior, other.account.email == a.email else {
          if other != current { conflicts = true }
          continue
        }
        var merged = other
        // Prefer the server for conflicting edits to the same field. Keep independent
        // edits. The endpoints and keychain generation must always travel together.
        func choose<T: Equatable>(_ old: T, _ mine: T, _ theirs: T) -> T {
          if mine == old || mine == theirs { return theirs }
          if theirs == old { return mine }
          conflicts = true
          return theirs
        }
        let old = prior.account
        let theirs = other.account
        merged.account.name = choose(old.name, a.name, theirs.name)
        merged.account.icon = choose(old.icon, a.icon, theirs.icon)
        merged.account.tone = choose(old.tone, a.tone, theirs.tone)
        if current.generation != prior.generation || a.server != old.server {
          if other.generation == prior.generation && theirs.server == old.server {
            merged.account.imap = a.imap
            merged.account.pop = a.pop
            merged.account.smtp = a.smtp
            merged.account.popPort = a.popPort
            merged.account.smtpPort = a.smtpPort
            merged.generation = current.generation
            if let key = prior.key(owner: owner), key != merged.key(owner: owner) {
              retireKeys.insert(key)
            }
          } else if current.generation != other.generation || a.server != theirs.server {
            conflicts = true
          }
        }
        book.profiles[i] = merged
      } else if let match = book.profiles.first(where: {
        $0.account.email.caseInsensitiveCompare(a.email) == .orderedSame
      }) {
        // Two installations independently created the same address. Re-key only local
        // messages, never forward either credential to a different profile.
        aliases[a.id] = match.account.id
        conflicts = true
      } else if prior == nil {
        book.profiles.append(current)
      }
    }
    if ledger.orderEdited {
      let ordered = active.compactMap { item in book.profile(aliases[item.id] ?? item.id) }
      var queue = ordered[...]
      let ids = Set(ordered.map { $0.account.id })
      for i in book.profiles.indices where ids.contains(book.profiles[i].account.id) {
        if let next = queue.popFirst() { book.profiles[i] = next }
      }
    }
    if let id = local.primary, !ledger.paused.contains(id),
      ledger.primaryEdited || book.primary == nil,
      let profile = book.profile(aliases[id] ?? id)
    {
      book.primary = profile.account.id
    }
    if book.primary.flatMap({ book.profile($0) }) == nil {
      book.primary = book.profiles.first?.account.id
    }
    let deletedTags = Set(ledger.base.tags).subtracting(ledger.customTags)
    book.tags.removeAll { deletedTags.contains($0) }
    for tag in ledger.customTags where !ledger.base.tags.contains(tag) && !book.tags.contains(tag) {
      book.tags.append(tag)
    }
  }
}
