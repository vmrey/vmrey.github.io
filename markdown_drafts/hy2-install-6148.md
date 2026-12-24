---
title: Hysteria 2 全平台一键安装脚本：证书托管、防火墙放行与节点链接生成
date: 2026-12-23
category: Linux 与服务端
subcategory: 网络与反代
tags: Linux,Hysteria2,Salamander,端口跳跃,iptables,Shell,证书,防火墙
summary: 基于 Bash 的 Hysteria 2 终极稳定兼容版一键部署脚本，支持 Salamander 流量混淆、随机 UDP 端口跳跃、证书托管、config.yaml 自动生成、iptables 防火墙与 NAT 持久化、开机自启及 IPv4/IPv6 节点链接输出。
readTime: 10 分钟阅读
---

# Hysteria 2 全平台一键安装脚本：证书托管、防火墙放行与节点链接生成

Hysteria 2 是基于 QUIC 的现代网络传输工具，适合在 Linux 服务器上快速搭建高性能加密通道。实际部署时，真正耗时的往往不是安装核心，而是证书路径、目录权限、每日续签同步、防火墙规则、系统自启、流量混淆、端口跳跃以及客户端链接整理这些琐碎环节。

本文分享一套可直接使用的 `hy2_install.sh` 一键安装脚本。最新版本已升级为“终极稳定兼容版”，在自动部署 Hysteria 2 的基础上，新增 Salamander 流量混淆、随机 UDP 端口跳跃、端口占用交互确认、iptables 防火墙与 NAT 规则持久化、IPv4/IPv6 内核转发、多源公网 IP 校验与旧规则清理等能力。

<div class="nested-file-row standalone-file-card">
  <div class="file-row-left">
    <div class="file-type-pill" style="color: #a855f7; border-color: #a855f740; background: rgba(168, 85, 247, 0.1);">
      .SH
    </div>
    <div class="file-name-meta">
      <div class="file-name-line">
        <span class="file-main-name">hy2_install.sh</span>
        <span class="file-size-tag">Shell 脚本</span>
      </div>
      <div class="file-desc-line" title="Hysteria 2 终极稳定兼容版一键安装脚本（支持 Salamander 混淆、随机 UDP 端口跳跃、证书托管、iptables 防火墙与 NAT 持久化及节点链接生成）">Hysteria 2 终极稳定兼容版一键安装脚本（支持 Salamander 混淆、随机 UDP 端口跳跃、证书托管、iptables 防火墙与 NAT 持久化及节点链接生成）</div>
    </div>
  </div>
  <div class="file-row-actions">
    <a href="../assets/files/hy2_install.sh" download="hy2_install.sh" class="file-action-btn primary" title="直接下载 hy2_install.sh">
      <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 15V3"></path><path d="M7 10l5 5 5-5"></path><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"></path></svg>
      <span>直接下载</span>
    </a>
    <a href="../files.html" class="file-action-btn" title="前往全站文件中心在线预览与管理">
      <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M1 12s4-8 11-8 11 8 11 8-4 8-11 8-11-8-11-8z"></path><circle cx="12" cy="12" r="3"></circle></svg>
      <span>文件中心</span>
    </a>
  </div>
</div>

## 一、脚本解决哪些问题

手动部署 Hysteria 2 通常需要处理以下事项，而“终极稳定兼容版”脚本将这些步骤串成了一条完整流水线：

- 检查并补齐 `curl`、`openssl`、`iproute2`（提供 `ss`）、`iptables` 与 `cron/cronie` 等基础依赖；
- 自动清洗输入的域名并统一转为小写，分离纯域名 SNI 与伪装站点 URL；
- 对主监听 UDP 端口进行 `1-65535` 范围校验，并通过 `ss -ulnp` 排除 Hysteria 自身后检测端口占用；如被其他程序占用，会交互确认是否强制使用；
- 自动生成 16～24 位随机主连接密码；
- 可选开启 Salamander 流量混淆，支持自定义混淆密码或自动生成 16～24 位密码；
- 可选开启 UDP 端口跳跃（Port Hopping），在 `26000-36000` 区间内随机生成 500～1000 个连续端口的默认范围，用于降低 QoS 限速影响；
- 调用 Hysteria 2 官方脚本安装最新版核心；
- 复制并托管证书，设置正确的属主、权限与 SELinux 上下文；
- 写入每日证书同步任务，保留 crontab 其他非 Hysteria 任务，证书续签后自动重启服务；
- 生成 `/etc/hysteria/config.yaml`，并按需写入 `obfs` 混淆配置与 `masquerade` 伪装代理配置；
- 自动适配 UFW、Firewalld 与 iptables，放行主端口及端口跳跃范围；
- 为非 Firewalld 环境创建独立的 `hy2-port-hopping.service`，同时持久化纯 iptables 的 INPUT 放行规则与 NAT 端口跳跃规则，并开启 IPv4/IPv6 内核转发；
- 每次运行时自动清理旧版 `hy2_port_hopping` NAT 规则与 `hy2_firewall_allow` INPUT 规则，避免更换端口后残留冲突；
- 启动并设置 `hysteria-server.service` 开机自启；
- 轮询多个公网 IP 接口并进行正则校验，优先获取 IPv4，纯 IPv6 环境自动输出带方括号的地址；
- 生成带 `sni`、`mport`、`obfs` 参数的 IP 直连与域名直连节点链接。

