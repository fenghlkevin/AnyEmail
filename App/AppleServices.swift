import CloudKit
import Foundation
import Security

/// One encrypted configuration document in the signed-in user's private database.
@MainActor
final class AppleCloud: AccountCloud {
  private let container: CKContainer
  private let recordID = CKRecord.ID(recordName: "accounts-v1")
  private let recordType = "AnyEmailConfiguration"
  private var loaded: (user: String, record: CKRecord?)?
  private var retryAfter: Date?

  private init(container: CKContainer) { self.container = container }

  static func configured() -> AppleCloud? {
    #if ANYEMAIL_ICLOUD
      #if os(macOS)
        // Initializing CloudKit without an entitled container can raise an exception.
        guard let task = SecTaskCreateFromSelf(nil),
          let services = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.icloud-services" as CFString, nil) as? [String],
          services.contains("CloudKit"),
          let containers = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
          !containers.isEmpty
        else { return nil }
      #endif
      return AppleCloud(container: .default())
    #else
      return nil
    #endif
  }

  func userID() async throws -> String {
    if let retryAfter, retryAfter > Date() {
      throw MailError("iCloud 暂时繁忙，请稍后重试。")
    }
    do {
      switch try await container.accountStatus() {
      case .available: return try await container.userRecordID().recordName
      case .noAccount: throw MailError("请先在系统设置中登录 iCloud。")
      case .restricted: throw MailError("这台设备限制了 iCloud 访问。")
      default: throw MailError("暂时无法确认 iCloud 账号，请稍后重试。")
      }
    } catch let error as CKError { throw explain(error) }
  }

  private func verify(_ user: String) async throws {
    guard try await userID() == user else {
      loaded = nil
      throw MailError("Apple 账号已更改，已暂停同步。请切回原来的账号。")
    }
    try Task.checkCancellation()
  }

  func load(user: String) async throws -> CloudSnapshot {
    loaded = nil
    try await verify(user)
    let record: CKRecord?
    do {
      record = try await container.privateCloudDatabase.record(for: recordID)
    } catch let error as CKError {
      guard error.code == .unknownItem else { throw explain(error) }
      record = nil
    }
    try await verify(user)
    guard let record else {
      loaded = (user, nil)
      return CloudSnapshot(data: nil, version: nil)
    }
    guard record.recordType == recordType, let version = record.recordChangeTag,
      let data = record.encryptedValues["payload"] as? Data, !data.isEmpty
    else { throw MailError("无法读取 iCloud 中的加密配置，已保留本机和云端数据。") }
    loaded = (user, record)
    return CloudSnapshot(data: data, version: version)
  }

  func save(_ data: Data, replacing snapshot: CloudSnapshot, user: String) async throws -> Bool {
    try await verify(user)
    guard let source = loaded, source.user == user,
      source.record?.recordChangeTag == snapshot.version
    else { return false }
    // Preserve the original CKRecord and its server change tag. Consume each read once.
    loaded = nil
    let record = source.record ?? CKRecord(recordType: recordType, recordID: recordID)
    record.encryptedValues["payload"] = data as NSData
    do {
      let result = try await container.privateCloudDatabase.modifyRecords(
        saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
      guard let saved = result.saveResults[recordID] else {
        throw MailError("iCloud 未确认保存账号配置，请稍后重试。")
      }
      _ = try saved.get()
    } catch let error as CKError {
      let cause = error.partialErrorsByItemID?[recordID] as? CKError ?? error
      if cause.code == .serverRecordChanged || cause.code == .unknownItem { return false }
      throw explain(cause)
    }
    try await verify(user)
    return true
  }

  private func explain(_ error: CKError) -> MailError {
    if let interval = error.retryAfterSeconds, interval > 0 {
      retryAfter = Date().addingTimeInterval(interval)
    }
    switch error.code {
    case .networkFailure, .networkUnavailable:
      return MailError("网络不可用，恢复连接后将重试同步。")
    case .notAuthenticated, .accountTemporarilyUnavailable:
      return MailError("无法访问 iCloud，请检查系统设置中的 Apple 账号。")
    case .requestRateLimited, .zoneBusy, .serviceUnavailable:
      return MailError("iCloud 暂时繁忙，请稍后重试。")
    case .missingEntitlement, .badContainer, .badDatabase:
      return MailError("此版本的 iCloud 容器或签名配置有误。")
    case .quotaExceeded: return MailError("iCloud 储存空间不足，请清理后重试。")
    case .limitExceeded: return MailError("账号配置超出 iCloud 的单次保存限制。")
    case .zoneNotFound, .userDeletedZone:
      return MailError("iCloud 配置区域已移除或加密密钥已重置。本机数据已保留。")
    case .permissionFailure, .managedAccountRestricted:
      return MailError("当前 Apple 账号无权访问此应用的 iCloud 数据。")
    default: return MailError("iCloud 同步失败，请稍后重试（\(error.code.rawValue)）。")
    }
  }
}

/// The account key is opaque and includes the mailbox and server identity.
@MainActor
final class AppleVault: SecretVault {
  private func query(_ key: String, synced: Bool) throws -> [String: Any] {
    #if !ANYEMAIL_ICLOUD
      guard !synced else { throw MailError("当前版本仅支持本机钥匙串。") }
    #endif
    #if os(macOS) && !ANYEMAIL_ICLOUD
      // The ad-hoc local build has no provisioned access group. Use the Mac login
      // keychain for local credentials only. No synchronizable query is allowed here.
      return [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "AnyEmail.LocalAuthorization.v1",
        kSecAttrAccount as String: key,
        kSecUseDataProtectionKeychain as String: false,
      ]
    #else
      return [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "AnyEmail.MailAuthorization.v1",
        kSecAttrAccount as String: key,
        kSecAttrSynchronizable as String: synced,
        kSecUseDataProtectionKeychain as String: true,
      ]
    #endif
  }

  func read(_ key: String, synced: Bool) throws -> String? {
    var request = try query(key, synced: synced)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    try check(status)
    guard let bytes = result as? Data, let value = String(data: bytes, encoding: .utf8),
      !value.isEmpty
    else { throw MailError("钥匙串中的授权码不可用，请重新填写。") }
    return value
  }

  func put(_ password: String, key: String, synced: Bool) throws {
    guard !password.isEmpty else { throw MailError("无法保存空授权码。") }
    let request = try query(key, synced: synced)
    var values: [String: Any] = [kSecValueData as String: Data(password.utf8)]
    #if !os(macOS) || ANYEMAIL_ICLOUD
      values[kSecAttrAccessible as String] =
        synced
        ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    #endif
    let item = request.merging(values) { _, new in new }
    let status = SecItemAdd(item as CFDictionary, nil)
    if status == errSecDuplicateItem {
      try check(SecItemUpdate(request as CFDictionary, values as CFDictionary))
    } else {
      try check(status)
    }
  }

  func remove(_ key: String, synced: Bool) throws {
    let status = SecItemDelete(try query(key, synced: synced) as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }

  private func check(_ status: OSStatus) throws {
    switch status {
    case errSecSuccess: return
    case errSecMissingEntitlement: throw MailError("当前应用签名没有钥匙串权限。")
    case errSecInteractionNotAllowed: throw MailError("请解锁设备后重试访问钥匙串。")
    case errSecNotAvailable: throw MailError("钥匙串暂不可用，请检查系统设置。")
    default: throw MailError("钥匙串操作失败（\(status)）。")
    }
  }
}
