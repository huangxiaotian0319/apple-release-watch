# Apple 更新监控（OpenWrt / iStoreOS）

在路由器上定时查询 Apple 的发布源，发现 iOS / macOS 有新的**正式版、RC、开发者测试版或公测版**时，
用 [Bark](https://github.com/Finb/Bark) 推送到手机。带一个 LuCI 页面，可以看状态、历史和手动操作。

一个 Lua 脚本加 cron，不需要 Docker，也不常驻进程。

![LuCI 页面](docs/images/luci-overview.png)

## 它查什么

每一轮用一次 `curl --parallel` 并行请求全部源，失败的源在同一轮内重试一次：

| 源 | 内容 |
|---|---|
| `apple-releases` | Apple 开发者网站的发布 RSS（请求带时间戳，绕过 5 分钟的 CDN 缓存） |
| `iOS-release`、`iOS-alternate-release`、`macOS-release` | 系统更新（OTA）目录里的正式版通道；“alternate” 是上一代大版本 |
| `iOS-developer-<大版本>`、`macOS-developer-<大版本>` | 开发者测试版通道 |
| `iOS-public-<大版本>`、`macOS-public-<大版本>` | 公测版通道 |

监控 iOS 18 及以上、macOS 15 及以上的大版本。通道 ID 表（`audiences.json`）每天从
[AppleDB](https://github.com/littlebyteorg/appledb) 更新一次，出现新的大版本会自动加入。

只请求公开的版本目录，不安装任何东西，也不需要 Apple 账号。OTA 查询用固定的参考机型
（iPhone16,1 和 Mac14,2），所以这是“有新版本了”的提醒，不保证每个机型和地区都能立刻收到。

## 怎么判断是什么版本

- 去重按**构建号**：RSS 和 OTA 发现同一个构建只推送一次，谁先发现谁推。开发者通道和公测通道分别推送。
- 测试版：OTA 资产带 `IsSeed` 标记、构建号以小写字母结尾，或文档 ID 含 beta。
- RC：测试通道里出现的非测试构建，并且正式版通道里**没有**它。正式版通道这一轮没查到时不下结论，
  留到下一轮。
- 首次运行只记录当前版本、不推送；之后才对新出现的构建推送。以后新增的大版本通道第一次出现时会推送。

## 时间

cron 每分钟调用一次 `run.sh --scheduled`，由脚本决定是否真的检查：北京时间 00:00–08:59 每分钟，
其余时间每 5 分钟。Apple 通常在北京时间凌晨发布。检测时间取决于源的发布时间和网络，这不是 Apple 的
实时推送。

## 需要什么

- OpenWrt / iStoreOS（实测 iStoreOS 25.12，x86/64），有 `lua`、Lua 模块 `luci.jsonc`、`curl` 7.66 以上、
  `logger`、cron。装了 LuCI 的系统一般都满足。
- 手机上的 Bark App 和它的设备 Key。
- 路由器能访问 `gdmf.apple.com`、`developer.apple.com`、`raw.githubusercontent.com` 和 `api.day.app`。

## 安装

把仓库拷到路由器上运行安装脚本：

```sh
scp -r . root@192.168.1.1:/tmp/apple-release-watch
ssh root@192.168.1.1 'sh /tmp/apple-release-watch/install.sh --bark-key 你的BarkKey'
```

安装脚本会：把脚本放到 `/root/apple-release-watch`，运行自检，安装 LuCI 页面，加入 cron，
然后做第一次检查（只建立基线，不推送）。已有的 `config.json`、`state.json`、`history.log` 会保留，
所以重复运行就是升级。

选项：`--no-luci` 不装页面，`--no-cron` 不加定时任务。不带 `--bark-key` 时，之后在 LuCI 页面里设置。

卸载：`sh uninstall.sh`（保留配置和历史）或 `sh uninstall.sh --purge`。

## LuCI 页面

重新登录 LuCI 后在 **服务 → Apple 更新监控**：

- 状态：是否在运行、最近一次检查、多少个源正常、Bark 是否已配置。
- 每个源当前提供的版本，失败的源显示错误。
- 事件记录，可筛选“只看新版本”“只看异常”。
- 按钮：立即检查、试运行（完整抓取和分类，但不推送也不记录）、发送测试推送、设置 Bark Key、
  暂停 / 恢复监控。

Bark Key 只写入、不回显。页面每 30 秒刷新。手机端：

![手机](docs/images/luci-mobile.png)

## 文件

| 路径 | 内容 |
|---|---|
| `/root/apple-release-watch/watch.lua` | 监控脚本 |
| `/root/apple-release-watch/run.sh` | cron 入口：时间判断、暂停开关、防重叠锁 |
| `/root/apple-release-watch/config.json` | Bark Key（权限 600） |
| `/root/apple-release-watch/state.json` | 已推送过的构建（去重状态） |
| `/root/apple-release-watch/history.log` | 事件记录，超过 256 KB 轮转为 `history.log.1` |
| `/root/apple-release-watch/disabled` | 存在时暂停定时检查 |
| `/root/apple-release-watch/apple-root.pem` | Apple Root CA，只用于校验 `gdmf.apple.com` |
| `/tmp/apple-release-watch/status.json` | 最近一次检查的结果 |

`apple-root.pem` 来自 `https://www.apple.com/appleca/AppleIncRootCertificate.cer`，SHA-256 指纹
`B0:B1:73:0E:CB:C7:FF:45:05:14:2C:49:F1:29:5E:6E:DA:6B:CA:ED:7E:2C:68:C5:BE:91:B5:A1:10:01:F0:24`。
路由器的系统信任库不会被修改。

事件记录的类型：

| 类型 | 含义 |
|---|---|
| `NOTIFY` | 发现新构建并已推送 |
| `ALSO` | 另一个源随后也看到了同一构建，附带晚了多少分钟 |
| `PUSH-FAIL` | 推送失败，下一轮重试（每个构建只记一次） |
| `SOURCE-DOWN` / `SOURCE-UP` | 某个源重试后仍失败 / 恢复 |
| `ALERT` | 某个源连续失败 30 分钟后的告警推送，以及恢复推送 |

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
- 只监控 iOS 和 macOS。

## 开发与测试

脚本是 Lua 5.1，只依赖路由器自带的 `luci.jsonc`。本机测试需要一个 Lua 5.1 解释器（`tests/run.sh` 顶部
的 `LUA` 路径，默认 `/tmp/arw-lua/src/lua`，用 lua.org 的 5.1.5 源码 `make` 即可）、python3 和 curl：

```sh
bash tests/run.sh
```

测试用 `tests/fixtures/live/` 里抓取的真实响应回放（升级不补发、正式版 / RC / 测试版分类、推送失败重试、
告警、时间判断、暂停、安装脚本），最后对 Apple 的真实接口做 5 次只读试运行。测试不会发送任何推送。

`tests/luci/jsonc.lua` 只是测试用的 `luci.jsonc` 替身。

## 许可

[MIT](LICENSE)。`audiences.json` 来自 [AppleDB](https://github.com/littlebyteorg/appledb)（MIT），
`apple-root.pem` 是 Apple 的公开根证书，说明见 [NOTICE.md](NOTICE.md)。本项目与 Apple 无关。

版本记录见 [CHANGELOG.md](CHANGELOG.md)。
