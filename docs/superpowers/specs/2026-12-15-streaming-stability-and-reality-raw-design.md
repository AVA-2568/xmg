# XMG 代理连接稳定性、流媒体观影自适应调优与 REALITY RAW+Vision 设计文档

- **日期**：2026-12-15
- **状态**：待评审与审批（Draft for Approval）
- **适用范围**：`xmg` 全链路配置渲染、代理方案、内核调优、WARP 出站与健康体检

---

## 1. 背景与意图（Intent & Why）

XMG 现有的底层架构（两阶段原子事务、纯 Bash + jq 双渲染引擎、cgroup 内存/CPU 感知、地区化无 CDN REALITY 源站池、WARP 原生进程内出站）工程健壮度较高，但当前默认参数与部分传输选型**过度向“215MB 极低内存 + 短连接网页浏览”倾斜**，导致用户在日常观看国外电影 / 4K 流媒体、追求长期连接稳定的场景下存在明显短板：

1. **REALITY 锁死在 XHTTP**：当前 `inbound-reality` 写死 `"network": "xhttp"`，无法发挥 `RAW (TCP) + REALITY + xtls-rprx-vision` 的底层 TCP Splice 零拷贝转发优势，也不能用 Vision 接管浏览器 UDP 443（QUIC）降回更稳的 TCP+BBR，在 0.5C/1C 小鸡上存在额外 HTTP/2 帧封装与调度开销。
2. **Xray 会话策略偏向短连接网页**：`policy.levels.0` 全机型写死 `connIdle: 60`、`uplinkOnly: 0`、`downlinkOnly: 0`，`extreme_low` 档 `bufferSize` 仅 `4 KB`。影片缓冲静默或暂停超过 60 秒即被断连，UDP/QUIC 突发也容易因缓存过小被直接丢包。
3. **缺少自适应的连接保活与双栈容错**：入站未配置 `sockopt` TCP Keep-Alive（NAT 超时后易留半开僵尸连接）；双栈 `direct` 出站未启用 `happyEyeballs`；内置 DNS 未启用 `serveStale` 乐观缓存。
4. **内核与 WARP 未充分联动硬件/网络拓扑**：`tune.sh` 缺少 UDP 默认/最小缓冲配置且内核 Keep-Alive 偏长（600s）；`warp.sh` 写死 `mtu: 1280` 且端点测速仅做单次 ping；默认内核通道为 `preview` 预发布版而非 `stable`。

本设计的目标是在**不牺牲 215MB 极低配主机防 OOM 底线**、**不破坏零外部重依赖与双引擎一致性**的前提下：
- 将 REALITY 彻底切换为 **`RAW + Vision`**（保留 `VLESS + XHTTP + TLS` 用于 CDN 场景）；
- 让 Xray 策略、`sockopt`、DNS、内核网络参数、WARP 出站参数与默认内核通道**按 VPS 真实配置（内存、CPU、虚拟化、单双栈）自动选择最优解**。

---

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）
1. **REALITY 全面切换为 `RAW + Vision`**：
   - `inbound-reality` 在 jq 与纯 Bash 两条渲染路径统一输出 `"network": "raw"`、`"rawSettings": {"header": {"type": "none"}}`、`users[].flow: "xtls-rprx-vision"`。
   - 分享链接 `xmg_proxy_reality_link` 输出全客户端通用格式 `type=tcp&headerType=none&flow=xtls-rprx-vision`。
   - 清理不再使用的 `PROXY_REALITY_PATH` / `PROXY_REALITY_MODE` 与 `--reality-path` / `--reality-mode`，并确保升级旧 `state.env` 时平滑兼容、不阻断。
2. **Xray `policy.levels.0` 按内存分档自适应**：
   - 根据 `detect.sh` 内存档位（`extreme_low` / `low` / `mid` / `high`）自动映射 `connIdle`、`uplinkOnly`、`downlinkOnly`、`bufferSize`，兼顾低配抗 OOM 与观影长连接稳定性。