```mermaid
flowchart TD
    A["Root 与交互终端检查"] --> B["补齐基础依赖"]
    B --> C["校验域名、端口占用与证书路径"]
    C --> D["配置 Salamander 与随机端口跳跃"]
    D --> E["生成随机主连接密码"]
    E --> F["安装 Hysteria 2 核心"]
    F --> G["托管证书并写入每日同步任务"]
    G --> H["生成 config.yaml（含可选 obfs）"]
    H --> I["配置防火墙与 iptables/NAT 持久化"]
    I --> J["启动服务并设置开机自启"]
    J --> K["多源检测公网 IPv4 / IPv6"]
    K --> L["输出带 sni / mport / obfs 参数的节点链接"]
```

## 二、运行前准备

在运行脚本前，建议先确认服务器满足以下条件：

1. 使用具有 `root` 权限的账号，或可以通过 `sudo` 执行命令；
2. 系统基于 `systemd`，例如 Debian、Ubuntu、CentOS、AlmaLinux、Rocky Linux；
3. 已准备一个解析到服务器公网 IP 的域名；
4. 已持有有效的 SSL 证书公钥与私钥文件；
5. 云厂商安全组或宝塔面板已放行目标 UDP 主端口；
6. 如果启用端口跳跃，需要同时放行终端实际显示的跳跃端口段；脚本默认会在 `26000-36000` 区间内随机生成 500～1000 个连续端口，因此请在运行后按实际显示范围放行；
7. 如果使用宝塔面板申请证书，默认路径通常为：
   - 公钥：`/www/server/panel/vhost/cert/你的域名/fullchain.pem`
   - 私钥：`/www/server/panel/vhost/cert/你的域名/privkey.pem`

> [!IMPORTANT]
> Hysteria 2 使用 UDP 传输，而不是 TCP。启用端口跳跃后，需要同时放行主监听端口和跳跃端口段。若云厂商安全组不支持一次性开放过大端口范围，建议缩小跳跃范围，或在交互提示中选择关闭端口跳跃。

## 三、安装与脚本下载

请先使用 `root` 用户登录服务器（例如执行 `sudo -i`），然后根据服务器环境选择以下任意一种方式运行脚本。

### 方法一：使用 `curl`（推荐，最快捷）

此命令会直接读取网络文件并执行，不会在服务器本地留下脚本文件。

```bash
bash <(curl -Ls https://vmrey.github.io/assets/files/hy2_install.sh)
```

### 方法二：使用 `wget`

如果服务器没有安装 `curl`，可以使用 `wget` 达到相同的效果。脚本已适配管道执行，会自动从终端读取交互参数。

```bash
wget -O- https://vmrey.github.io/assets/files/hy2_install.sh | bash
```

### 方法三：分步执行（适合需要先检查代码的用户）

将脚本下载到本地，赋予执行权限后再手动运行。

```bash
# 1. 下载脚本
curl -O https://vmrey.github.io/assets/files/hy2_install.sh

# 2. 赋予脚本执行权限
chmod +x hy2_install.sh

# 3. 运行脚本
./hy2_install.sh
```

> [!NOTE]
> `bash <(curl ...)` 与 `wget -O- ... | bash` 都需要在交互式 SSH 终端中运行。脚本已针对管道执行进行兼容处理，交互参数会通过 `/dev/tty` 从当前终端读取，因此无需提前把脚本保存到本地。

## 四、怎么用？（使用步骤）

