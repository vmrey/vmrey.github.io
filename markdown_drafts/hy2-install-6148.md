---
title: Hysteria 2 全平台一键安装脚本：证书托管、防火墙放行与节点链接生成
date: 2026-12-23
category: Linux 与服务端
subcategory: 网络与反代
tags: Linux,Hysteria2,Shell,证书,防火墙,网络代理
summary: 基于 Bash 的 Hysteria 2 一键部署脚本，自动补齐依赖、托管 SSL 证书、生成 config.yaml、放行 UDP 端口、配置开机自启，并输出 IPv4/IPv6 节点链接。
readTime: 9 分钟阅读
---

# Hysteria 2 全平台一键安装脚本：证书托管、防火墙放行与节点链接生成

Hysteria 2 是基于 QUIC 的现代网络传输工具，适合在 Linux 服务器上快速搭建高性能加密通道。实际部署时，真正耗时的往往不是安装核心，而是证书路径、目录权限、每日续签同步、防火墙规则、系统自启以及客户端链接整理这些琐碎环节。

本文分享一套可直接使用的 `hy2_install.sh` 一键安装脚本。它会自动识别常见 Linux 发行版，补齐缺失依赖，引导填写域名、UDP 端口和证书路径，并完成 Hysteria 2 的安装、配置与验证。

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
      <div class="file-desc-line" title="Hysteria 2 全平台一键安装与证书托管脚本（自动配置伪装、防火墙、自启与节点链接）">Hysteria 2 全平台一键安装与证书托管脚本（自动配置伪装、防火墙、自启与节点链接）</div>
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

手动部署 Hysteria 2 通常需要依次处理以下事项，而脚本将这些步骤串成了一条完整流水线：

- 检查并补齐 `curl`、`openssl`、`iproute2`、`cron/cronie` 等基础依赖；
- 自动清洗输入的域名，分离纯域名 SNI 与伪装站点 URL；
- 检测 UDP 端口占用情况，降低与 Nginx HTTP/3 冲突的概率；
- 自动生成 16～24 位随机字母数字密码；
- 调用 Hysteria 2 官方脚本安装最新版核心；
- 复制并托管证书，设置正确的属主、权限与 SELinux 上下文；
- 写入每日证书同步任务，证书续签后自动重启服务；
- 生成 `/etc/hysteria/config.yaml` 配置文件；
- 自动适配 UFW、Firewalld 与 iptables 放行 UDP 端口；
- 启动并设置 `hysteria-server.service` 开机自启；
- 优先获取公网 IPv4，纯 IPv6 环境下自动回退并输出带方括号的地址；
- 最终直接生成 IP 直连与域名直连两种 `hy2://` 节点链接。

```mermaid
flowchart TD
    A["Root 权限检查"] --> B["补装基础依赖"]
    B --> C["输入域名、端口与证书路径"]
    C --> D["生成随机连接密码"]
    D --> E["安装 Hysteria 2 核心"]
    E --> F["托管证书并设置权限"]
    F --> G["写入每日证书同步任务"]
    G --> H["生成 config.yaml"]
    H --> I["适配并放行防火墙 UDP 端口"]
    I --> J["启动服务并设置开机自启"]
    J --> K["输出 IPv4 / IPv6 节点链接"]
```

## 二、运行前准备

在运行脚本前，建议先确认服务器满足以下条件：

1. 使用具有 `root` 权限的账号，或可以通过 `sudo` 执行命令；
2. 系统基于 `systemd`，例如 Debian、Ubuntu、CentOS、AlmaLinux、Rocky Linux；
3. 已准备一个解析到服务器公网 IP 的域名；
4. 已持有有效的 SSL 证书公钥与私钥文件；
5. 云厂商安全组或宝塔面板已放行目标 UDP 端口；
6. 如果使用宝塔面板申请证书，默认路径通常为：
   - 公钥：`/www/server/panel/vhost/cert/你的域名/fullchain.pem`
   - 私钥：`/www/server/panel/vhost/cert/你的域名/privkey.pem`

