# Mihomo Wi-Fi Auto Switcher

[English](README.md) | **简体中文**

在 macOS 切换 Wi-Fi 时，自动选择 Mihomo 的逻辑配置分支和节点。面向 Clash Verge Rev，全程使用 Mihomo 本地 Unix Socket/API，不点击 UI，也不依赖屏幕自动化。

另有一个默认关闭的可选层：**本地网络接入 adapter**。它只承接你自己审计过的本机逻辑；仓库不会内置 VPN、TUN、系统代理、浏览器、公司网络或任何厂商特定规则。协议见 [adapter 说明](docs/network-access-adapter.md)。

它解决的是这样一类通用需求：

```text
指定 Wi-Fi
  -> 主配置
  -> 固定节点

其他可识别 Wi-Fi
  -> 按新鲜的剩余额度均衡两个备用订阅
  -> 按美国、新加坡、其他允许地区逐层容灾
  -> 在每个订阅/地区分支内并发探测并选择可达节点
```

本仓库不包含任何真实 Wi-Fi、订阅、节点、服务器、凭据、网络指纹或用户路径。示例和测试数据全部是合成内容。

## 为什么不直接点击 Clash Verge

UI 自动点击不耐重启，也很难区分“卡片看起来切了”和“实际流量真的走了预期线路”。本项目把主分支与多个订阅/地区备用分支合成一个仅存在于本机 application-data 目录的运行时配置，再通过 Mihomo API 切换内部 selector group。

因此 Clash Verge 可见的 profile 卡片可能不变化。真正的运行时真值是：

- 当前网络被识别为 `primary` 还是 `other`；
- Mihomo 实际选中的 branch；
- branch 内实际选中的 node；
- 新鲜的 delay probe；
- 可选的、通过本地代理发出的 HTTP 204 探测。

## 安全边界

- 默认只读或 dry-run。
- 任何 Mihomo 在线修改都必须显式加 `--live`。
- SSID 为空、被系统脱敏或无法读取时 fail closed，绝不会擅自当成“其他 Wi-Fi”。
- 生成的 Mihomo YAML 只写到 Clash Verge application-data 目录，权限为 `0600`，不会进入仓库。
- 真实配置 `config/config.json` 已被 Git 忽略。
- 默认日志不记录原始 SSID 和节点名。
- watcher 使用进程锁，避免两个循环同时改线路。
- `pause` 会写入持久人工接管状态，优先级高于 watcher，并可跨登录/重启保持。
- 线路写入另有互斥锁；`pause` 返回时，不会遗留仍在执行或刚要开始的自动写入。
- `resume --live` 会分别为每个已配置层完成新的 apply 与读回；失败的层退回 manual hold，但不会停掉已经恢复的另一层。
- 连续 probe/apply/readback 失败会打开熔断并进入 manual，而不是无限重试。
- Mihomo 路由与可选网络接入 adapter 各有独立的 auto/manual、锁、退避和熔断；一层失败不会停掉另一层。
- adapter 只有在显式启用、状态可读、允许动作且确实不一致时才会被调用；不满足时 fail closed。
- `rollback --live` 可以重新加载 Clash Verge 原始生成配置并恢复固定节点。

使用 live 模式前请先读 [SECURITY.md](SECURITY.md)。

## 环境要求

- macOS
- Clash Verge Rev，且使用 Mihomo 内核
- Clash Verge 已缓存一个主 profile 和至少两个备用 remote profile
- `curl`、`jq`、Ruby
- LaunchAgent 管理器和可选 adapter runner 额外需要 Python 3
- 可选菜单栏控制中心需要 Xcode Command Line Tools（`swiftc`）

可通过 Homebrew 安装：

```bash
brew install jq ruby python
```

默认 Mihomo Socket 是 `/tmp/verge/verge-mihomo.sock`。如果本机不同，在私有配置中修改。

## 快速开始

先创建不会提交到 Git 的本地配置：

```bash
cp config/config.example.json config/config.json
chmod 600 config/config.json
```

把以下占位符替换为你自己的值：

