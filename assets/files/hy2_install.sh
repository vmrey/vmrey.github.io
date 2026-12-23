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
echo -e "${GREEN}  Hysteria 2 一键安装脚本 (全平台增强兼容版)      ${NC}"
echo -e "${GREEN}=================================================${NC}"

# 0. 检查并补齐基础依赖 (兼容极简版 Debian/Ubuntu/CentOS/Alma/Rocky)
MISSING_PKGS=()
command -v curl &>/dev/null || MISSING_PKGS+=("curl")
command -v openssl &>/dev/null || MISSING_PKGS+=("openssl")
command -v ss &>/dev/null || MISSING_PKGS+=("iproute2")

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

# 1. 交互式获取域名（自动清洗纯域名用于 SNI，并自动拼接 https:// 用于伪装网址）
while true; do
    read_prompt "1. 请输入绑定域名 (如 example.com): " RAW_DOMAIN
    RAW_DOMAIN=$(echo "$RAW_DOMAIN" | tr -d ' ')
    if [[ -n "$RAW_DOMAIN" ]]; then
        break
    else
        echo -e "${RED}域名不能为空，请重新输入！${NC}"
    fi
done

# 提取纯域名（去掉可能误输入的 http://、https:// 和末尾 /）
CLEAN_DOMAIN=$(echo "$RAW_DOMAIN" | sed -E 's#^https?://##; s#/.*$##')

