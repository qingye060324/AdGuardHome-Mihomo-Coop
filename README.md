# AdGuardHome Mihomo-Coop

基于 [liuzq2002/Adguard-Home-For-Magisk-Mod](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod)（MIT License，原作者 **春梦无痕**）进行精简重构与深度二改，专为与 **[Surfing (Mihomo 透明代理)](https://github.com/GitMetaio/Surfing)** 在 Android（KernelSU / SukiSU / APatch / Magisk）上稳定协同而设计。

---

## 核心特性（V2 精简重构版）

1. **Surfing 开启 / 关闭无缝切换（支持应用黑名单）**
   - **Surfing 运行时**：Mihomo（`:1053`）统一接管系统 53 端口，国内/视频/苹果/微软域名走本地 AdGuardHome（`127.0.0.1:5391`，GID `9000`），境外域名走代理 DoH；默认采用 **`redir-host` + 嗅探**，确保未来你在 Surfing 中通过**黑名单排除国内应用**时，黑名单应用拿到真实 IP 直连，不会因命中 `198.18.x.x` Fake-IP 而断网。
   - **Surfing 关闭时**：`inotifyd` 监听到进程/规则变化后自动挂载 `ADGUARD` NAT 链，将全部 53 端口重定向回 AdGuardHome，网络、去广告与禁 AAAA 依旧正常工作。
2. **专用 IPv6 治理与控制面板（防畸形 RA + 保护 VoLTE/VoNR IMS）**
   - 内置 **KernelSU / SukiSU 原生 WebUI**（模块卡片点「打开」），提供独立的 **IPv6 专项策略** 与 **Mihomo DNS 模式** 切换：
     - `off`（**默认，推荐**）：在内核 `ip6tables INPUT`（`AGH_V6_IN`）直接丢弃 `wlan+` 的 ICMPv6 RA（Type 134）与 DHCPv6（UDP 546），并清空现有公网/ULA IPv6；配合 `AGH_V6_OUT` 阻断非 IMS 出站及 Mihomo/AGH 返回空 AAAA，彻底根治同网段路由器乱发无出口 ULA/IPv6 导致的卡顿，且重连 Wi-Fi 或关闭 Surfing 均持续生效。
     - `block`：保留网卡地址，仅阻断非 IMS IPv6 出站并返空 AAAA。
     - `on`：一键恢复双栈 IPv6 与 AAAA 解析。
   - 无论选择 `off` 还是 `block`，均**动态识别并豁免**运营商纯 IPv6 **VoLTE / VoNR IMS**（UID `1001`、`org.codeaurora.ims` 及无 IPv4 的 `rmnet_data*` 接口），不影响通话和短信。
3. **代码精简与事件驱动低功耗**
   - 将原版及 V1 的 6 个分散脚本（1,119 行）合并为单个统一控制器 `scripts/agh.sh` + 轻量化脚本，核心控制采用 `inotifyd` 事件驱动（监听 `/data/misc/net/rt_tables`、`clash.pid`、`box.iptables`、`config.yaml`）配合 60 秒轻量巡检，告别高频轮询与 `crash.log` 膨胀。
4. **抗 Surfing 更新自动自愈（兼容 Surfing `v7.10.0+`）**
   - 每次开机或检测到 Surfing 更新覆写了 `box.iptables` / `config.yaml`，自动重打 `AGH_COOP_V3` 协同补丁（同时兼容 `v7.10.0+` 的 `iptables-restore` 批量快速路径 `start_tproxy_restore` 与旧版逐条路径；修改前备份至 `/data/adb/agh/backup/`，经 `/system/bin/sh -n` 与 `clash -t` 校验通过后才生效）。
   - 运行时 `sync_v4_rules()` 注入 `GID 9000` 时保留 `SURF_GATE_ON` / `SURF_GATE_OFF` 在规则第 1 位，`sync_ipv6_rules()` 自动为 Surfing `IPV6_DISABLE` 链补齐 VoLTE/VoNR IMS 免死规则。

---

## 原版模块 vs 本二改对比

| 项目 | 原版（liuzq2002/Adguard-Home-For-Magisk-Mod） | 本二改（AdGuardHome Mihomo-Coop） |
|---|---|---|
| **监听端口** | 开机随机化端口 | 固定 **DNS `127.0.0.1:5391`**，**WebUI `127.0.0.1:3000`** |
| **与 Mihomo 的关系** | `ProxyConfig.sh` 强改 Mihomo 且全量导流给 AGH（引发境外 DNS 污染） | 停用 `ProxyConfig.sh`；Mihomo 负责分流与境外 DoH，AGH 负责国内解析、规则编译与离线兜底 |
| **Mihomo DNS 模式** | 强制 `redir-host` 且破坏原有分流 | 默认 **`redir-host`**（保留分流与黑名单直连兼容性），支持 WebUI/CLI 一键切换 `fake-ip` |
| **运行身份与防回环** | 普通启动，易与透明代理回环 | 以 **GID `9000`** 启动，与 Mihomo（**GID `3005 / net_admin`**）双向互免 |
| **规则同步** | 无 | `agh.sh mrs` 仅提取纯域名级黑/白名单并做子域名差集，编译为 `AGH_Ads.mrs` / `AGH_White.mrs` |
| **DoT / QUIC / SNI** | 硬拦 UDP 443 + `AGH_SNI` | 放行 QUIC 交由 Mihomo 分流；保留 `ADGUARD_PROTECT` 拦截 DoT `853` 防绕过 |
| **IPv6 与 RA 防护** | 仅配置层处理 | **独立 IPv6 控制入口**：`AGH_V6_IN` 丢弃 Wi-Fi 畸形 RA/DHCPv6 + `AGH_V6_OUT` 豁免 IMS + AAAA 空响应 |
| **守护机制** | 5 秒高频轮询 + 强制删 hosts 模块 + `chattr +i` 锁 | `inotifyd` 事件驱动 + 60 秒轻量巡检 + `patch_surfing` 抗更新自愈，脚本不上锁 |

---

## 整体架构与网络路由流向

### Surfing 开启时（协同模式）与关闭时（兜底模式）

```mermaid
flowchart TD
    App["手机应用 DNS 查询 (UDP/TCP 53)"] --> CheckSurf{"Surfing (CLASH_DNS_LOCAL) 是否开启?"}

    CheckSurf -->|"开启: 协同模式"| MihomoDNS["Mihomo DNS (:1053)\nipv6: false → AAAA 返回空\ndns_mode: redir-host"]
    CheckSurf -->|"关闭: 兜底模式"| AGHFallback["iptables nat: ADGUARD → 127.0.0.1:5391\nAdGuardHome 独立接管 53 端口"]

    MihomoDNS -->|"命中 AGH_Ads_域 / No-ads-all_域"| NX["直接返回 NXDOMAIN"]
    MihomoDNS -->|"国内 / 音视频 / Apple / Microsoft / 自定义"| AGH["转发至 AdGuardHome (:5391, GID 9000)\n加密国内 DoH (223.5.5.5 / 1.12.12.12)"]
    MihomoDNS -->|"境外域名 (Google / YouTube / TG 等)"| ProxyDoH["经代理组走境外 DoH\n8.8.8.8 / 94.140.14.140 / 1.1.1.1"]

    AGH -->|"GID 9000 豁免"| DirectOut["直连出站 (不进 Mihomo TPROXY)"]

    AppTraffic["应用 TCP/UDP 业务流量"] --> BlackCheck{"在 Surfing 黑名单中?"}
    BlackCheck -->|"是 (如国内 App)"| DirectApp["绕过 BOX_LOCAL，真实 IPv4 直接出站"]
    BlackCheck -->|"否"| TPROXY["Mihomo TPROXY (:1536) + sniffer 嗅探分流"]

    WifiRA["Wi-Fi 路由器畸形 IPv6 RA / DHCPv6"] -->|"ipv6_mode=off: AGH_V6_IN"| DropRA["内核 INPUT 直接 DROP"]
    IMS["VoLTE / VoNR IMS\n(UID 1001 / org.codeaurora.ims / 纯 IPv6 rmnet_data*)"] -->|"AGH_V6_OUT、IPV6_DISABLE 与 AGH_COOP_V3 放行"| IMSOut["保留原生 IPv6 链路"]
    OtherV6["普通应用外网 IPv6 出站"] -->|"AGH_V6_OUT"| V6Reject["REJECT 快速回退 IPv4"]
```

---

## 会对 Surfing 修改什么？（自动备份 + 校验放行）

1. **`/data/adb/box_bll/scripts/box.iptables`**（备份至 `/data/adb/agh/backup/box.iptables.pre_patch`，经 `/system/bin/sh -n` 校验后替换）：
   - 同时在旧版逐条路径与 Surfing `v7.10.0+` 的 `start_tproxy_restore` 批量快速路径中，向 `BOX_LOCAL`（`nat`/`mangle`）及 `CLASH_DNS_LOCAL`（`nat`/`mangle`）注入 `GID 9000` 放行规则（且保留 `SURF_GATE_ON` / `SURF_GATE_OFF` 在链首第 1 位）；
   - 补全 `CLASH_DNS_LOCAL` / `CLASH_DNS_EXTERNAL` 的 TCP 53 重定向；
   - 在 `disable_ipv6()` 植入 `# AGH_COOP_V3`：对无 IPv4 地址的纯 IPv6 `rmnet*` 网卡跳过关闭，并在存在 `IPV6_DISABLE` 链时同步补充 `lo`、`fe80::/10`、`ipv6-icmp`、`org.codeaurora.ims` 与纯 IPv6 `rmnet_data*` 放行规则，保护 VoLTE/VoNR IMS。
2. **`/data/adb/box_bll/clash/config.yaml`**（仅在缺失 `AGH_Ads_域` 或 `ipv6`/`enhanced-mode` 与配置不一致时触发；备份至 `config.yaml.pre_patch`，经 `clash -t` 校验通过后热重载）：
   - 保留原有 `proxy-providers` 与 `proxy-groups`；
   - 同步 `ipv6` / `dns.ipv6` 与 `enhanced-mode`（默认 `redir-host`）；
   - 分离 `nameserver-policy` 的 `RULE-SET:` 键并注入无锚点 `AGH_White_域` / `AGH_Ads_域`。
3. **`/data/adb/box_bll/scripts/box.config`**：按 `ipv6_mode` 同步 `ipv6="disable"` 或 `"enable"`。

---

## 命令行与 WebUI 使用说明

### 1. KernelSU / SukiSU WebUI（推荐）
在 KernelSU / SukiSU 管理器模块列表点击本模块的 **「WebUI / 打开」**，即可直接查看实时状态（AGH/Surfing 状态、WLAN 全局 IPv6 数量、IMS 豁免网卡），并一键切换：
- **IPv6 专项策略**：`off`（彻底关闭，推荐） / `block`（仅阻断出站） / `on`（恢复双栈）
- **Mihomo DNS 模式**：`redir-host`（推荐，兼容黑名单排除） / `fake-ip`
- **同步 `.mrs` 规则到 Mihomo** / **打开 AdGuardHome 原生面板（`127.0.0.1:3000`，默认账号密码 `root` / `root`）**

### 2. CLI 命令（`/data/adb/agh/scripts/agh.sh`）
```sh
su -c "/data/adb/agh/scripts/agh.sh status"            # 查看运行状态
su -c "/data/adb/agh/scripts/agh.sh ipv6 off"          # 彻底关闭（去RA+禁AAAA，保留IMS）
su -c "/data/adb/agh/scripts/agh.sh ipv6 block"        # 仅阻断非IMS IPv6出站
su -c "/data/adb/agh/scripts/agh.sh ipv6 on"           # 恢复双栈 IPv6
su -c "/data/adb/agh/scripts/agh.sh dnsmode redir-host"# 切换为 redir-host（黑名单安全）
su -c "/data/adb/agh/scripts/agh.sh mrs"               # 重新编译并热重载 .mrs 规则集
```

---

## 目录结构与自行打包

```text
AdGuardHome-Mihomo-Coop/
├── Adguardhome/
│   ├── action.sh                # 管理器「操作」按钮：打开 127.0.0.1:3000
│   ├── customize.sh             # 安装脚本（自动解锁旧版残留并保留备份）
│   ├── module.prop              # 模块元信息
│   ├── service.sh               # 开机入口：启动 AGH、应用规则、拉起事件守护
│   ├── uninstall.sh             # 完整清理进程、防火墙链与模块目录
│   ├── webroot/index.html       # KSU/SukiSU 原生控制面板（IPv6/DNS 设置入口）
│   ├── bin/AdGuardHome.yaml     # 协同版默认配置模板（端口 5391 / WebUI 3000）
│   └── scripts/
│       ├── config.prop          # 端口、ipv6_mode、dns_mode、fallback_hijack 配置
│       └── agh.sh               # 统一控制器（服务启停、IPv6/v4防护、MRS编译、Surfing协同与自愈）
├── build_module.py              # 一键打包脚本（生成 dist/AdGuardHome-Mihomo-Coop-*.zip）
├── LICENSE                      # MIT License
└── README.md
```

### 自行打包刷机包
将原版 [Adguard-Home-For-Magisk-Mod Releases](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod/releases) 中的 `bin/AdGuardHome`（arm64）与 `bin/data/filters/*.txt` 解压至 `vendor/bin/` 后运行：
```bash
python build_module.py
```

## 致谢与许可

- 原项目：[liuzq2002/Adguard-Home-For-Magisk-Mod](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod)（作者：春梦无痕）
- 透明代理框架：[GitMetaio/Surfing](https://github.com/GitMetaio/Surfing) & [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)
- 开源协议：**[MIT License](LICENSE)**