- `PRIMARY_WIFI`：指定 Wi-Fi 的精确 SSID。
- `PRIMARY_PROFILE`：主配置在 Clash Verge 中的名称。
- `PRIMARY_SELECTOR_GROUP`：包含固定节点的 selector group。
- `PRIMARY_NODE`：指定 Wi-Fi 下固定选择的节点。
- `FALLBACK_PROFILE_A`、`FALLBACK_PROFILE_B`：两个参与额度均衡的备用配置。
- 每个备用配置的稳定 `id`、唯一 `node_prefix` 和三个地区 group 名。
- `regions.patterns`：识别美国、新加坡节点的正则；未匹配但允许的节点进入 `other`。
- `regions.excluded_name_pattern`：无论健康与否都不能进入候选集的节点名称正则。
- `balance.deadband_gib` 和 `balance.emergency_reserve_gib`：分别控制防抖区和独立保命额度。
- `network_access.enabled`：默认保持 `false`；只有你已有单独审计过的本地 adapter 时才启用，具体协议见 [docs/network-access-adapter.md](docs/network-access-adapter.md)。

先用模拟 SSID 验证策略，不碰 Mihomo：

```bash
./bin/mihomo-wifi-switcher dry-run --ssid PRIMARY_WIFI
./bin/mihomo-wifi-switcher dry-run --ssid PUBLIC_WIFI
```

构建并校验本地运行时配置；这一步会写私有 YAML，但不会在线加载：

```bash
./bin/mihomo-wifi-switcher prepare
```

做一次真实应用与严格读回：

```bash
./bin/mihomo-wifi-switcher apply --live
./bin/mihomo-wifi-switcher quota
./bin/mihomo-wifi-switcher health
./bin/mihomo-wifi-switcher status
```

一次性验证通过后，再安装开机自动恢复：

```bash
./bin/manage-launch-agent render > /tmp/mihomo-wifi-auto-switcher.plist
plutil -lint /tmp/mihomo-wifi-auto-switcher.plist
./bin/manage-launch-agent install --live
./bin/manage-launch-agent status
```

生成的 LaunchAgent 使用 `RunAtLoad + KeepAlive`。即使 watcher 比 Clash Verge/Mihomo 更早启动，它也会留在进程内等待 Socket/API 就绪，不会因为一个过短的启动窗口就退出。

### 从旧版单备用配置升级

本版本使用配置 schema v2，不会猜测旧的单个 `profiles.fallback` 应该如何映射成两个订阅。请以当前 `config/config.example.json` 为模板：保留并迁移主配置字段，在 `profiles.fallbacks` 下至少增加两个条目，为每个订阅配置唯一 prefix/group，再配置 `balance` 与 `regions`。重新安装或恢复 watcher 前，依次完成 `dry-run`、`prepare` 和一次带读回的 `apply --live`。

可选安装一个可发现的菜单栏控制中心：

```bash
./bin/manage-control-center render > /tmp/mihomo-wifi-control-center.plist
plutil -lint /tmp/mihomo-wifi-control-center.plist
./bin/manage-control-center install --live
./bin/mihomo-wifi-control status | jq .
```

安装后，Spotlight 中会出现 **Mihomo Wi-Fi Control Center**。菜单把 **Mihomo 路由** 与可选的 **网络接入 adapter** 分成两个清晰的控制区，并在各自处展示人工接管指引。菜单里的“退出”会先暂停两层并停掉 watcher；重新打开只恢复 UI，不会顺便恢复自动切换。

## 人工接管与实际运行真值

日常操作统一从 `bin/mihomo-wifi-control` 进入：

```bash
# 同时查看控制权、watcher、Mihomo 实际 branch/node、系统代理、
# 活动连接与控制中心状态。
./bin/mihomo-wifi-control status | jq .

# 全局安全暂停：两层都进入人工接管，并 disable/bootout watcher。
./bin/mihomo-wifi-control pause

# 只重新打开菜单栏；不会恢复自动化。
./bin/mihomo-wifi-control open

# 全局恢复：启动 watcher，并分别尝试恢复所有已配置层；失败时只让该层保持 manual。
./bin/mihomo-wifi-control resume --live

# 只暂停 Mihomo 路由；随后在 Clash/Mihomo 里手动选 profile/node。
./bin/mihomo-wifi-control pause-route
./bin/mihomo-wifi-control resume-route --live

# 只暂停可选 adapter；随后在 adapter 或它自己的应用里手动操作。
./bin/mihomo-wifi-control pause-network
./bin/mihomo-wifi-control resume-network --live

# 先暂停 watcher，再退出并隐藏菜单栏控制中心。
./bin/mihomo-wifi-control quit
```

