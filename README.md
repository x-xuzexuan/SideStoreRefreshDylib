# SideStore 续签逻辑 → iOS dylib 提取包

这个包把 SideStore 的 **7 天 profile 续期**流程抽成了一个可注入的 Swift 动态库：

```text
SideStore 原有 refresh pipeline
  UpdateAppCertificate
  → VerifyCertificate
  → FetchProvisioningProfiles
  → CacheResignedMetadata
  → RefreshAppOperation（只安装新的 provisioning profile）
```

关键点：**SideStore 的 refresh 不重签 IPA，也不重装 App。**

免费 Apple 账户的签名证书通常有一年有效期，真正 7 天过期的是
provisioning profile。SideStore 在续签时只做：

1. 用 Apple 账户重新下载当前 App ID 的 provisioning profile；
2. 通过 `minimuxer`/`misagent` 把新的 profile 安装到设备；
3. 更新本地记录。

所以这个 dylib 不需要带 SideStore 的 UI、CoreData、商店和安装器，只留下：

- `SideSign`：Apple 登录、GSA/Xcode token、Developer Portal、profile 下载；
- `Minimuxer`：取 UDID、通过 `misagent` 安装 profile；
- 一层薄的 C ABI，方便 `dlopen`/`dlsym` 或直接链接。

## 目录

```text
sidestore-renewal-dylib/
├── Package.swift
├── include/sidestore_refresh.h
└── Sources/SideStoreRefreshDylib/
    ├── CAPI.swift
    ├── RenewalService.swift
    ├── TwoFactorGate.swift
    ├── MinimuxerSession.swift
    └── Models.swift
```

## 它提取了 SideStore 的哪一段

对应 SideStore 源码：

| SideStore 源码 | 作用 |
| --- | --- |
| `OperationStepDefinition.swift` 的 `static let refresh` | refresh 流程只有 5 步 |
| `FetchProvisioningProfilesOperation.swift` | 向 Apple 下载/生成新 profile |
| `RefreshAppOperation.swift:48-53` | 调用 `installProvisioningProfile` 安装 profile |
| `MinimuxerApi.swift:120` | `installProvisioningProfile(profile:)` |
| `DeveloperPortalProxy.swift:182-186` | `downloadProvisioningProfile` |

## C ABI

头文件在 [include/sidestore_refresh.h](include/sidestore_refresh.h)，导出 4 个函数：

```c
void sidestore_refresh_init(callback, context);
int32_t sidestore_refresh_login(request_json);
int32_t sidestore_refresh_submit_two_factor(response_json);
int32_t sidestore_refresh_start(request_json);
```

所有结果都通过 callback 的 JSON event 返回，callback 在后台线程触发，必须快速返回并自行复制字符串。

### 使用顺序

```c
#include "sidestore_refresh.h"

static void on_renewal_event(const char *json, void *context) {
    puts(json);
}

sidestore_refresh_init(on_renewal_event, NULL);

sidestore_refresh_login(
    "{\"apple_id\":\"you@example.com\","
    "\"password\":\"APPLE_APP_PASSWORD\","
    "\"save_password\":true,"
    "\"keychain_service\":\"sidestore.refresh\"}"
);
```

如果 Apple 要求 2FA，会收到：

```json
{"event":"two_factor_request","mode":"trustedDevice","error":null}
```

或者 SMS：

```json
{"event":"two_factor_request","mode":"sms","active_id":"1","phone_numbers":[{"id":"1","number":"+86 ..."}]}
```

从另一边提交验证码：

```c
sidestore_refresh_submit_two_factor("{\"type\":\"code\",\"code\":\"123456\"}");
```

登录成功后：

```json
{"event":"login_result","ok":true,"team_id":"TEAMID","teams":[...]}
```

执行续签：

