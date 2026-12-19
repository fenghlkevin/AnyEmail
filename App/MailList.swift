import SwiftUI

private struct MailGroup: Identifiable {
  let id: String
  var messages: [Mail]
}

struct MailList: View {
  @EnvironmentObject private var store: MailStore
  @EnvironmentObject private var nav: MailNavigation
  @FocusState private var searching: Bool

  let mails: [Mail]
  let single: Bool
  let hasSidebar: Bool

  private var groups: [MailGroup] {
    let cal = Calendar.current
    let groups = Dictionary(grouping: mails) { mail in
      if cal.isDateInToday(mail.date) { return "今天" }
      if cal.isDateInYesterday(mail.date) { return "昨天" }
      return "更早"
    }
    return ["今天", "昨天", "更早"].compactMap { day in
      groups[day].map { MailGroup(id: day, messages: $0) }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      if isDesktop && !hasSidebar { Color.clear.frame(height: 29) }
      header
      search
      if !store.showExamples && store.waitingForCodes > 0 {
        Button {
          nav.panel = .manage
        } label: {
          Label("\(store.waitingForCodes) 个邮箱在等待 iCloud 钥匙串", systemImage: "key")
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 7)
        }.buttonStyle(.plain)
      }
      if mails.isEmpty {
        empty
      } else {
        ScrollViewReader { proxy in
          #if os(iOS)
            List {
              rows
            }.listStyle(.plain)
              .scrollContentBackground(.hidden)
              .environment(\.defaultMinListRowHeight, 0)
              .scrollDismissesKeyboard(.immediately)
              .refreshable { await store.refresh(store.box.accountID) }
              .onChange(of: nav.selected) { _, value in
                if let value { proxy.scrollTo(value) }
              }
          #else
            ScrollView {
              LazyVStack(spacing: 0) { rows }
            }
            .onChange(of: nav.selected, initial: true) { _, value in
              if let value { proxy.scrollTo(value) }
            }
            .scrollIndicators(.hidden)
          #endif
        }
        .id(store.box)
      }
      if single {
        Divider()
        HStack {
          refresh
          Spacer()
          Text("\(mails.count) 封邮件" + (store.showExamples ? " · 示例" : ""))
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
          write
        }.padding(.horizontal, 12).frame(height: 50)
      }
    }
    .background(Color.mailPaper)
  }

  @ViewBuilder private var rows: some View {
    ForEach(groups) { group in
      Text(group.id)
        .font(.system(size: isDesktop ? 12 : 13, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 19).padding(.top, 9).padding(.bottom, 7)
        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
      ForEach(group.messages) { item in
        if let owner = store.account(item.accountID) {
          Button {
            searching = false
            nav.open(item, in: store, compact: single)
          } label: {
            MessageRow(mail: item, owner: owner, selected: !single && nav.selected == item.id)
          }.buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
              if !single { nav.focus(item, in: store) }
            })
            .accessibilityIdentifier("mail-" + item.id.uuidString)
            .contextMenu { messageActions(item) }
            .padding(.horizontal, 8)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
            .swipeActions(edge: .trailing) {
              if item.folder == .inbox {
                Button {
                  store.move(item, to: .archive)
                } label: {
                  Label("归档", systemImage: "archivebox")
                }.tint(.teal)
              }
              if item.folder == .trash {
                Button {
                  store.move(item, to: item.originalFolder ?? .inbox)
                } label: {
                  Label("恢复", systemImage: "arrow.uturn.backward")
                }.tint(.blue)
              } else {
                Button(role: .destructive) {
                  store.move(item, to: .trash)
                } label: {
                  Label("删除", systemImage: "trash")
                }
              }
            }
            .swipeActions(edge: .leading) {
              Button {
                store.update(item.id) { $0.starred.toggle() }
              } label: {
                Label(item.starred ? "取消星标" : "星标", systemImage: "star")
              }.tint(.orange)
            }
            .id(item.id)
        }
      }
    }
  }

  @ViewBuilder private func messageActions(_ item: Mail) -> some View {
    Button(item.folder == .drafts ? "编辑草稿" : "回复") { nav.reply(to: item) }
    if item.folder != .drafts {
      Button("回复全部") { nav.replyAll(to: item, in: store) }
    }
    if !single && item.folder != .drafts {
      Button("专注阅读") { nav.focus(item, in: store) }
    }
    Divider()
    Button(item.starred ? "取消星标" : "添加星标") { store.update(item.id) { $0.starred.toggle() } }
    if !item.outgoing {
      Button(item.unread ? "标为已读" : "标为未读") { store.update(item.id) { $0.unread.toggle() } }
    }
    Menu("标签") { TagChoices(mail: item) }
    if item.remote != nil {
      Menu("移动到") {
        ForEach(store.folders(for: item.accountID).filter {
          $0.name != item.remote?.folder.name && $0.role != .sent && $0.role != .drafts
        }, id: \.name) { folder in
          Button(folder.title) {
            store.move(item, to: folder.role ?? .inbox, custom: folder.role == nil ? folder.name : nil)
          }
        }
      }
    }
    if item.folder == .inbox { Button("归档") { store.move(item, to: .archive) } }
    if item.folder == .archive { Button("移回收件箱") { store.move(item, to: .inbox) } }
    if item.folder == .trash {
      Button("恢复") { store.move(item, to: item.originalFolder ?? .inbox) }
    } else {
      Button("移到已删除", role: .destructive) { store.move(item, to: .trash) }
    }
  }

  private var write: some View {
    IconAction("写邮件", "square.and.pencil", color: .blue) { nav.compose(in: store) }
  }
  @ViewBuilder private var refresh: some View {
    if store.isSyncing {
      ProgressView().controlSize(.small).frame(width: isDesktop ? 32 : 44)
    } else {
      IconAction("收取邮件", "arrow.clockwise", color: isDesktop ? .secondary : .blue) {
        nav.refresh(store)
      }
    }
  }

  private func choose(_ id: UUID?) {
    var box = store.box
    box.accountID = id
    nav.select(box, in: store)
  }

  private var header: some View {
    HStack(spacing: 0) {
      if !hasSidebar {
        IconAction("显示邮箱文件夹", "sidebar.left", color: .blue) {
          if isDesktop { nav.hideSidebar = false } else { nav.drawer = true }
        }
      }
      Menu {
        Button {
          choose(nil)
        } label: {
          Label(
            "全部账号", systemImage: store.box.accountID == nil ? "checkmark" : "square.3.layers.3d")
        }
        ForEach(store.accounts) { a in
          Button {
            choose(a.id)
          } label: {
            Label(
              "\(a.name) · \(a.email)",
              systemImage: store.box.accountID == a.id ? "checkmark" : a.symbol)
          }
        }
        Divider()
        Button("添加邮箱") { nav.panel = .edit(nil) }
        Button("管理账号") { nav.panel = .manage }
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 5) {
            Text(store.box.title)
              .font(.system(size: single ? 21 : isDesktop ? 19 : 17, weight: .bold))
              .lineLimit(1).minimumScaleFactor(0.84)
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.secondary)
          }
          if store.box != Mailbox() {
            let owner = store.account(store.box.accountID)
            HStack(spacing: 4) {
              Circle().fill(owner?.color ?? .blue).frame(width: 6, height: 6)
              Text(owner?.label ?? "全部账号").lineLimit(1)
            }.font(.caption).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("切换邮箱账号")
      .accessibilityValue(store.box.title)
      if !single { refresh }
      Menu {
        ForEach(MessageFilter.allCases, id: \.self) { f in
          Button {
            nav.filter = f
          } label: {
            Label(f.rawValue, systemImage: nav.filter == f ? "checkmark" : f.symbol)
          }
        }
      } label: {
        Image(
          systemName: nav.filter == .all
            ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
        )
        .font(.system(size: isDesktop ? 16 : 18))
        .foregroundStyle(nav.filter == .all && isDesktop ? Color.secondary : .blue)
        .frame(width: isDesktop ? 32 : 44, height: 44).contentShape(Rectangle())
      }.menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("筛选邮件").help(
        nav.filter.rawValue)
      if !hasSidebar && !single { write }
    }.frame(height: 60)
      .padding(.leading, hasSidebar ? 19 : 5).padding(.trailing, isDesktop ? 10 : 5)
  }

  private var search: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField(nav.filter == .all ? "搜索邮件" : nav.filter.rawValue, text: $nav.query)
        .textFieldStyle(.plain).focused($searching).autocorrectionDisabled()
        .accessibilityLabel("搜索邮件")
      if !nav.query.isEmpty || nav.filter != .all {
        Button {
          nav.query = ""
          nav.filter = .all
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }.buttonStyle(.plain).accessibilityLabel("清除搜索与筛选")
      } else if isDesktop {
        Text("⌘ K").font(.system(size: 11)).foregroundStyle(.secondary)
      }
    }
    .font(.system(size: isDesktop ? 13 : 16))
    .padding(.horizontal, 11).frame(height: isDesktop ? 34 : 39)
    .background(Color.secondary.opacity(0.085), in: RoundedRectangle(cornerRadius: 9))
    .padding(.horizontal, 15).padding(.bottom, 9)
    .onChange(of: nav.searchRequest) { _, _ in searching = true }
  }

  private var empty: some View {
    VStack(spacing: 13) {
      Image(systemName: "tray").font(.title).foregroundStyle(.tertiary)
      if !nav.query.isEmpty || nav.filter != .all {
        Text("没有符合条件的邮件").foregroundStyle(.secondary)
        Button("显示全部") {
          nav.query = ""
          nav.filter = .all
        }
      } else if store.accounts.isEmpty {
        Button("添加邮箱") { nav.panel = .edit(nil) }.buttonStyle(.borderedProminent)
      } else if store.isSyncing {
        ProgressView("正在收信…")
      } else {
        Text("这里还没有邮件").foregroundStyle(.secondary)
        if store.box.folder == .inbox { Button("收取邮件") { nav.refresh(store) } }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct MessageRow: View {
  @EnvironmentObject private var store: MailStore
  let mail: Mail
  let owner: MailAccount
  let selected: Bool
  @State private var hovered = false

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      if store.showAvatars {
        MailAvatar(
          key: mail.avatar, name: mail.contact.isEmpty ? mail.address : mail.contact,
          size: store.compact ? 28 : isDesktop ? 33 : 36
        )
        .padding(.top, 1)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(mail.displayContact)
            .font(.system(size: isDesktop ? 14 : 15.5, weight: mail.unread ? .bold : .semibold))
            .foregroundStyle(selected ? Color.blue : .primary)
            .lineLimit(1)
          if store.box.accountID == nil { AccountBadge(owner: owner) }
          Spacer(minLength: 0)
          if mail.attachment {
            Image(systemName: "paperclip").font(.caption).foregroundStyle(.secondary)
          }
          Text(MailTime.row(mail.date))
            .font(.system(size: isDesktop ? 11.5 : 12)).foregroundStyle(.secondary)
            .monospacedDigit().fixedSize()
        }
        HStack(spacing: 4) {
          Text(mail.title).lineLimit(1)
            .font(.system(size: isDesktop ? 13.5 : 14.5, weight: mail.unread ? .semibold : .medium))
          Spacer(minLength: 0)
          if mail.starred { Image(systemName: "star.fill").foregroundStyle(.orange).font(.caption) }
        }
        if !store.compact {
          Text(mail.preview).lineLimit(1).font(.system(size: isDesktop ? 12.5 : 13))
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.leading, 17).padding(.trailing, 12).padding(.vertical, store.compact ? 10 : 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .topLeading) {
      if mail.unread {
        Circle().fill(Color.blue).frame(width: 7, height: 7)
          .padding(.leading, 4).padding(.top, store.compact ? 16 : 21).accessibilityLabel("未读")
      }
    }
    .overlay(alignment: .bottom) {
      if !selected {
        Rectangle().fill(Color.mailLine).frame(height: 0.5).padding(
          .leading, store.showAvatars ? 60 : 16
        ).padding(.trailing, 10)
      }
    }
    .background(
      selected ? Color.mailWash : hovered ? Color.secondary.opacity(0.065) : .clear,
      in: RoundedRectangle(cornerRadius: 10)
    )
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
  }
}
