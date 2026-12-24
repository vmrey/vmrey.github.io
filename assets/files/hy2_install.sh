#!/usr/bin/env bash

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# 检查 root 权限
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}错误: 请使用 root 权限运行此脚本 (sudo bash $0)${NC}"
   exit 1
fi

# 兼容 bash <(curl ...) 与 wget -O- ... | bash 两种执行方式
INPUT_REDIRECT=""
if [[ -t 0 ]]; then
    INPUT_REDIRECT=""
elif { true < /dev/tty; } 2>/dev/null; then
    INPUT_REDIRECT="/dev/tty"
else
    echo -e "${RED}错误: 当前脚本需要交互式终端，请在 SSH 终端中运行。${NC}" >&2
    exit 1
fi

read_prompt() {
    local prompt="$1"
    local var_name="$2"
    local value=""
    if [[ -n "$INPUT_REDIRECT" ]]; then
        read -rp "$prompt" value < "$INPUT_REDIRECT"
    else
        read -rp "$prompt" value
    fi
    printf -v "$var_name" '%s' "$value"
}

echo -e "${GREEN}=================================================${NC}"
echo -e "${GREEN}  Hysteria 2 一键安装脚本 (终极稳定兼容版)        ${NC}"
echo -e "${GREEN}=================================================${NC}"

# 0. 检查并补齐基础依赖 (兼容极简版 Debian/Ubuntu/CentOS/Alma/Rocky)
MISSING_PKGS=()
command -v curl &>/dev/null || MISSING_PKGS+=("curl")
command -v openssl &>/dev/null || MISSING_PKGS+=("openssl")
command -v ss &>/dev/null || MISSING_PKGS+=("iproute2")
command -v iptables &>/dev/null || MISSING_PKGS+=("iptables")

if ! command -v crontab &>/dev/null; then
    if command -v apt-get &>/dev/null; then
        MISSING_PKGS+=("cron")
    elif command -v dnf &>/dev/null || command -v yum &>/dev/null; then
        MISSING_PKGS+=("cronie")
    fi
fi

if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    echo -e "${YELLOW}正在自动补装缺失的基础组件: ${MISSING_PKGS[*]} ...${NC}"
    if command -v apt-get &>/dev/null; then
        apt-get update -y >/dev/null 2>&1 && apt-get install -y "${MISSING_PKGS[@]}" >/dev/null 2>&1
    elif command -v dnf &>/dev/null; then
        dnf install -y "${MISSING_PKGS[@]}" >/dev/null 2>&1
    elif command -v yum &>/dev/null; then
        yum install -y "${MISSING_PKGS[@]}" >/dev/null 2>&1
    fi
fi

# 确保 cron 服务处于运行状态（用于后续证书自动续签同步）
systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1 || true

# 1. 交互式获取域名
while true; do
    read_prompt "1. 请输入绑定域名 (如 example.com): " RAW_DOMAIN
    RAW_DOMAIN=$(echo "$RAW_DOMAIN" | tr -d ' ')
    if [[ -n "$RAW_DOMAIN" ]]; then
        break
    else
        echo -e "${RED}域名不能为空，请重新输入！${NC}"
    fi
done

# 统一提取并转小写，适配宝塔面板及标准证书目录规范
CLEAN_DOMAIN=$(echo "$RAW_DOMAIN" | sed -E 's#^https?://##; s#/.*$##' | tr '[:upper:]' '[:lower:]')