3. **自适应 `sockopt` 与内置 DNS 乐观缓存**：
   - 为 `inbound-reality` 和 `inbound-vless` 注入入站 TCP Keep-Alive（`inbound-socks` 保持无 `streamSettings`，`inbound-ss2022` 保持现状）。
   - 为 `direct`（`freedom`）出站注入出站 Keep-Alive + `tcpUserTimeout`，并在双栈（`UseIP`）主机上按内存档位自动启用 `happyEyeballs`。
   - 为内置 DNS 开启 `disableCache: false`、`serveStale: true`、`serveExpiredTTL: 3600`。
4. **内核网络参数、WARP 与内核通道自适应优化**：
   - `tune.sh`：保留 `extreme_low` 的 `1 MiB` TCP 上限防 OOM，新增分档 UDP/默认 Socket 缓冲并将系统级 `tcp_keepalive_time` 从 600s 收敛至 180s（`intvl=15`）。
   - `warp.sh` / `render.sh`：保留 `noKernelTun: true` 零侵入不变量；`mtu` 按「非容器（KVM/物理机）+ IPv4 端点 → 1420，容器或 IPv6 端点 → 1280」自动适配；`xmg_warp_optimize_endpoint` 升级为多包探测并优先选择零丢包低延迟端点。
   - 默认 `XRAY_CHANNEL` 从 `preview` 调整为 `stable`。
5. **观测与自检同步**：`doctor.sh`、`proxy status`、`proxy edit`、`README.md` 与单元测试套件同步更新并全量通过。

### 2.2 非目标（Non-Goals）
1. 不改动 `VLESS + XHTTP + TLS` 方案（该方案面向 Cloudflare CDN 回源与 VLESS Encryption，必须保留 XHTTP）。
2. 不改动 `WARP` 的 `noKernelTun: true` 架构（绝不在宿主机创建内核 TUN 网卡或修改系统路由）。
3. 不将 YouTube 强制塞入 WARP 57 条硬编码分流兜底清单（低配机走用户态 gVisor WARP 反而会拖慢 YouTube 4K；YouTube 继续由 `std`/`full` 档位按机型资源自动加载 `geosite:youtube`）。
4. 不引入 `jq`、`python3` 等强制依赖；纯 Bash 渲染引擎继续完整自包含。

### 2.3 反目标（Anti-Goals）
1. 禁止为 REALITY 保留 `raw` / `xhttp` 双模开关与冗余兼容分支。
2. 禁止在 `extreme_low`（≤256MB）档位盲目放大 `tcp_mem` 或允许 `happyEyeballs` 高并发拨号而引发 Swap 抖动或 OOM。
3. 禁止在升级读取旧 `state.env`（含历史 `PROXY_REALITY_PATH` / `PROXY_REALITY_MODE` 行）时报错中断用户现网配置。
4. 禁止给 `inbound-socks` 添加 `streamSettings` 或在 Xray `sockopt` 中默认开启 `tcpFastOpen`（国内运营商环境易触发 TFO 首包黑洞）。

---

## 3. 约束条件（Constraints）

1. **运行环境**：纯 Bash 4.4+，同时兼容 Debian/Ubuntu（systemd + ufw/apt）与 Alpine Linux（OpenRC + BusyBox + iptables/apk）。
2. **双引擎一致性**：`lib/render.sh` 的 `jq` 渲染路径与纯 Bash 渲染路径必须产生语义与字段完全等价的 `config.json`。
3. **测试门禁约束**：
   - `tests/cases/test_render.sh` 禁止产物出现 `"tcpSettings"`、`"mux"`、`"extra"`、`"email"`、`"accounts"`、`noauth`，且要求 `inbound-socks` 不含 `streamSettings`。
   - `tests/cases/test_adaptive_profile.sh` 校验 `XMG_BUFFER_AUTO=0`（遗留 `state.env`）与 `XMG_TEST_MODE=1` 时无参 `xmg_proxy_apply` 不擅自改写用户既有 `XMG_BUFFER_SIZE`。
   - `tests/cases/test_upgrade_preserve.sh` 校验遗留 `state.env` 升级不破坏既有 `shortId` / `SNI` 与合法配置。
   - `tests/cases/test_warp.sh` 校验 `ipv6_only` 场景下 WARP 导出 `mtu: 1280` 与 `noKernelTun: true`。
   - `tests/cases/test_tune_oom_guard.sh` 校验 `extreme_low` 保持 `1048576`（1 MiB）TCP 缓冲上限与 `tcp_mem = 3072 4096 6144`。

