import SwiftUI

struct CloudSettingsView: View {
  @ObservedObject var store: MailStore
  @State private var confirmPause = false
  @State private var confirmRestore = false

  private var enabled: Binding<Bool> {
    Binding(
      get: { store.cloudAvailable && store.cloudEnabled },
      set: { value in
        if value { store.setCloudEnabled(true) } else { confirmPause = true }
      }
    )
  }

  private var paused: Bool {
    !store.cloudAvailable || !store.cloudEnabled
  }

  private var busy: Bool { store.cloudBusy || store.isSyncing || store.sending }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          #if os(iOS)
            PushSettingsView(store: store)
            Divider()
          #endif
          Label("iCloud 同步", systemImage: "icloud").font(.headline).padding(.top, 8)
          Toggle("同步邮箱账号", isOn: enabled)
            .toggleStyle(.switch).frame(minHeight: 52)
            .disabled(!store.cloudAvailable || busy)
            .accessibilityIdentifier("cloud-switch")
            .alert("暂停这台设备的同步？", isPresented: $confirmPause) {
              Button("暂停同步") { store.setCloudEnabled(false) }
              Button("取消", role: .cancel) {}
            } message: {
              Text("本机、iCloud 和其他设备上的数据都会保留。其他设备仍可继续同步。")
            }
          if !store.cloudAvailable {
            Label("当前版本未配置 iCloud 签名，账号仅在本机使用。", systemImage: "icloud.slash")
              .font(.callout).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.bottom, 12)
          }
          Text("使用同一 Apple 账号的设备可以同步邮箱设置、排序和标签。授权码通过 iCloud 钥匙串同步，请在各台设备上开启钥匙串。")
            .mailNote().padding(.bottom, 12)
          Divider()
          LabeledContent("同步状态") {
            if store.cloudBusy {
              HStack {
                ProgressView().controlSize(.small)
                Text("正在同步…")
              }
            } else {
              Text(store.cloudAvailable ? store.cloudStatus : "仅本机")
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            }
          }
          .frame(minHeight: 46).padding(.vertical, 5)
          Divider()
          LabeledContent("已同步账号", value: "\(store.cloudCount) 个")
            .frame(minHeight: 46)
          Divider()
          LabeledContent(
            "上次同步",
            value: store.lastCloudSync?.formatted(date: .abbreviated, time: .shortened) ?? "尚未同步"
          )
          .frame(minHeight: 46)
          Divider()
          if store.hiddenCount > 0 {
            Button("恢复仅从本机移除的账号（\(store.hiddenCount)）") {
              confirmRestore = true
            }
            .buttonStyle(.borderless).frame(minHeight: 46)
            .disabled(paused || busy)
            .alert("恢复这些账号？", isPresented: $confirmRestore) {
              Button("恢复账号") { store.restoreHiddenAccounts() }
              Button("取消", role: .cancel) {}
            } message: {
              Text("仍保存在 iCloud 中的账号将重新出现在这台设备上。")
            }
            Divider()
          }
          Text("iCloud 不传输邮件正文、附件、草稿和已读状态。IMAP 邮件通过邮箱服务器同步。示例邮箱不参与同步。")
            .mailNote().padding(.vertical, 12)
        }
      }
      Divider()
      HStack {
        Spacer()
        Button("立即同步") { store.syncNow() }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(paused || busy)
          .accessibilityIdentifier("cloud-sync-now")
      }
      .padding(.vertical, 14)
    }
  }
}

struct TagSettingsView: View {
  @ObservedObject var store: MailStore
  @State private var name = ""
  @State private var error = ""
  @State private var removing: MailTag?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        TextField("新标签名称", text: $name).textFieldStyle(.roundedBorder)
          .onSubmit(add)
        Button("添加", action: add).buttonStyle(.borderedProminent)
          .disabled(name.isEmpty || store.cloudBusy)
      }.padding(.vertical, 12)
      if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
      ScrollView {
        VStack(spacing: 0) {
          ForEach(store.tags, id: \.self) { tag in
            HStack {
              Image(systemName: "tag.fill").foregroundStyle(tag.color)
              Text(tag.rawValue).lineLimit(1)
              Spacer()
              if MailTag.builtIn.contains(tag) {
                Text("内置").foregroundStyle(.secondary).font(.caption)
              } else {
                IconAction("删除标签 \(tag.rawValue)", "trash") { removing = tag }
                  .disabled(store.cloudBusy)
              }
            }.frame(minHeight: 46)
            Divider()
          }
          Text("标签名称随账号设置同步。每封邮件的标签标记只保留在本机。")
            .mailNote().padding(.vertical, 12)
        }
      }
    }
    .confirmationDialog(
      "删除「\(removing?.rawValue ?? "")」标签？",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible, presenting: removing
    ) { tag in
      Button("删除标签", role: .destructive) { store.removeTag(tag) }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("同步此标签的设备也会移除它，邮件会保留。")
    }
  }

  private func add() {
    do {
      try store.addTag(name)
      name = ""
      error = ""
    } catch { self.error = error.localizedDescription }
  }
}

