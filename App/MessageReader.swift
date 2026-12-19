import SwiftUI
import WebKit

struct TagChoices: View {
  @EnvironmentObject private var store: MailStore
  let mail: Mail
  var body: some View {
    ForEach(store.tags, id: \.self) { tag in
      Button {
        store.update(mail.id) { $0.tag = tag }
      } label: {
        Label(tag.rawValue, systemImage: mail.tag == tag ? "checkmark" : "tag")
      }
    }
    if mail.tag != nil {
      Divider()
      Button("移除标签") { store.update(mail.id) { $0.tag = nil } }
    }
  }
}

struct MessageReader: View {
  @EnvironmentObject private var store: MailStore
  @EnvironmentObject private var nav: MailNavigation
  let mail: Mail
  let owner: MailAccount
  let single: Bool
  @StateObject private var paging = ReaderPaging()
  @State private var expanded = false
  @State private var plain = false
  @State private var images = false
  @State private var webHeight: CGFloat = 120
  @State private var failed = false
  @State private var unavailable = false
  @State private var retry = 0

  private var toolColor: Color { isDesktop ? Color.primary.opacity(0.74) : .blue }
  private var name: String {
    if mail.outgoing { return owner.demo ? "沈亦舟" : owner.name }
    return mail.contact.isEmpty ? mail.address : mail.contact
  }
  private var recipient: String { mail.outgoing ? mail.address : owner.email }

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { size in
        toolbar(narrow: size.size.width < 535)
          .frame(width: size.size.width)
      }.frame(height: (single ? 52 : 60) + (nav.readingOnly && isDesktop ? 28 : 0))
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(mail.title).font(.system(size: single ? 21 : 23, weight: .bold))
              .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            IconAction(
              mail.starred ? "取消星标" : "添加星标", mail.starred ? "star.fill" : "star",
              color: mail.starred ? .orange : .secondary
            ) {
              store.update(mail.id) { $0.starred.toggle() }
            }.alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 8 }
          }
          identity.padding(.top, 16)
          if expanded { details.padding(.top, 12) }
          content.padding(.vertical, 23)
            .task(id: retry) {
              guard mail.checkedHTML != true, mail.remote != nil, owner.imap == true else { return }
              do {
                try await store.restoreHTML(mail)
              } catch { if !Task.isCancelled { unavailable = true } }
            }
          if mail.attachment && !mail.postcard {
            Label("邮件含附件，当前版本仅显示正文。", systemImage: "paperclip")
              .font(.callout).foregroundStyle(.secondary).padding(.bottom, 16)
          }
          Divider()
          actions.padding(.top, 18)
        }.frame(maxWidth: 760, alignment: .leading).padding(.horizontal, single ? 21 : 32)
          .padding(.top, single ? 16 : 24).padding(.bottom, 28)
          .frame(maxWidth: .infinity)
          .background(ReaderScrollAnchor(paging: paging))
      }
        .background {
          HStack {
            Button("正文上一页") { paging.page(up: true) }.keyboardShortcut(.pageUp, modifiers: [])
            Button("正文下一页") { paging.page(up: false) }.keyboardShortcut(.pageDown, modifiers: [])
          }.disabled(nav.panel != nil || nav.drawer).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
    }
  }

  private func reply() { nav.reply(to: mail) }
  private func replyAll() { nav.replyAll(to: mail, in: store) }
  private func forward() { nav.panel = .compose(.response(to: mail, forward: true)) }

  private func move(_ folder: MailFolder) {
    if single { nav.phoneReading = false }
    store.move(mail, to: folder)
  }
  private func toolbar(narrow: Bool) -> some View {
    HStack(spacing: isDesktop ? 7 : 0) {
      if single {
        IconAction("返回列表", "chevron.left", color: .blue) { nav.phoneReading = false }
        Spacer(minLength: 0)
      } else if nav.readingOnly {
        Button { nav.readingOnly = false } label: {
          Label("退出专注", systemImage: "arrow.down.right.and.arrow.up.left")
            .labelStyle(.titleAndIcon).fixedSize()
        }.keyboardShortcut(.cancelAction).help("退出专注 (Esc)")
        Divider().frame(height: 18)
      } else {
        IconAction("专注阅读", "arrow.up.left.and.arrow.down.right", color: toolColor) {
          nav.readingOnly = true
        }
      }
      if mail.folder == .inbox {
        IconAction("归档", "archivebox", color: toolColor) { move(.archive) }
      } else if mail.folder == .trash || mail.folder == .archive {
        IconAction("恢复", "arrow.uturn.backward.circle", color: toolColor) {
          move(mail.originalFolder ?? .inbox)
        }
      }
      if mail.folder != .trash {
        IconAction("移到已删除", "trash", color: toolColor) { move(.trash) }
      }
      if !mail.outgoing {
        IconAction(
          mail.unread ? "标为已读" : "标为未读", mail.unread ? "envelope.open" : "envelope",
          color: toolColor
        ) {
          store.update(mail.id) { $0.unread.toggle() }
        }
      }
      if !single && !narrow {
        if isDesktop { Divider().frame(height: 18).padding(.horizontal, 4) }
        Menu {
          TagChoices(mail: mail)
        } label: {
          Image(systemName: mail.tag == nil ? "tag" : "tag.fill")
            .font(.system(size: isDesktop ? 16 : 18)).foregroundStyle(mail.tag?.color ?? toolColor)
            .frame(width: isDesktop ? 32 : 44, height: 44).contentShape(Rectangle())
        }.menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("设置标签").help("设置标签")
        Spacer(minLength: 0)
      }
      if !single && narrow { Spacer(minLength: 0) }
      if isDesktop {
        Button(action: reply) {
          Label(mail.folder == .drafts ? "编辑草稿" : "回复",
            systemImage: mail.folder == .drafts ? "square.and.pencil" : "arrowshape.turn.up.left")
            .labelStyle(.titleAndIcon).fixedSize()
        }.help(mail.folder == .drafts ? "编辑草稿" : "回复 (⌘R)")
      } else {
        Button(mail.folder == .drafts ? "编辑草稿" : "回复", action: reply)
          .frame(minWidth: 44, minHeight: 44)
      }
      if mail.folder != .drafts {
        if narrow {
          IconAction("回复全部", "arrowshape.turn.up.left.2", color: toolColor, action: replyAll)
        } else {
          Button("回复全部", action: replyAll)
        }
      }
      if !single && !narrow { IconAction("转发", "arrowshape.turn.up.right", color: toolColor, action: forward) }
      Menu {
        if mail.folder != .drafts { Button("回复全部", action: replyAll) }
        if single || narrow {
          Button("转发", action: forward)
          Menu("标签") { TagChoices(mail: mail) }
        }
        if !single {
          Button(nav.readingOnly ? "退出专注" : "专注阅读") { nav.readingOnly.toggle() }
        }
        Button(expanded ? "隐藏详细信息" : "查看详细信息") { expanded.toggle() }
        Button(store.largeText ? "标准字号" : "放大正文") { store.largeText.toggle() }
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold))
          .foregroundStyle(toolColor).frame(width: isDesktop ? 32 : 44, height: 44).contentShape(
            Rectangle())
      }.buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("更多操作").help("更多操作")
    }
    .padding(.horizontal, isDesktop ? 18 : 6)
    .frame(height: single ? 52 : 60)
    .padding(.top, nav.readingOnly && isDesktop ? 28 : 0)
  }

  private var identity: some View {
    HStack(spacing: 11) {
      if store.showAvatars {
        MailAvatar(
          key: mail.outgoing ? (owner.demo ? "me" : nil) : mail.avatar, name: name, size: 40)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 5) {
          Text(name).lineLimit(1).font(.system(size: isDesktop ? 14.5 : 16, weight: .semibold))
          if mail.outgoing { AccountBadge(owner: owner) }
        }
        Button {
          expanded.toggle()
        } label: {
          HStack(spacing: 5) {
            Circle().fill(owner.color).frame(width: 6, height: 6)
            Text("发给 " + recipient).lineLimit(1).truncationMode(.middle)
            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
          }
          .font(.system(size: isDesktop ? 12.5 : 13))
          .foregroundStyle(.secondary).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      Spacer(minLength: 0)
      VStack {
        Text(MailTime.stamp(mail.date)).foregroundStyle(.secondary)
          .font(.system(size: 12)).monospacedDigit().fixedSize()
        Spacer(minLength: 0)
      }.frame(height: 38)
    }
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("邮箱　\(owner.label) · \(owner.email)")
      Text("发件人　" + (mail.outgoing ? owner.email : mail.fromHeader ?? "\(name) <\(mail.address)>"))
      if !mail.outgoing && !mail.address.isEmpty { Text("回复地址　\(mail.address)") }
      Text("收件人　" + (mail.recipients?.joined(separator: ", ") ?? recipient))
      if let copies = mail.copies, !copies.isEmpty { Text("抄送　" + copies.joined(separator: ", ")) }
      Text("日期　" + mail.date.formatted(date: .numeric, time: .standard))
      if let tag = mail.tag { Label(tag.rawValue, systemImage: "tag").foregroundStyle(tag.color) }
    }
    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.secondary.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 17) {
      if mail.postcard {
        let blocks = mail.body.components(separatedBy: "\n\n")
        ForEach(Array(blocks.enumerated()), id: \.offset) { index, text in
          Text(text).textSelection(.enabled)
          if index == 1 {
            Button {
              nav.panel = .image
            } label: {
              Image("Postcard").resizable().aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).accessibilityLabel("放大查看京都初雪")
          }
        }
      } else if let html = mail.html, !failed {
        HStack {
          if !plain && !images && html.range(of: #"(?i)(?:https?:)?//"#, options: .regularExpression) != nil {
            Button("显示外部图片") { images = true }
              .help("加载外部图片可能让发件人知道你打开了这封邮件")
          }
          Spacer()
          Button(plain ? "图文模式" : "纯文本") { plain.toggle() }
        }.font(.callout).buttonStyle(.borderless)
        if plain {
          Text(verbatim: mail.body).textSelection(.enabled)
        } else {
          HTMLBody(html: html, images: images, large: store.largeText,
            height: $webHeight, failed: $failed)
            .frame(maxWidth: .infinity).frame(height: webHeight)
            .background(.white).clipShape(RoundedRectangle(cornerRadius: 6))
        }
      } else if mail.checkedHTML != true && mail.remote != nil && owner.imap == true &&
        mail.popHost == owner.popSource && mail.draftRevision == nil && !unavailable && !plain {
        HStack {
          ProgressView().controlSize(.small)
          Text("正在获取图文正文…").foregroundStyle(.secondary)
          Spacer()
          Button("查看纯文本") { plain = true }.buttonStyle(.borderless)
        }.font(.callout)
      } else {
        if unavailable {
          Button("原文暂不可用，重新获取") { unavailable = false; plain = false; retry += 1 }.font(.callout)
        }
        Text(verbatim: mail.body).textSelection(.enabled)
      }
    }
    .font(.system(size: (isDesktop ? 14.5 : 16) + (store.largeText ? 3 : 0)))
    .lineSpacing(7).fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var actions: some View {
    HStack(spacing: 10) {
      Button(action: reply) {
        Label(
          mail.folder == .drafts ? "编辑草稿" : "回复",
          systemImage: mail.folder == .drafts ? "square.and.pencil" : "arrowshape.turn.up.left"
        )
        .frame(minWidth: 66)
      }
      if mail.folder != .drafts {
        Button("回复全部", action: replyAll)
        Button(action: forward) {
          Label("转发", systemImage: "arrowshape.turn.up.right").frame(minWidth: 66)
        }
      }
    }.buttonStyle(.bordered).controlSize(.regular).labelStyle(.titleOnly)
  }
}