---

## 4. 方案对比与选型（Approaches）

在讨论阶段对比了三条路径：
- **方案 A（已选定）：REALITY 直切 `RAW + Vision` + 全链路硬件/网络自适应引擎**。彻底精简掉 REALITY XHTTP 分支，保留 `VLESS+XHTTP+TLS` 负责 CDN 场景，同时让 Xray 策略、`sockopt`、DNS、内核 UDP/TCP、WARP MTU 与默认内核通道按 VPS 规格联动自适应。
- **方案 B：REALITY 保留 `raw`（默认）与 `xhttp` 双模切换 + 全链路自适应**。虽有 XHTTP 回退能力，但 `state.env`、渲染器、UI 与单测需长期背负双分支，不符合项目极简原则，已淘汰。
- **方案 C：仅改 REALITY 为 `RAW + Vision` + 静态调大 `policy` 参数**。无法根据 VPS 配置自动取优，低配机易 OOM 且高配机/双栈/WARP/UDP 收益不足，已淘汰。

---

## 5. 详细设计

### 5.1 REALITY 切换为 `RAW + Vision`（`lib/render.sh`、`lib/proxy.sh`、`lib/state.sh`）

#### 5.1.1 服务端 JSON 渲染（`lib/render.sh`）
`_xmg_render_reality_inbound_json` 不再接收/使用 `path` 与 `mode` 参数，统一渲染为：

```json
{
  "tag": "inbound-reality",
  "listen": "<listen>",
  "port": <port>,
  "protocol": "vless",
  "settings": {
    "users": [
      {
        "id": "<uuid>",
        "flow": "xtls-rprx-vision",
        "level": 0
      }
    ],
    "decryption": "none"
  },
  "streamSettings": {
    "network": "raw",
    "rawSettings": {
      "header": {
        "type": "none"
      }
    },
    "security": "reality",
    "realitySettings": {
      "show": false,
      "target": "<dest>",
      "dest": "<dest>",
      "xver": 0,
      "serverNames": ["<sni>"],
      "privateKey": "<privateKey>",
      "shortIds": ["<shortId>"]
    },
    "sockopt": {
      "tcpKeepAliveIdle": 60,
      "tcpKeepAliveInterval": 15,
      "tcpUserTimeout": 15000
    }
  },
  "sniffing": {
    "enabled": true,
    "destOverride": ["http", "tls", "quic"],
    "routeOnly": true
  }
}
```

- jq 路径直接复用 `_xmg_render_reality_inbound_json` 构造的 `$reality_json`，天然保证 jq 与纯 Bash 双引擎输出一致。

#### 5.1.2 分享链接规范（`xmg_proxy_reality_link` in `lib/proxy.sh`）
- 分享链接改为：
  ```text
  vless://<uuid>@<host>:<port>?encryption=none&flow=xtls-rprx-vision&security=reality&sni=<sni>&fp=chrome&pbk=<pbk>[&sid=<sid>]&spx=%2F&type=tcp&headerType=none#XMG-VLESS-REALITY
  ```
- **服务端写 `network: "raw"`、链接写 `type=tcp&headerType=none` 的原因**：Xray v24.9.30+ 内核配置使用 `raw` + `rawSettings`，而主流客户端（v2rayN、v2rayNG、Shadowrocket、Mihomo、sing-box）的 `vless://` 导入器最普遍兼容 `type=tcp&headerType=none`。

