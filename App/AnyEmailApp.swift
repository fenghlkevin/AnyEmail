import SwiftUI

@main
struct AnyEmailApp: App {
  #if os(iOS)
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var push
    @StateObject private var store = PushDelegate.mail
  #else
    @StateObject private var store = MailStore()
  #endif
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    #if os(macOS)
      Window("AnyEmail", id: "mail") {
        MailWindow().environmentObject(store)
          .frame(minWidth: 920, minHeight: 590)
          .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
          ) { _ in store.flush() }
      }
      .windowStyle(.hiddenTitleBar)
      .defaultSize(width: 1160, height: 760)
      .windowResizability(.contentMinSize)
      .commands { CommandGroup(replacing: .newItem) {} }
    #else
      WindowGroup {
        MailWindow().environmentObject(store)
          .onChange(of: phase) { _, value in if value == .background { store.flush() } }
      }
    #endif
  }
}

enum MailPanel: Identifiable {
  case manage
  case edit(MailAccount?)
  case settings
  case compose(Draft)
  case image
  var id: String {
    switch self {
    case .manage: return "manage"
    case .edit(let a): return "edit" + (a?.id.uuidString ?? "")
    case .settings: return "settings"
    case .compose(let d): return d.id.uuidString
    case .image: return "image"
    }
  }
}

@MainActor
final class MailNavigation: ObservableObject {
  @Published var panel: MailPanel?
  @Published var drawer = false
  @Published var hideSidebar = false
  @Published var readingOnly = false
  @Published var phoneReading = false
  @Published var selected: UUID?
  @Published var allExpanded = true
  @Published var expanded: Set<UUID> = []
  @Published var tagSections: Set<UUID?> = []
  @Published var filter: MessageFilter = .all
  @Published var query = ""
  @Published var searchRequest = 0

  func select(_ box: Mailbox, in store: MailStore) {
    drawer = false
    phoneReading = false
    readingOnly = false
    filter = .all
    query = ""
    if store.box != box { store.box = box }
    if let id = box.accountID { expanded.insert(id) } else { allExpanded = true }
    if box.tag != nil { tagSections.insert(box.accountID) }
    selected = store.library.list(box).first?.id
  }

  func open(_ mail: Mail, in store: MailStore, compact: Bool) {
    selected = mail.id
    phoneReading = compact
    // In the unread view, marking a message read would immediately remove it from the reader.
    if mail.unread && filter != .unread { store.update(mail.id) { $0.unread = false } }
    if mail.folder == .drafts { panel = .compose(.editing(mail)) }
  }

  func focus(_ mail: Mail, in store: MailStore) {
    guard mail.folder != .drafts, panel == nil else { return }
    open(mail, in: store, compact: false)
    readingOnly = true
  }

  func reply(to mail: Mail) {
    panel = .compose(mail.folder == .drafts ? .editing(mail) : .response(to: mail, forward: false))
  }

  private var replyRequest: UUID?

  func replyAll(to mail: Mail, in store: MailStore) {
    guard mail.folder != .drafts else { return }
    let request = UUID()
    replyRequest = request
    let selection = selected
    let progress = MailNotice(text: "正在读取原邮件收件人…")
    Task {
      if mail.recipients == nil && mail.remote != nil {
        store.notice = progress
        try? await store.restoreHTML(mail)
      }
      guard request == replyRequest, panel == nil, selected == selection,
        let current = store.mail(mail.id) else { return }
      if current.recipients == nil && (!current.outgoing || current.remote != nil) && store.account(mail.accountID)?.demo != true {
        store.notice = MailNotice(text: "无法读取完整收件人，请使用回复并手动添加地址")
        return
      }
      if store.notice?.id == progress.id { store.notice = nil }
      panel = .compose(.response(to: current, forward: false, all: true, own: store.accounts.map(\.email)))
    }
  }

  func compose(in store: MailStore) {
    guard let id = store.box.accountID ?? store.defaultID else {
      panel = .edit(nil)
      return
    }
    panel = .compose(Draft(accountID: id))
  }

  func refresh(_ store: MailStore) {
    if store.accounts.isEmpty {
      panel = .edit(nil)
      return
    }
    let targets = store.accounts.filter {
      store.box.accountID == nil || $0.id == store.box.accountID
    }
    if !store.showExamples, let locked = targets.first(where: { !store.hasSecret($0.id) }),
      targets.allSatisfy({ !store.hasSecret($0.id) })
    {
      panel = targets.count == 1 ? .edit(locked) : .manage
    } else {
      store.startRefresh(store.box.accountID)
    }
  }
}

