# Apple 更新监控（OpenWrt / iStoreOS）

[![CI](https://github.com/huangxiaotian0319/apple-release-watch/actions/workflows/ci.yml/badge.svg)](https://github.com/huangxiaotian0319/apple-release-watch/actions/workflows/ci.yml)

在路由器上定时查询 Apple 的发布源，发现 **iOS、iPadOS、macOS、watchOS、tvOS、visionOS、audioOS** 有新的**正式版、RC、开发者测试版或公测版**时，
用 [Bark](https://github.com/Finb/Bark) 推送到手机，每个 Bark 密钥可以单独选择接收哪些系统。带一个 LuCI 页面：选择监控哪些系统、管理 Bark 密钥、
看状态和历史、手动检查。

一个 Lua 脚本加 cron，不需要 Docker，也不常驻进程。

> **English summary.** A small Lua script for OpenWrt routers that polls Apple's developer release feed
> and software update catalog from cron and sends a [Bark](https://github.com/Finb/Bark) push when a new
> iOS, iPadOS, macOS, watchOS, tvOS, visionOS or audioOS build (release, RC, developer beta, public beta)
> appears. Includes a LuCI page with per-system switches and per-key Bark subscriptions.
> The page and the documentation are in Chinese.

![LuCI 页面](docs/images/luci-overview.png)

## 它查什么

每一轮用一次 `curl --parallel` 并行请求全部源，失败的请求在同一轮内最多重试两次：

| 源 | 内容 |
|---|---|
| `apple-releases` | Apple 开发者网站的发布 RSS（请求带时间戳，绕过 5 分钟的 CDN 缓存） |
| `<系统>-release`、`<系统>-alternate-release` | 系统更新（OTA）目录里的正式版通道；“alternate” 是上一代大版本（iOS / iPadOS 才有） |
| `<系统>-developer-<大版本>` | 开发者测试版通道 |
| `<系统>-public-<大版本>` | 公测版通道 |

| 系统 | 监控的大版本 | 查询时使用的参考机型 |
|---|---|---|
| iOS | 18 及以上 | iPhone 15 Pro（iPhone16,1） |
| iPadOS | 18 及以上 | iPad Pro 11 英寸 M4（iPad16,3），使用和 iOS 相同的通道 |
| macOS | 15 及以上 | MacBook Air M2（Mac14,2） |
| watchOS | 11 及以上 | Apple Watch Series 10（Watch7,8） |
| tvOS | 26 及以上 | Apple TV 4K 第三代（AppleTV14,1） |
| visionOS | 26 及以上 | Apple Vision Pro（RealityDevice14,1） |
| audioOS | 26 及以上 | HomePod mini（AudioAccessory5,1） |

七个系统都打开时一共 40 个源，一轮约 5–8 秒。tvOS 和 audioOS 同属一个发布序列（构建号相同），互相作证。通道 ID 表（`audiences.json`）每天从
[AppleDB](https://github.com/littlebyteorg/appledb) 更新一次，出现新的大版本会自动加入。

只请求公开的版本目录，不安装任何东西，也不需要 Apple 账号。OTA 查询用上表固定的参考机型，
所以这是“有新版本了”的提醒，不保证每个机型和地区都能立刻收到。

## 怎么判断是什么版本

- 去重按**系统 + 构建号**：RSS 和 OTA 发现同一个构建只推送一次，谁先发现谁推。开发者通道和公测通道分别推送；
  iOS 和 iPadOS 即使构建号相同也各推一条。
- 测试版：OTA 资产带 `IsSeed` 标记、构建号以小写字母结尾，或文档 ID 含 beta。
- RC：测试通道里出现的非测试构建，并且它不是已发布的版本。判断依据是正式版通道和 RSS（iOS 和 iPadOS 互相
  作证）；测试通道里仍挂着的、同一大版本下更旧的正式版不算 RC。正式版通道这一轮没查到时不下结论，留到下一轮。
- 首次运行只记录当前版本、不推送；之后才对新出现的构建推送。以后新增的大版本通道第一次出现时会推送。
- **打开一个系统**时同样先静默建立基线，不会把它现有的版本补推一遍；关掉再打开也是如此。

## 时间

cron 每分钟调用一次 `run.sh --scheduled`，由脚本决定是否真的检查：北京时间 00:00–08:59 每分钟，
其余时间每 5 分钟。Apple 通常在北京时间凌晨发布。检测时间取决于源的发布时间和网络，这不是 Apple 的
实时推送。

## 需要什么

- OpenWrt / iStoreOS（实测 iStoreOS 25.12，x86/64），有 `lua`、Lua 模块 `luci.jsonc`、`curl` 7.66 以上、
  `sha256sum`、`logger`、cron。装了 LuCI 的系统一般都满足。
- 手机上的 Bark App 和它的设备 Key。
- 路由器能访问 `gdmf.apple.com`、`developer.apple.com`、`raw.githubusercontent.com` 和 `api.day.app`。

## 安装

### 方式一：安装包（推荐）

从 [最新 Release](https://github.com/huangxiaotian0319/apple-release-watch/releases/latest) 下载安装包，拷到路由器上安装。
**选哪个格式，看路由器用哪个包管理器**（在路由器上运行 `which opkg apk` 或 `apk version` / `opkg --version` 看一眼）：

| 路由器系统 | 包管理器 | 下载 |
|---|---|---|
| OpenWrt 23.05 / 24.10 及更早的稳定版 | opkg | `.ipk` |
| OpenWrt 最新开发快照、iStoreOS 25.x | apk | `.apk` |

```sh
# 以 2.4.2 为例，按实际下载的版本替换文件名。opkg 体系：
opkg install apple-release-watch_2.4.2_all.ipk
# apk 体系（自己下载的包需要 --allow-untrusted）：
apk add --allow-untrusted apple-release-watch-2.4.2.apk
```

装好后重新登录 LuCI，在 **服务 → Apple 更新监控** 里填 Bark 密钥。安装包会自己加好 cron，
卸载或升级时 `config.json`、`settings.json`、`state.json`、`history.log` 都保留在 `/root/apple-release-watch`。

### 方式二：传统安装脚本

任何系统都适用，效果和安装包一致：

```sh
scp -r . root@192.168.1.1:/tmp/apple-release-watch
ssh root@192.168.1.1 'sh /tmp/apple-release-watch/install.sh --bark-url https://api.day.app/你的Key'
```

安装脚本会：把脚本放到 `/root/apple-release-watch`，运行自检，安装 LuCI 页面，加入 cron，
然后做第一次检查（只建立基线，不推送）。已有的 `config.json`、`settings.json`、`state.json`、`history.log`
会保留，所以重复运行就是升级。

| 选项 | 作用 |
|---|---|
| `--bark-url <链接>` | Bark 推送链接，可以重复写多个（多台设备）；`--bark-key <key>` 是官方服务器的简写 |
| `--systems iOS,macOS` | 只监控列出的系统（默认七个都监控） |
| `--no-luci` | 不安装 LuCI 页面 |
| `--no-cron` | 不加定时任务 |

推送地址和监控的系统之后都能在 LuCI 页面里改。

卸载：`sh uninstall.sh`（保留配置和历史）或 `sh uninstall.sh --purge`。

## 配置文件

一般不需要手改，LuCI 页面会写这两个文件；手改后下一轮检查生效。

`config.json`（权限 600）——Bark 密钥列表，每个密钥有链接、备注名和它接收的系统：

```json
{"bark_keys": [
  {"url": "https://api.day.app/你的Key", "name": "主力 iPhone", "systems": {}},
  {"url": "https://bark.example.com/另一个Key", "name": "备用机", "systems": {"visionOS": false, "audioOS": false}}
]}
```

`systems` 里写 `false` 的系统不会推给这个密钥；没写到的系统都会推送（`systems` 为空就是全部接收）。
写链接或只写 Key 都可以（只写 Key 表示官方服务器）；自建 Bark 服务器的链接也可以，包括内网的 http 地址。
旧格式 `{"bark_urls": [...]}` 和 `{"bark_key": "..."}` 仍然有效，其中的地址接收全部系统的推送。
某个系统没有任何密钥接收时，只记录构建，不记为已推送。无论部分还是全部地址失败，都只补发给原来失败且仍订阅的地址。
更改备注或排序不影响补发，删除或替换地址后不会把旧通知转给新设备。
合并推送时，每台设备只会看到它订阅的系统的条数和标题，没有匹配项就不推送。
待补发的版本和汇总保存在 `state.json`，只用地址摘要区分设备，不保存密钥。即使 Apple 已撤下也会重试，最长 7 天；
关闭对应系统会取消待发通知。失败后至少等 1、2、4、8… 分钟再试，间隔上限 1 小时，到期后在下一轮检查时补发。

`settings.json`——监控哪些系统，没有写到的系统视为打开：

```json
{"systems": {"iOS": true, "iPadOS": true, "macOS": true, "watchOS": false}}
```

## LuCI 页面

重新登录 LuCI 后在 **服务 → Apple 更新监控**：

- 状态：是否在运行、监控哪些系统、最近一次检查、多少个源正常、配置了几个 Bark 地址、多少条版本通知待补发。
- **监控的系统**：七个系统的开关，决定查询哪些系统，改动立即保存并马上检查一次。
- **Bark 推送密钥**：每行一个密钥，可以填备注名、单独勾选它接收哪些系统的推送，可以添加、删除，并发送测试推送。
- 每个源当前提供的版本，失败的源显示错误。
- 事件记录，可筛选“只看新版本”“只看异常”。
- 按钮：立即检查、试运行（完整抓取和分类，但不推送也不记录）、暂停 / 恢复监控。

Bark 链接在页面上明文显示，能登录路由器后台的人都能看到。页面每 30 秒刷新。手机端：

![手机](docs/images/luci-mobile.png)

## 文件

| 路径 | 内容 |
|---|---|
| `/root/apple-release-watch/watch.lua` | 监控脚本 |
| `/root/apple-release-watch/run.sh` | cron 入口：时间判断、暂停开关、防重叠锁 |
| `/root/apple-release-watch/config.json` | Bark 推送地址（权限 600） |
| `/root/apple-release-watch/settings.json` | 监控哪些系统 |
| `/root/apple-release-watch/state.json` | 已记录的构建（去重状态）及待重试的构建 |
| `/root/apple-release-watch/history.log` | 事件记录，超过 256 KB 轮转为 `history.log.1` |
| `/root/apple-release-watch/disabled` | 存在时暂停定时检查 |
| `/root/apple-release-watch/apple-root.pem` | Apple Root CA，只用于校验 `gdmf.apple.com` |
| `/tmp/apple-release-watch/status.json` | 最近一次检查的结果 |
| `/tmp/apple-release-watch/runs.log` | 每次检查一行（时间、源数量、失败的源、新版本数、耗时），在内存里，重启后清空 |

`apple-root.pem` 来自 `https://www.apple.com/appleca/AppleIncRootCertificate.cer`，SHA-256 指纹
`B0:B1:73:0E:CB:C7:FF:45:05:14:2C:49:F1:29:5E:6E:DA:6B:CA:ED:7E:2C:68:C5:BE:91:B5:A1:10:01:F0:24`。
路由器的系统信任库不会被修改。

事件记录的类型：

| 类型 | 含义 |
|---|---|
| `NOTIFY` | 发现新构建并已推送 |
| `ALSO` | 另一个源随后也看到了同一构建，附带晚了多少分钟 |
| `PUSH-FAIL` | 所有地址都推送失败，等待重试 |
| `PUSH-PARTIAL` | 部分地址未接受，只对这些地址重试 |
| `PUSH-RETRY` | 之前部分失败的推送已向一个或多个地址补发成功 |
| `SYSTEM-ON` / `SYSTEM-OFF` | 打开（并建立基线）/ 关闭了某个系统 |
| `SOURCE-DOWN` / `SOURCE-UP` | 某个源重试后仍失败 / 恢复 |
| `ALERT` | 某个源连续失败 30 分钟后的告警推送，以及恢复推送 |
| `STALE` | 发布源里新出现、但发布时间已超过 7 天的条目：只记录，不推送 |
| `FLOOD` | 发布源一次新增超过 20 个条目：合并成一条推送，全部记录 |

## 命令行

```sh
/root/apple-release-watch/run.sh               # 立即检查
/root/apple-release-watch/run.sh --dry-run     # 试运行，不推送、不写状态
/root/apple-release-watch/run.sh --test-push   # 发一条测试推送
/root/apple-release-watch/run.sh --self-test   # 自检（不联网）
cat /tmp/apple-release-watch/status.json
logread -e apple-release-watch
```

## 已知情况

- Apple 的 OTA 服务器偶尔返回证书错误或超时，RSS 偶尔返回 HTTP 500；通常一分钟内恢复，由轮内重试和
  下一轮吸收，历史里会留下 `SOURCE-DOWN` / `SOURCE-UP`。
- OTA 的正式版通道只覆盖最新和上一代大版本。更老的大版本（例如 iOS 18）的正式构建如果先出现在测试
  通道，可能先被标成 RC，等 RSS 列出后不会再推送一次正式版。
- Bark 已接受但回包丢失时，下一轮会重发，可能收到重复通知。
- Apple 的发布源（RSS）是一份带历史的列表。Apple 重建它时（2026-12-01：地址变更，条目从 51 个变成 272 个，
  最早到当年 5 月），里面会出现大量没有记录过的旧版本。发布时间超过 7 天的条目只记录、不推送；一次新增超过
  20 个条目时合并成一条推送。停机或暂停超过 7 天后，期间发布的版本因此不会补推。
- 发布源里的发布时间是 Apple 标注的时间，不等于 OTA 服务器实际放出更新的时间；监控记录的是自己第一次看到的时间。
  要核对某个时间段监控有没有在查，看 `runs.log`。
- watchOS 的正式版通道同时提供两条线（例如给老 iPhone 配对用的 watchOS 11 和最新的 watchOS），两条线的
  更新都会推送。
- 没有 Apple Silicon 之前机型的区分；tvOS/audioOS 没有 RSS 之外的公开测试通道区分（audioOS 没有开发者通道）。

## 开发与测试

脚本是 Lua 5.1，只依赖路由器自带的 `luci.jsonc`。本机测试需要一个 Lua 5.1 解释器、python3 和 curl：

```sh
LUA=lua5.1 bash tests/run.sh                 # LUA 默认是 /tmp/arw-lua/src/lua
SKIP_NETWORK=1 LUA=lua5.1 bash tests/run.sh  # 不访问 Apple
```

测试用 `tests/fixtures/live/` 里抓取的真实响应回放（升级不补发、正式版 / RC / 测试版分类、系统开关与静默基线、
多个 Bark 地址、推送失败重试、告警、时间判断、暂停、安装脚本），最后对 Apple 的真实接口做 5 次只读试运行。
测试不会发送任何推送。

`tests/luci/jsonc.lua` 只是测试用的 `luci.jsonc` 替身。

## 许可

[MIT](LICENSE)。`audiences.json` 来自 [AppleDB](https://github.com/littlebyteorg/appledb)（MIT），
`apple-root.pem` 是 Apple 的公开根证书，说明见 [NOTICE.md](NOTICE.md)。本项目与 Apple 无关。

版本记录见 [CHANGELOG.md](CHANGELOG.md)。
