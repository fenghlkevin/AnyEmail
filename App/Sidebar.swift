import SwiftUI

#if os(macOS)
  let isDesktop = true
#else
  let isDesktop = false
#endif

extension Color {
  static let mailBlue = Color(red: 0.14, green: 0.42, blue: 0.91)
  static let mailAccent = Color.blue
  #if os(macOS)
    static let mailPaper = Color(nsColor: .textBackgroundColor)
  #else
    static let mailPaper = Color(uiColor: .systemBackground)
  #endif
  static let mailWash = Color.blue.opacity(0.095)
  static let mailLine = Color.secondary.opacity(0.14)
}

struct IconAction: View {
  let title: String
  let symbol: String
  var color: Color = .secondary
  let action: () -> Void
  @State private var over = false

  init(_ title: String, _ symbol: String, color: Color = .secondary, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.color = color
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: isDesktop ? 16 : 18))
        .foregroundStyle(color)
        .frame(width: isDesktop ? 32 : 44, height: isDesktop ? 32 : 44)
        .background(
          over ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .help(title).accessibilityLabel(title)
      .onHover { over = $0 }
  }
}

struct MailAvatar: View {
  let key: String?
  let name: String
  var size: CGFloat = 34

  var body: some View {
    Group {
      if let key {
        Image("Avatar-" + key).resizable().scaledToFill()
      } else {
        let palette: [Color] = [.indigo, .teal, .blue, .orange, .purple]
        let color = palette[Int(name.utf8.first ?? 0) % palette.count]
        Text(String(name.prefix(1)).uppercased())
          .font(.system(size: size * 0.41, weight: .medium)).foregroundStyle(color)
          .frame(width: size, height: size).background(color.opacity(0.13))
      }
    }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
  }
}

struct AccountBadge: View {
  let owner: MailAccount
  var body: some View {
    Text(owner.name).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
      .padding(.horizontal, 5).padding(.vertical, 2)
      .foregroundStyle(owner.color).background(
        owner.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 4)
      )
      .frame(maxWidth: 74, alignment: .leading).fixedSize(horizontal: true, vertical: false)
  }
}

private struct SidebarStyle: ButtonStyle {
  let selected: Bool
  @State private var over = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, 9)
      .frame(maxWidth: .infinity, minHeight: isDesktop ? 33 : 44, alignment: .leading)
      .contentShape(Rectangle())
      .background(
        selected
          ? Color.blue.opacity(0.13)
          : over || configuration.isPressed
            ? Color.secondary.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: 8)
      )
      .onHover { over = $0 }
  }
}

struct MailSidebar: View {
  @EnvironmentObject var store: MailStore
  @EnvironmentObject var nav: MailNavigation
  @Environment(\.colorScheme) var scheme
  let inDrawer: Bool
  @State private var folderOwner: UUID?
  @State private var selectedFolder: IMAPFolder?
  @State private var folderTitle = ""
  @State private var namingFolder = false
  @State private var deletingFolder = false

  private var background: Color {
    scheme == .dark
      ? Color(red: 0.105, green: 0.116, blue: 0.139) : Color(red: 0.947, green: 0.959, blue: 0.976)
  }

