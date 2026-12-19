# AnyEmail 0.2 · 配置 iCloud 同步

同一位用户在 Mac、iPhone、iPad 上使用同一个 Apple 账号，即可在已签名的云端版之间同步邮箱配置。开发团队负责签名，用户用自己的 iCloud 登录设备。**邮箱授权码只在应用的钥匙串中保存**。请勿把它写进项目、构建参数或日志。

## 选择构建方案

| Xcode 方案 | 运行 / 归档 | 适用范围 |
| --- | --- | --- |
| `AnyEmail` | `Debug` / `Release` | 本机体验和模拟器调试。Mac 使用本地签名，设置页显示「仅本机」。 |
| `AnyEmail iCloud` | `CloudDebug` / `CloudRelease` | 启用 `ANYEMAIL_ICLOUD`，使用团队签名、CloudKit 和可同步的钥匙串。 |

两种方案使用同一份源码。若更换 Bundle ID，系统会将新包视为独立应用，旧包的本地邮件和草稿会留在原来的沙盒中。请保留原应用及其数据，首次从云端版开启同步时，在一台设备上完成邮箱配置。

## 首次签名

可以把[开发联调申请](ADMIN.md)转发给管理员。准备好 Team ID 和准确的 Bundle ID 后再填本地配置。工程按 `iCloud.<Bundle ID>` 自动推导容器名。

1. 在 Xcode 登录已加入 Apple Developer Program 且有权限配置 iCloud 的开发团队。为三端使用相同的显式 App ID。在项目根目录新建 `CloudSigning.local.xcconfig`，把下列占位值换成团队 ID 和已注册的 Bundle ID。这个文件由 `CloudSigning.xcconfig` 读取，已加入版本控制忽略列表。也可以通过同名的 `xcodebuild` 变量传入。

   ```xcconfig
   ANYEMAIL_TEAM = <开发团队 ID>
   ANYEMAIL_BUNDLE_ID = <三端共用的 Bundle ID>
   ```

2. 在 [Apple Developer 的标识符管理页](https://developer.apple.com/account/resources/identifiers/list) 注册 `iCloud.<三端共用的 Bundle ID>` 容器，将其关联到该 App ID 的 iCloud 服务并启用 CloudKit。云端方案的两个权限文件均已引用这个容器，Mac 还保留沙盒和出站网络权限。参见 [Apple 的 CloudKit 配置指南](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app)。
3. 用 Xcode 打开 `AnyEmail.xcodeproj`，选择 `AnyEmail iCloud`，在 `Signing & Capabilities` 核对云端配置的团队、自动签名和容器。让 Xcode 获取匹配权限的描述文件。三端使用相同 App ID 前缀和 Bundle ID，凭据使用系统的[默认钥匙串访问组](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)。若旧 App ID 使用不同前缀，请先核对两端完整的应用标识符。
4. 分别选中 My Mac 和已配对的 iPhone、iPad 运行。实测建议使用至少两台真实设备。各设备登录同一个 iCloud 账号，允许 AnyEmail 使用 iCloud，并在系统设置中打开「密码与钥匙串」同步。

## CloudKit 数据和发布

配置存放在每个用户私有数据库的默认记录区。记录类型为 `AnyEmailConfiguration`，记录名为 `accounts-v1`，唯一的业务字段为 `payload`，类型为 `Encrypted Bytes`。该字段保存账号配置与同步元数据。授权码、邮件正文、附件、草稿和邮件的已读状态均不写入此字段。

在开发环境首次保存同步配置后，进入 [CloudKit Console](https://icloud.developer.apple.com/) 检查 Development 数据结构。也可以直接按上述定义创建记录类型和字段。字段必须从创建时就使用加密类型，且无需索引。请参阅 [Apple 对加密字段的说明](https://developer.apple.com/documentation/cloudkit/encrypting-user-data)。

准备 TestFlight 或 App Store 版本前，在 CloudKit Console 将确认过的开发数据结构部署到 Production。部署仅迁移结构，开发环境的测试账号记录仍在原环境。请用生产签名的真机包重新测试。CloudKit [根据签名中的容器环境权限选择环境](https://developer.apple.com/documentation/cloudkit/ckcontainer)，只切换到 `CloudRelease` 无法保证访问生产环境。

## 双设备验收

1. 在设备 A 的「邮箱设置 → 同步」打开同步，添加一个可在多台设备使用的测试邮箱，确认该邮箱允许同步。点「立即同步」，检查状态和上次同步时间。
2. 在全新安装的设备 B 打开同环境的云端版。确认能恢复配置。CloudKit 和钥匙串可能先后到达，若看到等待授权的提示，先检查系统钥匙串同步、联网及解锁状态。等授权码到达后，验证 B 能收信并向自己的测试邮箱发信。
3. 在 A 修改显示名称、排序、默认发件账号和标签。将 B 切回前台或点「立即同步」，检查设置是否一致。另建一个关闭同步的账号，确认其配置不会出现在 B。
4. 用专门的测试账号检查 B 上「仅从本机移除」和恢复操作，确保 A 配置保持不变。再用测试数据验证全设备移除、断网后恢复和多端同时修改。同步按前台活动或手动刷新触发，不依赖后台推送。

如果服务商将授权码绑定到单台设备，其他设备仍需按服务商要求授权。无签名构建可用 `CODE_SIGNING_ALLOWED=NO` 检查编译，无法证明 CloudKit 和钥匙串的实际跨设备传输成功。
