#!/usr/bin/env bash
# REALITY 目标域名按地区独立池、无 CDN 门禁与官方合规探测单测
# shellcheck shell=bash

_TRT_TMP="$(mktemp -d)"
trap 'rm -rf "$_TRT_TMP"' EXIT

export XMG_HOME="$_TRT_TMP/opt_xmg"
export XMG_LIB_DIR="$TESTS_DIR/../lib"
export XMG_ETC_DIR="$_TRT_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$_TRT_TMP/log"
export XMG_BACKUP_DIR="$_TRT_TMP/backups"
export XMG_XRAY_CONFIG="$_TRT_TMP/xray/config.json"
export XMG_XRAY_BIN="$_TRT_TMP/fake-xray"
export XMG_NET_IPV4=1
export XMG_NET_IPV6=0

export XMG_TEST_MODE=1
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
export XMG_PROXY_NO_RELOAD=1

mkdir -p "$_TRT_TMP/xray" "$XMG_XRAY_STATE_DIR" "$XMG_LOG_DIR" "$XMG_BACKUP_DIR"

cat > "$XMG_XRAY_BIN" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
    uuid) echo "11111111-2222-4333-8444-555555555555" ;;
    x25519)
        echo "Private key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        echo "Public key: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
        ;;
    run) exit 0 ;;
    *) exit 0 ;;
esac
FAKE
chmod +x "$XMG_XRAY_BIN"

source "$XMG_LIB_DIR/common.sh"
source "$XMG_LIB_DIR/os.sh"
source "$XMG_LIB_DIR/detect.sh"
source "$XMG_LIB_DIR/state.sh"
source "$XMG_LIB_DIR/render.sh"
source "$XMG_LIB_DIR/xray.sh"
source "$XMG_LIB_DIR/proxy.sh"

# 1. 地区键映射：JP/SG/HK 独立保留，US 与其他地区/空值统一映射为 US
t_equals "JP 映射为独立区 JP" "$(_xmg_proxy_reality_region_key jp)" "JP"
t_equals "SG 映射为独立区 SG" "$(_xmg_proxy_reality_region_key SG)" "SG"
t_equals "HK 映射为独立区 HK" "$(_xmg_proxy_reality_region_key " hk ")" "HK"
t_equals "US 映射为 US" "$(_xmg_proxy_reality_region_key US)" "US"
t_equals "欧洲 DE 统一回退 US" "$(_xmg_proxy_reality_region_key DE)" "US"
t_equals "欧洲 NL 统一回退 US" "$(_xmg_proxy_reality_region_key NL)" "US"
t_equals "其他地区 AU 统一回退 US" "$(_xmg_proxy_reality_region_key AU)" "US"
t_equals "空地区码统一回退 US" "$(_xmg_proxy_reality_region_key "")" "US"

# 2. 四地区独立池完整性与无跨区重叠校验
_jp_pool="$(_xmg_proxy_reality_pool_for_region JP)"
_sg_pool="$(_xmg_proxy_reality_pool_for_region SG)"
_hk_pool="$(_xmg_proxy_reality_pool_for_region HK)"
_us_pool="$(_xmg_proxy_reality_pool_for_region US)"
_de_pool="$(_xmg_proxy_reality_pool_for_region DE)"

t_contains "JP 池含 ftp.jaist.ac.jp" "$_jp_pool" "ftp.jaist.ac.jp"
t_contains "JP 池含 ftp.riken.jp" "$_jp_pool" "ftp.riken.jp"
t_contains "SG 池含 mirror.freedif.org" "$_sg_pool" "mirror.freedif.org"
t_contains "SG 池含 download.nus.edu.sg" "$_sg_pool" "download.nus.edu.sg"
t_contains "HK 池含 mirror.xtom.com.hk" "$_hk_pool" "mirror.xtom.com.hk"
t_contains "HK 池含 ftp.cuhk.edu.hk" "$_hk_pool" "ftp.cuhk.edu.hk"
t_contains "US 池含 mirrors.ocf.berkeley.edu" "$_us_pool" "mirrors.ocf.berkeley.edu"
t_contains "US 池含 ftp.osuosl.org" "$_us_pool" "ftp.osuosl.org"
t_equals "其他地区(DE)池与 US 通用池完全一致" "$_de_pool" "$_us_pool"