```c
sidestore_refresh_start(
    "{"
    "\"bundle_id\":\"com.example.target.TEAMID\","
    "\"team_id\":\"TEAMID\","
    "\"udid\":\"00008150-XXXXXXXXXXXXXXXX\","
    "\"pairing_file_path\":\"/path/to/pairing/file\","
    "\"mount_path\":\"/tmp/sidestore-refresh\","
    "\"install\":true"
    "}"
);
```

成功事件：

```json
{
  "event": "refresh_result",
  "ok": true,
  "bundle_id": "com.example.target.TEAMID",
  "team_id": "TEAMID",
  "profile_uuid": "...",
  "profile_expires_at": 1799999999,
  "installed": true
}
```

如果传 `"install":false`，不会连接设备，只把新 profile 以 Base64 返回：

```json
{"event":"refresh_result","ok":true,"installed":false,"profile_base64":"..."}
```

这时可以让调用方自己的 `minimuxer` 或安装器去执行 `installProvisioningProfile`。

## 为什么 refresh 不需要重新签名

SideStore 的 refresh 步骤里没有 `resignApp`、`createIPA`、`installApp`：

```text
refresh =
  updateAppCertificate
  + verifyCertificate
  + fetchProvisioningProfiles
  + cacheResignedMetadata
  + refreshApp
```

只要 App 当前使用的开发证书仍然有效，新的 provisioning profile 安装到设备后，系统就会按新的 profile 到期时间验证这个 App。这样可以：

- 不重新下载 IPA；
- 不重新打包；
- 不替换 App 二进制；
- 不需要先结束 App 进程。

## 必要的运行条件

dylib 只能完成“已经有有效签名证书的 App 的 profile 续期”。运行前需要：

1. App 已经由同一个 Team 安装，且证书尚未过期或被撤销；
2. Apple 账户已登录，并保留可用的 GSA/Xcode token；
3. Apple Developer Portal 中存在对应的 App ID；
4. `install=true` 时，手机上有可用的 `10.7.0.1` loopback。**以下任选一种即可，彼此不是前置依赖**：
   - **SideStore 的 `EMProxy (WireGuard) Server` + WireGuard**：这条路径**不需要安装或运行 LocalDevVPN**；
   - LocalDevVPN（只适用于仍保留旧安装的设备）；
   - StosVPN（如果有已签名版本）；
   - Karing/Shadowrocket/Clash Mi 等配置了 `10.7.0.1` 回环的代理；
5. 有可用的 pairing file（RPPairing 或 lockdown pairing file 内容）；
6. `Minimuxer` 能找到手机的 RemotePairing 服务。

选用 SideStore + WireGuard 时，不需要 LocalDevVPN；但 **SideStore 必须保持运行**来响应 `127.0.0.1:51820` 上的 EMProxy 服务。SideStore 被挂起或杀掉后，WireGuard 虽然可能显示已连接，`10.7.0.1` 仍然没有应答。dylib 只要求存在一条可用的 `10.7.0.1` 回路，不关心这条回路由谁提供。

## 完整重签不在这个 dylib 里

SideStore 还有完整的 `install`/`resign` 流程，会：

- 下载 IPA；
- 解包；
- `AppBundleSigner.signApp` 重签；
- 重新打包 IPA；
- 安装新 App。

如果出现以下情况，只刷新 profile 不够，需要走完整的 SideSign + `Minimuxer.installIpa` 重签流程：

- 开发证书过期；
- 证书被撤销；
- 需要更换 Team；
- App ID、App Group、entitlements 发生变化；
- 需要升级 App 二进制。

本次提取的是 SideStore **日常 7 天续签实际使用的轻量 refresh 路径**，不是商店安装器。

## Release 产物说明与使用建议

在 [Releases](../../releases) 中提供的三个文件用途如下：