1. **连接服务器**：使用 SSH 客户端（如 Termius、Xshell、PuTTY 或系统终端）连接到 Linux 服务器，并切换到 `root` 用户。
2. **复制命令**：根据服务器环境复制上面的任意一条安装命令。
3. **执行安装**：在服务器终端内粘贴命令并按回车运行。
4. **跟随提示操作**：依次输入绑定域名、主监听 UDP 端口、SSL 公钥路径、SSL 私钥路径；如果主端口被其他程序占用，脚本会询问是否强制使用，默认按回车重新输入。随后按需选择是否开启 Salamander 流量混淆与 UDP 端口跳跃，端口跳跃可直接回车接受随机生成的默认范围。
5. **保存节点信息**：安装完成后，终端会输出主连接密码、混淆密码（如开启）、端口跳跃范围（如开启）以及 IP 直连与域名直连两种 `hy2://` 节点链接，请妥善复制并保存。
6. **检查运行状态**：根据文末的验证命令检查 `hysteria-server.service`、端口跳跃守护服务、UDP 端口监听和防火墙规则。

## 五、交互式配置说明

脚本启动后，会依次询问以下参数：

| 配置项 | 默认值 | 说明 |
| :--- | :--- | :--- |
| 绑定域名 | 无 | 例如 `example.com`，也可以直接输入 `https://example.com/path`，脚本会自动提取纯域名用于 SNI，并将纯域名统一转为小写 |
| Hysteria 2 主监听端口 | `443` | 使用 UDP 端口；脚本会校验是否为 `1-65535` 范围内的数字，并排除 Hysteria 自身后检查端口占用；如被其他程序占用，会询问是否强制使用（默认 `N`，按回车重新输入） |
| SSL 公钥证书路径 | 宝塔默认证书路径 | 必须指向真实存在的 `fullchain.pem` 文件 |
| SSL 私钥证书路径 | 宝塔默认私钥路径 | 必须指向真实存在的 `privkey.pem` 文件 |
| Salamander 流量混淆 | 开启（默认 `Y`） | 选择 `Y` 后可以输入自定义混淆密码；直接回车会自动生成 16～24 位随机密码；选择 `n` 则不启用 |
| UDP 端口跳跃 | 开启（默认 `Y`） | 启用后会在 `26000-36000` 内随机生成 500～1000 个连续端口的默认范围并在终端显示；可直接回车接受，也可手动输入 `起始端口-结束端口`，要求端口在 `1024-65535` 之间且起始端口小于结束端口 |
| 主连接密码 | 自动生成 | 脚本会生成 16～24 位随机字母数字密码 |

域名处理规则较为宽松：

```text
输入 https://example.com/some-path
  -> SNI 纯域名：example.com
  -> 伪装网址：https://example.com/some-path

输入 example.com
  -> SNI 纯域名：example.com
  -> 伪装网址：https://example.com
```

这样既能让证书域名与 SNI 保持一致，也不影响伪装代理站点使用完整 URL。脚本还会将提取出的纯域名统一转为小写，便于匹配宝塔面板和标准证书目录规范；如果输入完整 URL，建议使用小写 `http://` 或 `https://` 协议前缀。

## 六、安装流程逐项拆解

### 1. 依赖补装与服务检查

脚本会检查 `curl`、`openssl`、`ss`、`iptables` 与 `crontab`，并根据系统包管理器自动补齐：

- Debian / Ubuntu 使用 `apt-get`；
- CentOS / AlmaLinux / Rocky 使用 `dnf` 或 `yum`；
- 同时尝试启用 `cron` 或 `crond` 服务，为后续证书自动同步做准备。

### 2. 调用官方脚本安装核心

核心安装阶段会执行 Hysteria 2 官方安装入口：

```bash
bash <(curl -fsSL https://get.hy2.sh/)
```

如果网络连接失败，脚本会直接退出并提示检查网络。

### 3. 托管证书与权限收敛

脚本会将源证书复制到 Hysteria 2 的独立证书目录：

```text
/etc/hysteria/cert/fullchain.pem
/etc/hysteria/cert/privkey.pem
```

随后执行权限配置：

```bash
chown -R hysteria:hysteria /etc/hysteria/cert
chmod 644 /etc/hysteria/cert/fullchain.pem
chmod 600 /etc/hysteria/cert/privkey.pem
```

如果系统存在 `restorecon`，脚本还会自动修复 RHEL / CentOS / AlmaLinux / Rocky 上的 SELinux 上下文，避免服务因安全上下文不正确而无法读取证书。

### 4. 每日证书自动同步

