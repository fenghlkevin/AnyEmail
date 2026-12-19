import SwiftUI

struct MailAccount: Identifiable, Equatable, Codable {
  var id = UUID()
  var name = ""
  var email = ""
  var pop = ""
  var smtp = ""
  var demo = false
  var tone = 0
  var popPort: Int?
  var smtpPort: Int?
  var icon: String?
  // Missing in existing POP3 profiles. Keep their serialized host and port fields.
  var imap: Bool?
  var incomingPort: Int { popPort ?? (imap == true ? 993 : 995) }
  static let icons = ["envelope", "briefcase", "person", "newspaper", "graduationcap", "cart"]

  var server: Account {
    Account(email: email, pop: pop, smtp: smtp, popPort: incomingPort, smtpPort: smtpPort ?? 465, imap: imap)
  }
  var popSource: String {
    if imap == true { return "imap://" + pop + ":" + String(incomingPort) }
    return incomingPort == 995 ? pop : pop + ":" + String(incomingPort)
  }
  var label: String {
    name.hasSuffix("邮箱") || name.contains("@") ? name : name + "邮箱"
  }
  var symbol: String {
    guard demo else { return icon ?? "envelope" }
    return ["briefcase", "person", "newspaper"][tone % 3]
  }
  var color: Color {
    [Color.blue, .teal, .purple, .orange, .pink, .indigo][tone % 6]
  }
}

struct MailTag: RawRepresentable, Codable, Hashable {
  let rawValue: String
  static let work = MailTag(rawValue: "工作")
  static let life = MailTag(rawValue: "生活")
  static let travel = MailTag(rawValue: "旅行")
  static let builtIn = [work, life, travel]
  var validCustom: Bool {
    !rawValue.isEmpty && rawValue.count <= 24 && !Self.builtIn.contains(self)
      && rawValue == rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
      && !rawValue.contains(where: { $0.isNewline })
  }
  var color: Color {
    switch self {
    case .work: return .blue
    case .life: return .teal
    case .travel: return .orange
    default:
      return [.purple, .pink, .indigo, .mint][rawValue.utf8.reduce(0) { ($0 + Int($1)) % 4 }]
    }
  }
}

enum MailFolder: String, Codable, CaseIterable {
  case inbox = "收件箱"
  case starred = "星标邮件"
  case drafts = "草稿箱"
  case sent = "已发送"
  case archive = "已归档"
  case trash = "已删除"
  var icon: String {
    switch self {
    case .inbox: return "tray"
    case .starred: return "star"
    case .drafts: return "doc.text"
    case .sent: return "paperplane"
    case .archive: return "archivebox"
    case .trash: return "trash"
    }
  }
}

enum MessageFilter: String, CaseIterable {
  case all = "全部邮件"
  case unread = "仅看未读"
  case starred = "仅看星标"
  case attachments = "有附件"
  var symbol: String {
    switch self {
    case .all: return "tray"
    case .unread: return "envelope.badge"
    case .starred: return "star"
    case .attachments: return "paperclip"
    }
  }
}

struct IMAPFolder: Codable, Hashable {
  var name: String
  var role: MailFolder?
  var allMail = false
  static let inbox = IMAPFolder(name: "INBOX", role: .inbox)

  var title: String {
    if let role { return role.rawValue }
    // Modified UTF-7 mailbox names are decoded only for display.
    var text = "", rest = name[...]
    while let start = rest.firstIndex(of: "&"), let end = rest[start...].firstIndex(of: "-") {
      text += rest[..<start]
      var encoded = rest[rest.index(after: start)..<end].replacingOccurrences(of: ",", with: "/")
      while encoded.count % 4 != 0 { encoded += "=" }
      if encoded.isEmpty { text += "&" }
      else if let data = Data(base64Encoded: encoded), let value = String(data: data, encoding: .utf16BigEndian) {
        text += value
      } else { text += rest[start...end] }
      rest = rest[rest.index(after: end)...]
    }
    return text + rest
  }
}

struct IMAPState: Codable, Equatable {
  var folder: IMAPFolder
  var validity: UInt32
  var uid: UInt32
  var unread: Bool
  var starred: Bool
  var key: String { "\(validity):\(uid)" }
}