enum MailTime {
  private static func clock(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }

  static func row(_ date: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(date) || cal.isDateInYesterday(date) { return clock(date) }
    return date.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits))
  }

  static func stamp(_ date: Date) -> String {
    let cal = Calendar.current
    let day =
      cal.isDateInToday(date)
      ? "今天"
      : cal.isDateInYesterday(date)
        ? "昨天" : date.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits))
    return day + " " + clock(date)
  }
}

struct PostcardView: View {
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(spacing: 15) {
      HStack {
        Text("京都初雪.jpg").font(.headline)
        Spacer()
        IconAction("关闭预览", "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Image("Postcard").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
    }
    .padding(20)
    #if os(macOS)
      .frame(width: 780)
    #endif
  }
}

#if os(macOS)
@MainActor private final class ReaderPaging: ObservableObject {
  weak var anchor: NSView?
  func page(up: Bool) {
    guard let scroll = anchor?.enclosingScrollView else { return }
    let clip = scroll.contentView
    var bounds = clip.bounds
    bounds.origin.y += (up == clip.isFlipped ? -1 : 1) * max(1, bounds.height - 48)
    clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
    scroll.reflectScrolledClipView(clip)
  }
}

private struct ReaderScrollAnchor: NSViewRepresentable {
  let paging: ReaderPaging
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    paging.anchor = view
    return view
  }
  func updateNSView(_ nsView: NSView, context: Context) { paging.anchor = nsView }
}

