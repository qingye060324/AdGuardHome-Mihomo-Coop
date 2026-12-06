# AdGuard Home For Android (Mihomo 协同版)

基于 [liuzq2002/Adguard-Home-For-Magisk-Mod](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod)（MIT License，原作者 **春梦无痕**）进行的深度二改，专为与 **[Surfing (Mihomo 透明代理)](https://github.com/GitMetaio/Surfing)** 在 Android（Magisk / KernelSU / APatch）上稳定协同而设计。

---

## 为什么做这个二改？

原版 AdGuardHome 模块在单独使用时很方便，但与 **Surfing / Mihomo TPROXY 透明代理** 同时开启时，会出现几个核心冲突：

1. **境外 DNS 污染与超时**：原版 `ProxyConfig.sh` 会把 Mihomo 的 `enhanced-mode` 强改成 `redir-host`，并把**所有** DNS 上游（包括境外 `nameserver`）全指向本地 AdGuardHome，导致 Google / Play / YouTube 等境外域名全走国内上游而被污染，或引发回环超时。
2. **规则提取误伤**：若简单地把 AdBlock 白名单（含路径/`$script`/`$domain=` 修饰符）转换成全域名白名单并交给国内 DNS 解析，会把 `google.com`、`youtube.com` 等整个主域错误放行到国内上游。
3. **双栈 IPv6 假通与等待卡顿**：许多家庭宽带 / Wi-Fi 会下发无公网出口的 ULA（`fd00:...`）或不稳定 IPv6；单纯用 `hosts` 去广告无法阻止应用先发起 `AAAA` 查询并苦等 IPv6 TCP 连接超时。
4. **粗暴一刀切影响正常业务**：原版会在系统侧拦 UDP 443（QUIC）和挂载 `AGH_SNI`；同时直接全局禁 IPv6 或拦全部 IPv6 出站容易误伤运营商纯 IPv6 的 **VoLTE / VoNR IMS** 通话与短信通道。

本二改的核心思路是：**让 Mihomo 统一接管系统 53 端口与国内外分流，AdGuardHome 退居幕后担任“国内 DNS 上游 + 规则编译源 + Surfing 关闭时的离线兜底 DNS”**；并通过自动守护脚本抗 Surfing 版本更新，做到“一次刷入，升级不掉修改”。

---

## 原版模块 vs 本二改对比

| 项目 | 原版（liuzq2002/Adguard-Home-For-Magisk-Mod） | 本二改（Mihomo 协同版） |
|---|---|---|
| **监听端口** | 开机随机化端口 | 固定 **DNS `127.0.0.1:5391`**，**WebUI `127.0.0.1:3000`** |
| **与 Mihomo 的关系** | `ProxyConfig.sh` 强改 Mihomo 为 `redir-host` 且全量导流给 AGH，还会切飞行模式 | 停用 `ProxyConfig.sh` 与 `ModuleMOD.sh`；保持 Mihomo `fake-ip` 与国内外分流 |
| **运行身份与防回环** | 普通启动，易与代理 NAT/TPROXY 回环 | 以 **GID `9000`** 启动，与 Mihomo（**GID `3005 / net_admin`**）双向互免 |
| **53 端口接管逻辑** | 始终接管，与代理模块抢 53 端口 | **Surfing 运行时让位**给 Mihomo（`:1053`）；**Surfing 关闭时自动挂上 `ADGUARD` 兜底** |
| **规则同步** | 无 | 新增 `sync_mrs.sh`：仅提取纯域名级黑/白名单并做子域名差集，编译为 `AGH_Ads.mrs` / `AGH_White.mrs` |
| **DoT / QUIC / SNI** | 直接 REJECT UDP 443 + `AGH_SNI` 链 | **移除** UDP 443 与 `AGH_SNI` 拦截（交由 Mihomo 分流）；保留 `ADGUARD_PROTECT` 拦截 DoT `853` 防绕过 |
| **IPv6 与 AAAA 处理** | 仅配置层处理，易被代理侧覆盖 | **默认纯 IPv4 优先**：Mihomo 关 IPv6 使 AAAA 返回空结果；`ADGUARD6` 阻断普通应用外网 IPv6 |
| **VoLTE / VoNR IMS** | 未专门区分 | 自动识别并放行 UID `1001`、`org.codeaurora.ims` 及纯 IPv6 `rmnet_data*` IMS 网卡 |
| **升级与文件保护** | 安装时强制删除 hosts 模块，脚本 `chattr +i` 上锁 | Hosts 模块仅提示不强删；脚本不加不可变锁；新增 `patch_surfing.sh` 抗 Surfing 更新 |

---

## 整体架构与网络路由流向

### 1. Surfing (Mihomo) 开启时（日常协同模式）

```mermaid
flowchart TD
    App["手机应用 DNS 查询 (UDP/TCP 53)"] --> NAT["iptables nat: CLASH_DNS_LOCAL\n(跳过 GID 3005 & GID 9000)"]
    NAT --> MihomoDNS["Mihomo DNS (:1053)\nipv6: false → 所有 AAAA 返回空"]

    MihomoDNS -->|"命中 AGH_Ads_域 / No-ads-all_域"| NX["直接返回 NXDOMAIN\n(DNS 拦截)"]
    MihomoDNS -->|"命中 CN_域 / Private_域 / Apple_域 / Microsoft_域"| AGH["转发至 AdGuardHome\n127.0.0.1:5391 (GID 9000)"]
    MihomoDNS -->|"其余境外域名 (Google / YouTube / TG 等)"| ProxyDoH["经代理组走境外 DoH\n8.8.8.8 / 94.140.14.140 / 1.1.1.1\n返回 Fake-IP (198.18.0.0/16)"]

    AGH -->|"加密国内 DoH (223.5.5.5 / 223.6.6.6 / 1.12.12.12 / 120.53.53.53)"| DirectOut["BOX_LOCAL 豁免 GID 9000 → 直连出站"]

    AppTraffic["应用 TCP/UDP 业务流量"] --> Mangle["iptables mangle: BOX_LOCAL\n(豁免 GID 9000 & 内网段)"]
    Mangle --> TPROXY["Mihomo TPROXY (:1536)\n按规则走代理或直连 (全 IPv4)"]

    IMS["VoLTE / VoNR IMS\n(UID 1001 / org.codeaurora.ims / 纯 IPv6 rmnet_data*)"] -->|"ADGUARD6 与 box.iptables 放行"| IMSOut["保留原生 IPv6 链路"]
    OtherV6["普通应用 IPv6 出站 / 53 / 853"] -->|"ADGUARD6"| V6Reject["REJECT 快速回退 IPv4"]
```

### 2. Surfing 关闭时（离线兜底模式）

`iptables.sh` 每 5 秒检测一次 `clash` 进程与 `CLASH_DNS_LOCAL` 链：一旦发现 Surfing 已关闭，自动挂载 `iptables nat OUTPUT -> ADGUARD`，将全部本机 `53` 端口查询重定向至 `127.0.0.1:5391`，由 AdGuardHome 独立承担去广告与 `aaaa_disabled: true`（AAAA 返回空）兜底；Surfing 重新启动后会自动撤回 `ADGUARD` 链，无缝切回 Mihomo。

---

## 会对 Surfing 修改什么？（完整透明清单）

本模块内置 `/data/adb/agh/scripts/patch_surfing.sh`（开机及检测到 Surfing 更新时自动触发）与 `iptables.sh` 实时自愈，**所有文件修改前均会自动备份到 `/data/adb/agh/backup/` 并做语法/配置校验，校验失败绝不覆写**：

1. **修改 `/data/adb/box_bll/scripts/box.iptables`**（先备份为 `box.iptables.pre_patch`，通过 `/system/bin/sh -n` 校验后才替换）：
   - 在 `BOX_LOCAL`（`nat` 与 `mangle`）及 `CLASH_DNS_LOCAL`（`nat`）中插入 `GID 9000` 放行规则（防止 AdGuardHome 查国内 DoH 回环）；
   - 为 `CLASH_DNS_LOCAL` / `CLASH_DNS_EXTERNAL` 补全 **TCP 53** 重定向；
   - 在 `disable_ipv6()` 中加入 `# AGH_IMS_GUARD` 保护：遇到 `rmnet*` 网卡时先检查是否存在 IPv4 地址，**纯 IPv6 的运营商 IMS 网卡跳过关闭**，避免破坏 VoLTE / VoNR；
   - 补全 `mkdir -p "/dev/tmp"`（避免部分环境下标志目录未创建）。
2. **修改 `/data/adb/box_bll/clash/config.yaml`**（**仅当检测到缺少 `AGH_Ads_域` 时才触发**，先备份为 `config.yaml.pre_patch`，通过 `clash -t` 校验后热重载/重启）：
   - 保留原有 `proxy-providers` 与 `proxy-groups`，仅重写 `dns:` 段与补充规则：
   - 设置顶层 `ipv6: false` 与 `dns.ipv6: false`（`enhanced-mode: fake-ip`）；
   - 将 `nameserver-policy` 拆分为标准独立 `RULE-SET:` 键，国内/微软/苹果/自定义放行走 `127.0.0.1:5391`，广告集直接 `rcode://name_error`，境外走代理侧 DoH；
   - 在 `rule-providers` 注入无锚点依赖的 `AGH_White_域`（`./rules/AGH_White.mrs`）和 `AGH_Ads_域`（`./rules/AGH_Ads.mrs`），并在 `rules` 顶部接入拦截与白名单放行。
3. **运行时防火墙自愈（`iptables.sh` 每 5 秒巡检）**：
   - 自动检查并修复 `BOX_LOCAL` / `CLASH_DNS_LOCAL` 中的 `GID 9000` 放行与 TCP 53 劫持规则，防止 Surfing 热重载或切网重建防火墙链后规则丢失。
4. **强烈建议配合的 `box.config` 项**：
   - 建议保持 `/data/adb/box_bll/scripts/box.config` 中 `ipv6="disable"`（Surfing 正常更新时会自动迁移该变量，不会被重置）。

---

## 默认策略与常见调整说明

### 1. 默认关闭 IPv6 + AAAA 返回空结果
- **默认行为**：本方案默认将系统日常数据流限定为 **纯 IPv4**：
  - Surfing/Mihomo 侧默认 `ipv6="disable"`、`ipv6: false`、`dns.ipv6: false`，让所有应用的 `AAAA` 查询直接收到空响应，不再因等待无效 IPv6 握手超时而卡顿。
  - AdGuardHome 侧 `aaaa_disabled: true`（当 Surfing 关闭兜底时同样返回空 AAAA），`blocking_mode: nxdomain`。
  - 防火墙 `ADGUARD6` 阻断普通应用直连外网 IPv6 与 IPv6 DNS（53/853）泄漏，同时**动态放行 VoLTE/VoNR IMS**（`UID 1001`、`org.codeaurora.ims` 及纯 IPv6 `rmnet_data*` 接口）。
- **如需恢复双栈 IPv6**：
  1. 将 `/data/adb/box_bll/scripts/box.config` 中的 `ipv6="disable"` 改为 `ipv6="enable"`；
  2. 将 `/data/adb/box_bll/clash/config.yaml` 的顶层 `ipv6: false` 与 `dns.ipv6: false` 改为 `true`；
  3. 将 `/data/adb/agh/bin/AdGuardHome.yaml` 的 `aaaa_disabled: true` 改为 `false`，并按需调整 `/data/adb/agh/scripts/iptables.sh` 中的 `ADGUARD6` 规则，最后重启服务即可。
- **提示**：如果你使用 **SurfingTile** 磁贴覆写配置，请确保磁贴中不要把 `ipv6` 重新覆写为 `true`。

### 2. WebUI 与规则维护
- **管理面板**：`http://127.0.0.1:3000`（在 KernelSU / Magisk 管理器中点击本模块的「操作」按钮即可一键打开）。
- **默认账号 / 密码**：`root` / `root`（首次进入后建议在面板中修改密码，或保留本地回环监听仅本机访问）。
- **在面板修改过滤规则后**：可通过 `su -c "/data/adb/agh/scripts/sync_mrs.sh"` 立即同步重新编译 `AGH_Ads.mrs` / `AGH_White.mrs`，并重载 Mihomo 规则集（开机 15 秒后也会自动同步一次）。

---

## 目录结构与自行打包

仓库仅托管脚本、精简后的默认配置模板与构建工具，不包含大体积二进制文件：

```text
AdGuardHome-Mihomo-Coop/
├── Adguardhome/                 # 模块源码目录
│   ├── action.sh                # 管理器「操作」按钮：打开 127.0.0.1:3000
│   ├── customize.sh             # 模块安装脚本
│   ├── module.prop              # 模块元信息
│   ├── service.sh               # 开机启动：拉起 AGH (GID 9000)、自愈守护与 MRS 同步
│   ├── uninstall.sh             # 完整清理进程、iptables 链与数据目录
│   ├── bin/
│   │   ├── AdGuardHome.yaml     # 协同版默认配置模板（端口 5391 / WebUI 3000）
│   │   └── data/filters/        # 预留默认过滤规则位置
│   └── scripts/
│       ├── config.prop          # 端口与兜底开关（redir_port=5391, fallback_hijack=true）
│       ├── iptables.sh          # 5 秒巡检：防 DoT/IPv6 泄漏 + 兜底切换 + Surfing 自愈
│       ├── patch_surfing.sh     # Surfing 更新自动重打协同补丁（带备份与语法/配置校验）
│       ├── sync_mrs.sh          # AGH 规则 -> Mihomo .mrs 编译脚本
│       ├── NoAdsService.sh      # 原版开屏广告占位清理守护
│       ├── ModuleMOD.sh         # 已停用（防止改写 module.prop）
│       └── ProxyConfig.sh       # 已停用（防止把 Mihomo 改回 redir-host 导致污染）
├── build_module.py              # 一键打包脚本（生成 dist/AdGuardHome-Mihomo-Coop-*.zip）
├── LICENSE                      # MIT License
└── README.md
```

### 自行打包刷机包
1. 从原版 [Adguard-Home-For-Magisk-Mod Releases](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod/releases) 下载任意一版压缩包，解压其中的 `bin/AdGuardHome`（arm64 二进制）和 `bin/data/filters/*.txt` 到本仓库的 `vendor/bin/` 目录下：
   ```text
   vendor/bin/AdGuardHome
   vendor/bin/data/filters/1721861844.txt
   vendor/bin/data/filters/1721861846.txt
   vendor/bin/data/filters/1735560833.txt
   ```
2. 运行打包脚本：
   ```bash
   python build_module.py
   ```
   生成的可刷入模块包位于 `dist/AdGuardHome-Mihomo-Coop-<version>.zip`。

---

## 安装与卸载

- **安装 / 覆盖更新**：直接在 KernelSU / APatch / Magisk 管理器中从本地安装打包好的 `.zip` 后重启即可；如已安装 Surfing，开机后会自动打补丁并同步 `.mrs`。
- **卸载**：在管理器中点击移除模块并重启，`uninstall.sh` 会自动清理所有由本模块挂载的 `ADGUARD` / `ADGUARD_PROTECT` / `ADGUARD6` 链以及 `/data/adb/agh` 目录。如希望将 Surfing 还原至打补丁前状态，可在卸载前先从 `/data/adb/agh/backup/*.pre_patch` 恢复，或直接重新刷入一次 Surfing 模块。

## 致谢与许可

- 原项目：[liuzq2002/Adguard-Home-For-Magisk-Mod](https://github.com/liuzq2002/Adguard-Home-For-Magisk-Mod)（作者：春梦无痕）
- 透明代理框架：[GitMetaio/Surfing](https://github.com/GitMetaio/Surfing) & [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)
- 开源协议：本项目沿用原仓库的 **[MIT License](LICENSE)**。
