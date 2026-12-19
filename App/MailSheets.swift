import SwiftUI

struct MailSheet<Content: View>: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  var height: CGFloat
  var onClose: (() -> Void)?
  var back: (() -> Void)?
  @ViewBuilder var content: Content

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        if let back {
          Button(action: back) {
            Label("返回", systemImage: "chevron.left").frame(minHeight: 44)
          }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
          Divider().frame(height: 18)
        }
        Text(title).font(.title3.weight(.semibold))
        Spacer()
        Button {
          if let onClose { onClose() } else { dismiss() }
        } label: {
          Image(systemName: "xmark")
            .font(.body.weight(.medium)).foregroundStyle(.secondary)
            .frame(width: 36, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭")
        .keyboardShortcut(back == nil ? .cancelAction : KeyboardShortcut("w", modifiers: .command))
      }
      .padding(.vertical, 5)
      Divider()
      content
    }
    .padding(.horizontal, 20)
    #if os(macOS)
      .frame(width: 548, height: height, alignment: .top)
    #endif
  }
}

private struct MailField<Content: View>: View {
  let title: String
  var width: CGFloat = 70
  @ViewBuilder var content: Content

  var body: some View {
    HStack(spacing: 10) {
      Text(title).foregroundStyle(.secondary).frame(width: width, alignment: .leading)
      content
    }
    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    .textFieldStyle(.plain)
    Divider()
  }
}

private struct AccountSymbol: View {
  let account: MailAccount
  var body: some View {
    Image(systemName: account.symbol)
      .font(.system(size: 16, weight: .medium))
      .foregroundStyle(account.color)
      .frame(width: 35, height: 35)
      .background(account.color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
  }
}

private struct AuthorizationField: View {
  @Binding var password: String
  var optional = false
  var body: some View {
    SecureField(optional ? "留空保留已有授权码" : "授权码或密码", text: $password)
      .textContentType(.password)
      .privacySensitive()
      .accessibilityLabel("邮箱授权码")
  }
}

extension View {
  fileprivate func mailInput() -> some View {
    self.autocorrectionDisabled()
      #if os(iOS)
        .textInputAutocapitalization(.never)
      #endif
  }

  func mailNote() -> some View {
    self.font(.callout).foregroundStyle(.secondary).lineSpacing(3)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }
}

private enum SettingsTab: String, CaseIterable {
  case accounts = "账号", sync = "同步", signatures = "签名", tags = "标签", display = "显示"
}

struct PreferencesView: View {
  @ObservedObject var store: MailStore
  @State private var tab = SettingsTab.accounts
  @State private var editor: Editor?

  private enum Editor {
    case account(MailAccount?)
    case signature(MailSignature)
  }

  var body: some View {
    switch editor {
    case .account(let account):
      EditAccountView(store: store, account: account, back: { editor = nil })
    case .signature(let item):
      SignatureEditor(store: store, item: item, back: { editor = nil })
    case nil:
      MailSheet(title: "邮箱设置", height: 572) {
        Picker("设置分类", selection: $tab) {
          ForEach(SettingsTab.allCases, id: \.self) { section in
            Text(section.rawValue).tag(section)
          }
        }.pickerStyle(.segmented).labelsHidden().padding(.vertical, 12)
        Group {
          switch tab {
          case .accounts: ManageAccountsView(store: store) { editor = .account($0) }
          case .sync: CloudSettingsView(store: store)
          case .signatures: SignatureSettingsView(store: store) { editor = .signature($0) }
          case .tags: TagSettingsView(store: store)
          case .display: display
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
  }

  private var display: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Toggle("显示发件人头像", isOn: $store.showAvatars).frame(minHeight: 48)
        Divider()
        Toggle("紧凑邮件列表", isOn: $store.compact).frame(minHeight: 48)
        Divider()
        Toggle("放大正文字号", isOn: $store.largeText).frame(minHeight: 48)
      }.toggleStyle(.switch)
    }
  }
}

struct ManageAccountsView: View {
  @ObservedObject var store: MailStore
  var edit: (MailAccount?) -> Void
  @State private var ordering = false