  var body: some View {
    VStack(spacing: 0) {
      if !inDrawer {
        HStack {
          Spacer()
          IconAction("收起侧边栏", "sidebar.left") { nav.hideSidebar = true }
        }.frame(height: 43)
      }
      HStack(spacing: 9) {
        Image("Logo").resizable().frame(width: 31, height: 31)
        Text("AnyEmail").font(.system(size: 18, weight: .bold)).tracking(-0.5)
        Spacer()
        if inDrawer {
          IconAction("关闭菜单", "xmark") { nav.drawer = false }
        } else if store.showExamples {
          Text("示例").font(.system(size: 10)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.secondary.opacity(0.09), in: Capsule())
        }
      }.padding(.leading, 6).padding(.trailing, 3).padding(.top, inDrawer ? 8 : 3)
        .padding(.bottom, 16)
      Button {
        nav.compose(in: store)
      } label: {
        Label("写邮件", systemImage: "square.and.pencil")
          .font(.system(size: isDesktop ? 14 : 16, weight: .medium))
          .frame(maxWidth: .infinity).frame(height: isDesktop ? 38 : 44)
          .foregroundStyle(.white).background(Color.mailBlue, in: RoundedRectangle(cornerRadius: 9))
          .contentShape(Rectangle())
      }.buttonStyle(.plain).padding(.horizontal, 3).padding(.bottom, 12)
      groupHeader(nil)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 2) {
            if nav.allExpanded { folders(nil) }
            Divider().padding(.vertical, 4).padding(.horizontal, 6)
            HStack {
              Text("独立邮箱").font(.system(size: isDesktop ? 12 : 14, weight: .medium))
                .foregroundStyle(.secondary)
              Spacer()
              IconAction("添加邮箱", "plus") { nav.panel = .edit(nil) }
            }.padding(.leading, 9)
            ForEach(store.accounts) { account in
              VStack(spacing: 2) {
                groupHeader(account)
                if nav.expanded.contains(account.id) { folders(account) }
              }.id(account.id)
            }
            if store.accounts.isEmpty {
              Button("添加邮箱") { nav.panel = .edit(nil) }.buttonStyle(.bordered)
            }
          }
        }
        .onChange(of: nav.expanded) { old, new in
          if let id = new.subtracting(old).first {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
          }
        }
        .onChange(of: nav.allExpanded) { _, show in
          if show { proxy.scrollTo(Mailbox(), anchor: .top) }
        }
        .onChange(of: store.box, initial: true) { _, value in
          proxy.scrollTo(value)
        }
        .scrollIndicators(.hidden)
      }
      Divider().padding(.top, 10)
      HStack(spacing: 5) {
        Button {
          nav.panel = .manage
        } label: {
          HStack(spacing: 9) {
            if store.showExamples {
              MailAvatar(key: "me", name: "沈亦舟", size: 29)
            } else {
              Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(.secondary)
            }
            Text("管理账号").font(.system(size: isDesktop ? 13 : 15, weight: .medium))
            Spacer(minLength: 0)
          }.contentShape(Rectangle()).frame(height: 44)
        }.buttonStyle(.plain)
        IconAction("邮箱设置", "gearshape") { nav.panel = .settings }
      }.padding(.leading, 5).padding(.vertical, 5)
    }
    .padding(.horizontal, 11)
    .background(background.ignoresSafeArea())
    .alert(selectedFolder == nil ? "新建服务器文件夹" : "重命名服务器文件夹", isPresented: $namingFolder) {
      TextField("文件夹名称", text: $folderTitle)
      Button("取消", role: .cancel) {}
      Button("保存") {
        if let id = folderOwner {
          Task { await store.changeFolder(id, selectedFolder, to: folderTitle) }
        }
      }
    }
    .alert("从服务器删除“\(selectedFolder?.title ?? "")”？", isPresented: $deletingFolder) {
      Button("取消", role: .cancel) {}
      Button("删除空文件夹", role: .destructive) {
        if let id = folderOwner, let selectedFolder {
          Task { await store.changeFolder(id, selectedFolder, to: nil) }
        }
      }
    } message: { Text("此操作会同步到其他设备，仅允许删除空文件夹。") }
  }

  private func groupHeader(_ account: MailAccount?) -> some View {
    let id = account?.id
    let open = id.map { nav.expanded.contains($0) } ?? nav.allExpanded
    let name = account?.label ?? "全部账号"
    let color = account?.color ?? .blue
    let isCurrent = !open && store.box.accountID == id
    return Button {
      withAnimation(.easeInOut(duration: 0.16)) {
        if let id {
          if open { nav.expanded.remove(id) } else { nav.expanded.insert(id) }
        } else {
          nav.allExpanded.toggle()
        }
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: account?.symbol ?? "square.3.layers.3d")
          .font(.system(size: isDesktop ? 13 : 16, weight: .medium))
          .frame(width: isDesktop ? 22 : 26, height: isDesktop ? 22 : 26)
          .foregroundStyle(color).background(
            color.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        Text(name).font(.system(size: isDesktop ? 13.5 : 15, weight: .semibold))
          .lineLimit(1).foregroundStyle(isCurrent ? Color.blue : .primary).layoutPriority(1)
        Spacer(minLength: 0)
        if !open {
          count(Mailbox(accountID: id))
        } else if account == nil {
          Text("\(store.accounts.count) 个邮箱").font(.system(size: 11)).foregroundStyle(.secondary)
            .lineLimit(1)
        }
        arrow(open)
      }
      .frame(height: isDesktop ? 38 : 44)
    }
    .buttonStyle(SidebarStyle(selected: false))
    .accessibilityLabel(name).accessibilityValue(open ? "已展开" : "已收起")
    .help((open ? "收起" : "展开") + name)
    .contextMenu {
      if let account {
        Button("账号设置") { nav.panel = .edit(account) }
        Button("收取邮件") { nav.refreshAccount(account, store) }.disabled(store.isSyncing)
      } else {
        Button("管理账号") { nav.panel = .manage }
      }
    }
  }

  private func folders(_ account: MailAccount?) -> some View {
    let id = account?.id
    let tagsOpen = nav.tagSections.contains(id)
    return VStack(spacing: 1) {
      ForEach(MailFolder.allCases, id: \.self) { folder in
        folderButton(Mailbox(accountID: id, folder: folder))
      }
      if let id, account?.imap == true {
        ForEach(store.folders(for: id).filter { $0.role == nil }, id: \.name) { remote in
          folderButton(Mailbox(accountID: id, custom: remote))
            .contextMenu {
              Button("重命名") {
                folderOwner = id
                selectedFolder = remote
                folderTitle = remote.title
                namingFolder = true
              }
              Button("删除空文件夹", role: .destructive) {
                folderOwner = id
                selectedFolder = remote
                deletingFolder = true
              }
            }
        }
        Button {
          folderOwner = id
          selectedFolder = nil
          folderTitle = ""
          namingFolder = true
        } label: {
          Label("新建文件夹", systemImage: "folder.badge.plus").frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(SidebarStyle(selected: false)).disabled(store.isSyncing)
        if let status = store.imapStatus[id] {
          Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(status)
        }
      }
      Button {
        withAnimation(.easeOut(duration: 0.15)) {
          if tagsOpen { nav.tagSections.remove(id) } else { nav.tagSections.insert(id) }
        }
      } label: {
        HStack(spacing: 9) {
          Image(systemName: "tag").foregroundStyle(.secondary).frame(width: 16)
          Text("标签")
          Spacer()
          arrow(tagsOpen)
        }.font(.system(size: isDesktop ? 13 : 15))
      }.buttonStyle(SidebarStyle(selected: false))
      if tagsOpen {
        ForEach(store.tags, id: \.self) { tag in
          folderButton(Mailbox(accountID: id, tag: tag)).padding(.leading, 10)
        }
      }
    }
    .padding(.leading, 9)
    .overlay(alignment: .leading) {
      Rectangle().fill((account?.color ?? .blue).opacity(0.2)).frame(width: 1).padding(.vertical, 5)
    }
    .padding(.leading, 19).padding(.bottom, 5)
  }

  private func folderButton(_ box: Mailbox) -> some View {
    let active = store.box == box
    return Button {
      nav.select(box, in: store)
    } label: {
      HStack(spacing: 9) {
        if let tag = box.tag {
          Circle().strokeBorder(tag.color, lineWidth: 2).frame(width: 11, height: 11).frame(
            width: 16)
        } else {
          Image(systemName: box.custom == nil ? box.folder.icon : "folder").frame(width: 16).foregroundStyle(
            active ? Color.blue : .secondary)
        }
        Text(box.title).lineLimit(1)
        Spacer(minLength: 0)
        count(box)
      }
      .font(.system(size: isDesktop ? 13 : 15, weight: active ? .semibold : .regular))
      .foregroundStyle(active ? Color.blue : .primary)
    }
    .buttonStyle(SidebarStyle(selected: active))
    .accessibilityAddTraits(active ? .isSelected : [])
    .accessibilityIdentifier("folder-\(box.accountID?.uuidString ?? "all")-\(box.title)")
    .id(box)
  }

  private func arrow(_ open: Bool) -> some View {
    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
      .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
  }
  @ViewBuilder private func count(_ box: Mailbox) -> some View {
    let n = store.library.count(box)
    if n > 0 {
      Text("\(n)").font(.system(size: 12, weight: .medium)).monospacedDigit()
        .foregroundStyle(store.box == box ? Color.blue : .secondary)
    }
  }
}

extension MailNavigation {
  func refreshAccount(_ account: MailAccount, _ store: MailStore) {
    if !account.demo && !store.hasSecret(account.id) {
      panel = .edit(account)
    } else {
      store.startRefresh(account.id)
    }
  }
}