人工接管不是简单 kill 一个 PID，而是写入 runtime 下的私有 `operator-mode.json`。它兼容旧的路由状态，并新增彼此独立的 `route_mode` 和 `network_mode`。即使 watcher 被 launchd 重新拉起，也会尊重每一层的 manual。路由和 adapter 各有互斥锁，因此 `pause` 不会在旧的在线动作仍在执行时提前宣告成功。

日常记法很简单：**想在 Clash/Mihomo 手动调 profile/node，先暂停“Mihomo 路由”；想手动调 VPN、系统设置或其他接入方式，先暂停“网络接入 adapter”，然后去它自己的工具里调。** 分层命令不会启停 launchd；全局 `pause/resume` 才负责 watcher 生命周期。

`status` 会刻意分开呈现四类可能互相不一致的状态：

1. Wi-Fi 策略预期的 branch；
2. Clash Verge UI 中可见的 profile 卡片；
3. Mihomo API 读到的实际 selector branch 和 node；
4. 系统代理与 Mihomo 当前活动连接。

Clash Verge 卡片不是线路真值。`truth` 对象来自 Mihomo Unix Socket/API，包含来源、置信度和策略一致性读回；进程存在、菜单显示绿色或 wrapper 命令成功，都不会被当成实际流量已切换的证明。

## 命令

| 命令 | 是否修改 | 作用 |
|---|---:|---|
| `dry-run [--ssid SSID]` | 否 | 展示预期配置、分支与选点策略。 |
| `identity [--ssid SSID]` | 否 | 只返回是否识别成功以及 `primary/other`，不打印 SSID。 |
| `prepare` | 只写本地文件 | 构建并校验私有运行时 YAML，不加载。 |
| `prepare --live` | 是 | 构建、校验并加载运行时 YAML。 |
| `status` | 否 | 读当前网络分类、Mihomo 状态、branch 与 node。 |
| `health` | 否 | 严格验证预期 branch、node、delay 和可选 HTTP 204；不一致时返回非零。 |
| `pause [--reason TEXT]` | 只改控制状态 | 全局暂停两层，等待正在执行的在线动作结束；通过 control CLI 时也会停 watcher。 |
| `resume --live` | 是 | 分别恢复已配置层；若有一层失败，直接调用 switcher 会以非零状态返回 `resume_partial`，失败层退回 manual，另一层可继续 auto。 |
| `pause-route [--reason TEXT]` | 只改控制状态 | 只暂停 Wi-Fi 驱动的 Mihomo profile/node 变更；随后在 Mihomo 兼容客户端里手动选线路。 |
| `resume-route --live` | 是 | 完成一次 Mihomo 在线读回后，只恢复路由层 auto。 |
| `apply-route-once --live` | 是 | 单次应用 Wi-Fi 路由策略，保持路由层当前的 auto/manual 不变。 |
| `pause-network [--reason TEXT]` | 只改控制状态 | 只暂停可选本地网络接入 adapter。 |
| `resume-network --live` | 本地 adapter | 验证 adapter、必要时在线 apply 并读回后，只恢复网络接入层 auto。 |
| `apply-network-once --live` | 本地 adapter | 单次调用 adapter `--live` 并要求新鲜一致读回，保持其当前 auto/manual 不变。 |
| `apply --live` | 是 | 执行一次 reconcile，并读回 branch 与 node。 |
| `watch --live` | 是 | 长驻监测网络与运行时漂移。 |
| `rollback --live` | 是 | 恢复 Clash Verge 原始配置和固定节点。 |

所有命令都支持 `--config PATH`。`dry-run`、`identity`、`status`、`health`、`apply` 还支持 `--ssid SSID`，方便在不切换真实 Wi-Fi 时测试策略。这个参数只证明策略/API 逻辑，不等于完成了物理网络切换验收。

LaunchAgent 管理器支持：

```text
render
install --live
start --live
stop --live
pause
resume --live
status
uninstall --live
rollback --live
```

