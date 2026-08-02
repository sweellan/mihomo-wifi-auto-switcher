# Mihomo Wi-Fi Auto Switcher

在 macOS 切换 Wi-Fi 时，自动选择 Mihomo 的逻辑配置分支和节点。面向 Clash Verge Rev，全程使用 Mihomo 本地 Unix Socket/API，不点击 UI，也不依赖屏幕自动化。

它解决的是这样一类通用需求：

```text
指定 Wi-Fi
  -> 主配置
  -> 固定节点

其他可识别 Wi-Fi
  -> 备用配置
  -> 用正则筛候选节点
  -> 并发探测并选择最快可达节点
```

本仓库不包含任何真实 Wi-Fi、订阅、节点、服务器、凭据、网络指纹或用户路径。示例和测试数据全部是合成内容。

## 为什么不直接点击 Clash Verge

UI 自动点击不耐重启，也很难区分“卡片看起来切了”和“实际流量真的走了预期线路”。本项目把两个配置合成一个仅存在于本机 application-data 目录的运行时配置，再通过 Mihomo API 切换内部 selector group。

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
- `rollback --live` 可以重新加载 Clash Verge 原始生成配置并恢复固定节点。

使用 live 模式前请先读 [SECURITY.md](SECURITY.md)。

## 环境要求

- macOS
- Clash Verge Rev，且使用 Mihomo 内核
- Clash Verge 已缓存两个 remote profile
- `curl`、`jq`、Ruby
- LaunchAgent 管理器额外需要 Python 3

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
- `FALLBACK_PROFILE`：提供备用候选节点的配置。
- `candidate_name_pattern`：筛选备用节点的大小写不敏感正则。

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

## 命令

| 命令 | 是否修改 | 作用 |
|---|---:|---|
| `dry-run [--ssid SSID]` | 否 | 展示预期配置、分支与选点策略。 |
| `identity [--ssid SSID]` | 否 | 只返回是否识别成功以及 `primary/other`，不打印 SSID。 |
| `prepare` | 只写本地文件 | 构建并校验私有运行时 YAML，不加载。 |
| `prepare --live` | 是 | 构建、校验并加载运行时 YAML。 |
| `status` | 否 | 读当前网络分类、Mihomo 状态、branch 与 node。 |
| `health` | 否 | 严格验证预期 branch、node、delay 和可选 HTTP 204；不一致时返回非零。 |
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
status
uninstall --live
rollback --live
```

`uninstall --live` 不直接丢弃 plist，而是移动到私有 runtime 下的可恢复备份。`rollback --live` 会先停 watcher，再恢复 Clash Verge 原始配置。

## 冷启动与自动恢复

macOS 不保证登录项的启动顺序。watcher 可能先启动，而 Mihomo 的 Socket 和初始配置几十秒后才出现。本项目会：

- 在进程内持续等待 Mihomo 就绪；
- 每次等待使用有界间隔，避免忙循环；
- 网络变化后等待 settle；
- reconcile 失败后进入 cooldown；
- SSID 不可读时 fail closed 并继续等待；
- runtime wrapper 丢失时重建；
- branch 或固定节点漂移时重新选择；
- 备用节点从 group 中消失时重新测速选点；
- profile cache 更新后重新构建运行时配置。

这也解释了为什么“进程启动了”不等于“业务成功”。最终应以 `health` 对 branch、node 和探测结果的读回为准。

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
- `logging.include_node_names` 默认是 `false`；交互式 `status/health` 仍会显示本机节点读回，因为这是核验真实线路所必需的。
- 当前只导入备用配置里的 inline `proxies`，尚未支持只通过 proxy provider 暴露的节点。

## 更新订阅

watcher 会检查 profile cache 的修改时间，发现源文件更新后重建 wrapper。更新后建议执行：

```bash
./bin/mihomo-wifi-switcher health
```

如果固定节点消失或配置结构不再兼容，构建会明确失败，不会静默切到一个意外分支。此时更新私有配置，重新 `prepare`，再手动执行一次 `apply --live`。

## 测试

```bash
./tests/run-all.sh
```

测试只使用合成 profile 和文档专用 IP 段，覆盖：dry-run/fail-closed、runtime builder、LaunchAgent 渲染和 release-safety。它不宣称覆盖所有订阅格式，也不能替代你在本机进行一次真实的 Wi-Fi 去程/回程切换验收。

## 发布前隐私检查

1. 确认 `config/config.json` 仍被忽略。
2. 不提交 runtime YAML、manifest、日志、profile cache 或包含网络信息的截图。
3. 扫描完整 Git 历史中的真实 SSID、profile/group/node、URL、token、服务器和绝对用户路径。
4. 从干净 checkout 运行 `./tests/run-all.sh`。
5. 发布前人工检查一次 `git diff --cached`。

## License

MIT，见 [LICENSE](LICENSE)。