# 确认四地区池不包含常见 CDN 大厂域名
_all_pools="${_jp_pool}"$'\n'"${_sg_pool}"$'\n'"${_hk_pool}"$'\n'"${_us_pool}"
t_not_contains "候选池不含 www.microsoft.com" "$_all_pools" "microsoft.com"
t_not_contains "候选池不含 cloudflare.com" "$_all_pools" "cloudflare.com"
t_not_contains "候选池不含 www.kernel.org(Fastly CDN)" "$_all_pools" "www.kernel.org"
t_not_contains "候选池不含 www.freebsd.org(Fastly CDN)" "$_all_pools" "www.freebsd.org"

# 3. 扩展版共享 CDN 响应头拦截校验
t_assert "识别 Cloudflare cf-ray" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\ncf-ray: 8a123-NRT'
t_assert "识别 CloudFront x-amz-cf-id" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nx-amz-cf-id: abcdef=='
t_assert "识别 Fastly x-fastly-request-id" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nx-fastly-request-id: 12345'
t_assert "识别 Fastly x-served-by cache-" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nx-served-by: cache-hnd18720-HND'
t_assert "识别 Akamai server: AkamaiGHost" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nServer: AkamaiGHost'
t_assert "识别 Akamai x-akamai-transformed" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nX-Akamai-Transformed: 9 - 0'
t_assert "识别 BunnyCDN server: BunnyCDN" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nServer: BunnyCDN-SG1-123'
t_assert "识别 Azure FrontDoor x-azure-ref" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nX-Azure-Ref: 0abc=='
t_assert "识别 Via 中的 CloudFront" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nVia: 1.1 abc.cloudfront.net (CloudFront)'

_rc_nginx=0
_xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nServer: nginx/1.24.0\nContent-Type: text/html' || _rc_nginx=$?
t_equals "独立 nginx 镜像源不被误判为 CDN" "$_rc_nginx" "1"

_rc_apache=0
_xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nServer: Apache/2.4.58\nAccept-Ranges: bytes' || _rc_apache=$?
t_equals "独立 Apache 镜像源不被误判为 CDN" "$_rc_apache" "1"

# 4. 纯 Bash 秒转毫秒整数（零 fork）
t_equals "0.085321 转为 85ms" "$(_xmg_proxy_sec_to_ms "0.085321")" "85"
t_equals "1.250000 转为 1250ms" "$(_xmg_proxy_sec_to_ms "1.250000")" "1250"
t_equals "0.000400 下限保底 1ms" "$(_xmg_proxy_sec_to_ms "0.000400")" "1"
_rc_bad_ms=0
_xmg_proxy_sec_to_ms "invalid" >/dev/null 2>&1 || _rc_bad_ms=$?
t_equals "非法耗时返回非 0" "$_rc_bad_ms" "1"

# 5. 按 VPS 地区自动优选路由校验（JP / SG / HK / US / 其他地区→US）
t_equals "日本 VPS 优选日本独立域名" "$(XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_auto_target)" "ftp.jaist.ac.jp"
t_equals "新加坡 VPS 优选新加坡独立域名" "$(XMG_MOCK_VPS_COUNTRY=SG xmg_proxy_reality_auto_target)" "mirror.freedif.org"
t_equals "香港 VPS 优选香港独立域名" "$(XMG_MOCK_VPS_COUNTRY=HK xmg_proxy_reality_auto_target)" "mirror.xtom.com.hk"
t_equals "美国 VPS 优选美国独立域名" "$(XMG_MOCK_VPS_COUNTRY=US xmg_proxy_reality_auto_target)" "mirrors.ocf.berkeley.edu"
t_equals "德国 VPS 通用美国地区域名" "$(XMG_MOCK_VPS_COUNTRY=DE xmg_proxy_reality_auto_target)" "mirrors.ocf.berkeley.edu"
t_equals "英国 VPS 通用美国地区域名" "$(XMG_MOCK_VPS_COUNTRY=GB xmg_proxy_reality_auto_target)" "mirrors.ocf.berkeley.edu"
t_equals "显式传参 SG 覆盖地区优选" "$(xmg_proxy_reality_auto_target SG)" "mirror.freedif.org"

# 6. 端到端 xmg_proxy_apply --reality-sni auto 在多地区下正确落盘并同步 target
xmg_state_init >/dev/null 2>&1
t_equals "初始默认 PROXY_REALITY_SNI 为无 CDN 美国源站" "$(xmg_state_get PROXY_REALITY_SNI)" "mirrors.ocf.berkeley.edu"
t_equals "初始默认 PROXY_REALITY_DEST 为无 CDN 美国源站:443" "$(xmg_state_get PROXY_REALITY_DEST)" "mirrors.ocf.berkeley.edu:443"

XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_apply --vless off --socks off --reality on --reality-sni auto >/dev/null 2>&1
t_equals "JP VPS auto 模式写入日本 SNI" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.jaist.ac.jp"
t_equals "JP VPS auto 模式同步日本 target" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.jaist.ac.jp:443"

XMG_MOCK_VPS_COUNTRY=HK xmg_proxy_apply --reality on --reality-sni auto >/dev/null 2>&1
t_equals "HK VPS auto 模式写入香港 SNI" "$(xmg_state_get PROXY_REALITY_SNI)" "mirror.xtom.com.hk"
t_equals "HK VPS auto 模式同步香港 target" "$(xmg_state_get PROXY_REALITY_DEST)" "mirror.xtom.com.hk:443"

XMG_MOCK_VPS_COUNTRY=FR xmg_proxy_apply --reality on --reality-sni auto >/dev/null 2>&1
t_equals "FR VPS auto 模式回退美国通用 SNI" "$(xmg_state_get PROXY_REALITY_SNI)" "mirrors.ocf.berkeley.edu"
t_equals "FR VPS auto 模式回退美国通用 target" "$(xmg_state_get PROXY_REALITY_DEST)" "mirrors.ocf.berkeley.edu:443"

# 7. _xmg_proxy_reality_probe_domain 空域名防御
_rc_probe_empty=0
_xmg_proxy_reality_probe_domain "" >/dev/null 2>&1 || _rc_probe_empty=$?
t_equals "空域名探测安全返回 1" "$_rc_probe_empty" "1"

# 8. 边界回归：显式指定 --reality-sni 但未指定 --reality-dest 时，自动同步默认 target 防错配
xmg_state_init >/dev/null 2>&1
xmg_proxy_apply --vless off --socks off --reality on --reality-sni "ftp.riken.jp" >/dev/null 2>&1
t_equals "显式传 --reality-sni 未传 dest 时自动同步 target" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"

# 9. 边界回归：--reality-sni auto 同时显式传 --reality-dest 时，尊重显式 dest 不被误覆盖
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_apply --reality on --reality-sni auto --reality-dest "ftp.riken.jp:443" >/dev/null 2>&1
t_equals "auto 模式下显式 --reality-dest 不被覆盖" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"

# 10. 防被墙 / GFW SNI 阻断门禁校验
t_assert "拦截被墙根域名 google.com" _xmg_proxy_reality_is_gfw_blocked_domain "google.com"
t_assert "拦截被墙子域名 dl.google.com" _xmg_proxy_reality_is_gfw_blocked_domain "dl.google.com"
t_assert "拦截被墙域名 api.openai.com" _xmg_proxy_reality_is_gfw_blocked_domain "api.openai.com"
t_assert "拦截被墙域名 zh.wikipedia.org" _xmg_proxy_reality_is_gfw_blocked_domain "zh.wikipedia.org"
t_assert "拦截被墙域名 nhk.or.jp" _xmg_proxy_reality_is_gfw_blocked_domain "www.nhk.or.jp"
t_assert "拦截被墙短域名 x.com" _xmg_proxy_reality_is_gfw_blocked_domain "x.com"
t_assert "拦截被墙域名 t.me" _xmg_proxy_reality_is_gfw_blocked_domain "t.me"

_rc_suffix_safe=0
_xmg_proxy_reality_is_gfw_blocked_domain "notgoogle.com" || _rc_suffix_safe=$?
t_equals "不误杀相似后缀 notgoogle.com" "$_rc_suffix_safe" "1"

_rc_short_safe=0
_xmg_proxy_reality_is_gfw_blocked_domain "myx.com" || _rc_short_safe=$?
t_equals "不误杀相似后缀 myx.com" "$_rc_short_safe" "1"

# 全量校验 JP/SG/HK/US 四区候选池零命中被墙黑名单
_gfw_hit_cnt=0
for _reg in JP SG HK US; do
    while IFS= read -r _cand; do
        [ -n "$_cand" ] || continue
        if _xmg_proxy_reality_is_gfw_blocked_domain "$_cand"; then
            _gfw_hit_cnt=$((_gfw_hit_cnt + 1))
        fi
    done < <(_xmg_proxy_reality_pool_for_region "$_reg")
done
t_equals "四区独立候选池 100% 零命中被墙域名" "$_gfw_hit_cnt" "0"