#### 5.1.3 状态模型、CLI 与交互 UI 清理
- **`lib/state.sh`**：
  - 从 `xmg_state_defaults()` 与 `xmg_state_validate()` 中移除 `PROXY_REALITY_PATH` 与 `PROXY_REALITY_MODE`。
  - **升级平滑兼容**：`xmg_state_load()` 对文件中已有但不在 `XMG_STATE_DEFAULTS` 内的历史合法 `KEY=VALUE` 行仍允许加载进 `XMG_STATE` 不报错，重新渲染时直接忽略它们并生成 `RAW + Vision` 配置。
  - 同步将 `XRAY_CHANNEL` 默认值从 `preview` 改为 `stable`（同步更新 `lib/menu.sh` 中读取不到通道时的默认值 `preview` → `stable`，以及 `xmg_menu_core_xray` 选单默认推荐项 `[1=stable, 2=preview, 3=pinned]`；保留 `xmg_core_channel_set` 三通道能力）。
- **`lib/proxy.sh`**：
  - 从 `xmg_proxy_parse_args()`、`xmg_proxy_apply()`、`xmg_proxy_reality_wizard()`、`xmg_proxy_edit_reality()`、`xmg_proxy_status()`、`xmg_proxy_print_compact_table()` 中移除 `PROXY_REALITY_PATH` / `PROXY_REALITY_MODE` 与 `--reality-path` / `--reality-mode`。
  - `xmg_proxy_status` 文案由 `[VLESS + XHTTP + REALITY]` 改为 `[VLESS + RAW + REALITY]`，展示 `传输: raw (flow: xtls-rprx-vision)`；`xmg_proxy_status --json` 字段保持兼容不删除原有公开 JSON 键。
  - `xmg_proxy_edit_reality` 菜单项收敛为 8 项：
    1) 监听端口、2) 监听地址、3) 伪装域名(SNI)、4) 回落目标(dest)、5) UUID、6) NAT 外部端口、7) 公网地址、8) shortId（`tests/cases/test_proxy_menu_ux.sh` 同步调整测试序号输入）。
  - `xmg_proxy_reality_wizard` 提示文本更新为 `VLESS + RAW + REALITY + Vision (免证书)`，不再显示 `path` / `mode`。
  - `xmg_proxy_apply` 在检测到现网已启用 REALITY 且 `state.env` 曾记录过旧 `PROXY_REALITY_PATH` 时，可通过友好 info 提示用户重新获取 `xmg proxy link reality`（仅提示，不修改/阻塞流程）。

---

### 5.2 Xray `policy.levels.0` 自适应引擎（`lib/state.sh`、`lib/render.sh`、`templates/config.template.json`、`lib/doctor.sh`）

#### 5.2.1 `bufferSize` 分档升级（`xmg_state_adaptive_buffer_size` in `lib/state.sh`）
从「网页/极限省内存」升级为「观影高稳/防 QUIC 丢包」分档（仍严格按 `detect.sh` 的 cgroup 感知内存档位映射）：

| 内存档位 (`xmg_detect_mem_profile`) | 物理/配额范围 | 原 `bufferSize` | 新 `bufferSize` (KB) | 说明 |
| --- | --- | --- | --- | --- |
| `extreme_low` | ≤ 256MB | `4` | **`16`** | 避免 4KB 在 UDP/QUIC 下高频丢包，单流 16KB 在 215MB 机型并发开销仍极低 |
| `low` | 257–512MB | `32` | **`64`** | 满足单用户 1080p/4K 缓冲稳态 |
| `mid` | 513–2048MB | `128` | **`256`** | 充裕流媒体与多连接余量 |
| `high` | > 2048MB | `512` | **`512`** | 保持官方默认大缓冲 |

