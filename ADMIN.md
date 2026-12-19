# AnyEmail 开发联调申请

你好，麻烦在 Apple 开发团队（Team ID `YOUR_TEAM_ID`）下，为 **AnyEmail** 新增一套独立的开发配置，用于 Mac、iPhone 和 iPad 之间的邮箱配置同步测试。当前只需要 Development 环境。

1. 请注册三端共用的显式 App ID，名称为 `AnyEmail`，Bundle ID 为 `com.anyemail.mail`。
2. 请创建专用容器 `iCloud.com.anyemail.mail`。在 AnyEmail 的 App ID 下启用 iCloud，选择 **Include CloudKit support**，关联这个新容器。
3. 如果使用手动签名，请生成以下两份开发描述文件，勾选我的 Apple Development 证书及对应测试设备。
   - iPhone 和 iPad 共用 `AnyEmail iOS Development`
   - Mac 使用 `AnyEmail Mac Development`

完成后请把两份开发描述文件发给我，或确认可以用 Xcode 自动签名。如果标识已被占用，麻烦告知最终注册的 Bundle ID 和容器 ID。需要补充测试设备 UDID 的话，我可以单独提供。谢谢！

---

## 管理员操作参考

- 组织团队可通过 App Store Connect 的 Users and Access 管理成员。[团队角色与权限](https://developer.apple.com/help/account/access/roles/) · [自动签名限制](https://developer.apple.com/help/account/access/automatic-signing-controls/)
- Account Holder 或 Admin 可以在 Certificates, Identifiers & Profiles 的 Identifiers 里[注册 App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/)、[创建 iCloud 容器](https://developer.apple.com/help/account/identifiers/create-an-icloud-container/)并[为 App ID 启用 iCloud 和 CloudKit](https://developer.apple.com/help/account/identifiers/enable-app-capabilities/)。
- 使用自动签名时，Xcode 可注册已连接的设备。若需管理员手动登记，请参考 [Apple 测试设备注册说明](https://developer.apple.com/help/account/devices/register-a-single-device/)。
- 三端使用同一团队、同一个 App ID 前缀和 Bundle ID，使用系统默认钥匙串访问组。当前版本不需要为其他应用设置共享钥匙串组，也不需要自建服务器或 CloudKit 服务端密钥。