struct Mail: Identifiable, Equatable, Codable {
  var id = UUID()
  var accountID: UUID
  var folder: MailFolder = .inbox
  var contact: String
  var address: String
  var subject: String
  var body: String
  var date = Date()
  var uid: String?
  var popHost: String?
  var unread = false
  var starred = false
  var tag: MailTag?
  var attachment = false
  var avatar: String?
  var postcard = false
  var originalFolder: MailFolder?
  var fromHeader: String?
  var html: String?
  var checkedHTML: Bool?
  var internetID: String?
  var replyParent: String?
  var recipients: [String]?
  var copies: [String]?
  var replyAddresses: [String]?
  var draftRevision: UUID?
  var draftCopyOnly: Bool?
  var remote: IMAPState?
  var customFolder: String?
  var previousCustom: String?
  var needsUpload: Bool {
    guard let remote else { return false }
    return unread != remote.unread || starred != remote.starred ||
      folder != (remote.folder.role ?? .inbox) || customFolder != (remote.folder.role == nil ? remote.folder.name : nil)
  }
  mutating func adopt(_ state: IMAPState) {
    remote = state
    uid = state.key
    folder = state.folder.role ?? .inbox
    customFolder = state.folder.role == nil ? state.folder.name : nil
    unread = state.unread
    starred = state.starred
  }
  var outgoing: Bool {
    let source = originalFolder ?? folder
    return source == .sent || source == .drafts
  }
  var title: String { subject.isEmpty ? "无主题" : subject }
  var preview: String {
    let text = String(body.prefix(180)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return text.isEmpty ? "空白邮件" : text
  }
  var displayContact: String {
    let value = contact.isEmpty ? (address.isEmpty ? "未填写收件人" : address) : contact
    return outgoing ? "致 " + value : value
  }

  static func received(_ message: Message, accountID: UUID, popHost: String) -> Mail {
    let name =
      message.sender.components(separatedBy: "<").first?
      .trimmingCharacters(
        in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\""))) ?? ""
    return Mail(
      accountID: accountID, contact: name.isEmpty ? message.sender : name,
      address: message.address, subject: message.subject, body: message.body,
      date: message.timestamp ?? Date(), uid: message.uid, popHost: popHost, unread: message.unread, starred: message.starred,
      attachment: message.hasAttachment, fromHeader: message.sender, html: message.html, checkedHTML: true, internetID: message.internetID, replyParent: message.replyParent,
      recipients: message.recipients, copies: message.copies, replyAddresses: message.replyAddresses)
  }
}

struct Mailbox: Hashable {
  var accountID: UUID?
  var folder: MailFolder = .inbox
  var tag: MailTag?
  var custom: IMAPFolder?
  var title: String {
    if let custom { return custom.title }
    if let tag { return tag.rawValue }
    return folder == .inbox && accountID == nil ? "全部收件箱" : folder.rawValue
  }

  func includes(_ item: Mail) -> Bool {
    guard accountID == nil || accountID == item.accountID else { return false }
    if let tag { return item.folder != .trash && item.tag == tag }
    if folder == .starred { return item.folder != .trash && item.starred }
    return item.customFolder == custom?.name && item.folder == folder
  }
}

struct MailSignature: Identifiable, Codable {
  var id = UUID()
  var name = ""
  var text = ""
  var accounts: Set<UUID> = []
}

struct Draft: Identifiable {
  var id = UUID()
  var accountID: UUID
  var to = ""
  var cc = ""
  var replyingToAll = false
  var subject = ""
  var body = ""
  var title = "写邮件"
  var originalAccountID: UUID?
  var isEditing = false
  var replyParent: String?

  func signed(with signature: MailSignature?) -> Draft {
    guard let signature else { return self }
    var copy = self
    let end = body.range(of: "\n\n—— 转发邮件 ——\n")?.lowerBound ?? body.range(of: "\n\n—— 原邮件 ——\n")?.lowerBound ?? body.endIndex
    copy.body = String(body[..<end]) + (end == body.startIndex ? "" : "\n\n")
      + signature.text + String(body[end...])
    return copy
  }

