# iPhone 与 iPad 的后台新邮件通知

推送需要一台常在线的可信主机。每个邮箱由一个 Python 进程通过 TLS 登录，使用只读 INBOX、IDLE 和 UIDNEXT 检查新邮件。无 IDLE 时每 90 秒检查。Node 通过 HTTP/2 向 APNs 发送通用提示和随机设备路由标识，通知中不含邮箱地址、发件人、主题或正文。首次运行只记录起点，UIDVALIDITY 变化时重设起点。按 UIDNEXT 增长判断可能把移回收件箱的邮件视为新信。

手机直接从邮箱服务器收信，向推送服务提交配对码、设备令牌和随机标识。服务端需要单独配置邮箱凭据，具备该凭据授予的全部邮箱权限，即使监听程序仅查询元数据。只在受信任的主机上部署。无需在客户端嵌入 APNs 密钥。

## 1. Apple 配置

1. 在 Developer 账号为实际 App ID 开通 Push Notifications，更新描述文件。Xcode 中设置正确的开发团队和唯一 Bundle ID。iCloud 方案还需按 [iCloud 指南](../ICLOUD.md) 配置团队与容器。
2. iOS 的 Push.entitlements 和 AnyEmail-iCloud.entitlements 都包含 aps-environment。MobileInfo.plist 启用了 Background Modes 中的 Remote notifications。检查最终签名应用的 entitlement 与 APNs 环境是否一致。开发签名通常使用沙盒，TestFlight 和商店包使用生产环境。
3. 创建支持目标环境和应用的 APNs 签名密钥，将下载的 .p8 放在服务器私有目录，记录 Key ID 和 Team ID。topic 必须完全匹配手机上安装的应用 Bundle ID。不同环境使用独立的服务实例、地址及状态文件。详见 [Apple 令牌认证说明](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns)。

## 2. 常驻服务

使用 Node.js 22 或更新版本和 Python 3.14 或更新版本，仅使用标准库。先执行离线测试。

```sh
node PushRelay/test.mjs
python3 -B PushRelay/test_watch.py
```

复制 [配置样例](config.example.json) 到 /etc/anyemail/config.json，替换全部示例值。为专用非管理员用户准备可读配置目录和可写的 /var/lib/anyemail。配置、凭据和状态文件限服务用户读取，目录权限 0700，文件权限 0600。请勿提交到版本库。每个邮箱的 id、配对码都应唯一，换邮箱使用新 id。passwordFile 中只放服务商授权码，Gmail 使用单独生成的应用专用密码。codeFile 用下面的命令在服务器上生成，避免在命令行或日志中出现真实凭据。

```sh
umask 077
openssl rand -hex 32 > /etc/anyemail/personal.code
node PushRelay/relay.mjs /etc/anyemail/config.json
```

使用服务管理器保持上述 Node 进程运行并自动重启，工作目录为项目根目录。每份状态文件仅运行一个实例。允许访问 IMAP 993、APNs 443 和 DNS。服务仅监听 127.0.0.1，外层必须使用受信任的 HTTPS 证书。以下 Caddy 示例仅公开注册路径。

```
push.example.com {
  handle /v1/device {
    reverse_proxy 127.0.0.1:8787
  }
  respond 404
}
```

在入口限制请求频率，不记录 Authorization 或请求体。状态文件包含邮箱地址、路由标识、APNs 设备令牌和同步位置，请限制访问。撤销配对码时停止服务，轮换 codeFile，清空对应账号的 devices 后重启，再逐台重新配对。密钥或邮箱凭据泄露时到相应服务提供方吊销。

## 3. 配对与真机验收

1. 在真机登录 IMAP 账号，进入「邮箱设置 → 同步 → 后台新邮件通知」，选择对应邮箱，填写 HTTPS 根地址和该邮箱的配对码，允许系统通知。每台设备分别配对。配对码保存在本机钥匙串。请核对服务端邮箱与手机所选邮箱一致。
2. 等到提示已注册，并确认服务端状态文件里有该账号的 cursor 和设备路由。把应用切到后台，用另一邮箱发送新邮件，确认收到「你有新邮件」并在打开应用后看见邮件，检查重复刷新不会产生重复副本。
3. 断网后恢复连接，再测试一次。服务端重连会比较上次保存的 UIDNEXT。取消订阅后确认设备从状态文件消失。服务不可达时稍后重试，单纯清除本机配对不会撤销服务器记录。
4. 分别在 Mac 与移动端保存、修改、发送同一份纯文本草稿，在另一端刷新并核对服务器草稿箱。测试断网保存后联网重试，确认没有重复版本。

系统通知使用 alert 和 content-available。系统决定是否调度后台下载，锁屏钥匙串不可用、后台刷新关闭、强制退出或网络异常均可能延迟内容更新。后台只尝试获取收件箱新邮件，完整同步在前台执行。参见 [Apple 后台更新说明](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app)。
