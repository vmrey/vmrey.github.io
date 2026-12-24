#!/usr/bin/env bash
# ==============================================================================
# 脚本名称: hy2_install.sh
# 功能描述: Hysteria 2 自动化部署脚本（原生多端口跳跃、证书自动续签同步、自动随机混淆版）
# ==============================================================================

set -uo pipefail

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[0;33m'
readonly CYAN='\033[0;36m'
readonly NC='\033[0m'

readonly HY2_DIR="/etc/hysteria"
readonly HY2_CERT_DIR="${HY2_DIR}/cert"
readonly HY2_CONFIG="${HY2_DIR}/config.yaml"
readonly STATE_FILE="${HY2_DIR}/.last_fw_ports"
readonly DROPIN_DIR="/etc/systemd/system/hysteria-server.service.d"
readonly FW_TAG="hy2_rule"

# 统一管理脚本所需的外部依赖映射 (格式: "检测命令:Debian/Ubuntu包名:RHEL/CentOS包名")
readonly REQUIRED_DEPS=(
    "curl:curl:curl"
    "update-ca-certificates:ca-certificates:ca-certificates"
    "ss:iproute2:iproute"
    "iptables:iptables:iptables-nft"
    "nft:nftables:nftables"
    "crontab:cron:cronie"
)

INPUT_TTY=""
CLEAN_DOMAIN=""
MASQ_URL=""
HY2_PORT=""
CERT_PATH=""
KEY_PATH=""
OBFS_PASS=""
HOP_RANGE=""
HOP_START=""
HOP_END=""
LISTEN_ADDR=""
FW_UDP_SPEC=""
HY2_PASS=""

log_info()  { echo -e "${CYAN}$*${NC}"; }
log_ok()    { echo -e "${GREEN}$*${NC}"; }
log_warn()  { echo -e "${YELLOW}$*${NC}"; }
log_error() { echo -e "${RED}$*${NC}" >&2; }

read_prompt() {
    local prompt="$1"
    local var_name="$2"
    local value=""
    if [[ -n "$INPUT_TTY" ]]; then
        read -rp "$prompt" value < "$INPUT_TTY"
    else
        read -rp "$prompt" value
    fi
    printf -v "$var_name" '%s' "$value"
}

gen_rand() {
    local len="$1"
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$len"
}

# 1. 环境与终端兼容性检查
check_env() {
    if [[ $EUID -ne 0 ]]; then
        log_error "错误: 请使用 root 权限运行此脚本 (sudo bash $0)"
        exit 1
    fi

    if [[ -t 0 ]]; then
        INPUT_TTY=""
    elif { true < /dev/tty; } 2>/dev/null; then
        INPUT_TTY="/dev/tty"
    else
        log_error "错误: 需要交互式终端，请在 SSH 终端中运行。"
        exit 1
    fi

    log_ok "================================================="
    log_ok "  Hysteria 2 一键安装脚本 (全兼容原生多端口版)    "
    log_ok "================================================="
}

# 2. 统一检测并批量安装所有缺失的外部工具
install_dependencies() {
    local pkg_mgr="" item cmd deb_pkg rhel_pkg pkgs=()

    if command -v apt-get &>/dev/null; then
        pkg_mgr="apt"
    elif command -v dnf &>/dev/null; then
        pkg_mgr="dnf"
    elif command -v yum &>/dev/null; then
        pkg_mgr="yum"
    else
        log_error "错误: 未识别到受支持的包管理器 (apt/dnf/yum)。"
        exit 1
    fi

    for item in "${REQUIRED_DEPS[@]}"; do
        IFS=':' read -r cmd deb_pkg rhel_pkg <<< "$item"
        if ! command -v "$cmd" &>/dev/null; then
            [[ "$pkg_mgr" == "apt" ]] && pkgs+=("$deb_pkg") || pkgs+=("$rhel_pkg")
        fi
    done

    if (( ${#pkgs[@]} > 0 )); then
        log_warn "正在统一安装缺失的系统工具: ${pkgs[*]} ..."
        case "$pkg_mgr" in
            apt)
                apt-get update -y >/dev/null 2>&1
                DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}" >/dev/null 2>&1
                ;;
            dnf)
                dnf install -y "${pkgs[@]}" >/dev/null 2>&1
                ;;
            yum)
                yum install -y "${pkgs[@]}" >/dev/null 2>&1
                ;;
        esac
    fi

    systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1 || true
}