- `xmg_state_defaults()` 中静态初始 `XMG_BUFFER_SIZE` 设为 `16`（与 `extreme_low` 保底一致），`XMG_BUFFER_AUTO=1` 保持默认开启。
- 保留既有不变量：当老 `state.env` 缺失 `XMG_BUFFER_AUTO`（被判定为 `0`）或处于 `XMG_TEST_MODE=1` 且未传 `--buffer-size` 时，无参 `xmg_proxy_apply` 绝不篡改用户已有的 `XMG_BUFFER_SIZE`。
- `lib/doctor.sh` 中的 `_xmg_doctor_buffer_drift_hint` 继续直接复用 `xmg_state_adaptive_buffer_size()` 唯一真源，自动跟随新档位提示漂移，无需额外硬编码。

#### 5.2.2 `connIdle`、`uplinkOnly`、`downlinkOnly` 自适应分档（`lib/render.sh`）
在 `lib/render.sh` 新增统一真源函数 `_xmg_render_policy_params()`（jq 与纯 Bash 双路径共用），按内存档位一次性输出 `connIdle|uplinkOnly|downlinkOnly|he_max_concurrent`（同时供给 `policy.levels.0` 与 `direct` `happyEyeballs.maxConcurrentTry`）：

| 内存档位 | `connIdle` (秒) | `uplinkOnly` (秒) | `downlinkOnly` (秒) | `he_max_concurrent` | 设计依据 |
| --- | --- | --- | --- | --- | --- |
| `extreme_low` | `180` | `1` | `2` | `2` | 比 60s 宽容 3 倍以覆盖影片预缓冲静默期，同时避免过长闲置占满 `conntrack_max=8192` |
| `low` | `240` | `1` | `3` | `4` | 兼顾长连接观影与低内存释放速度，双栈竞速取官方默认 4 |
| `mid` / `high` | `300` | `2` | `5` | `4` | 对齐 Xray 官方默认空闲 300s 与完整半关闭宽限，彻底避免下载/拖动进度条截断 |

- **档位判定优先级（明确设计裁决，兼顾真机自省与独立渲染/测试确定性）**：
  - `render.sh` **不主动跨文件 `source detect.sh`**（保持独立加载 `render.sh` 时零磁盘/宿主机探测副作用）。
  - `_xmg_render_policy_params "$bufsz"` 按如下优先级确定档位：
    1. 仅当 **`XMG_BUFFER_AUTO` 为 `"1"`（经 `_xmg_render_get_val XMG_BUFFER_AUTO 1` 读取）、`${XMG_TEST_MODE:-0} != "1"`、且调用方已加载 `xmg_detect_mem_profile`（`declare -F xmg_detect_mem_profile >/dev/null 2>&1`）** 时，直接调用 `xmg_detect_mem_profile` 取实机硬件档位。注意：正常 `xmg proxy apply` 流程已先由 `xmg_state_adaptive_buffer_size` 同步好 `XMG_BUFFER_SIZE`（`16`/`64`/`256`/`512`），两种来源完全一致。
    2. 其余场景（独立调用 `render.sh` 未加载 `detect.sh`、处于 `XMG_TEST_MODE=1`、或用户显式锁定/老配置升级保留 `XMG_BUFFER_AUTO=0`），严格按入参 `$bufsz`（即渲染时的 `XMG_BUFFER_SIZE`）反推：`<=16` → `extreme_low`，`<=64` → `low`，`>64` → `mid`。这样既保证渲染层单元测试结果不随运行机器 `/proc/meminfo` 漂移，也让手工限制 `--buffer-size 16` 或保留 `4KB` 的老配置拥有相匹配的保守超时与并发上限（需全套升配时执行 `--buffer-size auto`）。
- `templates/config.template.json` 与 `_XMG_DEFAULT_CONFIG_TEMPLATE` 基线同步更新为 `connIdle: 300`、`uplinkOnly: 2`、`downlinkOnly: 5`、`bufferSize: 16`。

---

### 5.3 自适应 `sockopt` 与内置 DNS 乐观缓存（`lib/render.sh`、`templates/config.template.json`）

