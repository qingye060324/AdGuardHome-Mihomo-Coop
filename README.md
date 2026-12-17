# AdGuardHome Mihomo-Coop

基于 [liuzq2002/Adguard-Home-For-Magisk-Mod](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod)（MIT License，原作者 **春梦无痕**）进行精简重构与深度二改，专为与 **[Surfing (Mihomo 透明代理)](https://github.com/GitMetaio/Surfing)** 在 Android（KernelSU / SukiSU / APatch / Magisk）上稳定协同而设计。

---

## 核心特性（V3 极简架构：AGH 在前 + IPv6 单一归口）

1. **AGH 在前、Mihomo 在后（`App → AGH :5391 → Mihomo :1053`）**
   - **`nat OUTPUT` 首位永远由 `ADGUARD` 接管 53 端口**（AGH 运行时生效，离线时自动撤出让渡），全量拦截广告、CNAME 伪装与恶意域名，并在 AGH WebUI 实时生效与完整记录查询统计，同时全局强制 **`aaaa_disabled: true`**。
   - **Surfing 开启时**：AGH 上游指向 `127.0.0.1:1053`（Mihomo DNS），由 Mihomo 负责国内/境外分流（国内域名走直连 DoH 返回真实 IPv4，境外域名走代理 DoH 无污染）。默认使用 **`redir-host` + 嗅探**，在 Surfing 中用**黑名单排除国内应用**时，国内应用拿到真实 IP 直连不断网。
   - **Surfing 关闭时**：`127.0.0.1:1053` 拒绝连接，AGH 毫秒级自动切换至 `fallback_dns`（`223.5.5.5` / `1.12.12.12` 国内加密 DoH），**无需切换防火墙规则**，断代理后网络、去广告与禁 AAAA 一切如常。
   - **彻底移除 `.mrs` 编译同步体系**：不再提取规则编译 `AGH_Ads.mrs` / `AGH_White.mrs`，也不再往 Surfing `config.yaml` 注入外部 `rule-providers` 与复杂规则。
2. **极简单一归口 IPv6（不再和 Surfing 互相打架）**
   - 在 `box.iptables` 补丁中直接将 Surfing 自身的 `disable_ipv6()`、`enable_ipv6()`、`restore_ipv6_ra()`、`ipv6_filter_enable()` 置空（`return 0`），彻底消除双头管理与开机/停用竞态。
   - **只留一套干净的 IPv6 控制**：
     - `off`（**默认，推荐**）：`AGH_V6_IN` 在内核 `INPUT` 直接丢弃 `wlan+` 的 ICMPv6 RA（`134`）与 DHCPv6（`546`）并清理 Wi-Fi 残留全局 IPv6（不动 `sysctl` / `ndc`，保留 `fe80::`）；单一出站链 `AGH_V6_OUT` 阻断非 IMS 出站，配合 AGH 禁 AAAA。**蜂窝网络建议直接在系统「移动网络 → APN → 上网 APN 协议」设为 `IPv4`**，从基带源头断绝双栈（完全不影响 VoLTE/VoNR）。
     - `block`：保留网卡地址，仅由 `AGH_V6_OUT` 阻断非 IMS 出站并禁 AAAA。
     - `on`：一键放行并恢复双栈 IPv6 与 AAAA 解析。
   - **保护 VoLTE / VoNR IMS**：`AGH_V6_OUT` 动态识别并豁免 `lo`、`fe80::/10`、`icmpv6`、UID `1001`、`org.codeaurora.ims` 及无 IPv4 的纯 IPv6 `rmnet_data*` 网卡。
3. **事件驱动低功耗 + 抗 Surfing 更新自愈**
   - 仅保留单一核心控制器 `scripts/agh.sh`，配合 `inotifyd`（监听 `/data/misc/net/rt_tables`、`clash.pid`、`box.iptables`、`config.yaml`）与 60 秒巡检。
   - 兼容 Surfing `v7.10.0+` 的 `iptables-restore` 批量快速路径（`start_tproxy_restore`）及 `SURF_GATE_ON` 门控顺序（`AGH_COOP_V4`）。

---

## 原版模块 vs 本二改对比

| 项目 | 原版（liuzq2002/Adguard-Home-For-Magisk-Mod） | 本二改（AdGuardHome Mihomo-Coop V3） |
|---|---|---|
| **监听端口** | 开机随机化端口 | 固定 **DNS `127.0.0.1:5391`**，**WebUI `127.0.0.1:3000`** |
| **DNS 架构** | `ProxyConfig.sh` 强改 Mihomo 且全量导流给 AGH（易境外污染） | **`App → AGH (:5391) → Mihomo (:1053)`**，AGH 去广告/统计 + Mihomo 国内外 DoH 分流 |
| **Surfing 离线兜底** | 依赖重配或 5 秒轮询 | 上游 `127.0.0.1:1053` 拒连时自动切换 `fallback_dns`（国内 DoH） |
| **Mihomo DNS 模式** | 强制 `redir-host` 且破坏原有分流 | 默认 **`redir-host`**（黑名单直连安全），支持 WebUI/CLI 切换 `fake-ip`（自动联动开关 AGH 缓存） |
| **运行身份与防回环** | 普通启动，易与透明代理回环 | 以 **GID `9000`** 启动，与 Mihomo（**GID `3005 / net_admin`**）双向互免，兼容 `SURF_GATE_ON` |
| **DoT / QUIC / SNI** | 硬拦 UDP 443 + `AGH_SNI` | 放行 QUIC 交由 Mihomo 分流；保留 `ADGUARD_PROTECT` 拦截 DoT `853` 防绕过 |
| **IPv6 与 RA 防护** | 仅配置层处理 | **单一归口**：`AGH_V6_IN` 丢弃 Wi-Fi RA/DHCPv6 + `AGH_V6_OUT` 豁免 IMS + 屏蔽 Surfing 自身 IPv6 脚本 |
| **守护机制** | 5 秒高频轮询 + 强制删 hosts 模块 + `chattr +i` 锁 | `inotifyd` 事件驱动 + 60 秒轻量巡检 + `patch_surfing` 抗更新自愈，脚本不上锁 |

---

## 整体架构与网络路由流向

```mermaid
flowchart TD
    App["手机应用 DNS 查询 (UDP/TCP 53)"] --> ADGUARD["iptables nat OUTPUT #1: ADGUARD → 127.0.0.1:5391\nAdGuardHome (GID 9000, aaaa_disabled: true)"]
    ADGUARD -->|"命中 AGH 规则 / 黑名单 / CNAME"| NX["直接拦截 (NXDOMAIN)\nWebUI 实时生效并完整记录统计"]
    ADGUARD -->|"干净查询 → upstream 127.0.0.1:1053"| CheckSurf{"Surfing (Mihomo) 是否开启?"}

    CheckSurf -->|"开启: 协同分流"| MihomoDNS["Mihomo DNS (:1053, GID 3005)\nipv6: false, enhanced-mode: redir-host"]
    CheckSurf -->|"关闭: 毫秒兜底"| AGHFallback["端口拒连 → AGH fallback_dns\n国内加密 DoH (223.5.5.5 / 1.12.12.12)"]

    MihomoDNS -->|"国内 / 音视频 / Apple / Microsoft"| DomDoH["直连国内 DoH (真实 IPv4)"]
    MihomoDNS -->|"境外域名 (Google / YouTube / TG 等)"| ProxyDoH["经代理组走境外 DoH\n8.8.8.8 / 94.140.14.140 / 1.1.1.1"]

    AppTraffic["应用 TCP/UDP 业务流量"] --> BlackCheck{"在 Surfing 黑名单中?"}
    BlackCheck -->|"是 (如国内 App)"| DirectApp["绕过 BOX_LOCAL，真实 IPv4 直接出站"]
    BlackCheck -->|"否"| TPROXY["Mihomo TPROXY (:1536) + sniffer 嗅探分流"]

    WifiRA["Wi-Fi 畸形 IPv6 RA / DHCPv6"] -->|"ipv6_mode=off: AGH_V6_IN"| DropRA["内核 INPUT 直接 DROP"]
    IMS["VoLTE / VoNR IMS\n(UID 1001 / org.codeaurora.ims / 纯 IPv6 rmnet_data*)"] -->|"AGH_V6_OUT 放行"| IMSOut["保留原生 IPv6 链路"]
    OtherV6["普通应用 IPv6 出站"] -->|"AGH_V6_OUT"| V6Reject["REJECT 快速回退 IPv4"]
```

---

## 会对 Surfing 修改什么？（自动备份 + 校验放行）

1. **`/data/adb/box_bll/scripts/box.iptables`**（备份至 `/data/adb/agh/backup/box.iptables.pre_patch`，经 `/system/bin/sh -n` 校验后替换）：
   - 在旧版逐条路径与 Surfing `v7.10.0+` `start_tproxy_restore` 批量快速路径中，向 `BOX_LOCAL`（`nat`/`mangle`）及 `CLASH_DNS_LOCAL`（`nat`/`mangle`）注入 `GID 9000` 放行规则（且保留 `SURF_GATE_ON` 在链首第 1 位）；
   - 补全 `CLASH_DNS_LOCAL` / `CLASH_DNS_EXTERNAL` 的 TCP 53 重定向；
   - 将 Surfing 自身的 `disable_ipv6()`、`enable_ipv6()`、`restore_ipv6_ra()`、`ipv6_filter_enable()` 置空（`return 0 # AGH_COOP_V4`），交由本模块单一归口管理。
2. **`/data/adb/box_bll/clash/config.yaml`**（仅在仍含旧版 `127.0.0.1:5391` / `AGH_Ads_域` 或 `ipv6`/`enhanced-mode` 不一致时触发；经 `clash -t` 校验后热重载）：
   - 保留原有 `proxy-providers`、`proxy-groups` 与 `rules`；
   - 同步 `ipv6` / `dns.ipv6` 与 `enhanced-mode`（默认 `redir-host`）；
   - 确保 Mihomo 国内 `nameserver-policy` / `direct-nameserver` / `proxy-server-nameserver` 直连 `223.5.5.5` / `1.12.12.12`，与上游 AGH 零回环。
3. **`/data/adb/box_bll/scripts/box.config`**：按 `ipv6_mode` 同步 `ipv6="disable"` 或 `"enable"`。

---

## 命令行与 WebUI 使用说明

### 1. KernelSU / SukiSU WebUI（推荐）
在 KernelSU / SukiSU 管理器模块列表点击本模块的 **「WebUI / 打开」**，即可直接查看实时状态（AGH 状态、DNS 路由去向、WLAN 全局 IPv6 数量、IMS 豁免网卡），并一键切换：
- **IPv6 专项策略**：`off`（关 Wi-Fi RA + 阻断非 IMS 出站 + 禁 AAAA，推荐） / `block`（仅阻断出站） / `on`（恢复双栈）
- **Mihomo DNS 模式**：`redir-host`（推荐，兼容黑名单排除） / `fake-ip`（自动关闭 AGH 缓存）
- **重启 AdGuardHome** / **立即修复规则** / **打开 AdGuardHome 原生面板（`127.0.0.1:3000`，默认账号密码 `root` / `root`）**

### 2. CLI 命令（`/data/adb/agh/scripts/agh.sh`）
```sh
su -c "/data/adb/agh/scripts/agh.sh status"             # 查看运行状态
su -c "/data/adb/agh/scripts/agh.sh ipv6 off"           # 关 Wi-Fi RA + 阻断出站 + 禁 AAAA（保留 IMS）
su -c "/data/adb/agh/scripts/agh.sh ipv6 block"         # 仅阻断非 IMS IPv6 出站
su -c "/data/adb/agh/scripts/agh.sh ipv6 on"            # 恢复双栈 IPv6
su -c "/data/adb/agh/scripts/agh.sh dnsmode redir-host" # 切换为 redir-host（黑名单安全）
su -c "/data/adb/agh/scripts/agh.sh apply"              # 立即校准配置与防火墙规则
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
│   ├── bin/AdGuardHome.yaml     # V3 默认配置模板（端口 5391 / 上游 127.0.0.1:1053 / WebUI 3000）
│   └── scripts/
│       ├── config.prop          # 端口、ipv6_mode、dns_mode、fallback_hijack 配置
│       └── agh.sh               # 统一控制器（V3 DNS 串联、IPv6 单一归口与 Surfing 自愈）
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