# 自动拼接伪装网址（如果用户自带了 http:// 或 https:// 则保留，否则自动拼接 https://）
if [[ "$RAW_DOMAIN" =~ ^https?:// ]]; then
    MASQ_URL="${RAW_DOMAIN%/}"
else
    MASQ_URL="https://${CLEAN_DOMAIN}"
fi

echo -e "${CYAN}   -> 识别纯域名 (SNI): ${CLEAN_DOMAIN}${NC}"
echo -e "${CYAN}   -> 自动拼接伪装网址: ${MASQ_URL}${NC}"

# 2. 交互式获取监听端口
read_prompt "2. 请输入 Hysteria 2 监听的 UDP 端口 [默认: 443]: " HY2_PORT
HY2_PORT=${HY2_PORT:-443}

# 检查 UDP 端口是否已被占用（如 Nginx 开启了 HTTP/3）
if ss -ulnp 2>/dev/null | grep -q ":${HY2_PORT} "; then
    echo -e "${YELLOW}   警告: 检测到 UDP ${HY2_PORT} 端口当前已被占用（可能是 Nginx 开启了 HTTP/3），可能会导致启动冲突！${NC}"
fi

# 3. 交互式获取证书的两个地址（提供宝塔默认路径作为快捷默认值，直接回车即可）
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

# 自动生成 16-24 位随机强密钥
PASS_LEN=$(shuf -i 16-24 -n 1 2>/dev/null || echo 20)
HY2_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$PASS_LEN")
echo -e "${CYAN}   -> 已自动生成 ${PASS_LEN} 位随机密钥: ${HY2_PASS}${NC}"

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

# 兼容 RHEL/CentOS/AlmaLinux/Rocky 的 SELinux 上下文
if command -v restorecon &>/dev/null; then
    restorecon -Rv /etc/hysteria/cert >/dev/null 2>&1 || true
fi

# 添加每日自动同步证书的定时任务，防止宝塔/Certbot 续签后证书过期
if command -v crontab &>/dev/null; then
    CRON_JOB="15 3 * * * cp -f \"${CERT_PATH}\" /etc/hysteria/cert/fullchain.pem && cp -f \"${KEY_PATH}\" /etc/hysteria/cert/privkey.pem && chown -R hysteria:hysteria /etc/hysteria/cert && chmod 600 /etc/hysteria/cert/privkey.pem && (command -v restorecon >/dev/null 2>&1 && restorecon -Rv /etc/hysteria/cert >/dev/null 2>&1 || true) && systemctl restart hysteria-server.service >/dev/null 2>&1"
    (crontab -l 2>/dev/null | grep -v "/etc/hysteria/cert/fullchain.pem"; echo "$CRON_JOB") | crontab -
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

masquerade:
  type: proxy
  proxy:
    url: ${MASQ_URL}
    rewriteHost: true
EOF

echo -e "\n${YELLOW}[4/5] 正在检查并放行防火墙 UDP ${HY2_PORT} 端口...${NC}"
if command -v ufw &>/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    # 情况 1: UFW 已开启 (Ubuntu / Debian)
    ufw allow "${HY2_PORT}/udp" >/dev/null 2>&1
    echo -e "${GREEN}已通过 UFW 自动放行 ${HY2_PORT}/udp (规则已自动持久化)${NC}"

elif command -v firewall-cmd &>/dev/null && systemctl is-active --quiet firewalld; then
    # 情况 2: Firewalld 已开启 (CentOS / AlmaLinux / Rocky)
    firewall-cmd --permanent --add-port="${HY2_PORT}/udp" >/dev/null 2>&1
    firewall-cmd --reload >/dev/null 2>&1
    echo -e "${GREEN}已通过 Firewalld 自动放行 ${HY2_PORT}/udp (已重载并持久化)${NC}"

elif command -v iptables &>/dev/null && { iptables -S INPUT 2>/dev/null | grep -qE "\-P INPUT (DROP|REJECT)|DROP|REJECT"; }; then
    # 情况 3: UFW 和 Firewalld 均未开启，但底层 iptables 存在默认拦截规则 (甲骨文云 / 精简镜像)
    iptables -C INPUT -p udp --dport "${HY2_PORT}" -j ACCEPT 2>/dev/null || \
        iptables -I INPUT 1 -p udp --dport "${HY2_PORT}" -j ACCEPT 2>/dev/null

    if command -v ip6tables &>/dev/null && { ip6tables -S INPUT 2>/dev/null | grep -qE "\-P INPUT (DROP|REJECT)|DROP|REJECT"; }; then
        ip6tables -C INPUT -p udp --dport "${HY2_PORT}" -j ACCEPT 2>/dev/null || \
            ip6tables -I INPUT 1 -p udp --dport "${HY2_PORT}" -j ACCEPT 2>/dev/null
    fi

    # 尝试多种方式持久化保存 iptables 规则
    if command -v netfilter-persistent &>/dev/null; then
        netfilter-persistent save >/dev/null 2>&1
    elif [[ -d /etc/iptables ]] && command -v iptables-save &>/dev/null; then
        iptables-save > /etc/iptables/rules.v4 2>/dev/null
        command -v ip6tables-save &>/dev/null && ip6tables-save > /etc/iptables/rules.v6 2>/dev/null
    elif [[ -d /etc/sysconfig ]] && command -v iptables-save &>/dev/null; then
        iptables-save > /etc/sysconfig/iptables 2>/dev/null
        command -v ip6tables-save &>/dev/null && ip6tables-save > /etc/sysconfig/ip6tables 2>/dev/null
    fi
    echo -e "${GREEN}检测到 iptables 拦截规则，已插入放行 ${HY2_PORT}/udp 并尝试持久化保存${NC}"

else
    echo -e "${YELLOW}未检测到活跃的系统防火墙拦截，如使用宝塔面板或云厂商安全组，请确保放行 UDP ${HY2_PORT}。${NC}"
fi

echo -e "\n${YELLOW}[5/5] 正在启动 Hysteria 2 服务并设置开机自启...${NC}"
systemctl enable hysteria-server.service >/dev/null 2>&1
systemctl restart hysteria-server.service

sleep 2

# 检查服务状态
if systemctl is-active --quiet hysteria-server.service; then
    # 优先获取 IPv4，若为纯 IPv6 单栈机器则自动回退获取 IPv6 并加方括号
    SERVER_IP=$(curl -s4 --max-time 5 ifconfig.me || curl -s4 --max-time 5 ip.sb || true)
    if [[ -z "$SERVER_IP" ]]; then
        IPV6_ADDR=$(curl -s6 --max-time 5 ifconfig.me || curl -s6 --max-time 5 ip.sb || true)
        if [[ -n "$IPV6_ADDR" ]]; then
            SERVER_IP="[${IPV6_ADDR}]"
        else
            SERVER_IP="你的服务器IP"
        fi
    fi

    echo -e "\n${GREEN}=================================================${NC}"
    echo -e "${GREEN}           Hysteria 2 安装并启动成功！            ${NC}"
    echo -e "${GREEN}=================================================${NC}"
    echo -e "服务器 IP:         ${YELLOW}${SERVER_IP}${NC}"
    echo -e "绑定域名 (SNI):    ${YELLOW}${CLEAN_DOMAIN}${NC}"
    echo -e "端口 (UDP):        ${YELLOW}${HY2_PORT}${NC}"
    echo -e "连接密钥 (${#HY2_PASS}位):    ${YELLOW}${HY2_PASS}${NC}"
    echo -e "伪装网址:          ${MASQ_URL}"
    echo -e "托管证书目录:      /etc/hysteria/cert/ (已配置每日 03:15 自动同步)"
    echo -e "-------------------------------------------------"
    echo -e "${CYAN}方式 1：IP 直连链接 (推荐，无论域名是否开启 Cloudflare CDN 均可直接连接):${NC}"
    echo -e "${GREEN}hy2://${HY2_PASS}@${SERVER_IP}:${HY2_PORT}/?sni=${CLEAN_DOMAIN}#Hy2_Node_${CLEAN_DOMAIN}${NC}"
    echo -e "\n${CYAN}方式 2：域名直连链接 (仅限域名未开启 Cloudflare 小黄云/灰云直连时使用):${NC}"
    echo -e "${GREEN}hy2://${HY2_PASS}@${CLEAN_DOMAIN}:${HY2_PORT}/?sni=${CLEAN_DOMAIN}#Hy2_Domain_${CLEAN_DOMAIN}${NC}"
    echo -e "${GREEN}=================================================${NC}"
else
    echo -e "\n${RED}服务启动失败！请运行以下命令查看具体报错：${NC}"
    echo -e "journalctl -u hysteria-server.service -n 30 --no-pager"
fi