> [!IMPORTANT]
> Hysteria 2 使用 UDP 传输，而不是 TCP。请同时检查系统防火墙、宝塔面板防火墙和云服务器安全组，确保目标 UDP 端口已经放行。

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
4. **跟随提示操作**：依次输入绑定域名、UDP 端口、SSL 公钥证书路径和私钥证书路径；连接密码会由脚本自动生成。
5. **保存节点信息**：安装完成后，终端会输出 IP 直连与域名直连两种 `hy2://` 节点链接，请妥善复制并保存。
6. **检查运行状态**：根据文末的验证命令检查 `hysteria-server.service`、UDP 端口监听和防火墙规则。

## 五、交互式配置说明

脚本启动后，会依次询问以下参数：

| 配置项 | 默认值 | 说明 |
| :--- | :--- | :--- |
| 绑定域名 | 无 | 例如 `example.com`，也可以直接输入 `https://example.com/path`，脚本会自动提取纯域名用于 SNI |
| Hysteria 2 监听端口 | `443` | 使用 UDP 端口；脚本会调用 `ss -ulnp` 检查是否已被占用 |
| SSL 公钥证书路径 | 宝塔默认证书路径 | 必须指向真实存在的 `fullchain.pem` 文件 |
| SSL 私钥证书路径 | 宝塔默认私钥路径 | 必须指向真实存在的 `privkey.pem` 文件 |
| 连接密码 | 自动生成 | 脚本会生成 16～24 位随机字母数字密码 |

域名处理规则较为宽松：

```text
输入 https://example.com/some-path
  -> SNI 纯域名：example.com
  -> 伪装网址：https://example.com/some-path

输入 example.com
  -> SNI 纯域名：example.com
  -> 伪装网址：https://example.com
```

这样既能让证书域名与 SNI 保持一致，也不影响伪装代理站点使用完整 URL。

## 六、安装流程逐项拆解

### 1. 依赖补装与服务检查

脚本会检查 `curl`、`openssl`、`ss` 与 `crontab`，并根据系统包管理器自动补齐：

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

写入前，脚本会删除 crontab 中已有的 `/etc/hysteria/cert/fullchain.pem` 相关旧记录，避免重复任务不断累积。

可以使用以下命令确认任务是否存在：

```bash
crontab -l | grep '/etc/hysteria/cert/fullchain.pem'
```

### 5. 生成 Hysteria 2 配置文件

脚本会写入 `/etc/hysteria/config.yaml`，核心结构如下：

```yaml
listen: :443

tls:
  cert: /etc/hysteria/cert/fullchain.pem
  key: /etc/hysteria/cert/privkey.pem

auth:
  type: password
  password: <脚本生成的随机连接密码>

masquerade:
  type: proxy
  proxy:
    url: https://example.com
    rewriteHost: true
```

其中：

- `listen` 控制 UDP 监听端口；
- `tls` 指向托管后的证书副本；
- `auth` 使用随机密码认证；
- `masquerade` 将未认证请求伪装为反向代理访问目标网站；
- `rewriteHost: true` 会重写 Host 请求头，提升站点伪装兼容性。

### 6. 自动放行防火墙

脚本会根据系统当前状态选择不同策略：

| 防火墙环境 | 处理方式 |
| :--- | :--- |
| UFW 已启用 | 执行 `ufw allow <端口>/udp` |
| Firewalld 已启用 | 永久添加 UDP 端口并 `firewall-cmd --reload` |
| iptables 存在拦截规则 | 为 IPv4 / IPv6 插入 UDP ACCEPT 规则，并尝试使用 `netfilter-persistent`、`/etc/iptables` 或 `/etc/sysconfig` 持久化 |
| 未检测到活跃防火墙 | 输出提示，提醒手动检查宝塔面板或云厂商安全组 |

> [!TIP]
> 即使脚本已经自动放行本机防火墙，云服务器安全组仍然是独立的一层。购买 VPS 后请务必在云控制台放行相同的 UDP 端口。

### 7. 启动服务并生成节点链接

最后，脚本会启用并重启 `hysteria-server.service`，等待两秒后检查服务是否处于 `active` 状态。

如果启动成功，脚本会优先通过 `ifconfig.me` / `ip.sb` 获取公网 IPv4；如果服务器只有 IPv6，则会自动获取 IPv6 并在链接中加上方括号。随后输出两种客户端链接：