// The HTML view already has its full document height. Always scroll the reader.
private final class MailWebView: WKWebView {
  override func scrollWheel(with event: NSEvent) {
    if let outer = enclosingScrollView { outer.scrollWheel(with: event) }
    else { super.scrollWheel(with: event) }
  }
}
typealias BodyRepresentable = NSViewRepresentable
#else
@MainActor private final class ReaderPaging: ObservableObject {
  weak var anchor: UIView?
  func page(up: Bool) {
    var parent = anchor?.superview
    while let view = parent {
      if let scroll = view as? UIScrollView {
        let top = -scroll.adjustedContentInset.top
        let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let step = max(1, scroll.bounds.height - 48)
        let y = max(top, min(end, scroll.contentOffset.y + (up ? -step : step)))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: !UIAccessibility.isReduceMotionEnabled)
        return
      }
      parent = view.superview
    }
  }
}

private struct ReaderScrollAnchor: UIViewRepresentable {
  let paging: ReaderPaging
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    paging.anchor = view
    return view
  }
  func updateUIView(_ view: UIView, context: Context) { paging.anchor = view }
}

private typealias MailWebView = WKWebView
typealias BodyRepresentable = UIViewRepresentable
#endif

struct HTMLBody: BodyRepresentable {
  let html: String
  let images: Bool
  let large: Bool
  @Binding var height: CGFloat
  @Binding var failed: Bool

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var parent: HTMLBody
    var loaded = false
    init(_ parent: HTMLBody) { self.parent = parent }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard message.frameInfo.isMainFrame, let value = message.body as? Double, value.isFinite else { return }
      if value > 60000 { parent.failed = true; return }
      let next = max(48, ceil(value))
      if abs(parent.height - next) >= 1 { parent.height = next }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard let url = action.request.url else { decisionHandler(.cancel); return }
      if url.absoluteString == "about:blank", action.targetFrame?.isMainFrame == true {
        decisionHandler(.allow)
        return
      }
      decisionHandler(.cancel)
      guard action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme?.lowercased()) else { return }
      #if os(macOS)
        NSWorkspace.shared.open(url)
      #else
        UIApplication.shared.open(url)
      #endif
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      if (error as NSError).code != NSURLErrorCancelled { parent.failed = true }
    }
  }

  // Keep one blank renderer ready. Never recycle a view containing another message.
  @MainActor private static var spare: WKWebView?
  @MainActor static func warmUp() {
    guard spare == nil else { return }
    let view = newBrowser()
    view.loadHTMLString("<!doctype html><body></body>", baseURL: nil)
    spare = view
  }

  @MainActor private static func newBrowser() -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    return MailWebView(frame: .zero, configuration: configuration)
  }

  private func makeBrowser(_ context: Context) -> WKWebView {
    let view = Self.spare ?? Self.newBrowser()
    Self.spare = nil
    Task { @MainActor in
      await Task.yield()
      Self.warmUp()
    }
    let scripts = view.configuration.userContentController
    scripts.add(context.coordinator, contentWorld: .defaultClient, name: "bodyHeight")
    // Only our isolated sizing script runs. The mail document cannot access its bridge.
    let measure = """
      const body = document.body;
      const size = () => {
        const scale = Math.min(1, document.documentElement.clientWidth / Math.max(1, body.scrollWidth));
        body.style.transformOrigin = 'top left';
        body.style.transform = 'scale(' + scale + ')';
        window.webkit.messageHandlers.bodyHeight.postMessage(Math.ceil(body.scrollHeight * scale));
      };
      new ResizeObserver(size).observe(body);
      window.addEventListener('load', size);
      window.addEventListener('resize', size);
      size();
      """
    scripts.addUserScript(WKUserScript(source: measure, injectionTime: .atDocumentEnd,
      forMainFrameOnly: true, in: .defaultClient))
    view.navigationDelegate = context.coordinator
    #if os(iOS)
      view.scrollView.isScrollEnabled = false
      view.scrollView.contentInsetAdjustmentBehavior = .never
    #endif
    return view
  }

  private func render(_ web: WKWebView, _ context: Context) {
    let coordinator = context.coordinator
    guard !coordinator.loaded || coordinator.parent.images != images ||
      coordinator.parent.large != large || coordinator.parent.html != html else { return }
    coordinator.parent = self
    coordinator.loaded = true
    let source = """
      <!doctype html><html><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data: \(images ? "https:" : ""); base-uri 'none'; form-action 'none'; frame-src 'none'; object-src 'none'">
      <meta name="referrer" content="no-referrer"><meta http-equiv="x-dns-prefetch-control" content="off">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <style>
      html {overflow:hidden!important; background:white; color:#222; color-scheme:light}
      body {margin:0!important; padding:8px!important; box-sizing:border-box; overflow-wrap:anywhere;
        height:auto!important;min-height:0!important;font: \(large ? 19 : 16)px/1.55 -apple-system,sans-serif;}
      img,table {max-width:100%!important} img {height:auto!important}
      iframe,form,object,embed,video,audio {display:none!important}
      \(images ? "" : "img:not([src^='data:']) {display:none!important}")
      </style></head>
      \(html)
      """
    web.loadHTMLString(source, baseURL: nil)
  }

  #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { makeBrowser(context) }
    func updateNSView(_ view: WKWebView, context: Context) { render(view, context) }
  #else
    func makeUIView(context: Context) -> WKWebView { makeBrowser(context) }
    func updateUIView(_ view: WKWebView, context: Context) { render(view, context) }
  #endif
}