  private var busy: Bool { store.isSyncing || store.sending || store.cloudBusy }
  private var canOrder: Bool { !store.showExamples && store.accounts.count > 1 }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if let issue = store.keychainIssue { Text(issue).mailNote().foregroundStyle(.orange) }
          if store.accounts.isEmpty {
            ContentUnavailableView("尚未添加邮箱", systemImage: "envelope")
          }
          ForEach(store.accounts) { account in
            row(account).disabled(busy)
          }
          Divider()
          Toggle(
            "使用示例邮箱",
            isOn: Binding(
              get: { store.showExamples }, set: { store.setExamples($0) }
            )
          ).toggleStyle(.switch).disabled(busy)
          Text(
            store.showExamples
              ? "示例邮件仅用于体验。添加真实邮箱后会切换到真实账号列表。"
              : "示例邮箱和真实邮箱分开显示，切换时保留本机邮件。"
          ).mailNote()
          RecoveredDraftsView(store: store)
        }.padding(.bottom, 15)
      }
      Divider()
      HStack {
        if store.isSyncing {
          ProgressView().controlSize(.small)
          Text("正在收信…").font(.callout).foregroundStyle(.secondary)
        } else if canOrder {
          Button(ordering ? "完成排序" : "调整排序") { ordering.toggle() }
            .buttonStyle(.borderless)
        }
        Spacer()
        Button {
          edit(nil)
        } label: {
          Label("添加邮箱", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent).controlSize(.large).disabled(store.sending || store.cloudBusy)
      }.padding(.vertical, 14)
    }
    .onChange(of: canOrder) { _, value in if !value { ordering = false } }
  }

  private func status(_ account: MailAccount) -> String {
    let shared = store.isShared(account.id)
    let hasSecret = store.hasSecret(account.id)
    if !store.cloudAvailable || !store.cloudEnabled || !store.wantsSync(account.id) {
      let state = shared ? "同步已暂停" : "仅本机"
      return hasSecret ? state : state + " · 需授权码"
    }
    if !hasSecret { return shared ? "等待 iCloud 钥匙串" : "需授权码" }
    return shared ? "iCloud" : "待同步"
  }

  private func row(_ account: MailAccount) -> some View {
    HStack(spacing: 6) {
      Button {
        edit(account)
      } label: {
        HStack(spacing: 12) {
          AccountSymbol(account: account)
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
              Text(account.label).fontWeight(.medium).lineLimit(1)
              if account.id == store.defaultID {
                Text("默认发件").font(.caption2.weight(.medium))
                  .padding(.horizontal, 5).padding(.vertical, 2)
                  .foregroundStyle(Color.accentColor)
                  .background(
                    Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 4)
                  )
                  .fixedSize()
              }
            }
            Text(account.email).font(.callout).foregroundStyle(.secondary).lineLimit(1)
              .truncationMode(.middle)
            if !account.demo {
              Label(
                status(account),
                systemImage: store.hasSecret(account.id) ? "checkmark.circle" : "lock"
              )
              .font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 0)
          if !ordering {
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(minHeight: 48).contentShape(Rectangle())
      }
      .buttonStyle(.plain).disabled(ordering)
      if ordering {
        HStack(spacing: 0) {
          moveButton("上移", symbol: "arrow.up", account: account, by: -1)
            .disabled(account.id == store.accounts.first?.id)
          moveButton("下移", symbol: "arrow.down", account: account, by: 1)
            .disabled(account.id == store.accounts.last?.id)
        }
      }
    }
  }

  private func moveButton(_ title: String, symbol: String, account: MailAccount, by offset: Int)
    -> some View
  {
    Button {
      store.moveAccount(account.id, by: offset)
    } label: {
      Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(.borderless).help(title).accessibilityLabel(title + account.label)
  }
}