宝塔面板或 Certbot 续签证书时，通常会覆盖原路径文件，而 Hysteria 2 实际读取的是 `/etc/hysteria/cert/` 下的副本。为避免续签后证书不同步，脚本会创建每天 `03:15` 执行的 cron 任务：

```text
15 3 * * * 复制源证书到 /etc/hysteria/cert/ -> 修正权限与 SELinux -> 重启 hysteria-server
```

写入前，脚本会过滤 crontab 中已有的 `/etc/hysteria/cert/fullchain.pem` 相关旧记录，并保留其他定时任务，只追加本次 Hysteria 2 证书同步项，避免重复任务不断累积。

可以使用以下命令确认任务是否存在：

```bash
crontab -l | grep '/etc/hysteria/cert/fullchain.pem'
```

### 5. 生成 Hysteria 2 配置文件

脚本会写入 `/etc/hysteria/config.yaml`。基础配置与可选的 Salamander 混淆配置合在一起后，结构如下：

```yaml
listen: :443

tls:
  cert: /etc/hysteria/cert/fullchain.pem
  key: /etc/hysteria/cert/privkey.pem

auth:
  type: password
  password: <脚本生成的随机主连接密码>

obfs:
  type: salamander
  salamander:
    password: <自定义或自动生成的混淆密码>

masquerade:
  type: proxy
  proxy:
    url: https://example.com
    rewriteHost: true
```

其中：

- `listen` 控制主监听 UDP 端口；
- `tls` 指向托管后的证书副本；
- `auth` 使用随机密码认证；
- `obfs` 仅在开启 Salamander 流量混淆时写入；
- `masquerade` 将未认证请求伪装为反向代理访问目标网站；
- `rewriteHost: true` 会重写 Host 请求头，提升站点伪装兼容性。

### 6. 自动配置防火墙与端口跳跃持久化

脚本会先通过 `FW_MODE` 判断当前防火墙环境，并同步处理端口跳跃范围：

| 防火墙环境 | 处理方式 |
| :--- | :--- |
| UFW 已启用 | 放行主端口/udp 以及跳跃范围 `起始端口:结束端口/udp` |
| Firewalld 已启用 | 永久放行主端口和跳跃端口段，并添加 UDP forward-port 将跳跃范围转发到主端口，最后执行 `firewall-cmd --reload` |
| 纯 iptables 拦截策略 | 标记为 `iptables` 模式，交由后续 `hy2-port-hopping.service` 持久化 INPUT 放行与 NAT 跳跃规则 |
| 未检测到活跃防火墙 | 输出提示；如果开启了端口跳跃，仍会创建 NAT 持久化服务 |

对于非 Firewalld 环境，只要满足以下任一条件，脚本就会创建两个持久化组件：

- 开启了 UDP 端口跳跃；
- 检测到纯 iptables 拦截策略（即使关闭端口跳跃，也需要持久化主端口 INPUT 放行规则）。

```text
/etc/hysteria/port-hopping.sh
/etc/systemd/system/hy2-port-hopping.service
```

`port-hopping.sh` 会在开机时执行以下操作：

- 开启 `net.ipv4.ip_forward=1` 与 `net.ipv6.conf.all.forwarding=1`，降低部分环境下 NAT REDIRECT 丢包概率；
- 清理旧的 `hy2_port_hopping` NAT 规则与 `hy2_firewall_allow` INPUT 规则；
- 在纯 iptables 模式下，通过 `hy2_firewall_allow` 注释恢复主端口与跳跃范围的 IPv4 / IPv6 INPUT 放行规则；
- 在开启端口跳跃时，通过 `iptables -t nat -A PREROUTING ... -j REDIRECT --to-ports <主端口>` 将跳跃范围的 UDP 流量重定向到 Hysteria 2 主端口，并在存在 `ip6tables` 时同步配置 IPv6 规则。

`hy2-port-hopping.service` 会设置为开机自动启用，其启动顺序为 `After=network-online.target ufw.service netfilter-persistent.service`。如果后续重新运行脚本，既不开启端口跳跃、也不处于纯 iptables 模式，则脚本会自动禁用并删除旧的 `hy2-port-hopping.service` 与 `/etc/hysteria/port-hopping.sh`。

每次重新运行脚本时，脚本都会先清理旧的 IPv4 / IPv6 `hy2_port_hopping` NAT 规则与 `hy2_firewall_allow` INPUT 规则，避免更换端口后旧规则残留。

> [!NOTE]
> Firewalld 模式下，脚本会先清理现有的 UDP forward-port 规则，再写入 Hysteria 2 的端口跳跃转发规则。如果服务器上还有其他 UDP forward-port 规则，建议在运行前先备份 `firewall-cmd --permanent --list-forward-ports` 的结果。