  static func editing(_ item: Mail) -> Draft {
    Draft(
      id: item.draftCopyOnly == true ? UUID() : item.id, accountID: item.accountID, to: item.address, cc: item.copies?.joined(separator: ", ") ?? "", subject: item.subject,
      body: item.body, title: item.draftCopyOnly == true ? "编辑纯文本副本" : "编辑草稿", originalAccountID: item.accountID, isEditing: item.draftCopyOnly != true, replyParent: item.replyParent)
  }

  static func response(to item: Mail, forward: Bool, all: Bool = false, own: [String] = []) -> Draft {
    let name = forward ? "转发" : (all ? "回复全部" : "回复")
    let prefix = forward ? "转发：" : "Re: "
    let prefixed = forward ? item.title.hasPrefix(prefix)
      : item.title.lowercased().hasPrefix("re:") || item.title.hasPrefix("回复：")
    let title = prefixed ? item.title : prefix + item.title
    let text =
      forward
      ? "\n\n—— 转发邮件 ——\n\(item.contact) <\(item.address)>\n\(item.title)\n\n\(item.body)"
      : "\n\n—— 原邮件 ——\n\(item.date.formatted())  \(item.fromHeader ?? item.contact)\n\(item.title)\n\n> "
        + item.body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\n> ")
    var primary = [item.address], copied = [String]()
    if all {
      var seen = Set(own.map { $0.lowercased() })
      func include(_ value: String) -> Bool { validAddress(value) && seen.insert(value.lowercased()).inserted }
      let replies = item.replyAddresses ?? []
      primary = ((item.outgoing ? [] : (replies.isEmpty ? [item.address] : replies))
        + (item.recipients ?? (item.outgoing ? [item.address] : []))).filter(include)
      copied = (item.copies ?? []).filter(include)
      if primary.isEmpty && !copied.isEmpty { primary.append(copied.removeFirst()) }
    }
    return Draft(
      accountID: item.accountID, to: forward ? "" : primary.joined(separator: ", "), cc: copied.joined(separator: ", "), replyingToAll: all, subject: title,
      body: text, title: name, originalAccountID: item.accountID, replyParent: forward ? nil : item.internetID)
  }
}

// A nil account always means the union of the currently visible accounts.
struct DraftCleanup: Codable, Equatable {
  let source: String
  let state: IMAPState
}

struct MailLibrary: Codable {
  var accounts: [MailAccount] = []
  var primary: UUID?
  var messages: [Mail] = []
  var signatures: [MailSignature]?
  var folders: [UUID: [IMAPFolder]]?
  var sentDrafts: [UUID: [DraftCleanup]]?