if [[ "$RAW_DOMAIN" =~ ^https?:// ]]; then
    MASQ_URL="${RAW_DOMAIN%/}"
else
    MASQ_URL="https://${CLEAN_DOMAIN}"
fi

echo -e "${CYAN}   -> 识别纯域名 (SNI): ${CLEAN_DOMAIN}${NC}"
echo -e "${CYAN}   -> 自动拼接伪装网址: ${MASQ_URL}${NC}"

# 2. 交互式获取主监听端口
while true; do
    read_prompt "2. 请输入 Hysteria 2 主监听 UDP 端口 [默认: 443]: " HY2_PORT
    HY2_PORT=${HY2_PORT:-443}
    if [[ "$HY2_PORT" =~ ^[0-9]+$ ]] && (( HY2_PORT >= 1 && HY2_PORT <= 65535 )); then
        # 检查端口是否被非 hysteria 进程占用
        OCCUPIED_INFO=$(ss -ulnp 2>/dev/null | grep -E ":${HY2_PORT}[[:space:]]" | grep -v "hysteria" || true)
        if [[ -n "$OCCUPIED_INFO" ]]; then
            echo -e "${YELLOW}   警告: 检测到 UDP ${HY2_PORT} 端口已被其他程序占用（可能是 Nginx 开启了 HTTP/3/QUIC）！${NC}"
            read_prompt "   是否仍强制使用该端口? [y/N, 默认: N，按回车重新输入端口]: " FORCE_PORT
            if [[ "$FORCE_PORT" =~ ^[Yy]$ ]]; then
                break
            else
                continue
            fi
        fi
        break
    else
        echo -e "${RED}   端口号必须是 1-65535 之间的数字！${NC}"
    fi
done

# 3. 交互式获取证书路径
DEFAULT_CERT="/www/server/panel/vhost/cert/${CLEAN_DOMAIN}/fullchain.pem"
DEFAULT_KEY="/www/server/panel/vhost/cert/${CLEAN_DOMAIN}/privkey.pem"

while true; do
    read_prompt "3. 请输入 SSL 公钥证书路径 [默认: ${DEFAULT_CERT}]: " CERT_PATH
    CERT_PATH=${CERT_PATH:-$DEFAULT_CERT}
    if [[ -f "$CERT_PATH" ]]; then
        break
    else
        echo -e "${RED}   文件不存在: $CERT_PATH，请重新输入！${NC}"
    fi
done

while true; do
    read_prompt "4. 请输入 SSL 私钥证书路径 [默认: ${DEFAULT_KEY}]: " KEY_PATH
    KEY_PATH=${KEY_PATH:-$DEFAULT_KEY}
    if [[ -f "$KEY_PATH" ]]; then
        break
    else
        echo -e "${RED}   文件不存在: $KEY_PATH，请重新输入！${NC}"
    fi
done

# 5. 交互式配置 Salamander 流量混淆
read_prompt "5. 是否开启 Salamander 流量混淆? [Y/n, 默认: Y]: " ENABLE_OBFS
ENABLE_OBFS=${ENABLE_OBFS:-Y}
OBFS_PASS=""
if [[ "$ENABLE_OBFS" =~ ^[Yy]$ ]]; then
    read_prompt "   请输入自定义混淆密码 (直接回车则自动生成 16-24 位随机密码): " CUSTOM_OBFS
    CUSTOM_OBFS=$(echo "$CUSTOM_OBFS" | tr -d ' ')
    if [[ -n "$CUSTOM_OBFS" ]]; then
        OBFS_PASS="$CUSTOM_OBFS"
    else
        OBFS_LEN=$(shuf -i 16-24 -n 1 2>/dev/null || echo 20)
        OBFS_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$OBFS_LEN")
    fi
    echo -e "${CYAN}   -> 已开启 Salamander 混淆，混淆密码: ${OBFS_PASS}${NC}"
else
    echo -e "${CYAN}   -> 已跳过流量混淆${NC}"
fi

# 6. 交互式配置端口跳跃 (Port Hopping)
read_prompt "6. 是否开启 UDP 端口跳跃 (防 QoS 限速)? [Y/n, 默认: Y]: " ENABLE_HOPPING
ENABLE_HOPPING=${ENABLE_HOPPING:-Y}
HOP_RANGE=""
HOP_START=""
HOP_END=""
if [[ "$ENABLE_HOPPING" =~ ^[Yy]$ ]]; then
    # 在 26000 - 36000 之间随机生成一段 500 到 1000 个连续端口的区间
    PORT_COUNT=$(shuf -i 500-1000 -n 1 2>/dev/null || echo 750)
    RAND_SPAN=$((PORT_COUNT - 1))
    MAX_START=$((36000 - RAND_SPAN))
    DEFAULT_START=$(shuf -i 26000-${MAX_START} -n 1 2>/dev/null || echo 28000)
    DEFAULT_END=$((DEFAULT_START + RAND_SPAN))
    DEFAULT_HOP_RANGE="${DEFAULT_START}-${DEFAULT_END}"

    while true; do
        read_prompt "   请输入跳跃端口范围 (格式: 起始端口-结束端口) [默认随机: ${DEFAULT_HOP_RANGE} (共${PORT_COUNT}个)]: " HOP_RANGE
        HOP_RANGE=${HOP_RANGE:-$DEFAULT_HOP_RANGE}
        if [[ "$HOP_RANGE" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            HOP_START="${BASH_REMATCH[1]}"
            HOP_END="${BASH_REMATCH[2]}"
            if (( HOP_START >= 1024 && HOP_END <= 65535 && HOP_START < HOP_END )); then
                echo -e "${CYAN}   -> 已设置端口跳跃范围: UDP ${HOP_START}-${HOP_END} -> 转发至 ${HY2_PORT}${NC}"
                break
            fi
        fi
        echo -e "${RED}   端口范围格式错误或超出合法区间 (1024-65535)，请重新输入！${NC}"
    done
else
    echo -e "${CYAN}   -> 已跳过端口跳跃${NC}"
fi

# 自动生成 16-24 位主连接随机强密钥
PASS_LEN=$(shuf -i 16-24 -n 1 2>/dev/null || echo 20)
HY2_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$PASS_LEN")
echo -e "${CYAN}   -> 已自动生成 ${PASS_LEN} 位主连接密钥: ${HY2_PASS}${NC}"

echo -e "\n${YELLOW}[1/5] 正在调用官方脚本安装 Hysteria 2 核心...${NC}"
bash <(curl -fsSL https://get.hy2.sh/)
if [[ $? -ne 0 ]]; then
    echo -e "${RED}Hysteria 2 安装失败，请检查网络连接！${NC}"
    exit 1
fi

echo -e "\n${YELLOW}[2/5] 正在托管证书并设置权限 (适配宝塔/Let's Encrypt/SELinux)...${NC}"
mkdir -p /etc/hysteria/cert
cp -f "$CERT_PATH" /etc/hysteria/cert/fullchain.pem
cp -f "$KEY_PATH" /etc/hysteria/cert/privkey.pem
chown -R hysteria:hysteria /etc/hysteria/cert
chmod 644 /etc/hysteria/cert/fullchain.pem
chmod 600 /etc/hysteria/cert/privkey.pem

if command -v restorecon &>/dev/null; then
    restorecon -Rv /etc/hysteria/cert >/dev/null 2>&1 || true
fi

if command -v crontab &>/dev/null; then
    CRON_JOB="15 3 * * * cp -f \"${CERT_PATH}\" /etc/hysteria/cert/fullchain.pem && cp -f \"${KEY_PATH}\" /etc/hysteria/cert/privkey.pem && chown -R hysteria:hysteria /etc/hysteria/cert && chmod 600 /etc/hysteria/cert/privkey.pem && (command -v restorecon >/dev/null 2>&1 && restorecon -Rv /etc/hysteria/cert >/dev/null 2>&1 || true) && systemctl restart hysteria-server.service >/dev/null 2>&1"
    EXISTING_CRON=$(crontab -l 2>/dev/null | grep -v "/etc/hysteria/cert/fullchain.pem" || true)
    if [[ -n "$EXISTING_CRON" ]]; then
        printf "%s\n%s\n" "$EXISTING_CRON" "$CRON_JOB" | crontab -
    else
        printf "%s\n" "$CRON_JOB" | crontab -
    fi
fi

echo -e "\n${YELLOW}[3/5] 正在生成 /etc/hysteria/config.yaml 配置文件...${NC}"
cat > /etc/hysteria/config.yaml <<EOF
listen: :${HY2_PORT}

tls:
  cert: /etc/hysteria/cert/fullchain.pem
  key: /etc/hysteria/cert/privkey.pem

auth:
  type: password
  password: ${HY2_PASS}
EOF

if [[ -n "$OBFS_PASS" ]]; then
cat >> /etc/hysteria/config.yaml <<EOF

obfs:
  type: salamander
  salamander:
    password: ${OBFS_PASS}
EOF
fi

cat >> /etc/hysteria/config.yaml <<EOF

masquerade:
  type: proxy
  proxy:
    url: ${MASQ_URL}
    rewriteHost: true
EOF

echo -e "\n${YELLOW}[4/5] 正在配置防火墙规则及跨重启持久化端口跳跃...${NC}"

# 封装清理旧 iptables 规则的函数 (同时清理 NAT 转发规则与 INPUT 放行规则，避免残留)
clean_old_iptables_rules() {
    if command -v iptables &>/dev/null; then
        while iptables -t nat -S PREROUTING 2>/dev/null | grep -q "hy2_port_hopping"; do
            RULE=$(iptables -t nat -S PREROUTING | grep "hy2_port_hopping" | head -n 1 | sed 's/^-A /-D /')
            iptables -t nat $RULE 2>/dev/null || break
        done
        while iptables -S INPUT 2>/dev/null | grep -q "hy2_firewall_allow"; do
            RULE_IN=$(iptables -S INPUT | grep "hy2_firewall_allow" | head -n 1 | sed 's/^-A /-D /')
            iptables $RULE_IN 2>/dev/null || break
        done
    fi
    if command -v ip6tables &>/dev/null; then
        while ip6tables -t nat -S PREROUTING 2>/dev/null | grep -q "hy2_port_hopping"; do
            RULE6=$(ip6tables -t nat -S PREROUTING | grep "hy2_port_hopping" | head -n 1 | sed 's/^-A /-D /')
            ip6tables -t nat $RULE6 2>/dev/null || break
        done
        while ip6tables -S INPUT 2>/dev/null | grep -q "hy2_firewall_allow"; do
            RULE6_IN=$(ip6tables -S INPUT | grep "hy2_firewall_allow" | head -n 1 | sed 's/^-A /-D /')
            ip6tables $RULE6_IN 2>/dev/null || break
        done
    fi
}

# 4.1 清理可能存在的旧版本脚本 iptables 规则
clean_old_iptables_rules

# 4.2 检测并清理/配置系统防火墙 (支持多次重跑完全幂等清理)
FW_MODE="none"
STATE_FILE="/etc/hysteria/.last_fw_ports"

if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    FW_MODE="ufw"
    # 按注释标签 hy2_rule 倒序删除上次脚本放行的所有旧规则，防止多次执行堆积
    OLD_UFW_NUMS=$(ufw status numbered 2>/dev/null | grep "hy2_rule" | sed -E 's/^\[[[:space:]]*([0-9]+)\].*/\1/' | sort -rn || true)
    for num in $OLD_UFW_NUMS; do
        yes | ufw delete "$num" >/dev/null 2>&1 || true
    done

    ufw allow "${HY2_PORT}/udp" comment 'hy2_rule' >/dev/null 2>&1
    if [[ -n "$HOP_RANGE" ]]; then
        ufw allow "${HOP_START}:${HOP_END}/udp" comment 'hy2_rule' >/dev/null 2>&1
        echo -e "${GREEN}已通过 UFW 清理旧规则并放行 ${HY2_PORT}/udp 及跳跃端口段 ${HOP_START}:${HOP_END}/udp${NC}"
    else
        echo -e "${GREEN}已通过 UFW 清理旧规则并自动放行 ${HY2_PORT}/udp${NC}"
    fi

elif command -v firewall-cmd &>/dev/null && systemctl is-active --quiet firewalld; then
    FW_MODE="firewalld"
    # 清理上次记录的 firewalld 放行端口
    if [[ -f "$STATE_FILE" ]]; then
        while IFS= read -r old_port; do
            [[ -n "$old_port" ]] && firewall-cmd --permanent --remove-port="$old_port" >/dev/null 2>&1 || true
        done < "$STATE_FILE"
        rm -f "$STATE_FILE"
    fi
    # 清理 firewalld 旧转发规则
    OLD_FWDS=$(firewall-cmd --permanent --list-forward-ports 2>/dev/null | tr ' ' '\n' | grep "proto=udp" || true)
    for fwd in $OLD_FWDS; do
        firewall-cmd --permanent --remove-forward-port="$fwd" >/dev/null 2>&1 || true
    done

    firewall-cmd --permanent --add-port="${HY2_PORT}/udp" >/dev/null 2>&1
    echo "${HY2_PORT}/udp" > "$STATE_FILE"
    if [[ -n "$HOP_RANGE" ]]; then
        firewall-cmd --permanent --add-port="${HOP_START}-${HOP_END}/udp" >/dev/null 2>&1
        echo "${HOP_START}-${HOP_END}/udp" >> "$STATE_FILE"
        firewall-cmd --permanent --add-forward-port="port=${HOP_START}-${HOP_END}:proto=udp:toport=${HY2_PORT}" >/dev/null 2>&1
        echo -e "${GREEN}已通过 Firewalld 清理旧规则并配置放行及端口跳跃 (${HOP_START}-${HOP_END} -> ${HY2_PORT})${NC}"
    else
        echo -e "${GREEN}已通过 Firewalld 清理旧规则并自动放行 ${HY2_PORT}/udp${NC}"
    fi
    firewall-cmd --reload >/dev/null 2>&1

elif command -v iptables &>/dev/null && { iptables -S INPUT 2>/dev/null | grep -qE "\-P INPUT (DROP|REJECT)|DROP|REJECT"; }; then
    FW_MODE="iptables"
    echo -e "${GREEN}检测到底层 iptables 拦截策略，将配置持久化放行相应 UDP 端口${NC}"
else
    echo -e "${YELLOW}未检测到活跃的系统防火墙拦截。${NC}"
fi

# 4.3 为非 Firewalld 环境配置独立 systemd 守护服务 (每次重跑强制 restart 确保最新规则立即生效)
HOP_SERVICE="/etc/systemd/system/hy2-port-hopping.service"
HOP_SCRIPT="/etc/hysteria/port-hopping.sh"

NEED_PERSIST_SERVICE=false
if [[ "$FW_MODE" != "firewalld" ]] && { [[ -n "$HOP_RANGE" ]] || [[ "$FW_MODE" == "iptables" ]]; }; then
    NEED_PERSIST_SERVICE=true
fi

if [[ "$NEED_PERSIST_SERVICE" == "true" ]]; then
    cat > "$HOP_SCRIPT" <<EOF
#!/usr/bin/env bash
# 1. 确保开启内核转发 (防止部分环境下 NAT REDIRECT 丢包)
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
sysctl -w net.ipv6.conf.all.forwarding=1 >/dev/null 2>&1 || true

# 2. 清理旧规则防止重复叠加
while iptables -t nat -S PREROUTING 2>/dev/null | grep -q "hy2_port_hopping"; do
    RULE=\$(iptables -t nat -S PREROUTING | grep "hy2_port_hopping" | head -n 1 | sed 's/^-A /-D /')
    iptables -t nat \$RULE 2>/dev/null || break
done
while iptables -S INPUT 2>/dev/null | grep -q "hy2_firewall_allow"; do
    RULE_IN=\$(iptables -S INPUT | grep "hy2_firewall_allow" | head -n 1 | sed 's/^-A /-D /')
    iptables \$RULE_IN 2>/dev/null || break
done

if command -v ip6tables &>/dev/null; then
    while ip6tables -t nat -S PREROUTING 2>/dev/null | grep -q "hy2_port_hopping"; do
        RULE6=\$(ip6tables -t nat -S PREROUTING | grep "hy2_port_hopping" | head -n 1 | sed 's/^-A /-D /')
        ip6tables -t nat \$RULE6 2>/dev/null || break
    done
    while ip6tables -S INPUT 2>/dev/null | grep -q "hy2_firewall_allow"; do
        RULE6_IN=\$(ip6tables -S INPUT | grep "hy2_firewall_allow" | head -n 1 | sed 's/^-A /-D /')
        ip6tables \$RULE6_IN 2>/dev/null || break
    done
fi
EOF

    # 若底层为纯 iptables 拦截策略，开机自动恢复 INPUT 放行规则
    if [[ "$FW_MODE" == "iptables" ]]; then
        cat >> "$HOP_SCRIPT" <<EOF

# 3. 恢复纯 iptables 环境下的 INPUT 放行规则
iptables -I INPUT 1 -p udp --dport ${HY2_PORT} -m comment --comment "hy2_firewall_allow" -j ACCEPT
if command -v ip6tables &>/dev/null; then
    ip6tables -I INPUT 1 -p udp --dport ${HY2_PORT} -m comment --comment "hy2_firewall_allow" -j ACCEPT 2>/dev/null || true
fi
EOF
        if [[ -n "$HOP_RANGE" ]]; then
            cat >> "$HOP_SCRIPT" <<EOF
iptables -I INPUT 1 -p udp --dport ${HOP_START}:${HOP_END} -m comment --comment "hy2_firewall_allow" -j ACCEPT
if command -v ip6tables &>/dev/null; then
    ip6tables -I INPUT 1 -p udp --dport ${HOP_START}:${HOP_END} -m comment --comment "hy2_firewall_allow" -j ACCEPT 2>/dev/null || true
fi
EOF
        fi
    fi

    # 若开启了端口跳跃，写入 NAT PREROUTING 转发规则
    if [[ -n "$HOP_RANGE" ]]; then
        cat >> "$HOP_SCRIPT" <<EOF

# 4. 恢复 NAT 端口跳跃转发规则
iptables -t nat -A PREROUTING -p udp --dport ${HOP_START}:${HOP_END} -m comment --comment "hy2_port_hopping" -j REDIRECT --to-ports ${HY2_PORT}
if command -v ip6tables &>/dev/null; then
    ip6tables -t nat -A PREROUTING -p udp --dport ${HOP_START}:${HOP_END} -m comment --comment "hy2_port_hopping" -j REDIRECT --to-ports ${HY2_PORT} 2>/dev/null || true
fi
EOF
    fi

    chmod +x "$HOP_SCRIPT"

    cat > "$HOP_SERVICE" <<EOF
[Unit]
Description=Hysteria 2 Firewall & UDP Port Hopping Rules
After=network-online.target ufw.service netfilter-persistent.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash ${HOP_SCRIPT}

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable hy2-port-hopping.service >/dev/null 2>&1
    systemctl restart hy2-port-hopping.service
    echo -e "${GREEN}已刷新并启用 hy2-port-hopping.service 守护服务，防火墙与跳跃规则已立即及重启永久生效${NC}"
elif [[ -f "$HOP_SERVICE" ]]; then
    systemctl disable --now hy2-port-hopping.service >/dev/null 2>&1 || true
    rm -f "$HOP_SERVICE" "$HOP_SCRIPT"
    systemctl daemon-reload
    echo -e "${CYAN}已清理旧的端口跳跃守护服务${NC}"
fi

echo -e "\n${YELLOW}[5/5] 正在启动 Hysteria 2 服务并设置开机自启...${NC}"
systemctl enable hysteria-server.service >/dev/null 2>&1
systemctl restart hysteria-server.service

sleep 2

# 多源轮询并正则校验公网 IP，避免返回 HTML 错误页污染链接
get_public_ip() {
    local ip=""
    for url in "https://api.ipify.org" "https://icanhazip.com" "https://ifconfig.me" "https://ip.sb"; do
        ip=$(curl -s4 --max-time 4 "$url" 2>/dev/null | tr -d ' \r\n')
        if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            echo "$ip"
            return 0
        fi
    done
    for url in "https://api6.ipify.org" "https://icanhazip.com" "https://ifconfig.me" "https://ip.sb"; do
        ip=$(curl -s6 --max-time 4 "$url" 2>/dev/null | tr -d ' \r\n')
        if [[ "$ip" =~ ^[0-9a-fA-F:]+$ ]] && [[ "$ip" == *":"* ]]; then
            echo "[${ip}]"
            return 0
        fi
    done
    echo "你的服务器IP"
}

# 检查服务状态并生成客户端链接
if systemctl is-active --quiet hysteria-server.service; then
    SERVER_IP=$(get_public_ip)

    URI_PARAMS="sni=${CLEAN_DOMAIN}"
    if [[ -n "$HOP_RANGE" ]]; then
        URI_PARAMS="${URI_PARAMS}&mport=${HOP_RANGE}"
    fi
    if [[ -n "$OBFS_PASS" ]]; then
        URI_PARAMS="${URI_PARAMS}&obfs=salamander&obfs-password=${OBFS_PASS}"
    fi

    echo -e "\n${GREEN}=================================================${NC}"
    echo -e "${GREEN}           Hysteria 2 安装并启动成功！            ${NC}"
    echo -e "${GREEN}=================================================${NC}"
    echo -e "服务器 IP:         ${YELLOW}${SERVER_IP}${NC}"
    echo -e "绑定域名 (SNI):    ${YELLOW}${CLEAN_DOMAIN}${NC}"
    echo -e "主监听端口 (UDP):  ${YELLOW}${HY2_PORT}${NC}"
    if [[ -n "$HOP_RANGE" ]]; then
        echo -e "端口跳跃范围:      ${YELLOW}${HOP_RANGE} (UDP, 已配置开机自启守护)${NC}"
    else
        echo -e "端口跳跃范围:      未开启"
    fi
    echo -e "连接密钥 (${#HY2_PASS}位):    ${YELLOW}${HY2_PASS}${NC}"
    if [[ -n "$OBFS_PASS" ]]; then
        echo -e "流量混淆模式:      ${YELLOW}salamander${NC}"
        echo -e "混淆密码 (${#OBFS_PASS}位):    ${YELLOW}${OBFS_PASS}${NC}"
    else
        echo -e "流量混淆模式:      未开启"
    fi
    echo -e "伪装网址:          ${MASQ_URL}"
    echo -e "托管证书目录:      /etc/hysteria/cert/ (每日 03:15 自动同步)"
    echo -e "-------------------------------------------------"
    echo -e "${CYAN}方式 1：IP 直连链接 (推荐，无论域名是否开启 Cloudflare CDN 均可直接连接):${NC}"
    echo -e "${GREEN}hy2://${HY2_PASS}@${SERVER_IP}:${HY2_PORT}/?${URI_PARAMS}#Hy2_Node_${CLEAN_DOMAIN}${NC}"
    echo -e "\n${CYAN}方式 2：域名直连链接 (仅限域名未开启 Cloudflare 小黄云/灰云直连时使用):${NC}"
    echo -e "${GREEN}hy2://${HY2_PASS}@${CLEAN_DOMAIN}:${HY2_PORT}/?${URI_PARAMS}#Hy2_Domain_${CLEAN_DOMAIN}${NC}"
    echo -e "${GREEN}=================================================${NC}"

    if [[ -n "$HOP_RANGE" ]]; then
        if [[ -d "/www/server/panel" ]]; then
            echo -e "${YELLOW}检测到宝塔面板环境：请前往宝塔「安全」面板放行 UDP ${HY2_PORT} 及 ${HOP_START}:${HOP_END} 端口！${NC}"
        fi
        echo -e "${YELLOW}云厂商安全组提示：如使用阿里云/腾讯云/甲骨文等，请务必在网页控制台安全组放行 UDP ${HY2_PORT} 及 ${HOP_START}-${HOP_END}！${NC}"
    fi
else
    echo -e "\n${RED}服务启动失败！请运行以下命令查看具体报错：${NC}"
    echo -e "journalctl -u hysteria-server.service -n 30 --no-pager"
fi