| 文件 | 大小 | 作用 | 注入方式 |
| --- | --- | --- | --- |
| `SideStoreRefreshLoader.dylib` | 约 68 KB | 通用轻量入口加载器（Objective-C）：任意 iOS App 内**摇一摇**唤起续签面板（抖音内自动保留「设置 → SideStore 续签」原生入口） | 注入到主二进制（`LC_LOAD_DYLIB`） |
| `SideStoreRefreshDylib.dylib` | 约 22.8 MB | 续签核心库 + 面板 UI（Swift / SideSign / Minimuxer） | 放入 `Frameworks/`，由入口按需加载 |
| `SideStoreRefreshDylib-ios-arm64.zip` | 约 9.9 MB | **完整合集包（推荐下载）**，内含上述两个 `.dylib` 及依赖 `OpenSSL.framework` | 解压后按上表配合使用 |

### 签名与启用建议

* **通用适用性**：本动态库不绑定特定 App，自动读取宿主 `Bundle.main.bundleIdentifier`。注入任意 iOS arm64 App 后，**摇一摇手机**即可唤起续签面板；若宿主为抖音，会自动适配到「设置 → SideStore 续签」入口。
* **建议使用 LCSign 签名与启用**：**LCSign** 自带专门的插件管理与启用开关，可直接管理注入与插件启停，配合 `SideStoreRefreshDylib-ios-arm64.zip` 使用更省心。
* 若使用其他工具手动注入：请将 `SideStoreRefreshLoader.dylib`、`SideStoreRefreshDylib.dylib` 与 `OpenSSL.framework` 一同放入 `Payload/<AppName>.app/Frameworks/`，主程序仅注入 `@rpath/SideStoreRefreshLoader.dylib`，重签安装后摇一摇（抖音内在「设置 → SideStore 续签」）开启开关即可使用。

## 编译

环境：macOS + Xcode 16+（SideSign 当前使用 Swift 6，设备侧需要 iOS 15+）。

依赖版本已经固定在 `Package.swift`：

- `SideStore/SideSign`：`752d1ef602aa792a432ffa1e71646dc1ecf7363c`
- `SideStore/minimuxer`：`f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb`

做法：

1. 在 macOS 上用 Xcode 打开 `Package.swift`；
2. 选择 `SideStoreRefreshDylib` 动态库 product；
3. 目标选择 Generic iOS Device 或你的手机；
4. 编译得到动态库，再按你已有的 dylib 注入方法处理签名和打包。

也可以把 `Sources/SideStoreRefreshDylib` 加入你现有的 Xcode dylib target，并保留相同的 SideSign/Minimuxer 依赖。

## 需要关注的工程点

- **Keychain**：默认 service 是 `sidestore.refresh`，可以按 App 修改。它保存 AuthSession、Team ID、Apple password（仅 `save_password=true` 时）和 Anisette 状态。
- **keychain access group**：dylib 没有写死 access group，使用宿主 App 默认 Keychain group。注入到不同签名的 App 时，必须使用该 App 的 keychain entitlement。
- **Anisette**：默认 `https://ani.sidestore.io`。如果 Apple 登录返回异常，先换 anisette server 再试。
- **2FA callback**：`sidestore_refresh_login` 的 Task 会在 2FA 挑战处挂起，直到调用 `sidestore_refresh_submit_two_factor`。
- **并发**：同一时间只跑一个 login 和一个 refresh；新的 login 会取消上一个尚未完成的 2FA continuation。
- **证书/App ID**：refresh 只查找已存在的 App ID，不会自动创建新的 App ID，也不会自动更新 App Group/feature。首次安装由完整重签流程完成。
- **日志**：回调 JSON 不包含密码、token 或 Base64 profile 以外的秘密；宿主自己的日志仍应避免记录 login 请求和 `profile_base64`。

## 来源与许可

本提取包基于：

- SideStore/SideStore 的 refresh pipeline 设计；
- SideStore/SideSign 的 Apple 登录、Developer Portal 和 profile 下载接口；
- SideStore/minimuxer 的 `installProvisioningProfile`。

SideStore 使用 AGPL-3.0，SideSign 使用 GPL-3.0。分发或集成时保留对应许可证和来源声明。