struct EditAccountView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var store: MailStore
  private let original: MailAccount?
  private let back: (() -> Void)?
  @State private var showServers = false
  @State private var account: MailAccount
  @State private var provider: MailProvider
  @State private var popPort: String
  @State private var smtpPort: String
  @State private var password = ""
  @State private var sync: Bool
  @State private var signatureID: UUID?
  @State private var makeDefault: Bool
  @State private var confirmRemoval = false
  @State private var error = ""

  init(store: MailStore, account: MailAccount?, back: (() -> Void)? = nil) {
    self.back = back
    self.store = store
    original = account
    let nextTone = store.showExamples ? 0 : store.accounts.count % 6
    _account = State(initialValue: account ?? MailAccount(tone: nextTone, imap: true))
    _provider = State(initialValue: account.map(MailProvider.matching) ?? .automatic)
    _popPort = State(initialValue: String(account?.incomingPort ?? 993))
    _smtpPort = State(initialValue: String(account?.smtpPort ?? 465))
    _sync = State(initialValue: account.map { store.wantsSync($0.id) } ?? true)
    _signatureID = State(initialValue: account.flatMap { store.signature(for: $0.id)?.id })
    _makeDefault = State(initialValue: account?.id == store.defaultID)
  }

  private var canReusePassword: Bool {
    guard let original, store.hasSecret(account.id) else { return false }
    return original.pop == account.pop && original.smtp == account.smtp
      && original.imap == account.imap && original.incomingPort == Int(popPort) && (original.smtpPort ?? 465) == Int(smtpPort)
  }

  private var syncNote: String {
    if !sync {
      return store.isShared(account.id)
        ? "暂停本机同步。iCloud 中已有的配置和其他设备上的账号会保留。"
        : "此邮箱仅在本机使用。"
    }
    if !store.cloudAvailable { return "此版本未配置 iCloud 签名，邮箱仅在本机使用。" }
    if !store.cloudEnabled { return "当前仅在本机使用。开启「iCloud 同步」后，此邮箱将参与同步。" }
    if original != nil && !store.hasSecret(account.id) && store.isShared(account.id) {
      return "正在等待 iCloud 钥匙串。你也可以在上方重新输入授权码。"
    }
    return "邮箱配置会同步到你的其他设备，授权码通过 iCloud 钥匙串同步。"
  }

  private var outdated: Bool {
    original != nil && store.account(account.id) != original
  }

  private func finish() {
    if let back { back() } else { dismiss() }
  }

  var body: some View {
    MailSheet(title: original == nil ? "添加邮箱" : "账号设置", height: 572, back: back) {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if !account.demo {
            MailField(title: "服务商") {
              Picker("邮箱服务商", selection: Binding(
                get: { provider },
                set: { choice in
                  guard choice != provider else { return }
                  provider = choice
                  applyProvider(choice == .automatic ? MailProvider.detect(account.email) : choice)
                }
              )) {
                ForEach(MailProvider.allCases, id: \.self) { option in
                  if original == nil || option != .automatic {
                    Text(option.rawValue).tag(option)
                  }
                }
              }
              .pickerStyle(.menu).labelsHidden().accessibilityLabel("邮箱服务商")
              .accessibilityIdentifier("mail-provider")
              if provider == .automatic, let match = MailProvider.detect(account.email) {
                Text(match.rawValue).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          MailField(title: "邮箱地址") {
            if original == nil {
              TextField("name@" + (provider.domain ?? "example.com"), text: $account.email)
                .onChange(of: account.email) { old, new in
                  if provider == .automatic && MailProvider.detect(old) != MailProvider.detect(new) {
                    applyProvider(MailProvider.detect(new))
                  }
                }
                .accessibilityLabel("邮箱地址")
                #if os(iOS)
                  .keyboardType(.emailAddress)
                #endif
            } else {
              Text(account.email).textSelection(.enabled)
            }
          }
          if !account.demo { servers }
          MailField(title: "邮箱名称") {
            TextField(original == nil ? "可选，默认使用邮箱地址" : "例如工作、个人", text: $account.name).accessibilityLabel("邮箱名称")
          }
          if original != nil && !store.signatures.isEmpty {
            SignaturePicker(items: store.signatures, selection: $signatureID).frame(minHeight: 46)
            Divider()
          }
          if !account.demo {
            DisclosureGroup("外观与同步") {
              appearance
              if store.cloudAvailable {
                Toggle("允许同步此邮箱", isOn: store.cloudAvailable ? $sync : .constant(false))
                  .frame(minHeight: 46)
                  .disabled(!store.cloudAvailable)
                  .accessibilityIdentifier("account-sync")
                Text(syncNote).mailNote().padding(.bottom, 12)
                Divider()
              } else {
                Text(syncNote).mailNote().padding(.vertical, 8)
              }
            }.padding(.vertical, 12)
            Divider()
          }
          Toggle("默认发件账号", isOn: $makeDefault)
            .disabled(store.defaultID == nil || store.defaultID == account.id)
            .frame(minHeight: 46)
          Text("从全部账号写信时使用默认账号。回复时优先使用收到原信的账号。")
            .mailNote().padding(.bottom, 13)
          if account.demo {
            Text("这是示例邮箱，收发操作均为模拟。").mailNote()
          }
        }
        .toggleStyle(.switch)
        .mailInput()
        .padding(.vertical, 8)
      }
      .onChange(of: account.server) { _, _ in password = "" }
      .onChange(of: popPort) { _, _ in password = "" }
      .onChange(of: smtpPort) { _, _ in password = "" }
      if outdated || !error.isEmpty {
        Text(outdated ? "此账号已发生变化，请关闭后重新打开。" : error)
          .foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 6)
      }
      Divider()
      HStack {
        if original != nil && !account.demo { removeButton }
        Spacer()
        Button(original == nil ? "添加并收信" : "保存设置", action: save)
          .buttonStyle(.borderedProminent).controlSize(.large)
      }
      .disabled(outdated || (original != nil && store.isSyncing) || store.sending || store.cloudBusy)
      .padding(.vertical, 14)
    }
  }

  private var appearance: some View {
    MailField(title: "外观") {
      Menu {
        let names = ["邮件", "工作", "个人", "订阅", "学校", "购物"]
        ForEach(MailAccount.icons.indices, id: \.self) { index in
          let icon = MailAccount.icons[index]
          Button {
            account.icon = icon
          } label: {
            Label(names[index], systemImage: icon)
          }
        }
      } label: {
        HStack(spacing: 5) {
          AccountSymbol(account: account)
          Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
        }.frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("邮箱图标")
      Spacer(minLength: 0)
      Menu {
        let colors = ["蓝色", "青色", "紫色", "橙色", "粉色", "靛蓝"]
        ForEach(colors.indices, id: \.self) { tone in
          Button {
            account.tone = tone
          } label: {
            if account.tone == tone {
              Label(colors[tone], systemImage: "checkmark")
            } else {
              Text(colors[tone])
            }
          }
        }
      } label: {
        HStack(spacing: 5) {
          Circle().fill(account.color).frame(width: 14, height: 14)
          Text("颜色")
          Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
        }.frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("邮箱颜色")
    }
  }

  private var resolved: MailProvider {
    provider == .automatic ? (MailProvider.detect(account.email) ?? .automatic) : provider
  }

  private func applyProvider(_ choice: MailProvider?) {
    account.pop = choice?.incoming(imap: account.imap == true) ?? ""
    account.smtp = choice?.smtp ?? ""
    popPort = account.imap == true ? "993" : "995"
    smtpPort = "465"
    password = ""
    showServers = false
  }

  private func manual(_ field: Binding<String>) -> Binding<String> {
    Binding(get: { field.wrappedValue }, set: { value in
      guard value != field.wrappedValue else { return }
      provider = .custom
      field.wrappedValue = value
    })
  }

  @ViewBuilder private var servers: some View {
    MailField(title: "收信协议") {
      Picker("收信协议", selection: Binding(
        get: { account.imap == true },
        set: { useIMAP in
          guard useIMAP != (account.imap == true) else { return }
          account.imap = useIMAP ? true : nil
          popPort = useIMAP ? "993" : "995"
          if let host = resolved.incoming(imap: useIMAP) { account.pop = host }
        })) {
          Text("IMAP").tag(true)
          Text("POP3").tag(false)
        }.pickerStyle(.segmented).labelsHidden()
    }
    MailField(title: "授权码") {
      AuthorizationField(password: $password, optional: canReusePassword)
    }
    Text(resolved.hint).mailNote().padding(.vertical, 8)
    if resolved == .custom || (resolved == .automatic && validAddress(account.email)) {
      serverFields
    } else {
      DisclosureGroup(isExpanded: $showServers) {
        serverFields
      } label: {
        HStack {
          Text("服务器")
          Spacer()
          Text(account.pop.isEmpty ? "自动配置" : account.pop + " · " + popPort)
            .font(.caption).foregroundStyle(.secondary)
        }
      }.padding(.vertical, 10).accessibilityIdentifier("server-details")
    }
    Divider()
  }

  @ViewBuilder private var serverFields: some View {
    serverRow(account.imap == true ? "IMAP" : "POP3", host: manual($account.pop), port: manual($popPort),
              example: account.imap == true ? "imap.example.com" : "pop.example.com")
    serverRow("SMTP", host: manual($account.smtp), port: manual($smtpPort), example: "smtp.example.com")
    Text("收发均使用隐式 TLS 和同一个授权码。更改服务器后请重新输入授权码。").mailNote().padding(.vertical, 8)
  }

  private func serverRow(
    _ title: String, host: Binding<String>, port: Binding<String>, example: String
  ) -> some View {
    MailField(title: title) {
      TextField(example, text: host).accessibilityLabel(title + " 主机")
        #if os(iOS)
          .keyboardType(.URL)
        #endif
      Divider().frame(height: 20)
      TextField("端口", text: port)
        .accessibilityLabel(title + " 端口")
        .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 58)
        #if os(iOS)
          .keyboardType(.numberPad)
        #endif
    }
  }

  private var removeButton: some View {
    Button("移除账号", role: .destructive) { confirmRemoval = true }
      .buttonStyle(.borderless)
      .confirmationDialog(
        "移除 \(account.email)？", isPresented: $confirmRemoval, titleVisibility: .visible
      ) {
        Button("仅从本机移除", role: .destructive) {
          remove(everywhere: false)
        }
        if store.isShared(account.id) && store.cloudAvailable && store.cloudEnabled {
          Button("从所有设备移除", role: .destructive) {
            remove(everywhere: true)
          }
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("所选设备上的邮箱配置和邮件缓存会被移除。草稿保留在各自设备上，服务器上的邮件会保留。")
      }
  }

  private func remove(everywhere: Bool) {
    guard !outdated else { return }
    store.removeAccount(account.id, everywhere: everywhere)
    if store.account(account.id) == nil { finish() } else { error = "当前无法移除账号，请稍后重试。" }
  }

  private func save() {
    guard !outdated else { return }
    var value = account
    if original == nil && value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      value.name = value.email.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if !account.demo {
      guard let pop = UInt16(popPort), pop > 0, let smtp = UInt16(smtpPort), smtp > 0,
        (popPort + smtpPort).utf8.allSatisfy({ (48...57).contains($0) })
      else {
        error = "收发端口请填写 1 到 65535 之间的数字。"
        return
      }
      value.popPort = Int(pop)
      value.smtpPort = Int(smtp)
    }
    do {
      try store.saveAccount(value, password: password, makeDefault: makeDefault, sync: sync)
      if original != nil { store.assignSignature(signatureID, to: value.id) }
      password = ""
      finish()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

struct ComposerView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var store: MailStore
  private let original: Draft
  @State private var draft: Draft
  @State private var password = ""
  @State private var sending = false
  @State private var error = ""
  @State private var askToSave = false
  private enum Focus { case to, subject, body, password }
  @FocusState private var focus: Focus?

  init(store: MailStore, draft: Draft) {
    self.store = store
    original = draft
    _draft = State(initialValue: draft)
  }

  private var sender: MailAccount? {
    store.account(draft.accountID)
  }

  private var changed: Bool {
    draft.cc != original.cc || draft.to != original.to || draft.subject != original.subject || draft.body != original.body
      || draft.accountID != original.accountID
  }

  private var needsPassword: Bool {
    sender?.demo == false && !store.hasSecret(draft.accountID)
  }

  private var senderMenu: some View {
    Menu {
      ForEach(store.accounts) { account in
        Button {
          if account.id != draft.accountID {
            password = ""
            error = ""
            draft.accountID = account.id
          }
        } label: {
          let suffix = account.id == store.defaultID ? "（默认）" : ""
          Label(
            "\(account.name) · \(account.email)\(suffix)",
            systemImage: draft.accountID == account.id ? "checkmark" : account.symbol)
        }
      }
    } label: {
      HStack(spacing: 7) {
        Circle().fill(sender?.color ?? .gray).frame(width: 8, height: 8)
        if let sender {
          ViewThatFits(in: .horizontal) {
            Text("\(sender.name) · \(sender.email)").fixedSize()
            Text(sender.email).lineLimit(2)
          }
        } else {
          Text("请选择发件账号")
        }
        Spacer(minLength: 2)
        Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .accessibilityLabel("切换发件账号")
    .accessibilityValue(sender?.email ?? "")
  }

  private var editor: some View {
    ZStack(alignment: .topLeading) {
      if draft.body.isEmpty {
        Text("写下正文…").foregroundStyle(.tertiary)
          .padding(.horizontal, 5).padding(.top, 7)
          .allowsHitTesting(false)
      }
      TextEditor(text: $draft.body)
        .focused($focus, equals: .body)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("邮件正文")
    }
    .font(.body)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity)
  }

  private var controls: some View {
    HStack(spacing: 12) {
      if sending {
        ProgressView().controlSize(.small)
        Text("正在发送…").font(.caption).foregroundStyle(.secondary)
      } else if sender?.demo == true {
        Text("仅模拟发送").font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      Button("存草稿", action: saveDraft)
        .buttonStyle(.borderless).keyboardShortcut("s")
        .disabled(sender == nil)
      Button {
        Task { await send() }
      } label: {
        Label("发送", systemImage: "paperplane")
      }
      .buttonStyle(.borderedProminent).controlSize(.large)
      .keyboardShortcut(.return, modifiers: .command)
      .disabled(sender == nil)
    }
    .padding(.vertical, 12)
  }

  private var fields: some View {
    VStack(spacing: 0) {
      MailField(title: "发件人", width: 52) { senderMenu }
      if let initial = draft.originalAccountID, draft.accountID != initial,
        let account = store.account(initial)
      {
        Label("已切换发件账号，原邮件属于 \(account.email)", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 6)
      }
      MailField(title: "收件人", width: 52) {
        TextField("name@example.com", text: $draft.to)
          .mailInput()
          .focused($focus, equals: .to)
          .accessibilityLabel("收件人")
          .onSubmit { focus = .subject }
          #if os(iOS)
            .keyboardType(.emailAddress)
            .submitLabel(.next)
          #endif
      }
      if draft.replyingToAll || !original.cc.isEmpty {
        MailField(title: "抄送", width: 52) {
          TextField("多个地址用逗号分隔", text: $draft.cc).mailInput().accessibilityLabel("抄送")
        }
      }
      MailField(title: "主题", width: 52) {
        TextField("邮件主题", text: $draft.subject)
          .focused($focus, equals: .subject)
          .onSubmit { focus = .body }
      }
      if needsPassword {
        MailField(title: "授权码", width: 52) {
          AuthorizationField(password: $password).focused($focus, equals: .password)
        }
        Text(
          store.cloudAvailable && store.cloudEnabled && store.wantsSync(draft.accountID)
            ? "此邮箱已启用同步。授权码会通过 iCloud 钥匙串同步。"
            : "此邮箱仅在本机使用授权码。"
        ).mailNote().padding(.top, 6)
      }
      editor
      if let signature = store.signature(for: draft.accountID) {
        Divider()
        VStack(alignment: .leading, spacing: 4) {
          Label("发送时附加 · " + signature.name, systemImage: "signature").font(.caption)
          ScrollView { Text(signature.text).frame(maxWidth: .infinity, alignment: .leading) }
            .frame(maxHeight: 64)
        }.foregroundStyle(.secondary).padding(.vertical, 8)
      }
    }
  }

  var body: some View {
    MailSheet(title: draft.title, height: store.signatures.isEmpty ? 528 : 624, onClose: close) {
      #if os(iOS)
        ViewThatFits(in: .vertical) {
          fields
          ScrollView {
            fields
          }
          .scrollDismissesKeyboard(.interactively)
        }
      #else
        fields
      #endif
      if !error.isEmpty {
        Text(error).foregroundStyle(.red)
          .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 6)
      }
      Divider()
      controls
    }
    .disabled(sending)
    .interactiveDismissDisabled(changed || sending)
    .onChange(of: sender?.server) { _, _ in password = "" }
    .onChange(of: needsPassword) { _, needed in if !needed { password = "" } }
    .onAppear { focus = draft.to.isEmpty ? .to : .body }
    .confirmationDialog("要保存这次编辑吗？", isPresented: $askToSave, titleVisibility: .visible) {
      Button("存草稿", action: saveDraft)
      Button("放弃更改", role: .destructive) { dismiss() }
      Button("继续编辑", role: .cancel) {}
    }
  }

  private func close() {
    if changed { askToSave = true } else { dismiss() }
  }

  private func saveDraft() {
    guard !sending else { return }
    store.saveDraft(draft)
    dismiss()
  }

  @MainActor private func send() async {
    guard !sending else { return }
    draft.to = draft.to.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Recipients(draft.to, cc: draft.cc) != nil else {
      error = "请检查收件人和抄送地址，多个地址用逗号分隔"
      focus = .to
      return
    }
    if original.body.hasPrefix("\n\n—— 原邮件 ——\n"),
      draft.body.trimmingCharacters(in: .whitespacesAndNewlines) == original.body.trimmingCharacters(in: .whitespacesAndNewlines) {
      error = "请先填写回复内容"
      focus = .body
      return
    }
    guard !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      error = "请填写邮件正文"
      focus = .body
      return
    }
    guard !needsPassword || !password.isEmpty else {
      error = "请填写发件邮箱的授权码"
      focus = .password
      return
    }
    error = ""
    sending = true
    defer { sending = false }
    do {
      try await store.send(draft, password: password)
      password = ""
      dismiss()
    } catch {
      self.error = error.localizedDescription
    }
  }
}