```text
IP 直连（推荐）：
hy2://<password>@<server-ip>:<port>/?sni=<domain>#Hy2_Node_<domain>

域名直连：
hy2://<password>@<domain>:<port>/?sni=<domain>#Hy2_Domain_<domain>
```

## 七、两种节点链接怎么选

### IP 直连链接（推荐）

格式：

```text
hy2://<password>@<server-ip>:<port>/?sni=<domain>#Hy2_Node_<domain>
```

即使域名开启了 Cloudflare 小黄云代理，也可以使用 IP 直连方式，因为链接中仍然通过 `sni=<domain>` 完成证书校验与域名匹配，同时绕开了 CDN 对 UDP 流量的限制。

### 域名直连链接

格式：

```text
hy2://<password>@<domain>:<port>/?sni=<domain>#Hy2_Domain_<domain>
```

域名直连要求域名解析直接指向服务器 IP。如果域名开启了 Cloudflare 橙色云朵代理，UDP 流量通常无法按预期到达源站，此时应使用 IP 直连链接，或将域名切换为 DNS Only 灰云模式。

> [!NOTE]
> 脚本输出的连接密码和 `hy2://` 链接等同于客户端凭据，请勿公开截图、提交到代码仓库或发送给无关人员。

## 八、安装后验证与常见排障

### 1. 检查服务状态

```bash
systemctl status hysteria-server.service --no-pager
```

正常状态应显示 `active (running)`。

### 2. 查看最近日志

```bash
journalctl -u hysteria-server.service -n 50 --no-pager
```

如果服务启动失败，优先查看日志中的证书路径、权限、端口占用和 YAML 配置错误。

### 3. 检查 UDP 端口监听

```bash
ss -ulnp | grep ':443 '
```

如果使用了自定义端口，将 `443` 替换为实际端口。

### 4. 检查防火墙规则

```bash
# UFW
ufw status verbose

# Firewalld
firewall-cmd --list-ports

# iptables
iptables -L INPUT -n --line-numbers
```

### 5. 常见问题对照

| 现象 | 可能原因 | 处理方式 |
| :--- | :--- | :--- |
| 服务无法启动 | 证书路径错误、权限异常或配置语法错误 | 查看 `journalctl -u hysteria-server -n 50 --no-pager` |
| 客户端无法连接 | 云安全组或面板未放行 UDP 端口 | 同时检查安全组、宝塔防火墙、UFW / Firewalld / iptables |
| 443 端口冲突 | Nginx 开启了 HTTP/3 并占用 UDP 443 | 更换 Hysteria 2 端口，或关闭 Nginx HTTP/3 |
| 域名链接不可用 | 域名开启了 Cloudflare 橙色云代理 | 改用 IP 直连链接，或切换为 DNS Only |
| 续签后证书过期 | 源证书路径与控制任务不一致 | 检查 `crontab -l` 并确认证书实际续签路径 |
| 纯 IPv6 主机显示占位地址 | 公网 IP 检测接口暂时不可用 | 手动将节点链接中的服务器地址替换为实际 IPv6 地址并保留方括号 |

## 九、安全与合规提醒

这套脚本会以 `root` 身份修改系统软件包、`/etc/hysteria/` 配置、cron 任务、防火墙规则以及 systemd 服务，因此请只在自有或已获授权的服务器上运行，并在执行前阅读脚本内容。

建议同时做好以下防护：

- 妥善保存脚本生成的连接密码与节点链接；
- 不要将真实 `config.yaml`、私钥文件或节点链接提交到公开仓库；
- 定期更新系统和 Hysteria 2 核心；
- 仅开放业务所需的 UDP 端口；
- 遵守所在地区法律法规、云服务商条款以及单位网络管理规定。

## 十、总结

`hy2_install.sh` 将 Hysteria 2 部署中最容易遗漏的证书托管、权限设置、续签同步、防火墙适配和开机自启整合为一条可重复执行的流程。对于需要快速搭建测试环境或统一运维多台 Linux 服务器的场景，可以显著减少手工配置成本。

下载脚本后，建议先使用“下载再检查”的方式浏览内容，再根据实际域名、证书路径和 UDP 端口执行安装。安装完成后，优先保存 IP 直连节点链接，并通过服务状态、日志与防火墙规则逐项确认部署结果。