#### 5.3.1 入站 `sockopt`（长连接防半开僵尸）
- 仅注入到有流式传输层的入站：`inbound-reality` 与 `inbound-vless` 的 `streamSettings.sockopt`：
  ```json
  "sockopt": {
    "tcpKeepAliveIdle": 60,
    "tcpKeepAliveInterval": 15,
    "tcpUserTimeout": 15000
  }
  ```
- **强制不变量**：`inbound-socks` 绝对不生成 `streamSettings`；`inbound-ss2022` 保持当前无 `streamSettings` 结构。
- **不启用 `tcpFastOpen`**：避免国内运营商/中间盒丢弃 TFO 数据包导致首包卡顿。

#### 5.3.2 出站 `direct`（`freedom`）`sockopt` 与双栈 `happyEyeballs`
- 基础字段（所有主机恒定注入）：
  ```json
  "sockopt": {
    "domainStrategy": "<out_strat>",
    "tcpKeepAliveIdle": 45,
    "tcpKeepAliveInterval": 15,
    "tcpUserTimeout": 10000
  }
  ```
- **双栈 `happyEyeballs` 自适应注入与精确判定边界（明确设计裁决）**：
  - 新增辅助函数 `_xmg_render_direct_sockopt_json(out_strat, is_ipv6_only, he_max_concurrent)`（jq 与纯 Bash 双路径共用，其中 `he_max_concurrent` 直接取自 `_xmg_render_policy_params`）。
  - 精确判定条件为 **`[ "$out_strat" = "UseIP" ] && [ "$is_ipv6_only" != "true" ]`**（即非确认单栈主机），逐类场景行为如下：
    1. **双栈宿主机**（`XMG_NET_IPV4=1` & `XMG_NET_IPV6=1`）：`out_strat="UseIP"` 且 `is_ipv6_only="false"` → 注入 `happyEyeballs`。
    2. **栈未知场景与静态基线模板**（`XMG_NET_IPV4` / `XMG_NET_IPV6` 未设置、静态 `templates/config.template.json` 及 `_XMG_DEFAULT_CONFIG_TEMPLATE`）：沿用 `_xmg_render_dns_servers_json`「未知栈按双栈默认处理」约定 → `out_strat="UseIP"` 且 `is_ipv6_only="false"` → 注入 `happyEyeballs`（静态模板使用保守值 `maxConcurrentTry: 2`，动态渲染取 `_xmg_render_policy_params` 的 `2` 或 `4`）。
    3. **纯 IPv4 宿主机**（无论是否启用 WARP）：`out_strat="UseIPv4"` → **不注入** `happyEyeballs`。
    4. **纯 IPv6 宿主机**（`is_ipv6_only="true"`，即便开启 `WARP global` 后 `direct.domainStrategy` 按旧策略被放开为 `"UseIP"`）：宿主机自身的 `freedom` 直连口仍无 IPv4 出口，因此 **仍不注入** `happyEyeballs`。
  - **与 `lib/warp.sh` 的边界协作**：正因确认纯 IPv6 宿主机上的 `direct` 出站无论 WARP 开关与否均不挂载 `happyEyeballs`，`lib/warp.sh` 的 `_xmg_warp_relax_stack_strategy` / `_xmg_warp_restore_stack_strategy` / `xmg_warp_enable` 只需继续维护 `domainStrategy`（`UseIPv6` ↔ `UseIP`），既有的 `.streamSettings.sockopt` 字段（包括双栈主机上的 `happyEyeballs` 与 Keep-Alive）均原样保留，无需编写易碎的 jq/文本增删补丁。
  - `happyEyeballs` 字段模板：
    ```json
    "happyEyeballs": {
      "tryDelayMs": 250,
      "prioritizeIPv6": false,
      "interleave": 1,
      "maxConcurrentTry": <he_max_concurrent>
    }
    ```
  - `maxConcurrentTry` 由 `_xmg_render_policy_params` 统一输出：`extreme_low` 取 `2`（保护 8192 conntrack 上限）；`low` / `mid` / `high` 取 `4`（官方默认）。