> [!TIP]
> 即使脚本已经自动放行本机防火墙，云服务器安全组仍然是独立的一层。开启端口跳跃后，请务必在云控制台和宝塔面板同时放行主 UDP 端口及终端实际显示的跳跃端口段。

### 7. 启动服务、检测公网 IP 与生成链接

最后，脚本会启用并重启 `hysteria-server.service`，等待两秒后检查服务是否处于 `active` 状态。

如果启动成功，脚本会轮询多个公网 IP 接口并校验返回格式：

- IPv4 优先尝试：`api.ipify.org`、`icanhazip.com`、`ifconfig.me`、`ip.sb`；
- IPv6 回退尝试：`api6.ipify.org`、`icanhazip.com`、`ifconfig.me`、`ip.sb`；
- IPv4 使用正则校验，IPv6 会检查冒号与十六进制字符，并在链接中加上方括号；
- 如果所有接口均不可用，则输出“你的服务器 IP”作为占位符。

节点链接中的可选参数会根据配置自动拼接：

```text
sni=<domain>
mport=<起始端口>-<结束端口>              # 仅在开启端口跳跃时添加
obfs=salamander&obfs-password=<混淆密码>  # 仅在开启 Salamander 时添加
```

如果开启了端口跳跃，脚本还会在安装完成后额外提示：宝塔面板环境需要在「安全」中放行主端口与跳跃范围，云厂商安全组同样需要放行对应的 UDP 主端口与端口段。

## 七、两种节点链接怎么选

### IP 直连链接（推荐）

完整格式示例：

```text
hy2://<主连接密码>@<server-ip>:<主端口>/?sni=<domain>&mport=<起始端口>-<结束端口>&obfs=salamander&obfs-password=<混淆密码>#Hy2_Node_<domain>
```

如果未开启端口跳跃或 Salamander，对应的 `mport`、`obfs`、`obfs-password` 参数会自动省略。

即使域名开启了 Cloudflare 小黄云代理，也可以使用 IP 直连方式，因为链接中仍然通过 `sni=<domain>` 完成证书校验与域名匹配，同时绕开了 CDN 对 UDP 流量的限制。

### 域名直连链接

完整格式示例：

```text
hy2://<主连接密码>@<domain>:<主端口>/?sni=<domain>&mport=<起始端口>-<结束端口>&obfs=salamander&obfs-password=<混淆密码>#Hy2_Domain_<domain>
```

域名直连要求域名解析直接指向服务器 IP。如果域名开启了 Cloudflare 橙色云朵代理，UDP 流量通常无法按预期到达源站，此时应使用 IP 直连链接，或将域名切换为 DNS Only 灰云模式。

> [!NOTE]
> 脚本输出的主连接密码、混淆密码和 `hy2://` 链接等同于客户端凭据，请勿公开截图、提交到代码仓库或发送给无关人员。

## 八、安装后验证与常见排障

### 1. 检查 Hysteria 2 服务

```bash
systemctl status hysteria-server.service --no-pager
```

正常状态应显示 `active (running)`。

### 2. 检查防火墙持久化与端口跳跃守护服务

如果开启了端口跳跃，或系统使用纯 iptables 拦截策略，可以检查 `hy2-port-hopping.service`。对于非 Firewalld 环境，端口跳跃使用 NAT 规则，纯 iptables 模式还会维护带 `hy2_firewall_allow` 注释的 INPUT 放行规则；Firewalld 环境则直接检查原生 forward-port：

```bash
# 非 Firewalld 环境
systemctl status hy2-port-hopping.service --no-pager

# 端口跳跃 NAT 规则（开启端口跳跃时）
iptables -t nat -S PREROUTING | grep hy2_port_hopping
ip6tables -t nat -S PREROUTING | grep hy2_port_hopping

# 纯 iptables 模式的 INPUT 放行规则
iptables -S INPUT | grep hy2_firewall_allow
ip6tables -S INPUT | grep hy2_firewall_allow

# Firewalld 环境
firewall-cmd --list-forward-ports
```

### 3. 查看最近日志

```bash
journalctl -u hysteria-server.service -n 50 --no-pager
```

如果服务启动失败，优先查看日志中的证书路径、权限、端口占用和 YAML 配置错误。

### 4. 检查 UDP 端口监听

```bash
ss -ulnp | grep ':443 '
```