  func list(_ box: Mailbox, filter: MessageFilter = .all, query: String = "") -> [Mail] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return messages.filter { item in
      guard box.includes(item) else { return false }
      switch filter {
      case .unread where !item.unread: return false
      case .starred where !item.starred: return false
      case .attachments where !item.attachment: return false
      default: break
      }
      guard !term.isEmpty else { return true }
      let owner = accounts.first { $0.id == item.accountID }
      return [
        item.contact, item.address, item.subject, owner?.name ?? "", owner?.email ?? "", item.body,
      ]
      .contains { $0.localizedCaseInsensitiveContains(term) }
    }
  }

  func count(_ box: Mailbox) -> Int {
    guard box.tag == nil, box.folder == .inbox || box.folder == .drafts else { return 0 }
    return messages.lazy.filter { box.includes($0) && (box.folder == .drafts || $0.unread) }.count
  }

  func knownUIDs(for account: MailAccount) -> Set<String> {
    Set(
      messages.lazy.filter { $0.accountID == account.id && $0.popHost == account.popSource }
        .compactMap(
          \.uid))
  }

  mutating func merge(_ incoming: [Message], for id: UUID) -> Int {
    guard let account = accounts.first(where: { $0.id == id }), !incoming.isEmpty else { return 0 }
    var known = knownUIDs(for: account)
    let additions = incoming.filter { known.insert($0.uid).inserted }.map {
      Mail.received($0, accountID: id, popHost: account.popSource)
    }
    guard !additions.isEmpty else { return 0 }
    messages.insert(contentsOf: additions, at: 0)
    messages.sort { $0.date > $1.date }
    return additions.count
  }

  mutating func put(_ draft: Draft, in folder: MailFolder) {
    let contact = messages.first {
      $0.accountID == draft.accountID && !$0.outgoing && $0.address == draft.to
    }
    let group = Recipients(draft.to, cc: draft.cc, allowEmpty: true)
    var item = Mail(
      id: draft.id, accountID: draft.accountID, folder: folder, contact: contact?.contact ?? "",
      address: draft.to, subject: draft.subject, body: draft.body, avatar: contact?.avatar, replyParent: draft.replyParent,
      recipients: group?.to,
      copies: group?.cc ?? [draft.cc])
    if folder == .drafts, let a = accounts.first(where: { $0.id == draft.accountID }), a.imap == true {
      if let previous = messages.first(where: { $0.id == draft.id }), previous.accountID == a.id,
        previous.popHost == a.popSource, previous.remote?.folder.role == .drafts {
        item.remote = previous.remote
        item.uid = previous.uid
        item.starred = previous.starred
        item.tag = previous.tag
      }
      item.popHost = a.popSource
      item.draftRevision = UUID()
    }
    messages.removeAll { $0.id == item.id }
    messages.insert(item, at: 0)
  }
}

extension MailLibrary {
  // Merge in-flight edits per field, retaining the server snapshot for the next upload.
  mutating func reconcile(_ result: IMAPResult, account: MailAccount, snapshot: [Mail]) -> Int {
    let belongs: (Mail) -> Bool = { $0.accountID == account.id && $0.popHost == account.popSource }
    let before = Dictionary(uniqueKeysWithValues: snapshot.filter(belongs).map { ($0.id, $0) })
    let current = Dictionary(uniqueKeysWithValues: messages.filter(belongs).map { ($0.id, $0) })
    var additions = 0
    let sent = Set(result.messages.filter { $0.folder == .sent }.compactMap(\.internetID))
    let changedDrafts = current.values.filter { mail in
      mail.draftRevision != nil && mail.draftRevision != before[mail.id]?.draftRevision
    }
    let changedIDs = Set(changedDrafts.map(\.id))
    let present = Set(messages.map(\.id))
    messages.removeAll { mail in
      (belongs(mail) && !changedIDs.contains(mail.id)) || (mail.accountID == account.id && mail.folder == .sent &&
        mail.popHost == nil && mail.internetID.map(sent.contains) == true)
    }
    // Some servers do not send COPYUID. Reuse a displaced message only when its
    // Message-ID and requested destination both match the new server record.
    let retained = Set(result.messages.map(\.id))
    var displaced = before.values.filter { !retained.contains($0.id) && $0.internetID != nil }
    for var mail in result.messages {
      if changedIDs.contains(mail.id) {
        if let i = messages.firstIndex(where: { $0.id == mail.id }), mail.remote?.folder.role == .drafts {
          messages[i].remote = mail.remote
          messages[i].uid = mail.uid
        }
        continue
      }
      if before[mail.id] != nil && current[mail.id] == nil && present.contains(mail.id) { continue }
      if before[mail.id] == nil, let key = mail.internetID,
        let index = displaced.firstIndex(where: { $0.internetID == key && $0.folder == mail.folder &&
          $0.customFolder == mail.customFolder }) {
        let original = displaced.remove(at: index)
        mail.id = original.id
        mail.originalFolder = original.originalFolder
        mail.previousCustom = original.previousCustom
      }
      if let old = before[mail.id], let now = current[mail.id] {
        if now.unread != old.unread { mail.unread = now.unread }
        if now.starred != old.starred { mail.starred = now.starred }
        if now.folder != old.folder || now.customFolder != old.customFolder {
          mail.folder = now.folder
          mail.customFolder = now.customFolder
          mail.originalFolder = now.originalFolder
          mail.previousCustom = now.previousCustom
        }
        if now.checkedHTML == true && old.checkedHTML != true {
          mail.html = now.html
          mail.checkedHTML = true
        }
        if mail.recipients == nil && now.recipients != nil {
          mail.recipients = now.recipients
          mail.copies = now.copies
          mail.replyAddresses = now.replyAddresses
        }
        mail.tag = now.tag
      } else if mail.folder == .inbox && mail.customFolder == nil { additions += 1 }
      messages.append(mail)
    }
    if folders == nil { folders = [:] }
    folders?[account.id] = result.folders
    messages.sort { $0.date > $1.date }
    return additions
  }
}