struct MailWindow: View {
  @EnvironmentObject private var store: MailStore
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var nav = MailNavigation()
  @AppStorage("sidebarWidth") private var preferredSidebar = 0.0
  @AppStorage("messageListWidth") private var preferredList = 0.0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var lastSelection: Int = 0

  private var watchKeys: [MailStore.IMAPWatch] {
    (scenePhase == .active || (isDesktop && scenePhase == .inactive)) ? store.watchKeys : []
  }

  private var visible: [Mail] {
    store.library.list(store.box, filter: nav.filter, query: nav.query)
  }

  var body: some View {
    GeometryReader { geo in
      let single = geo.size.width < 665
      let sidebar = isDesktop && !nav.hideSidebar && !nav.readingOnly
      let sideLimit = min(350, max(188, geo.size.width - 720))
      let side = sidebar ? min(sideLimit, max(188, preferredSidebar > 0 ? preferredSidebar : min(230, geo.size.width * 0.195))) : 0
      let listLimit = max(250, min(580, geo.size.width - side - (isDesktop ? 450 : 395)))
      let list = min(listLimit, max(250, preferredList > 0 ? preferredList : listWidth(geo.size.width, sidebar: sidebar)))
      let mails = visible
      ZStack(alignment: .leading) {
        HStack(spacing: 0) {
          if sidebar {
            MailSidebar(inDrawer: false)
              .frame(width: side)
              .transition(.move(edge: .leading).combined(with: .opacity))
            ColumnGrip(title: "调整侧边栏宽度", width: side, limits: 188...sideLimit, preference: $preferredSidebar)
              .zIndex(2)
          }
          if !nav.readingOnly || single {
            MailList(mails: mails, single: single, hasSidebar: sidebar)
              .frame(width: single ? geo.size.width : list)
              .transition(.move(edge: .leading).combined(with: .opacity))
            if !single {
              ColumnGrip(title: "调整邮件列表宽度", width: list, limits: 250...listLimit, preference: $preferredList)
                .zIndex(1)
            }
          }
          if !single { reader(single: false) }
        }
        .accessibilityHidden(nav.drawer || single && nav.phoneReading)
        .allowsHitTesting(!nav.drawer && (!single || !nav.phoneReading))

        if single && nav.phoneReading {
          reader(single: true)
            .transition(.move(edge: .trailing))
            .simultaneousGesture(
              DragGesture(minimumDistance: 25).onEnded { drag in
                if drag.startLocation.x < 36 && drag.translation.width > 65 {
                  nav.phoneReading = false
                }
              })
        }
        if nav.drawer {
          Color.black.opacity(0.22).ignoresSafeArea().onTapGesture { nav.drawer = false }
          MailSidebar(inDrawer: true)
            .frame(width: min(306, geo.size.width * 0.83))
            .shadow(color: .black.opacity(0.12), radius: 20)
            .transition(.move(edge: .leading))
            .gesture(
              DragGesture(minimumDistance: 25).onEnded { drag in
                if drag.translation.width < -60 { nav.drawer = false }
              })
        }
      }
      .background(Color.mailPaper.ignoresSafeArea())
      .animation(.easeOut(duration: 0.2), value: nav.drawer)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: nav.readingOnly)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: nav.phoneReading)
      .overlay(alignment: .bottom) { notice }
      .onChange(of: mails.map(\.id), initial: true) { _, ids in
        if let id = nav.selected, let i = ids.firstIndex(of: id) {
          lastSelection = i
          return
        }
        nav.selected = ids.isEmpty ? nil : ids[min(lastSelection, ids.count - 1)]
        nav.phoneReading = false
        if ids.isEmpty { nav.readingOnly = false }
      }
      .onChange(of: nav.selected) { _, id in
        lastSelection = mails.firstIndex { $0.id == id } ?? 0
      }
      .onChange(of: single) { _, _ in
        nav.phoneReading = false
        nav.readingOnly = false
        nav.drawer = false
      }
    }
    #if os(macOS)
      .ignoresSafeArea(.container, edges: .top)
      .background(shortcuts)
    #endif
    .overlay {
      if store.restoring {
        ZStack {
          Color.mailPaper.ignoresSafeArea()
          VStack(spacing: 17) {
            Image("Logo").resizable().frame(width: 64, height: 64)
            Text("正在从 iCloud 恢复邮箱…").font(.headline)
            ProgressView().controlSize(.small)
            Button("先使用本机数据") { store.skipRestore() }.buttonStyle(.borderless)
          }
        }.task {
          try? await Task.sleep(for: .seconds(6))
          if !Task.isCancelled { store.skipRestore() }
        }
      }
    }
    .task { HTMLBody.warmUp() }
    .task(id: watchKeys) {
      await store.monitorIMAP(watchKeys)
    }
    .task(id: scenePhase) {
      if scenePhase == .active { await store.monitorAccounts() }
    }
    .onChange(of: nav.panel?.id) { _, _ in
      if case .compose = nav.panel { store.composing = true } else { store.composing = false }
    }
    .environmentObject(nav)
    .tint(.mailBlue)
    .onChange(of: store.showExamples) { _, _ in
      nav.expanded = []
      nav.tagSections = []
      nav.allExpanded = true
      nav.select(store.box, in: store)
    }
    .onChange(of: store.box) { _, box in
      nav.select(box, in: store)
    }
    .sheet(item: $nav.panel) { panel in
      switch panel {
      case .manage, .settings: PreferencesView(store: store)
      case .edit(let account): EditAccountView(store: store, account: account)
      case .compose(let draft): ComposerView(store: store, draft: draft)
      case .image: PostcardView()
      }
    }
    .alert(
      "AnyEmail",
      isPresented: Binding(
        get: { store.problem != nil && nav.panel == nil },
        set: { if !$0 { store.problem = nil } }
      )
    ) {
      Button("知道了", role: .cancel) { store.problem = nil }
    } message: {
      Text(store.problem ?? "")
    }
  }

  private func listWidth(_ width: CGFloat, sidebar: Bool) -> CGFloat {
    if sidebar { return max(270, min(360, width * 0.298)) }
    return min(356, max(266, width * 0.36))
  }

  @ViewBuilder private func reader(single: Bool) -> some View {
    Group {
      if let item = store.mail(nav.selected), let account = store.account(item.accountID) {
        MessageReader(mail: item, owner: account, single: single).id(item.id)
      } else {
        ContentUnavailableView("选择一封邮件", systemImage: "envelope.open")
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.mailPaper)
  }

  @ViewBuilder private var notice: some View {
    if let notice = store.notice, nav.panel == nil {
      HStack(spacing: 14) {
        Text(notice.text).font(.callout)
        if let undo = notice.undo {
          Button("撤销") {
            store.notice = nil
            undo()
          }.buttonStyle(.plain).fontWeight(.bold)
        }
      }
      .foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 12)
      .background(Color(white: 0.15).opacity(0.96), in: RoundedRectangle(cornerRadius: 12))
      .shadow(color: .black.opacity(0.1), radius: 6)
      .padding(16)
      .task(id: notice.id) {
        try? await Task.sleep(for: .seconds(notice.undo == nil ? 3 : 6))
        if !Task.isCancelled && store.notice?.id == notice.id { store.notice = nil }
      }
    }
  }

  #if os(macOS)
    private func step(_ offset: Int) {
      let list = visible
      let index = (list.firstIndex { $0.id == nav.selected } ?? 0) + offset
      if list.indices.contains(index) { nav.open(list[index], in: store, compact: false) }
    }
    private var shortcuts: some View {
      Group {
        Button("写邮件") { nav.compose(in: store) }.keyboardShortcut("n")
        Button("查找") {
          nav.readingOnly = false
          nav.searchRequest += 1
        }.keyboardShortcut("k")
        Button("检查新邮件") { nav.refresh(store) }.keyboardShortcut("r", modifiers: [.command, .shift])
        Button("邮箱设置") { nav.panel = .settings }.keyboardShortcut(",")
        Button("上一封") { step(-1) }.keyboardShortcut(.upArrow, modifiers: [])
        Button("下一封") { step(1) }.keyboardShortcut(.downArrow, modifiers: [])
        Button("回复") {
          if let m = store.mail(nav.selected) {
            nav.reply(to: m)
          }
        }.keyboardShortcut("r")
      }.disabled(nav.panel != nil).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
  #endif
}


private struct ColumnGrip: View {
  let title: String
  let width: CGFloat
  let limits: ClosedRange<CGFloat>
  @Binding var preference: Double
  @State private var start: CGFloat?
  @State private var hovering = false

  private func resize(_ value: CGFloat) {
    preference = min(limits.upperBound, max(limits.lowerBound, value))
  }

  var body: some View {
    Divider().overlay {
      Capsule().fill(hovering || start != nil ? Color.accentColor : Color.secondary.opacity(0.4))
        .frame(width: 4, height: 40)
        .frame(width: isDesktop ? 10 : 24, height: nil)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
          .onChanged { event in
            if start == nil { start = width }
            resize((start ?? width) + event.translation.width)
          }.onEnded { _ in start = nil })
        .onTapGesture(count: 2) { preference = 0 }
        .onHover { over in
          hovering = over
          #if os(macOS)
          if over { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
          #endif
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(width)) 点")
        .accessibilityAdjustableAction { direction in resize(width + (direction == .increment ? 20 : -20)) }
    }
  }
}