#### 5.3.3 内置 DNS 乐观缓存（`lib/render.sh`、`templates/config.template.json`）
在顶层 `dns` 对象固定追加：
```json
"disableCache": false,
"serveStale": true,
"serveExpiredTTL": 3600
```
当 DoH 上游（1.1.1.1 / 8.8.8.8）短暂超时时立即返回缓存记录并在后台刷新，减少影片分片切换时的 DNS 抖动卡顿。

---

### 5.4 内核网络与 WARP 出站自适应调优（`lib/tune.sh`、`lib/warp.sh`、`lib/render.sh`）

#### 5.4.1 内核 TCP/UDP 与 Keep-Alive 优化（`xmg_tune_net_optimize` in `lib/tune.sh`）
1. **TCP 上限保持既有安全边界**：
   - `extreme_low`（≤256MB）：继续保持 `rmem_max / wmem_max = 1048576`、`tcp_mem = 3072 4096 6144`、`conntrack_max = 8192`（防 Swap 颠簸与 OOM）。
   - `low`（≤512MB）：`buf_max = 16777216`（16 MiB）；`mid`/`high`（>512MB）：`buf_max = 33554432`（32 MiB）。
2. **新增分档 UDP 与默认 Socket 缓冲**（改善 QUIC/HTTP3 与 WARP UDP 传输）：
   - `extreme_low`：`net.core.rmem_default = 262144`、`net.core.wmem_default = 262144`、`net.ipv4.udp_rmem_min = 8192`、`net.ipv4.udp_wmem_min = 8192`
   - `low`：`net.core.rmem_default = 524288`、`net.core.wmem_default = 524288`、`net.ipv4.udp_rmem_min = 16384`、`net.ipv4.udp_wmem_min = 16384`
   - `mid` / `high`：`net.core.rmem_default = 1048576`、`net.core.wmem_default = 1048576`、`net.ipv4.udp_rmem_min = 16384`、`net.ipv4.udp_wmem_min = 16384`
   - 注意：走现有的 `_xmg_tune_sysctl_one` 写入逻辑，若精简容器内核缺少某个 UDP 键（`/proc/sys/...` 不存在），自动计为 `skipped` 不报错中断。
3. **系统级 TCP Keep-Alive 收敛**：
   - `net.ipv4.tcp_keepalive_time` 从 `600` 调整为 `180`，`net.ipv4.tcp_keepalive_intvl` 从 `30` 调整为 `15`，`net.ipv4.tcp_keepalive_probes = 5`（总探测周期约 255s，匹配常见 NAT/路由器映射周期）。

#### 5.4.2 WARP 出站自适应 MTU 与多包优选（`lib/render.sh`、`lib/warp.sh`）
1. **安全前提不变**：`noKernelTun: true` 恒定不变；`keepAlive: 25` 恒定不变。
2. **自适应 `mtu` 计算函数 `_xmg_warp_adaptive_mtu()`（置于 `lib/render.sh`，由 `render.sh` 与 `warp.sh` 共用）**：
   - 输入：WARP 归一化后的 `endpoint`（判断是否含 `[` 的 IPv6 端点）+ 虚拟化类型；`render.sh` 仅检查 `declare -F xmg_detect_virt >/dev/null 2>&1`（不从磁盘强行 `source detect.sh`，在生产 `xmg` CLI 与 `warp.sh` 下 `detect.sh` 均已载入）。
   - 为保证测试与宿主机隔离：当 `${XMG_TEST_MODE:-0} = "1"` 且未设置 `MOCK_VIRT` 时，默认按保守未知 `unknown` 处理（输出 `1280`），显式传入 `MOCK_VIRT` 或真实运行（`XMG_TEST_MODE=0`）时按 `xmg_detect_virt` 返回值分档。
   - 规则：
     - 若 endpoint 为 IPv6（含 `[...]`）、或宿主机为容器虚拟化（`docker` / `lxc` / `openvz` / `wsl`）、或虚拟化未知（`unknown`）：`mtu = 1280`（IPv6 最小 MTU，规避嵌套隧道/容器网桥分片黑洞，同时确保 `test_warp.sh` 的 `ipv6_only` 用例稳定命中 `1280`）。
     - 若宿主机为独立内核虚拟机/物理机（`kvm` / `vmware` / `xen` / `hyperv` / `virtualbox` / `baremetal` / `none` 等非容器环境）且 endpoint 为 IPv4：`mtu = 1420`（降低 ~10% WireGuard 封包头开销，提升 4K 吞吐）。