`pause` 会持久进入 manual、disable/bootout 服务并读回三层状态。`resume --live` 先让 watcher 在 manual 下启动，再分别完成各层可验证 apply；部分失败时，只让失败层保持 manual，已恢复的层仍可由 watcher 维护。`uninstall --live` 不直接丢弃 plist，而是移动到私有 runtime 下的可恢复备份。`rollback --live` 会先进入 manual 并停 watcher，再恢复 Clash Verge 原始配置。

## 冷启动与自动恢复

macOS 不保证登录项的启动顺序。watcher 可能先启动，而 Mihomo 的 Socket 和初始配置几十秒后才出现。本项目会：

- 在进程内持续等待 Mihomo 就绪；
- 每次等待使用有界间隔，避免忙循环；
- 网络变化后等待 settle；
- reconcile 失败后进入 cooldown；
- 连续失败达到 `watch.max_consecutive_failures`（默认 `3`）后打开熔断，持久进入人工接管；
- SSID 不可读时 fail closed 并继续等待；
- runtime wrapper 丢失时重建；
- branch 或固定节点漂移时重新选择；
- 备用节点从 group 中消失时重新测速选点；
- profile cache 更新后重新构建运行时配置。
- 额度元数据变化后重新评估订阅顺序。
- 周期健康探测失败后重新选择可达线路。

如果路由层处于 manual、但 adapter 层处于 auto，watcher 仍会继续维护 adapter，不会因为 Mihomo Socket 尚未就绪而一起停住。

这也解释了为什么“进程启动了”不等于“业务成功”。最终应以 `health` 对 branch、node 和探测结果的读回为准。

熔断后不会自动猜另一个 profile 或地区。只有显式执行 `resume --live`，并且新的 apply/readback 成功，失败计数才会清零并重新授权 watcher 写入。

## macOS 无法读取 SSID 怎么办

默认使用 `networksetup`。部分 macOS 版本或隐私设置可能返回空值或 `<redacted>`，此时程序不会猜测。

如果你已有可信的本地网络识别脚本，可以把 `network.identity_script` 设置为一个由你控制的绝对可执行路径。脚本可以输出一行纯 SSID，也可以输出：

```json
{"ssid":"PRIMARY_WIFI"}
```

这个脚本会以当前用户权限运行，启用前应自行审计，不要指向来源不明或其他用户可写的文件。

## 配置说明与已知边界

- `runtime.app_data_dir` 默认指向 Clash Verge Rev 标准 macOS application-data 目录。
- `runtime.runtime_dir` 必须位于 `app_data_dir` 内，才能通过 Mihomo SAFE_PATH 检查。
- 自动找不到内核时，可以显式设置 `runtime.core_binary`。
- `probe.require_http_204` 用 `mixed-port` 做端到端探测；只有探测地址在你的网络不可用时才建议关闭。
- `watch.failure_cooldown_seconds` 控制一次失败后最早何时允许重试。
- `watch.failure_backoff_seconds` 可以配置递增退避，例如 30、120、300 秒。
- `watch.max_consecutive_failures` 控制连续失败多少次后进入持久 manual hold。
- `network_access.enabled` 默认是 `false`。启用时，`network_access.adapter_path` 必须是绝对可执行路径，并遵守 [adapter 状态/apply 协议](docs/network-access-adapter.md)；仍需显式执行 `resume-network --live` 才会允许自动调用。
- `network_access.command_timeout_seconds` 限制每次本地 adapter 调用时间（默认 10 秒）。超时、JSON 不合法或状态不可读都会 fail closed；若 adapter 需要调整但不允许动作也会 fail closed，已经一致时则无需修改。
- `balance.metric` 当前固定为 `remaining`，即总额度减上传和下载用量。
- `balance.deadband_gib` 是防抖区：当前订阅与剩余最多的订阅相差不超过该值时保持当前订阅。
- `balance.emergency_reserve_gib` 是独立保命额度：低于该值就退出正常均衡，但在未耗尽、未过期且真实节点探测成功时仍可应急救援。
- `profiles.fallbacks[].quota_cycle.next_reset_at` 是可选的人工锚点，不代表服务商返回了精确重置时间。启用 `balance.reset_aware` 后，平时仍按剩余额度均衡；任一订阅进入 `deadband_reference_days` 指定的临近重置窗口后，改按“剩余额度减保命额度，再除以距重置天数”决定优先级，减少即将清零的额度浪费。
- 标准 `subscription-userinfo` 通常只有上传、下载、总额度和到期日，没有 reset 字段。因此程序会持久保存新鲜额度快照；如果更新后的累计用量出现足够大的回落，就标记为 `usage_drop_observed` 并推算下个月。这只能定位到重置后首次刷新所在日期，不是账务系统的秒级真值。
- 额度来自 Clash Verge 缓存 `profiles.yaml` 的 `extra.upload/download/total/expire` 与 `updated`；项目不抓取订阅商后台。
- 额度未知或陈旧时不参与正常均衡，但缓存仍存在且节点真实可达时可以作为 emergency-only 候选。
- `regions.order` 控制地区层级。默认在每个地区内按订阅顺序尝试，因此是“首选订阅美国 → 另一订阅美国 → 首选订阅新加坡……”
- `regions.excluded_name_pattern` 在 builder 层硬排除。示例排除了香港，用来演示如何禁止与特定应用不兼容的地区。
- `logging.include_node_names` 默认是 `false`；交互式 `status/health` 仍会显示本机节点读回，因为这是核验真实线路所必需的。
- 当前只导入备用配置里的 inline `proxies`，尚未支持只通过 proxy provider 暴露的节点。