# 3. 交互收集并校验所有参数
collect_inputs() {
    local raw_domain="" occupied_info="" force_port=""
    local enable_hop="" port_count rand_span max_start def_start def_end def_range

    # 3.1 域名
    while true; do
        read_prompt "1. 请输入绑定域名 (如 example.com): " raw_domain
        raw_domain=$(printf '%s' "$raw_domain" | tr -d '[:space:]')
        [[ -n "$raw_domain" ]] && break
        log_error "域名不能为空，请重新输入！"
    done
    CLEAN_DOMAIN=$(printf '%s' "$raw_domain" | sed -E 's#^https?://##; s#/.*$##' | tr '[:upper:]' '[:lower:]')
    [[ "$raw_domain" =~ ^https?:// ]] && MASQ_URL="${raw_domain%/}" || MASQ_URL="https://${CLEAN_DOMAIN}"
    log_info "   -> 识别域名 (SNI): ${CLEAN_DOMAIN} | 伪装地址: ${MASQ_URL}"

    # 3.2 主端口与占用检测
    while true; do
        read_prompt "2. 请输入 Hysteria 2 主监听 UDP 端口 [默认: 443]: " HY2_PORT
        HY2_PORT=$(printf '%s' "${HY2_PORT:-443}" | tr -d '[:space:]')
        if [[ "$HY2_PORT" =~ ^[0-9]+$ ]] && (( HY2_PORT >= 1 && HY2_PORT <= 65535 )); then
            occupied_info=$(ss -ulnp 2>/dev/null | grep -E ":${HY2_PORT}[[:space:]]" | grep -v "hysteria" || true)
            if [[ -n "$occupied_info" ]]; then
                log_warn "   警告: UDP ${HY2_PORT} 端口已被其他程序占用（可能是 Nginx 开启了 HTTP/3/QUIC）！"
                read_prompt "   是否仍强制使用该端口? [y/N, 默认: N]: " force_port
                [[ "$force_port" =~ ^[Yy]$ ]] && break || continue
            fi
            break
        fi
        log_error "   端口号必须是 1-65535 之间的数字！"
    done

    # 3.3 证书路径
    local def_cert="/www/server/panel/vhost/cert/${CLEAN_DOMAIN}/fullchain.pem"
    local def_key="/www/server/panel/vhost/cert/${CLEAN_DOMAIN}/privkey.pem"
    while true; do
        read_prompt "3. 请输入 SSL 公钥证书路径 [默认: ${def_cert}]: " CERT_PATH
        CERT_PATH="${CERT_PATH:-$def_cert}"
        [[ -f "$CERT_PATH" ]] && break
        log_error "   文件不存在: ${CERT_PATH}，请重新输入！"
    done
    while true; do
        read_prompt "4. 请输入 SSL 私钥证书路径 [默认: ${def_key}]: " KEY_PATH
        KEY_PATH="${KEY_PATH:-$def_key}"
        [[ -f "$KEY_PATH" ]] && break
        log_error "   文件不存在: ${KEY_PATH}，请重新输入！"
    done

    # 3.4 原生端口跳跃范围
    read_prompt "5. 是否开启 UDP 端口跳跃 (防 QoS 限速)? [Y/n, 默认: Y]: " enable_hop
    LISTEN_ADDR=":${HY2_PORT}"
    FW_UDP_SPEC="${HY2_PORT}"

    if [[ "${enable_hop:-Y}" =~ ^[Yy]$ ]]; then
        port_count=$(shuf -i 500-1000 -n 1 2>/dev/null || echo 750)
        rand_span=$(( port_count - 1 ))
        max_start=$(( 36000 - rand_span ))
        def_start=$(shuf -i 26000-${max_start} -n 1 2>/dev/null || echo 28000)
        def_end=$(( def_start + rand_span ))
        def_range="${def_start}-${def_end}"

        while true; do
            read_prompt "   请输入跳跃端口范围 [默认随机: ${def_range} (共${port_count}个)]: " HOP_RANGE
            HOP_RANGE=$(printf '%s' "${HOP_RANGE:-$def_range}" | tr -d '[:space:]')
            if [[ "$HOP_RANGE" =~ ^([0-9]+)-([0-9]+)$ ]]; then
                HOP_START="${BASH_REMATCH[1]}"
                HOP_END="${BASH_REMATCH[2]}"
                if (( HOP_START >= 1024 && HOP_END <= 65535 && HOP_START < HOP_END )); then
                    LISTEN_ADDR=":${HY2_PORT},${HOP_START}-${HOP_END}"
                    FW_UDP_SPEC="${HY2_PORT},${HOP_START}:${HOP_END}"
                    log_info "   -> 已配置原生多端口监听: ${LISTEN_ADDR}"
                    break
                fi
            fi
            log_error "   端口范围格式错误或超出合法区间 (1024-65535)，请重新输入！"
        done
    else
        log_info "   -> 已跳过端口跳跃"
    fi

    # 3.5 自动生成主连接强密钥与 Salamander 混淆密钥（无需手动询问）
    local pass_len obfs_len
    pass_len=$(shuf -i 16-24 -n 1 2>/dev/null || echo 20)
    obfs_len=$(shuf -i 16-24 -n 1 2>/dev/null || echo 20)
    HY2_PASS=$(gen_rand "$pass_len")
    OBFS_PASS=$(gen_rand "$obfs_len")
    log_info "   -> 已自动生成 ${pass_len} 位主连接密钥: ${HY2_PASS}"
    log_info "   -> 已自动生成 ${obfs_len} 位 Salamander 混淆密钥: ${OBFS_PASS}"
}

# 4. 安装核心并托管证书 + 定时续签同步
install_and_sync_cert() {
    log_warn "\n[1/4] 正在安装 Hysteria 2 核心..."
    if ! bash <(curl -fsSL https://get.hy2.sh/); then
        log_error "Hysteria 2 安装失败，请检查网络连接！"
        exit 1
    fi

    log_warn "\n[2/4] 正在托管 SSL 证书并配置每日自动续签同步..."
    mkdir -p "$HY2_CERT_DIR"
    cp -f "$CERT_PATH" "${HY2_CERT_DIR}/fullchain.pem"
    cp -f "$KEY_PATH" "${HY2_CERT_DIR}/privkey.pem"
    chown -R hysteria:hysteria "$HY2_CERT_DIR"
    chmod 644 "${HY2_CERT_DIR}/fullchain.pem"
    chmod 600 "${HY2_CERT_DIR}/privkey.pem"
    command -v restorecon &>/dev/null && restorecon -Rv "$HY2_CERT_DIR" >/dev/null 2>&1 || true

    if command -v crontab &>/dev/null; then
        local sync_cmd existing_cron
        sync_cmd="15 3 * * * cp -f \"${CERT_PATH}\" ${HY2_CERT_DIR}/fullchain.pem && cp -f \"${KEY_PATH}\" ${HY2_CERT_DIR}/privkey.pem && chown -R hysteria:hysteria ${HY2_CERT_DIR} && chmod 600 ${HY2_CERT_DIR}/privkey.pem && (command -v restorecon >/dev/null 2>&1 && restorecon -Rv ${HY2_CERT_DIR} >/dev/null 2>&1 || true) && systemctl restart hysteria-server.service >/dev/null 2>&1"
        existing_cron=$(crontab -l 2>/dev/null | grep -v "${HY2_CERT_DIR}/fullchain.pem" || true)
        if [[ -n "$existing_cron" ]]; then
            printf "%s\n%s\n" "$existing_cron" "$sync_cmd" | crontab -
        else
            printf "%s\n" "$sync_cmd" | crontab -
        fi
    fi
}

# 5. 一次性原子写入 config.yaml
write_config() {
    log_warn "\n[3/4] 正在一次性生成 ${HY2_CONFIG}..."
    cat > "$HY2_CONFIG" <<EOF
listen: ${LISTEN_ADDR}

tls:
  cert: ${HY2_CERT_DIR}/fullchain.pem
  key: ${HY2_CERT_DIR}/privkey.pem

auth:
  type: password
  password: ${HY2_PASS}

obfs:
  type: salamander
  salamander:
    password: ${OBFS_PASS}

masquerade:
  type: proxy
  proxy:
    url: ${MASQ_URL}
    rewriteHost: true
EOF
}

# 6. 配置进程网络权限并按需放行/重载防火墙 (兼容 UFW / Firewalld / iptables / nftables)
configure_firewall() {
    log_warn "\n[4/4] 正在配置权限并放行防火墙 UDP 端口 (${FW_UDP_SPEC})..."

    # 6.1 清理早期版本遗留的冗余脚本或守护服务
    for svc in hy2-port-hopping.service hy2-firewall.service; do
        if [[ -f "/etc/systemd/system/${svc}" ]]; then
            systemctl disable --now "$svc" >/dev/null 2>&1 || true
            rm -f "/etc/systemd/system/${svc}"
        fi
    done
    rm -f "${HY2_DIR}/port-hopping.sh" "${HY2_DIR}/firewall-allow.sh"

    # 6.2 赋予 hysteria-server 进程完整 netfilter 能力（兼容 iptables-nft 与新内核）
    mkdir -p "$DROPIN_DIR"
    cat > "${DROPIN_DIR}/cap.conf" <<EOF
[Service]
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
EOF
    systemctl daemon-reload

    # 6.3 识别防火墙类型 -> 清理旧标签规则 -> 放行当前 UDP 端口 -> 按需重载/持久化
    if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
        local old_nums num
        old_nums=$(ufw status numbered 2>/dev/null | grep "$FW_TAG" | sed -E 's/^\[[[:space:]]*([0-9]+)\].*/\1/' | sort -rn || true)
        for num in $old_nums; do
            yes | ufw delete "$num" >/dev/null 2>&1 || true
        done
        ufw allow "${HY2_PORT}/udp" comment "$FW_TAG" >/dev/null 2>&1
        [[ -n "$HOP_RANGE" ]] && ufw allow "${HOP_START}:${HOP_END}/udp" comment "$FW_TAG" >/dev/null 2>&1
        log_ok "已通过 UFW 放行 UDP: ${FW_UDP_SPEC}"

    elif command -v firewall-cmd &>/dev/null && systemctl is-active --quiet firewalld; then
        local old_port old_fwds fwd
        if [[ -f "$STATE_FILE" ]]; then
            while IFS= read -r old_port; do
                [[ -n "$old_port" ]] && firewall-cmd --permanent --remove-port="$old_port" >/dev/null 2>&1 || true
            done < "$STATE_FILE"
        fi
        old_fwds=$(firewall-cmd --permanent --list-forward-ports 2>/dev/null | tr ' ' '\n' | grep "proto=udp" || true)
        for fwd in $old_fwds; do
            firewall-cmd --permanent --remove-forward-port="$fwd" >/dev/null 2>&1 || true
        done

        local fw_ports=("${HY2_PORT}/udp")
        [[ -n "$HOP_RANGE" ]] && fw_ports+=("${HOP_START}-${HOP_END}/udp")
        printf "%s\n" "${fw_ports[@]}" > "$STATE_FILE"

        firewall-cmd --permanent "${fw_ports[@]/#/--add-port=}" >/dev/null 2>&1
        firewall-cmd --reload >/dev/null 2>&1
        log_ok "已通过 Firewalld 放行 UDP 并重载: ${fw_ports[*]}"

    elif command -v nft &>/dev/null && nft list chain inet filter input 2>/dev/null | grep -q "policy drop"; then
        local handle
        while nft -a list chain inet filter input 2>/dev/null | grep -q "$FW_TAG"; do
            handle=$(nft -a list chain inet filter input | grep "$FW_TAG" | head -n 1 | awk '{print $NF}')
            nft delete rule inet filter input handle "$handle" 2>/dev/null || break
        done
        local nft_ports="{ ${HY2_PORT}${HOP_RANGE:+, ${HOP_START}-${HOP_END}} }"
        nft insert rule inet filter input udp dport "$nft_ports" accept comment "\"${FW_TAG}\"" 2>/dev/null || true
        log_ok "已通过 nftables 放行 UDP: ${FW_UDP_SPEC}"

    elif command -v iptables &>/dev/null; then
        local cmd rule
        for cmd in iptables ip6tables; do
            command -v "$cmd" &>/dev/null || continue
            while "$cmd" -t nat -S PREROUTING 2>/dev/null | grep -q "hy2_port_hopping"; do
                rule=$("$cmd" -t nat -S PREROUTING | grep "hy2_port_hopping" | head -n 1 | sed 's/^-A /-D /')
                "$cmd" -t nat $rule 2>/dev/null || break
            done
            while "$cmd" -S INPUT 2>/dev/null | grep -qE "hy2_firewall_allow|${FW_TAG}"; do
                rule=$("$cmd" -S INPUT | grep -E "hy2_firewall_allow|${FW_TAG}" | head -n 1 | sed 's/^-A /-D /')
                "$cmd" $rule 2>/dev/null || break
            done
            if "$cmd" -S INPUT 2>/dev/null | grep -qE "\-P INPUT (DROP|REJECT)|DROP|REJECT"; then
                "$cmd" -I INPUT 1 -p udp -m multiport --dports "${FW_UDP_SPEC}" -m comment --comment "$FW_TAG" -j ACCEPT 2>/dev/null || true
            fi
        done
        if command -v netfilter-persistent &>/dev/null; then
            netfilter-persistent save >/dev/null 2>&1 || true
        elif [[ -d /etc/iptables ]]; then
            iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
            command -v ip6tables-save &>/dev/null && ip6tables-save > /etc/iptables/rules.v6 2>/dev/null || true
        elif command -v service &>/dev/null; then
            service iptables save >/dev/null 2>&1 || true
        fi
        log_ok "已完成 iptables 规则检查与放行 (${FW_UDP_SPEC})"
    else
        log_warn "未检测到活跃的系统防火墙拦截，跳过放行操作。"
    fi
}

# 7. 获取并校验公网 IP (支持 IPv4 / 纯 IPv6 VPS)
get_public_ip() {
    local ip="" url=""
    local apis=("https://api.ipify.org" "https://icanhazip.com" "https://ifconfig.me" "https://ip.sb")

    for url in "${apis[@]}"; do
        ip=$(curl -s4 --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]')
        [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && { echo "$ip"; return 0; }
    done
    for url in "https://api6.ipify.org" "${apis[@]:1}"; do
        ip=$(curl -s6 --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]')
        [[ "$ip" =~ ^[0-9a-fA-F:]+$ ]] && [[ "$ip" == *":"* ]] && { echo "[${ip}]"; return 0; }
    done
    echo "你的服务器IP"
}

# 8. 启动服务、检查原生端口跳跃日志并输出连接信息
start_and_summary() {
    systemctl enable hysteria-server.service >/dev/null 2>&1
    systemctl restart hysteria-server.service
    sleep 2

    if ! systemctl is-active --quiet hysteria-server.service; then
        log_error "\n服务启动失败！请运行以下命令排查报错：\njournalctl -u hysteria-server.service -n 30 --no-pager"
        exit 1
    fi

    local hop_warn=""
    if [[ -n "$HOP_RANGE" ]]; then
        if journalctl -u hysteria-server.service -n 20 --no-pager 2>/dev/null | grep -qiE "port hopping.*(fail|error|perm)|nftables|iptables"; then
            hop_warn="${RED}警告：检测到原生端口跳跃初始化出现告警，请运行 journalctl -u hysteria-server.service -n 20 查看详情！${NC}\n"
        fi
    fi

    local server_ip uri_params panel_tips=""
    server_ip=$(get_public_ip)

    uri_params="sni=${CLEAN_DOMAIN}&obfs=salamander&obfs-password=${OBFS_PASS}"
    [[ -n "$HOP_RANGE" ]] && uri_params="${uri_params}&mport=${HOP_RANGE}"

    if [[ -n "$HOP_RANGE" ]]; then
        [[ -d "/www/server/panel" ]] && panel_tips+="${YELLOW}宝塔面板提示：请前往宝塔「安全」面板放行 UDP ${FW_UDP_SPEC} 端口！${NC}\n"
        panel_tips+="${YELLOW}云厂商安全组提示：请务必在云控制台安全组放行 UDP ${HY2_PORT} 及 ${HOP_START}-${HOP_END}！${NC}\n"
    fi

    echo -e "\n${GREEN}=================================================${NC}
${GREEN}           Hysteria 2 安装并启动成功！            ${NC}
${GREEN}=================================================${NC}
服务器 IP:         ${YELLOW}${server_ip}${NC}
绑定域名 (SNI):    ${YELLOW}${CLEAN_DOMAIN}${NC}
服务端监听配置:    ${YELLOW}${LISTEN_ADDR} (UDP)${NC}
连接密钥 (${#HY2_PASS}位):    ${YELLOW}${HY2_PASS}${NC}
混淆模式:          ${YELLOW}salamander${NC}
混淆密钥 (${#OBFS_PASS}位):    ${YELLOW}${OBFS_PASS}${NC}
伪装网址:          ${MASQ_URL}
证书同步计划:      每日 03:15 自动同步并重载服务
-------------------------------------------------
${CYAN}方式 1：IP 直连链接 (推荐，开启 Cloudflare CDN 时也可直连):${NC}
${GREEN}hy2://${HY2_PASS}@${server_ip}:${HY2_PORT}/?${uri_params}#Hy2_Node_${CLEAN_DOMAIN}${NC}

${CYAN}方式 2：域名直连链接 (仅限域名未开启 CDN 时使用):${NC}
${GREEN}hy2://${HY2_PASS}@${CLEAN_DOMAIN}:${HY2_PORT}/?${uri_params}#Hy2_Domain_${CLEAN_DOMAIN}${NC}
${GREEN}=================================================${NC}
${hop_warn}${panel_tips}"
}

main() {
    check_env
    install_dependencies
    collect_inputs
    install_and_sync_cert
    write_config
    configure_firewall
    start_and_summary
}

main "$@"