extension IMAPFolder {
  static func encode(_ text: String) -> String {
    var result = "", run = ""
    func flush() {
      guard !run.isEmpty else { return }
      let data = run.data(using: .utf16BigEndian) ?? Data()
      result += "&" + data.base64EncodedString().replacingOccurrences(of: "/", with: ",")
        .replacingOccurrences(of: "=", with: "") + "-"
      run = ""
    }
    for scalar in text.unicodeScalars {
      if (32...126).contains(scalar.value) {
        flush()
        result += scalar == "&" ? "&-" : String(scalar)
      } else { run.unicodeScalars.append(scalar) }
    }
    flush()
    return result
  }
}

// Presets only fill the editor. The saved account always uses its explicit hosts and ports.
enum MailProvider: String, CaseIterable {
  case automatic = "自动识别"
  case gmail = "Gmail"
  case netease163 = "网易 163"
  case netease126 = "网易 126"
  case aliyun = "阿里云个人邮箱"
  case aliBusiness = "阿里云企业邮箱"
  case qq = "QQ 邮箱"
  case tencentBusiness = "腾讯企业邮箱"
  case yahoo = "Yahoo Mail"
  case custom = "其他（手动配置）"

  var domain: String? {
    switch self {
    case .gmail: "gmail.com"
    case .netease163: "163.com"
    case .netease126: "126.com"
    case .aliyun: "aliyun.com"
    case .qq: "qq.com"
    case .yahoo: "yahoo.com"
    case .automatic, .custom, .aliBusiness, .tencentBusiness: nil
    }
  }

  static func detect(_ email: String) -> Self? {
    let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let parts = address.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty else { return nil }
    switch parts[1] {
    case "googlemail.com": return .gmail
    case "foxmail.com": return .qq
    default: return allCases.first { $0.domain == String(parts[1]) }
    }
  }

  var suffix: String? {
    switch self {
    case .aliBusiness: "qiye.aliyun.com"
    case .tencentBusiness: "exmail.qq.com"
    case .yahoo: "mail.yahoo.com"
    default: domain
    }
  }

  func incoming(imap: Bool) -> String? {
    guard let suffix else { return nil }
    let prefix = imap ? "imap" : (self == .aliyun ? "pop3" : "pop")
    return prefix + "." + suffix
  }

  var smtp: String? { suffix.map { "smtp." + $0 } }

  static func matching(_ account: MailAccount) -> Self {
    allCases.first {
      $0.incoming(imap: account.imap == true) == account.pop && $0.smtp == account.smtp
    } ?? .custom
  }

  var hint: String {
    switch self {
    case .automatic: "输入完整邮箱地址后自动填写服务器。自定义域名请手动选择服务商。"
    case .gmail: "请使用 Google 应用专用密码。选择 POP3 时还需在 Gmail 网页设置中开启 POP 下载。"
    case .netease163, .netease126: "在网易邮箱网页版开启对应收发协议，生成客户端授权码。"
    case .qq: "在 QQ 邮箱网页版开启对应收发服务，使用生成的授权码。"
    case .aliBusiness, .tencentBusiness: "请填写完整的企业邮箱地址，并确认管理员已允许第三方客户端收发邮件。"
    case .aliyun: "请确认已开启对应的收发协议，并使用阿里邮箱的客户端密码。"
    case .yahoo: "请使用 Yahoo 账号生成的应用专用密码。"
    case .custom: "请填写服务商提供的收发主机和隐式 TLS 端口。"
    }
  }
}