如果使用了自定义主端口，将 `443` 替换为实际端口。

### 5. 检查防火墙规则

```bash
# UFW
ufw status verbose

# Firewalld
firewall-cmd --list-ports
firewall-cmd --list-forward-ports

# iptables
iptables -L INPUT -n --line-numbers
```

### 6. 常见问题对照

| 现象 | 可能原因 | 处理方式 |
| :--- | :--- | :--- |
| 服务无法启动 | 证书路径错误、权限异常或配置语法错误 | 查看 `journalctl -u hysteria-server -n 50 --no-pager` |
| 客户端无法连接 | 云安全组、宝塔面板或本地防火墙未放行 UDP 端口 | 同时检查安全组、宝塔防火墙、UFW / Firewalld / iptables |
| 开启端口跳跃后连接超时 | 云安全组或宝塔面板未放行跳跃端口段，或 NAT 规则未生效 | 检查 `hy2-port-hopping.service`、NAT 规则与安全组；必要时缩小范围或关闭端口跳跃 |
| 每次默认端口跳跃范围不同 | 脚本会在 `26000-36000` 内随机生成 500～1000 个连续端口 | 属于正常设计，直接按终端显示的默认范围配置安全组，或手动输入自定义范围 |
| 开启混淆后客户端连接失败 | 客户端未使用带 `obfs` 参数的链接，或混淆密码不一致 | 直接导入脚本输出的完整链接，或手动填写相同的 `salamander` 密码 |
| 443 端口冲突 | Nginx 开启了 HTTP/3/QUIC 并占用 UDP 443 | 脚本会询问是否强制使用，默认回车重新输入；建议更换主端口，或关闭 Nginx HTTP/3 |
| 端口输入反复报错 | 主端口不在 `1-65535`，或跳跃范围不满足 `1024-65535` 且起始端口小于结束端口 | 根据终端提示重新输入合法端口或范围 |
| 纯 iptables 环境重启后规则失效 | `hy2-port-hopping.service` 未启用，或 INPUT 规则被其他组件覆盖 | 检查 `systemctl status hy2-port-hopping.service`，并确认 `iptables -S INPUT` 中存在 `hy2_firewall_allow` |
| 域名链接不可用 | 域名开启了 Cloudflare 橙色云代理 | 改用 IP 直连链接，或切换为 DNS Only |
| 续签后证书过期 | 源证书路径与 cron 任务路径不一致 | 检查 `crontab -l` 并确认证书实际续签路径 |
| 纯 IPv6 主机显示占位地址 | 公网 IP 检测接口均不可用或返回格式校验失败 | 手动将节点链接中的服务器地址替换为实际 IPv6 地址并保留方括号 |

## 九、安全与合规提醒

这套脚本会以 `root` 身份修改系统软件包、`/etc/hysteria/` 配置、cron 任务、防火墙规则、iptables INPUT/NAT 规则以及 systemd 服务；非 Firewalld 持久化服务还会开启 IPv4/IPv6 内核转发，因此请只在自有或已获授权的服务器上运行，并在执行前阅读脚本内容。

建议同时做好以下防护：

- 妥善保存脚本生成的主连接密码、混淆密码与节点链接；
- 不要将真实 `config.yaml`、私钥文件或节点链接提交到公开仓库；
- 开启端口跳跃会增加对外暴露的 UDP 端口范围（默认随机 500～1000 个端口），建议按需缩小范围，并在不需要时关闭；
- 在纯 iptables 或非 Firewalld 环境使用持久化服务前，确认服务器允许开启 IPv4/IPv6 转发；
- 定期更新系统和 Hysteria 2 核心；
- 仅开放业务所需的 UDP 端口，并遵守所在地区法律法规、云服务商条款以及单位网络管理规定。

## 十、总结

更新后的 `hy2_install.sh` 将 Hysteria 2 部署中的证书托管、权限设置、续签同步、Salamander 流量混淆、随机 UDP 端口跳跃、端口占用交互确认、iptables INPUT 与 NAT 规则持久化、IPv4/IPv6 转发、旧规则清理与开机自启整合为一条可重复执行的流程。对于需要快速搭建测试环境或统一运维多台 Linux 服务器的场景，可以显著减少手工配置成本。

下载脚本后，建议先使用分步方式浏览内容，再根据实际域名、证书路径、主端口和终端显示的随机跳跃范围执行安装。安装完成后，优先保存 IP 直连节点链接，并通过服务状态、日志、防火墙、INPUT/NAT 规则逐项确认部署结果。



