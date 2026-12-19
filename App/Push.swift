#if os(iOS)
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate {
  static let mail = MailStore()

  func application(_ app: UIApplication, didFinishLaunchingWithOptions options:
    [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    if !PushService.shared.links.isEmpty { app.registerForRemoteNotifications() }
    return true
  }

  func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken data: Data) {
    let hex = data.map { String(format: "%02x", $0) }.joined()
    Task { await PushService.shared.register(hex) }
  }

  func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    PushService.shared.status = "APNs 注册失败，请检查签名、推送权限和网络。"
  }

  func application(_ app: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any],
    fetchCompletionHandler finish: @escaping (UIBackgroundFetchResult) -> Void) {
    guard let route = info["anyemail"] as? String,
      let id = PushService.shared.links.first(where: { $0.value.route == route && !$0.value.removing })?.key
    else { finish(.noData); return }
    Task {
      do {
        let changed = try await Self.mail.backgroundInbox(id)
        finish(changed ? .newData : .noData)
      } catch { finish(.failed) }
    }
  }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class PushService: ObservableObject {
  struct Link: Codable, Equatable {
    var endpoint: URL
    var route = UUID().uuidString
    var removing = false
    var key: String { "push." + route }
  }
  static let shared = PushService()
  private let vault = AppleVault()
  private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
  @Published private(set) var links: [UUID: Link] = {
    guard let data = UserDefaults.standard.data(forKey: "push.links") else { return [:] }
    return (try? JSONDecoder().decode([UUID: Link].self, from: data)) ?? [:]
  }() {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(links), forKey: "push.links") }
  }
  @Published var status = ""
  private var token: String?
  private var busy = Set<UUID>()

  func enable(_ id: UUID, host: String, code: String) async {
    guard links[id] == nil, let url = URL(string: host), url.scheme == "https",
      url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      code.count >= 32, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) })
    else { status = "请填写 HTTPS 地址和至少 32 位的配对码。"; return }
    do {
      guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
        status = "请在系统设置中允许 AnyEmail 发送通知。"; return
      }
      let link = Link(endpoint: url.appendingPathComponent("v1/device"))
      try vault.put(code, key: link.key, synced: false)
      links[id] = link
      status = "等待设备注册…"
      if token != nil { await update(id) }
      else { UIApplication.shared.registerForRemoteNotifications() }
    } catch { status = error.localizedDescription }
  }

  func register(_ value: String) async {
    token = value
    for id in Array(links.keys) { await update(id) }
  }

  func forget(_ id: UUID) {
    guard let link = links[id], !busy.contains(id) else { return }
    try? vault.remove(link.key, synced: false)
    links[id] = nil
    status = "已移除本机配对，请在服务端确认撤销该设备。"
  }

  func disableRemoved(_ id: UUID) {
    guard links[id] != nil else { return }
    links[id]?.removing = true
    Task { await update(id) }
  }

  func update(_ id: UUID) async {
    guard let link = links[id], busy.insert(id).inserted else { return }
    defer {
      busy.remove(id)
      if let current = links[id], current != link { Task { await update(id) } }
    }
    do {
      guard let secret = try vault.read(link.key, synced: false) else {
        throw MailError("配对码不可用，请在服务端撤销旧设备。")
      }
      var request = URLRequest(url: link.endpoint, timeoutInterval: 12)
      request.httpMethod = link.removing ? "DELETE" : "PUT"
      request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(["route": link.route, "token": token ?? ""])
      let (_, response) = try await session.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 204 else {
        throw MailError("推送服务拒绝请求，请检查地址和配对码。")
      }
      if link.removing {
        try vault.remove(link.key, synced: false)
        links[id] = nil
        status = "已取消订阅"
      } else { status = "已注册新邮件通知" }
    } catch { status = error.localizedDescription }
  }
}

struct PushSettingsView: View {
  @ObservedObject var store: MailStore
  @ObservedObject private var service = PushService.shared
  @State private var host = ""
  @State private var code = ""
  @State private var selected: UUID?
  private var accounts: [MailAccount] { store.accounts.filter { $0.imap == true } }

  var body: some View {
    DisclosureGroup("后台新邮件通知") {
      VStack(alignment: .leading, spacing: 16) {
        Text("需要自托管推送服务。服务端独立监听邮箱，手机仅提交配对码、随机标识与设备令牌。通知不含发件人、主题或正文。").mailNote()
        if accounts.isEmpty { Text("请先添加 IMAP 账号。") }
        else {
          Picker("邮箱", selection: $selected) {
            ForEach(accounts) { a in Text(a.email).tag(Optional(a.id)) }
          }.onChange(of: selected) { _, _ in code = "" }
          if let id = selected {
            if let link = service.links[id] {
              Text(link.endpoint.host ?? "").font(.headline)
              Text(link.removing ? "等待服务端取消订阅" : "已配置设备配对")
              Button("重试注册") { UIApplication.shared.registerForRemoteNotifications() }
              Button("取消订阅", role: .destructive) { service.disableRemoved(id) }
              if link.removing {
                Button("仅清除本机配对", role: .destructive) { service.forget(id) }
                Text("仅清除本机配对不会撤销服务器上的设备，请在服务端另行移除。").mailNote()
              }
            } else {
              TextField("https://push.example.com", text: $host).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
              SecureField("推送服务配对码", text: $code)
              Button("开启通知") {
                Task { await service.enable(id, host: host, code: code); code = "" }
              }.buttonStyle(.borderedProminent)
            }
          }
        }
        Text(service.status).mailNote()
      }.textFieldStyle(.roundedBorder).padding(.vertical)
    }
    .padding(.vertical, 12)
    .onAppear { selected = accounts.first?.id }
  }
}
#endif
