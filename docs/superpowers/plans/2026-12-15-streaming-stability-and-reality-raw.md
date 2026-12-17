# XMG Streaming Stability, Adaptive Tuning & REALITY RAW+Vision Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Switch XMG REALITY from XHTTP to `RAW + Vision` and make Xray session policies, `sockopt`, stale DNS caching, kernel TCP/UDP parameters, WARP MTU/endpoint selection, and the default core channel adapt automatically to VPS hardware and network topology while preserving 215MB anti-OOM safety.

**Architecture:** Keep pure Bash 4.4+ and jq dual rendering strictly equivalent via shared helper functions in `lib/render.sh`, single-source hardware/stack detection in `lib/detect.sh`/`lib/state.sh`, and isolated render/test execution without cross-file sourcing side effects in `render.sh`. Remove obsolete REALITY XHTTP path/mode knobs cleanly while letting `xmg_state_load` tolerate legacy `state.env` keys on upgrade.

**Tech Stack:** Bash 4.4+, `jq` (optional accelerator), `xray` core (`v24.9.30+` RAW/Vision/policy/sockopt/DNS/WireGuard), Linux `sysctl` (Debian/Ubuntu systemd + Alpine OpenRC/BusyBox), custom `tests/run.sh` test harness.

**Spec:** [2026-12-15-streaming-stability-and-reality-raw-design.md](file:///e:/WK/xmg/docs/superpowers/specs/2026-12-15-streaming-stability-and-reality-raw-design.md)

## Global Constraints

- Pure Bash 4.4+ compatibility across Debian/Ubuntu (`systemd`) and Alpine Linux (`OpenRC` / BusyBox tools); zero forced `jq` or `python3` runtime dependency.
- `lib/render.sh` `jq` path and `_xmg_render_config_bash` path MUST produce semantically identical JSON; `render.sh` MUST NOT proactively `source detect.sh` from disk.
- Forbidden output tokens enforced by `test_render.sh`: `"tcpSettings"`, `"mux"`, `"extra"`, `"email"`, `"accounts"`, `noauth`; `inbound-socks` MUST have zero `streamSettings`; `sockopt` MUST NOT enable `tcpFastOpen`.
- Preserve `extreme_low` (<=256MB) OOM caps (`rmem_max`/`wmem_max=1048576`, `tcp_mem=3072 4096 6144`, `conntrack_max=8192`) and `XMG_BUFFER_AUTO=0` / `XMG_TEST_MODE=1` non-mutation guarantees.
- Keep `WARP` `noKernelTun: true` and `VLESS + XHTTP + TLS` untouched for CDN / VLESS Encryption compatibility.
- Preserve legacy `state.env` upgrade compatibility (`PROXY_REALITY_PATH`, `PROXY_REALITY_MODE`, `XMG_BUFFER_AUTO` absent, empty `shortId`, explicit `XRAY_CHANNEL=preview`).

## Review Focus

1. **`ipv6_only` host + `WARP global` (`direct.domainStrategy` relaxed to `UseIP`)**: `direct` outbound (`freedom`) still has no direct IPv4 interface on an `ipv6_only` host, so `happyEyeballs` MUST NOT be injected when `is_ipv6_only == "true"`, and `_xmg_warp_relax_stack_strategy` / `_xmg_warp_restore_stack_strategy` MUST toggle `UseIPv6 <-> UseIP` without mutating or corrupting `sockopt` -> Pinned in **Task 2**.
2. **Legacy `state.env` upgrade (`PROXY_REALITY_PATH=/xhttp`, `PROXY_REALITY_MODE=auto`, missing `XMG_BUFFER_AUTO`, `XMG_BUFFER_SIZE=4`, `XRAY_CHANNEL=preview`)**: `xmg_state_load` -> `xmg_state_validate` -> `xmg_proxy_apply` MUST succeed with exit 0, preserve `XMG_BUFFER_AUTO=0`, `XMG_BUFFER_SIZE=4`, `XRAY_CHANNEL=preview`, empty `shortId`, derive `connIdle=180` from `$bufsz=4`, and render `RAW + Vision` -> Pinned in **Task 1** & **Task 3**.
3. **Manual `--buffer-size 16` (`XMG_BUFFER_AUTO=0`) / `XMG_TEST_MODE=1` / standalone `render.sh` on a high-RAM host**: `_xmg_render_policy_params "$bufsz"` MUST NOT probe hardware or read `/proc/meminfo`; it MUST derive `180|1|2|2` (`bufsz<=16`), `240|1|3|4` (`<=64`), or `300|2|5|4` (`>64`) directly from `$bufsz` -> Pinned in **Task 2** & **Task 3**.
4. **Partial packet loss vs ICMP-blocked WARP endpoints across BusyBox and iputils `ping`**: `xmg_warp_optimize_endpoint` MUST rank `0% packet loss` strictly above any non-zero loss even when the lossy node has lower RTT (e.g., `33% loss, 12ms` loses to `0% loss, 35ms`), and treat `100% loss` / failed ping as unreachable so `curl` TCP `:80` fallback engages -> Pinned in **Task 4**.
5. **Minimal container sysctl lacking `net.ipv4.udp_rmem_min` / `udp_wmem_min` under `/proc/sys`**: `xmg_tune_net_optimize` MUST preserve `extreme_low` TCP 1MB/`tcp_mem` caps, emit new UDP/default buffers and `tcp_keepalive_time=180` / `tcp_keepalive_intvl=15`, and let `_xmg_tune_sysctl_one` skip absent `/proc/sys` keys cleanly with exit 0 -> Pinned in **Task 5**.

---

### Task 1: State Schema, Adaptive `bufferSize`, Default `XRAY_CHANNEL=stable`, and Menu Defaults

**Files:**
- Modify: `lib/state.sh:100-128,141-171,797-830`
- Modify: `lib/menu.sh:698-706,742-760,1171-1176`
- Modify: `lib/core.sh:15-17`
- Test: `tests/cases/test_state.sh`, `tests/cases/test_dashboard_ux.sh`, `tests/cases/test_standalone_load.sh`

**Interfaces:**
- Produces:
  - `xmg_state_defaults()` emitting `XMG_BUFFER_SIZE=16`, `XRAY_CHANNEL=stable`, without `PROXY_REALITY_PATH` / `PROXY_REALITY_MODE`.
  - `xmg_state_adaptive_buffer_size([profile])` mapping `extreme_low -> 16`, `low -> 64`, `mid -> 256`, `high -> 512`, with fallback `low -> 64` when profile detection is unavailable.
  - `xmg_state_load()` continuing to accept arbitrary valid `KEY=VALUE` lines from legacy `state.env` without failing validation in `xmg_state_validate()`.

- [ ] **Step 1: Update & add failing assertions in `test_state.sh`, `test_dashboard_ux.sh`, and `test_standalone_load.sh`**

Update old expectations and add legacy-key tolerance test:
- `tests/cases/test_state.sh` lines ~57-59 & ~118: assert defaults `XMG_BUFFER_SIZE` == `"16"`, `XRAY_CHANNEL` == `"stable"`, `xmg_state_all` contains `"XRAY_CHANNEL=stable"`, and add a test loading a legacy `state.env` containing `PROXY_REALITY_ENABLED=1`, `PROXY_REALITY_PATH=/xhttp`, `PROXY_REALITY_MODE=auto`, and valid REALITY UUID/dest/sni/pk/sid, asserting `xmg_state_load` returns `0` and `xmg_state_validate` returns `0`.
- `tests/cases/test_dashboard_ux.sh` line ~583: assert missing `state.env` in `xmg_menu_core_xray` runs with `MISSING_ARGS=[]` (and does NOT emit `--beta`).
- `tests/cases/test_standalone_load.sh` line ~59: assert `core status` outputs `"内核通道: stable"`.

- [ ] **Step 2: Run the targeted tests to verify they fail against current code**

Run: `bash tests/run.sh tests/cases/test_state.sh tests/cases/test_dashboard_ux.sh tests/cases/test_standalone_load.sh`
Expected: FAIL on `XMG_BUFFER_SIZE=16`, `XRAY_CHANNEL=stable`, `MISSING_ARGS=[]`, `"内核通道: stable"`.

- [ ] **Step 3: Implement state defaults, adaptive buffer tiers, and menu/comment updates**

- `lib/state.sh`:
  - In `xmg_state_defaults()` (lines 107-125): remove `'PROXY_REALITY_PATH=/xhttp'` and `'PROXY_REALITY_MODE=auto'`; change `'XMG_BUFFER_SIZE=4'` -> `'XMG_BUFFER_SIZE=16'` and `'XRAY_CHANNEL=preview'` -> `'XRAY_CHANNEL=stable'`.
  - In `xmg_state_adaptive_buffer_size()` (lines 158-169): change `extreme_low -> 16`, `low -> 64`, `mid -> 256`, `high -> 512`, fallback `* -> 64`.
  - In `xmg_state_validate()` (lines 798-825): remove local `rpath`/`rmode`, `_state_val rpath PROXY_REALITY_PATH` check, and `_state_val rmode PROXY_REALITY_MODE` check (keep `xmg_state_validate_mode` for `PROXY_VLESS_MODE`).
- `lib/menu.sh`:
  - In `xmg_menu_core_xray()` (lines 699-705, 743-759): default fallback `chan="stable"`; reorder channel menu prompt to `"选择通道 [1=stable, 2=preview, 3=pinned 指定版本]"` with default `"1"` mapping `1|stable)` and `2|preview)`.
  - In `xmg_onboarding_wizard()` (line 1172): change `"1. VLESS + XHTTP + REALITY..."` to `"1. VLESS + RAW + REALITY + Vision (免证书，推荐；自动优选同区域名)"`.
- `lib/core.sh`:
  - Update comment at line 16 to mark `stable` as panel default.

- [ ] **Step 4: Run targeted tests to verify pass**

Run: `bash tests/run.sh tests/cases/test_state.sh tests/cases/test_dashboard_ux.sh tests/cases/test_standalone_load.sh tests/cases/test_core.sh`
Expected: PASS (`FAIL=0` across all 4 files).

- [ ] **Step 5: Commit Task 1**

```bash
git add lib/state.sh lib/menu.sh lib/core.sh tests/cases/test_state.sh tests/cases/test_dashboard_ux.sh tests/cases/test_standalone_load.sh
git commit -m "feat(state,menu): upgrade bufferSize tiers, set stable default, drop REALITY xhttp state schema"
```

---

### Task 2: Config Template & Dual-Engine Renderer (`RAW + Vision`, Adaptive Policy, `sockopt`, Stale DNS, Adaptive MTU)

**Files:**
- Modify: `templates/config.template.json`
- Modify: `lib/render.sh:74-129,633-721,797-1155,1295-1747`
- Test: `tests/cases/test_render.sh`, `tests/cases/test_render_extreme.sh`, `tests/cases/test_warp_stack_strategy.sh`, `tests/cases/test_dns_servers_stack.sh`

**Interfaces:**
- Consumes: `XMG_BUFFER_SIZE`, `XMG_BUFFER_AUTO` from `state.sh`; optional `xmg_detect_mem_profile` / `xmg_detect_virt` if already declared (`declare -F`).
- Produces:
  - `_xmg_render_policy_params(bufsz)` -> `"<connIdle>|<uplinkOnly>|<downlinkOnly>|<he_max_concurrent>"` (`180|1|2|2`, `240|1|3|4`, `300|2|5|4`).
  - `_xmg_render_reality_inbound_json(listen, port, uuid, dest, sni, privkey, shortid)` rendering `"flow": "xtls-rprx-vision"`, `"network": "raw"`, `"rawSettings": {"header": {"type": "none"}}`, and `streamSettings.sockopt` (`tcpKeepAliveIdle: 60`, `tcpKeepAliveInterval: 15`, `tcpUserTimeout: 15000`).
  - `_xmg_render_direct_sockopt_json(out_strat, is_ipv6_only, he_max_concurrent)` rendering `domainStrategy`, `tcpKeepAliveIdle: 45`, `tcpKeepAliveInterval: 15`, `tcpUserTimeout: 10000`, and conditional `happyEyeballs` ONLY when `[ "$out_strat" = "UseIP" ] && [ "$is_ipv6_only" != "true" ]`.
  - `_xmg_warp_adaptive_mtu(endpoint)` returning `1280` or `1420`.

- [ ] **Step 1: Write/update failing tests in `test_render.sh` and `test_render_extreme.sh`**

- Update `tests/cases/test_render.sh`:
  - Replace hardcoded `connIdle: 60`/`uplinkOnly: 0`/`downlinkOnly: 0` checks in dual-stack (`UseIP`) and default standalone scenarios with adaptive expectations (`bufsz=16` default when `detect.sh` absent -> `connIdle: 180`, `uplinkOnly: 1`, `downlinkOnly: 2`, `bufferSize: 16`; verify `bufsz=64` -> `240/1/3`, `bufsz=256` -> `300/2/5`).
  - Add REALITY `RAW + Vision` assertions on BOTH `jq` (`xmg_render_config`) and Bash (`_xmg_render_config_bash`) paths: `"network": "raw"`, `"rawSettings"`, `"header": {"type": "none"}`, `"flow": "xtls-rprx-vision"`, inbound `"tcpKeepAliveIdle": 60`, `"tcpUserTimeout": 15000`, and assert absence of `"tcpSettings"` and legacy REALITY `"xhttpSettings"`.
  - Add `inbound-vless` (`VLESS+XHTTP+TLS`) `sockopt` assertion (`"tcpKeepAliveIdle": 60`, `"tcpKeepAliveInterval": 15`, `"tcpUserTimeout": 15000`), while keeping `"inbound-socks"` free of `streamSettings` and `"inbound-ss2022"` free of `streamSettings`, and asserting `"tcpFastOpen"` does NOT appear anywhere.
  - Add DNS cache assertions: `"disableCache": false`, `"serveStale": true`, `"serveExpiredTTL": 3600`.
  - Add **Review Focus #1 & #3** assertions on both `jq` and Bash paths:
    1. `dual` (`XMG_NET_IPV4=1 XMG_NET_IPV6=1`) -> `direct.streamSettings.sockopt` has `tcpKeepAliveIdle: 45`, `tcpUserTimeout: 10000`, AND `happyEyeballs` (`tryDelayMs: 250`, `prioritizeIPv6: false`, `interleave: 1`, `maxConcurrentTry: 2` when `bufsz=16`, `4` when `bufsz=64`).
    2. `ipv4_only` (`XMG_NET_IPV4=1 XMG_NET_IPV6=0`) -> `direct` omits `happyEyeballs`.
    3. `ipv6_only` + `WARP global` (`XMG_NET_IPV4=0 XMG_NET_IPV6=1`, `WARP_ENABLED=1`, `WARP_MODE=global`, `WARP_IPV4=172.16.0.2`) -> `direct.streamSettings.sockopt.domainStrategy` is `"UseIP"` yet `happyEyeballs` MUST be absent!
    4. Even with `detect.sh` sourced and `MOCK_MEM_TOTAL_KB=4194304`, setting `XMG_BUFFER_AUTO=0` & `XMG_BUFFER_SIZE=16` (or `XMG_TEST_MODE=1`) yields `connIdle: 180`, `uplinkOnly: 1`, `downlinkOnly: 2`, `maxConcurrentTry: 2`; with `XMG_BUFFER_AUTO=1` & `XMG_TEST_MODE=0` & `XMG_BUFFER_SIZE=256`, yields `300`, `2`, `5`, `maxConcurrentTry: 4`.
- Update `tests/cases/test_render_extreme.sh` line 81: empty/invalid `bufsz` fallback becomes `16` instead of `4` (`"bufferSize": 16`).

- [ ] **Step 2: Run `test_render.sh` and `test_render_extreme.sh` to verify expected failures**

Run: `bash tests/run.sh tests/cases/test_render.sh tests/cases/test_render_extreme.sh`
Expected: FAIL on `"network": "raw"`, `"connIdle": 180`, `"serveStale": true`, `"happyEyeballs"`, fallback `16`.

- [ ] **Step 3: Implement template & dual-engine helpers in `templates/config.template.json` and `lib/render.sh`**

- Update `templates/config.template.json` and `_XMG_DEFAULT_CONFIG_TEMPLATE` in `lib/render.sh`:
  - `dns`: add `"disableCache": false`, `"serveStale": true`, `"serveExpiredTTL": 3600`.
  - `policy.levels.0`: `"connIdle": 300`, `"uplinkOnly": 2`, `"downlinkOnly": 5`, `"bufferSize": 16`.
  - `direct` (`freedom`) `sockopt`: add `"tcpKeepAliveIdle": 45`, `"tcpKeepAliveInterval": 15`, `"tcpUserTimeout": 10000`, `"happyEyeballs": {"tryDelayMs": 250, "prioritizeIPv6": false, "interleave": 1, "maxConcurrentTry": 2}`.
- Implement helpers in `lib/render.sh`:
  - `_xmg_render_policy_params(bufsz)`: read `buf_auto="$(_xmg_render_get_val XMG_BUFFER_AUTO 1)"`; ONLY if `[ "$buf_auto" = "1" ] && [ "${XMG_TEST_MODE:-0}" != "1" ]` and `declare -F xmg_detect_mem_profile >/dev/null 2>&1`, determine tier via `xmg_detect_mem_profile`; otherwise map `bufsz <= 16 -> extreme_low`, `<= 64 -> low`, `> 64 -> mid`. Return `180|1|2|2`, `240|1|3|4`, or `300|2|5|4`. (Never source `detect.sh` from disk.)
  - `_xmg_warp_adaptive_mtu(endpoint)`: if `endpoint` contains `[` (IPv6), return `1280`; if `XMG_TEST_MODE=1` and `MOCK_VIRT` unset, treat virt as `unknown`; else if `declare -F xmg_detect_virt >/dev/null 2>&1`, read `xmg_detect_virt`. Container/unknown (`docker`/`lxc`/`openvz`/`wsl`/`unknown`/`""`) -> `1280`; non-container (`kvm`/`vmware`/`xen`/`hyperv`/`virtualbox`/`baremetal`/`none`) -> `1420`.
  - `_xmg_render_direct_sockopt_json(out_strat, is_ipv6_only, he_max_concurrent)`: emit compact valid JSON object containing `domainStrategy`, `tcpKeepAliveIdle: 45`, `tcpKeepAliveInterval: 15`, `tcpUserTimeout: 10000`, and append `happyEyeballs` (`tryDelayMs: 250`, `prioritizeIPv6: false`, `interleave: 1`, `maxConcurrentTry: <he_max_concurrent>`) iff `[ "$out_strat" = "UseIP" ] && [ "$is_ipv6_only" != "true" ]`.
  - `_xmg_render_reality_inbound_json(listen, port, uuid, dest, sni, privkey, shortid)`: drop `path`/`mode`; add `"flow": "xtls-rprx-vision"` under `users[0]`; change `streamSettings` to `"network": "raw"`, `"rawSettings": {"header": {"type": "none"}}`; add `"sockopt": {"tcpKeepAliveIdle": 60, "tcpKeepAliveInterval": 15, "tcpUserTimeout": 15000}` inside `streamSettings`.
  - Update `_xmg_render_config_bash` & `xmg_render_config` (`jq` path):
    - Change `XMG_BUFFER_SIZE` default/fallback `"4"` -> `"16"`.
    - Read `conn_idle`, `uplink_only`, `downlink_only`, `he_max_concurrent` from `_xmg_render_policy_params "$bufsz"`.
    - Emit `dns.disableCache = false`, `dns.serveStale = true`, `dns.serveExpiredTTL = 3600`.
    - Inject `"sockopt": {"tcpKeepAliveIdle": 60, "tcpKeepAliveInterval": 15, "tcpUserTimeout": 15000}` into `inbound-vless` (`streamSettings`), NEVER into `inbound-socks` or `inbound-ss2022`.
    - Use `$(_xmg_render_direct_sockopt_json ...)` (passed via `--argjson direct_sockopt` in `jq` path) for `direct.streamSettings.sockopt` across all 3 outbound branches (`warp routing`, `warp global`, `no warp`).
    - Use `$(_xmg_warp_adaptive_mtu "$warp_endpoint")` (computed after `_xmg_render_normalize_warp_endpoint` and passed via `--argjson warp_mtu` in `jq` path) for `warp-out.settings.mtu`.
    - Remove dead `PROXY_REALITY_PATH` / `PROXY_REALITY_MODE` lookups in `lib/render.sh`.

- [ ] **Step 4: Run render and stack tests to verify pass**

Run: `bash tests/run.sh tests/cases/test_render.sh tests/cases/test_render_extreme.sh tests/cases/test_dns_servers_stack.sh tests/cases/test_warp_stack_strategy.sh tests/cases/test_warp_stack_matrix.sh`
Expected: PASS (`FAIL=0` across all 5 files).

- [ ] **Step 5: Commit Task 2**

```bash
git add templates/config.template.json lib/render.sh tests/cases/test_render.sh tests/cases/test_render_extreme.sh
git commit -m "feat(render): switch REALITY to RAW+Vision, add adaptive policy/sockopt/happyEyeballs/DNS/WARP MTU"
```

---

### Task 3: REALITY CLI, Share Links, Status, Interactive Wizards/Editor & Adaptive Profile Tests (`lib/proxy.sh`)

**Files:**
- Modify: `lib/proxy.sh:140-163,306-315,435-490,880-1002,1235-1257,2875-2921,3235-3245,3510-3593,3842-3955,4274-4278`
- Test: `tests/cases/test_share_link.sh`, `tests/cases/test_adaptive_profile.sh`, `tests/cases/test_proxy_menu_ux.sh`, `tests/cases/test_upgrade_preserve.sh`, `tests/cases/test_proxy_cli.sh`, `tests/cases/test_reality_switch.sh`

**Interfaces:**
- Consumes: Task 1 (`xmg_state_adaptive_buffer_size` `16|64|256|512`, cleaned `state.sh` schema) & Task 2 (`RAW + Vision` rendered JSON).
- Produces:
  - `xmg_proxy_reality_link()` printing `vless://<uuid>@<host>:<port>?encryption=none&flow=xtls-rprx-vision&security=reality&sni=<sni>&fp=chrome&pbk=<pbk>[&sid=<sid>]&spx=%2F&type=tcp&headerType=none#XMG-VLESS-REALITY`.
  - `xmg_proxy_edit_reality()` 8-item menu (`1) 监听端口`, `2) 监听地址`, `3) 伪装域名(SNI)`, `4) 回落目标(dest)`, `5) UUID`, `6) NAT 外部端口`, `7) 公网地址`, `8) shortId`).
  - `xmg_proxy_apply` rejecting obsolete `--reality-path` / `--reality-mode` cleanly via unknown flag error (`exit 2`), while tolerating and printing one friendly migration tip when upgrading an active REALITY node that still carries `PROXY_REALITY_PATH` in `XMG_STATE`.

- [ ] **Step 1: Update & add failing assertions across proxy test files**

- `tests/cases/test_share_link.sh`: remove `PROXY_REALITY_PATH`/`PROXY_REALITY_MODE` fixtures from lines ~134-185; replace `"type=xhttp"` expectation at line ~153 with assertions for `"flow=xtls-rprx-vision"`, `"type=tcp"`, `"headerType=none"`, and `t_not_contains` `"type=xhttp"`.
- `tests/cases/test_adaptive_profile.sh`: update adaptive buffer mapping assertions (`extreme_low -> 16`, `low -> 64`, `mid -> 256`, `high -> 512`, cgroup 256MB -> `16`, cgroup 512MB -> `64`), fresh init default `XMG_BUFFER_SIZE=16`, OpenRC `32 -> 64`, and `--buffer-size auto` policy assertions (`"connIdle": 300`, `"uplinkOnly": 2`, `"downlinkOnly": 5`); keep legacy `state.env` `XMG_BUFFER_SIZE=4` upgrade test (`bufferSize: 4`, `XMG_BUFFER_AUTO=0`) and assert legacy constrained config renders `"connIdle": 180` + drift hint warns `bufferSize=4` vs `512`.
- `tests/cases/test_proxy_menu_ux.sh` line ~214: adjust edit menu selection from `8` (old NAT port) -> `6` (new NAT port index in 8-item menu), plus assert removed path/mode options are gone.
- `tests/cases/test_upgrade_preserve.sh`: keep `PROXY_REALITY_PATH=/xhttp` + `PROXY_REALITY_MODE=auto` in the legacy fixture and assert `xmg_proxy_apply` exits `0`, preserves empty `shortId`, and renders `"network": "raw"` + `"xtls-rprx-vision"`.

- [ ] **Step 2: Run the targeted proxy tests to verify they fail**

Run: `bash tests/run.sh tests/cases/test_share_link.sh tests/cases/test_adaptive_profile.sh tests/cases/test_proxy_menu_ux.sh tests/cases/test_upgrade_preserve.sh`
Expected: FAIL on `flow=xtls-rprx-vision`, `type=tcp`, `16/64/256`, `connIdle: 300`, edit menu item 6, `"network": "raw"`.

- [ ] **Step 3: Implement `lib/proxy.sh` updates**

- Remove `--reality-path` / `--reality-mode` from `xmg_proxy_parse_args()` and `_xmg_stage_param PROXY_REALITY_PATH` / `PROXY_REALITY_MODE` from `xmg_proxy_apply()`.
- In `xmg_proxy_apply()`: when `${_was_reality_on:-0} = "1"` and `[ -n "${XMG_STATE[PROXY_REALITY_PATH]:-}" ]`, emit one non-blocking `xmg_info` reminding users upgrading REALITY from XHTTP to RAW+Vision to refresh client share link (`xmg proxy link reality`).
- In `xmg_proxy_reality_link()`: remove `path`/`mode`/`q_path`; output `vless://${q_uuid}@${host}:${port}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${q_sni}&fp=chrome&pbk=${q_pbk}${sid_q}&spx=%2F&type=tcp&headerType=none#XMG-VLESS-REALITY`.
- Update `xmg_proxy_status()`: `[VLESS + RAW + REALITY]`, print `"  传输: raw (flow: xtls-rprx-vision)"` instead of `path`/`mode` (keep `--json` public keys intact).
- Update `xmg_proxy_print_compact_table()`: replace `path: $r_path` on REALITY line with `raw+Vision`.
- Update `xmg_proxy_reality_wizard()`: banner `"配置 VLESS + RAW + REALITY + Vision (免证书)"`, remove `r_path`/`r_mode` reads, info text, and `--reality-path`/`--reality-mode` args.
- Update `xmg_proxy_edit_reality()`: remove `r_path`/`r_mode` options (`5)`/`6)`), renumber items `1..8` (`5) UUID`, `6) NAT 外部端口`, `7) 公网地址`, `8) shortId`), update confirm prompt `"确认立即应用并启用 VLESS + RAW + REALITY + Vision (保留其余并行协议)?"`, remove `--reality-path`/`--reality-mode` from `apply_args`.
- Update `xmg_proxy_advanced_menu()` line 4276 to `"3. 停用 VLESS + RAW + REALITY"`.

- [ ] **Step 4: Run all proxy tests to verify pass**

Run: `bash tests/run.sh tests/cases/test_share_link.sh tests/cases/test_adaptive_profile.sh tests/cases/test_proxy_menu_ux.sh tests/cases/test_upgrade_preserve.sh tests/cases/test_proxy_cli.sh tests/cases/test_reality_switch.sh`
Expected: PASS (`FAIL=0` across all 6 files).

- [ ] **Step 5: Commit Task 3**

```bash
git add lib/proxy.sh tests/cases/test_share_link.sh tests/cases/test_adaptive_profile.sh tests/cases/test_proxy_menu_ux.sh tests/cases/test_upgrade_preserve.sh
git commit -m "feat(proxy): migrate REALITY CLI, links, status, and edit UI to RAW+Vision"
```

---

### Task 4: WARP Adaptive MTU Export & Multi-Packet Loss-Aware Endpoint Optimization (`lib/warp.sh`)

**Files:**
- Modify: `lib/warp.sh:456-577,1138-1168`
- Test: `tests/cases/test_warp.sh`

**Interfaces:**
- Consumes: `_xmg_warp_adaptive_mtu(endpoint)` from `lib/render.sh` (sourced at `lib/warp.sh:108-116`, with defensive `1280` fallback if function absent).
- Produces:
  - `xmg_warp_export_xray_outbound` writing `"mtu": <1280_or_1420>` computed via `_xmg_warp_adaptive_mtu`.
  - `xmg_warp_optimize_endpoint` probing each endpoint via `ping -c 3 -W 1 -i 0.2` (plus `-6` / `ping6 -c 3 -W 1 -i 0.2` for IPv6), extracting loss percentage and avg RTT across BusyBox/iputils formats, preferring `0%` loss strictly ahead of any non-zero loss, breaking ties by lowest avg RTT, and falling back to TCP `:80` `curl` when `ping` is missing or returns `100%` loss / unparseable RTT.

- [ ] **Step 1: Add failing tests in `tests/cases/test_warp.sh`**

Append two focused test blocks to `tests/cases/test_warp.sh`:
1. Adaptive MTU export test under dual-stack IPv4 endpoint (`162.159.192.1:2408`):
   - `MOCK_VIRT=kvm xmg_warp_export_xray_outbound` -> contains `"mtu": 1420` (allow explicitly opting out of the default `XMG_TEST_MODE=1` `unknown` guard when `MOCK_VIRT` is non-empty, matching Spec §5.4.2).
   - `MOCK_VIRT=docker xmg_warp_export_xray_outbound` -> contains `"mtu": 1280`.
   - `ipv6_only` existing test -> continues asserting `"mtu": 1280` even if `MOCK_VIRT=kvm`.
2. Multi-packet ping quality ranking test (override `XMG_TEST_MODE=0`, mock `xmg_require_root`, `xmg_warp_detect_native_geo`, `ping`, and `curl`):
   - Endpoint A (`162.159.192.1`) returns iputils-style `3 packets transmitted, 2 received, 33% packet loss ... rtt min/avg/max/mdev = 10.0/12.0/15.0/2.0 ms`.
   - Endpoint B (`162.159.193.1`) returns BusyBox-style `3 packets transmitted, 3 packets received, 0% packet loss ... round-trip min/avg/max = 30.0/35.0/40.0 ms`.
   - All other endpoints timeout -> `ping` fails / `curl` stub fails.
   - Assert chosen endpoint is `"162.159.193.1:2408"` (`0%` loss beats lower-RTT `33%` loss!).
   - Also test all `ping` returning `100% packet loss` -> falls back cleanly to `curl` TCP `:80` timing without failing.

- [ ] **Step 2: Run `test_warp.sh` to verify failures**

Run: `bash tests/run.sh tests/cases/test_warp.sh`
Expected: FAIL on `"mtu": 1420` and multi-packet loss-aware selection (`162.159.193.1:2408`).

- [ ] **Step 3: Implement WARP adaptive MTU & multi-packet ping ranking in `lib/warp.sh`**

- In `xmg_warp_export_xray_outbound()` (around line 1161): compute `w_mtu="1280"`; after finalizing `endpoint`, if `declare -F _xmg_warp_adaptive_mtu >/dev/null 2>&1`, set `w_mtu="$(_xmg_warp_adaptive_mtu "$endpoint")"` and emit `"mtu": $w_mtu`.
- In `xmg_warp_optimize_endpoint()` (lines 515-566):
  - Parse integer packet loss (`0..100`) and average RTT (`avg` in `min/avg/max`, supporting both iputils `min/avg/max/mdev` and BusyBox `min/avg/max`) from `ping -c 3 -W 1 -i 0.2` (with `-6` / `ping6 -c 3 -W 1 -i 0.2` for IPv6).
  - If `ping` is unavailable or yields `100%` loss / empty RTT, fall back to `curl` TCP `:80` timing and assign `loss=0` when `ping` binary is absent or `loss=1` when `ping` exists (so verified `0%`-loss ICMP nodes outrank partial-loss and ICMP-blocked fallback nodes, while ICMP-blocked hosts still rank reachable endpoints cleanly by TCP connect ms).
  - Compare `(loss < best_loss) || (loss == best_loss && rtt < best_rtt)` to select `best_ep` and log loss% + avg RTT clearly.

- [ ] **Step 4: Run all WARP tests to verify pass**

Run: `bash tests/run.sh tests/cases/test_warp.sh tests/cases/test_warp_tune_ux.sh tests/cases/test_warp_stack_strategy.sh tests/cases/test_warp_stack_matrix.sh`
Expected: PASS (`FAIL=0` across all 4 files).

- [ ] **Step 5: Commit Task 4**

```bash
git add lib/warp.sh tests/cases/test_warp.sh
git commit -m "feat(warp): adapt MTU by endpoint/virtualization and prefer zero-loss endpoints in multi-ping"
```

---

### Task 5: Kernel UDP/Default Buffer & Keep-Alive Tuning, Documentation Sync & Full Verification (`lib/tune.sh`, `README.md`)

**Files:**
- Modify: `lib/tune.sh:640-670`
- Modify: `README.md`
- Test: `tests/cases/test_tune_oom_guard.sh` (plus full `bash tests/run.sh` sweep)

**Interfaces:**
- Consumes: `profile` (`extreme_low`, `low`, `mid`, `high`) already computed in `xmg_tune_net_optimize()` (`lib/tune.sh:574-615`).
- Produces: sysctl config `$XMG_TUNE_SYSCTL_NET_CONF` containing tiered `net.core.rmem_default`/`wmem_default`, `net.ipv4.udp_rmem_min`/`udp_wmem_min`, and `tcp_keepalive_time = 180`, `tcp_keepalive_intvl = 15`.

- [ ] **Step 1: Add failing tests in `tests/cases/test_tune_oom_guard.sh`**

Assert on `NET_CONF` (`extreme_low`), a new `low` (`512MB`) sysctl output, and `NET_CONF_HIGH` (`4096MB`):
- `extreme_low`: keeps existing `1048576` & `tcp_mem = 3072 4096 6144`, AND contains `net.core.rmem_default = 262144`, `net.core.wmem_default = 262144`, `net.ipv4.udp_rmem_min = 8192`, `net.ipv4.udp_wmem_min = 8192`, `net.ipv4.tcp_keepalive_time = 180`, `net.ipv4.tcp_keepalive_intvl = 15`.
- `low`: contains `net.core.rmem_default = 524288`, `net.core.wmem_default = 524288`, `net.ipv4.udp_rmem_min = 16384`, `net.ipv4.udp_wmem_min = 16384`.
- `high`: contains `net.core.rmem_default = 1048576`, `net.core.wmem_default = 1048576`, `net.ipv4.udp_rmem_min = 16384`, `net.ipv4.udp_wmem_min = 16384`.
- **Review Focus #5**: invoke `xmg_tune_sysctl_apply "$XMG_TUNE_SYSCTL_NET_CONF"` against a temp `XMG_PROC_SYS_ROOT` containing `net/core/somaxconn` etc. while intentionally omitting `net/ipv4/udp_rmem_min` and `net/ipv4/udp_wmem_min`, asserting `xmg_tune_sysctl_apply` returns `0` cleanly (absent UDP keys counted as skipped, not error).

- [ ] **Step 2: Run `test_tune_oom_guard.sh` to verify failure**

Run: `bash tests/run.sh tests/cases/test_tune_oom_guard.sh`
Expected: FAIL on missing `rmem_default`, `udp_rmem_min`, `tcp_keepalive_time = 180`, `tcp_keepalive_intvl = 15`.

- [ ] **Step 3: Update `lib/tune.sh` and `README.md`**

- `lib/tune.sh` in `xmg_tune_net_optimize()` (lines ~575-666):
  - Set `buf_default` and `udp_min` alongside `buf_max` inside `case "$profile"`:
    - `extreme_low`: `buf_default=262144`, `udp_min=8192`
    - `low`: `buf_default=524288`, `udp_min=16384`
    - `mid` / `high`: `buf_default=1048576`, `udp_min=16384`
  - Emit `net.core.rmem_default = $buf_default`, `net.core.wmem_default = $buf_default`, `net.ipv4.udp_rmem_min = $udp_min`, `net.ipv4.udp_wmem_min = $udp_min`.
  - Change `net.ipv4.tcp_keepalive_time = 180` and `net.ipv4.tcp_keepalive_intvl = 15`.
- `README.md`: update protocol/channel/tuning descriptions around lines 56-135 to document `VLESS + RAW + REALITY + Vision`, `stable` default core channel, hardware/network-adaptive policy/sockopt/DNS/kernel/WARP behavior, and `type=tcp&headerType=none&flow=xtls-rprx-vision` link format (keeping `VLESS + XHTTP + TLS` documented accurately).

- [ ] **Step 4: Run `test_tune_oom_guard.sh` and the ENTIRE test suite**

Run: `bash tests/run.sh tests/cases/test_tune_oom_guard.sh`
Run: `bash tests/run.sh`
Expected: ALL test cases in `tests/cases/test_*.sh` PASS (`FAIL=0`).

- [ ] **Step 5: Commit Task 5**

```bash
git add lib/tune.sh README.md tests/cases/test_tune_oom_guard.sh
git commit -m "feat(tune,docs): add adaptive UDP/socket buffers, tighten keepalive, update README"
```