3. **WARP 端点多包质量优选（`xmg_warp_optimize_endpoint` in `lib/warp.sh`）**：
   - Ping 探测从单包 `ping -c 1 -W 1` 升级为 `ping -c 3 -W 1 -i 0.2`（总耗时仅多 ~0.4s/节点），同时提取**丢包率**与**平均 RTT**；
   - 排序规则：**零丢包（0% loss）的端点严格优先于有丢包端点**，同为 0% loss 时取最低平均 RTT（不再因为第 1 个包碰巧回包而选到高丢包节点）。若无 `ping` 或 ICMP 被禁，保留现有 `curl` TCP `:80` 测速兜底。

---

## 6. 迁移、兼容性与影响面

1. **升级已有节点的无缝兼容**：
   - 已部署 `xmg` 的 VPS 升级后，读取旧 `state.env`（可能含 `PROXY_REALITY_PATH`、`PROXY_REALITY_MODE`、`XMG_BUFFER_AUTO` 缺失、`XRAY_CHANNEL=preview`）：
     - `PROXY_REALITY_PATH` / `PROXY_REALITY_MODE` 静默忽略且不触发校验失败；
     - `XMG_BUFFER_AUTO` 缺失时保持既有 `0`（不覆盖用户手工锁定值），新装或显式 `--buffer-size auto` 启用新分档；
     - 已显式写入 `state.env` 的 `XRAY_CHANNEL=preview` 保持用户既有选择，仅新装默认改为 `stable`；
     - REALITY 由 XHTTP 变更为 `RAW + Vision`，用户需重新执行 `xmg proxy link reality` 导入客户端链接。
2. **受影响的文件清单**：
   - 核心脚本：`templates/config.template.json`、`lib/state.sh`、`lib/render.sh`、`lib/proxy.sh`、`lib/tune.sh`、`lib/warp.sh`、`lib/menu.sh`、`lib/doctor.sh`
   - 文档：`README.md`
   - 单元测试更新与新增：`tests/cases/test_render.sh`、`tests/cases/test_render_extreme.sh`、`tests/cases/test_share_link.sh`、`tests/cases/test_state.sh`、`tests/cases/test_adaptive_profile.sh`、`tests/cases/test_proxy_menu_ux.sh`、`tests/cases/test_upgrade_preserve.sh`、`tests/cases/test_tune_oom_guard.sh`、`tests/cases/test_warp.sh`、`tests/cases/test_warp_stack_matrix.sh`（以及新增流媒体自适应/Vision/sockopt/DNS 断言）

---

## 7. 留给实施者的自主决策范围（What's Left to the Builder）

以下细粒度实现细节由实施者结合仓库惯例自行决定，无需再向用户确认：
1. 纯 Bash 与 jq 引擎中新增辅助函数（如 `_xmg_render_policy_params`、`_xmg_render_direct_sockopt_json`、`_xmg_warp_adaptive_mtu`）的具体命名与 JSON 缩进格式。
2. `xmg_warp_optimize_endpoint` 中 3 包 ping 的输出解析细节（兼容 BusyBox `ping` 与 iputils `ping` 的丢包率/avg RTT 正则），以及是否加轻量并发加速。
3. 现有测试文件中因默认参数调整（如 `connIdle`、`bufferSize`、`XRAY_CHANNEL`、`type=tcp`、`edit_reality` 菜单编号）而需同步更新的旧断言，以及新增回归测试的组织方式。