## 选点时机与已知边界

- watcher 会按配置轮询，但不是每一轮都重新测速。只有网络身份变化，或发现 wrapper、源 profile、branch、固定节点、候选成员发生漂移时才 apply。
- 其他 Wi-Fi 平时按剩余额度与防抖区决定订阅顺序，进入临近重置窗口后按重置压力排序；随后再按美国、新加坡、其他允许地区逐层尝试，每个分支内并发测速。
- 节点迟滞会在当前节点与最快结果的绝对延迟差和倍数都不超阈值时保持当前节点，避免轻微波动造成来回切换。
- 所有允许地区都 timeout 时，本次 apply 失败并恢复 selector 快照；永远不会进入被排除地区。
- timeout 只说明节点健康，不代表额度耗尽；额度和可达性始终分层判断。
- 熔断能限制自动化反复争夺线路，但无法让不可用订阅恢复；它的目标是及时把控制权交还给人。
- 当前 runtime builder 只导入备用 profile 的 inline `proxies`，尚不支持只通过 proxy provider 暴露的节点。

## 更新订阅

watcher 会检查 profile cache 的修改时间，发现源文件更新后重建 wrapper。更新后建议执行：

```bash
./bin/mihomo-wifi-switcher health
```

如果固定节点消失或配置结构不再兼容，构建会明确失败，不会静默切到一个意外分支。此时更新私有配置，重新 `prepare`，再手动执行一次 `apply --live`。

## 回滚与卸载

紧急回滚会先进入 manual 并停 watcher：

```bash
./bin/manage-launch-agent rollback --live
```

卸载自动启动和菜单栏控制中心时，plist 会进入私有 runtime 下的可恢复备份：

```bash
./bin/manage-launch-agent uninstall --live
./bin/manage-control-center uninstall --live
```

## 测试

```bash
./tests/run-all.sh
```

测试只使用合成 profile 和文档专用 IP 段，覆盖：dry-run/fail-closed、多订阅 runtime builder、排除地区、剩余额度均衡与防抖、美国/新加坡/其他地区容灾、全 timeout 回滚、API 读回、双层独立人工接管、adapter fail-closed、分层熔断、LaunchAgent/控制中心渲染、Swift typecheck 和 release-safety。它不宣称覆盖所有订阅格式，也不能替代你在本机进行一次真实的 Wi-Fi 去程/回程切换验收。

## 发布前隐私检查

1. 确认 `config/config.json` 仍被忽略。
2. 不提交 runtime YAML、manifest、日志、profile cache 或包含网络信息的截图。
3. 扫描完整 Git 历史中的真实 SSID、profile/group/node、URL、token、服务器和绝对用户路径。
4. 从干净 checkout 运行 `./tests/run-all.sh`。
5. 发布前人工检查一次 `git diff --cached`。

## License

MIT，见 [LICENSE](LICENSE)。