struct RecoveredDraftsView: View {
  @ObservedObject var store: MailStore
  var body: some View {
    if !store.recoverableDrafts.isEmpty {
      DisclosureGroup("已移除邮箱的草稿") {
        VStack(alignment: .leading, spacing: 14) {
          Text("可以选中并复制下方文字。重新添加相同邮箱地址后，草稿会自动回到该账号的草稿箱。").mailNote()
          ForEach(store.recoverableDrafts.keys.sorted(), id: \.self) { address in
            Text(address).foregroundStyle(.secondary)
            ForEach(store.recoverableDrafts[address] ?? []) { item in
              VStack(alignment: .leading, spacing: 9) {
                Text(item.title).font(.headline)
                Text("收件人　" + item.address).foregroundStyle(.secondary)
                Text(verbatim: item.body)
              }.textSelection(.enabled)
              Divider()
            }
          }
        }.padding(.vertical, 14)
      }
    }
  }
}

struct SignaturePicker: View {
  let items: [MailSignature]
  @Binding var selection: UUID?

  var body: some View {
    Picker("邮件签名", selection: $selection) {
      Text("无签名").tag(nil as UUID?)
      ForEach(items) { item in Text(item.name).tag(Optional(item.id)) }
    }.pickerStyle(.menu)
  }
}

struct SignatureSettingsView: View {
  @ObservedObject var store: MailStore
  var edit: (MailSignature) -> Void
  @State private var removing: MailSignature?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("邮件签名").font(.headline)
          Spacer()
          Button { edit(MailSignature()) } label: {
            Label("新建签名", systemImage: "plus")
          }.buttonStyle(.borderedProminent)
        }
        ForEach(store.signatures) { item in
          HStack {
            Button { edit(item) } label: {
              VStack(alignment: .leading, spacing: 4) {
                Text(item.name).fontWeight(.medium)
                Text(item.text).lineLimit(2).foregroundStyle(.secondary)
              }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button("编辑") { edit(item) }
            Button(role: .destructive) { removing = item } label: {
              Image(systemName: "trash")
            }.accessibilityLabel("删除签名\(item.name)")
          }
        }
        Divider()
        Text("账号默认签名").font(.headline)
        Text(store.signatures.isEmpty ? "新建签名后，即可为每个邮箱选择签名。" : "同一签名可用于多个账号。新邮件、回复和转发都会使用发件账号的签名。")
          .mailNote()
        ForEach(store.accounts) { account in
          HStack {
            VStack(alignment: .leading) {
              Text(account.name)
              Text(account.email).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            SignaturePicker(items: store.signatures, selection: Binding(
              get: { store.signature(for: account.id)?.id },
              set: { store.assignSignature($0, to: account.id) }
            )).labelsHidden().accessibilityLabel("\(account.email) 的签名")
          }
        }
        Divider()
        Text("签名和账号选择仅保存在本机。示例邮箱与真实邮箱的签名分开管理。").mailNote()
      }.padding(.vertical, 14)
    }
    .alert("删除签名“\(removing?.name ?? "")”？", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }
    ), presenting: removing) { item in
      Button("删除", role: .destructive) { store.removeSignature(item.id) }
      Button("取消", role: .cancel) {}
    } message: { _ in Text("使用此签名的账号将改为无签名。") }
  }
}

struct SignatureEditor: View {
  @ObservedObject var store: MailStore
  @State var item: MailSignature
  let back: () -> Void
  @State private var error = ""

  var body: some View {
    MailSheet(title: store.signatures.contains { $0.id == item.id } ? "编辑签名" : "新建签名", height: 572, back: back) {
      VStack(alignment: .leading, spacing: 12) {
        TextField("签名名称，例如工作、个人", text: $item.name).textFieldStyle(.roundedBorder)
        Text("签名内容").font(.headline)
        TextEditor(text: $item.text).font(.body).padding(6)
          .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.35)))
          .accessibilityLabel("签名内容")
        if !error.isEmpty { Text(error).foregroundStyle(.red) }
        HStack {
          Spacer()
          Button("保存签名") {
            do {
              try store.saveSignature(item)
              back()
            } catch { self.error = error.localizedDescription }
          }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
      }.padding(.vertical, 14)
    }
  }
}
