# OpenCode 远程访问安全部署

- 日期：2026-12-06
- 适用：Feral 远程 monitor 连接的 OpenCode server
- 目标：电脑只暴露一个受限目录给远程，同时保持日常开发流畅

## 结论

**只靠 OpenCode 配置做不到“远程 token 只能访问指定目录”。**

- 配对 token 是整台 server 的 API 凭据，没有目录 scope。
- `permissions` 限制的是 **agent 工具**（read/edit/shell 等），不是 HTTP API。
- 手机端可以绕过 agent，直接调 `/api/fs/list`、`/api/fs/read`、`/api/session`。
- 因此真正的边界必须在 **OpenCode 进程外面**：容器、VM，或专用 OS 用户 + 文件权限。

推荐：**一个允许目录 = 一个容器/VM + 一个 token**。多个目录不要共用同一个 server。

## 1. 安全模型

### 当前配对方式

- `opencode pair` / `opencode pair --remote` 生成一次性链接。
- 手机用链接换到 server token。
- token 存在 Feral 的 Keychain 里，不写日志、不进 SwiftData。
- token 泄露 = 对方能访问 OpenCode 进程能访问的整个文件系统。

### `--remote` 的风险

- `opencode pair --remote` 会把 server 通过 OpenTunnel 暴露到公网。
- token 是唯一门禁；不要把这个链接发到聊天或公开地方。
- 长期公网使用，建议加 Tailscale ACL 或 Cloudflare Access。

## 2. OpenCode permissions（纵深防御）

配置文件位置：

- 全局：`~/.config/opencode/opencode.jsonc`
- 系统级：`/etc/opencode/opencode.json`（macOS：`/Library/Application Support/opencode`）
- 项目级：项目根目录 `opencode.jsonc`

V2 使用 `permissions`（复数），不是 V1 的 `permission`。规则是后面的覆盖前面的。

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "permissions": [
    // 默认不允许碰项目 / worktree 之外的目录
    { "action": "external_directory", "resource": "*", "effect": "deny" },

    // 只放行指定目录
    { "action": "external_directory", "resource": "~/work/allowed/*", "effect": "allow" },

    // 写操作也只允许这个目录
    { "action": "edit", "resource": "*", "effect": "deny" },
    { "action": "edit", "resource": "~/work/allowed/*", "effect": "allow" },

    // shell 要么 ask，要么 deny
    { "action": "shell", "resource": "*", "effect": "ask" }
  ]
}
```

只读场景：

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "permissions": [
    { "action": "edit", "resource": "*", "effect": "deny" },
    { "action": "shell", "resource": "*", "effect": "deny" },
    { "action": "external_directory", "resource": "*", "effect": "deny" }
  ]
}
```

改完执行：

```sh
opencode reload
```

注意：

- 这是 agent 工具层的限制，**不能阻止**远程客户端直接调文件 API。
- `shell` 以运行 OpenCode 的用户权限执行，目录推断只是尽力而为。
- 想真正限制目录，必须继续看下一节。

## 3. 容器隔离（推荐）

### 原则

- 容器里只挂载允许的目录。
- 不挂载整个 home、`~/.ssh`、Docker socket。
- OpenCode 以非 root 用户运行。
- server 只绑定 `127.0.0.1`，公网通过带认证的隧道进入。
- 一个目录一个容器/token。

### Docker Compose 示例

```yaml
services:
  opencode:
    image: your-opencode-image
    working_dir: /workspace
    user: "1000:1000"
    volumes:
      - /Users/you/allowed-project:/workspace
      - opencode-state:/home/opencode/.local/share/opencode
      - opencode-config:/home/opencode/.config/opencode
    ports:
      - "127.0.0.1:4096:4096"
    security_opt:
      - no-new-privileges:true
    # 不要挂载：
    # - /Users/you
    # - ~/.ssh
    # - /var/run/docker.sock
```

容器里启动：

```sh
opencode serve --hostname 0.0.0.0 --port 4096
```

只读挂载：

```yaml
volumes:
  - /Users/you/allowed-project:/workspace:ro
```

### 公网暴露

不要把 4096 端口直接开放到公网。

- **Tailscale**：只允许自己的设备/账号访问
- **Cloudflare Tunnel + Access**：加一层身份认证
- 反向代理加 TLS、访问日志、速率限制

配对：

```sh
opencode pair --url https://opencode.example.com
```

不要用 `opencode pair --remote` 直接把 server 暴露到 OpenTunnel，除非你接受 token 就是唯一门禁。

## 4. 本机资源评估

当前机器：

- Apple M5，10 核
- 16GB 内存
- 460GB 磁盘，约 180GB 可用
- 虚拟化支持正常
- 当前未安装 Docker / Colima / OrbStack
- 当前已运行 Xcode / iOS Simulator，swap 已用约 6.2GB / 7GB，空闲内存约 35%

结论：**能跑，但 16GB 已经偏紧，不要给容器分配 4GB+。**

### 推荐配置

只跑一个 OpenCode 容器：

| 资源 | 建议 |
|---|---|
| CPU | 2 核 |
| 内存 | 2–3GB（先 2GB，不够再加） |
| 磁盘 | 20GB |
| 服务数量 | 一个 OpenCode 容器，不跑 K8s / 多服务 compose |

### OrbStack（优先）

```sh
brew install --cask orbstack
```

装完在设置里把 CPU 调到 2、内存 2–3GB、磁盘 20GB。

### Colima（免费替代）

```sh
brew install colima docker
colima start --cpu 2 --memory 3 --disk 20
```

### 日常开发流畅度

- 不用远程时停掉：`colima stop`，或退出 OrbStack
- 不要把整个 home 挂进容器
- 跑完检查：

```sh
memory_pressure
sysctl vm.swapusage
```

如果 swap 继续涨：

1. 容器内存降到 2GB
2. 关闭不用的模拟器
3. 改用下面的“专用 macOS 用户”方案
4. 或把 OpenCode 放到另一台常开机器

## 5. 更省内存：专用 macOS 用户

没有 VM 开销，隔离强度弱于容器，但比当前用户直接跑强：

- 新建 `opencode` 用户
- 只给允许目录 ACL
- 用 `sudo -u opencode opencode serve ...` 启动
- 公网入口仍然走 Tailscale / Cloudflare Access

注意：

- macOS 的用户 home 默认是 `700`，别的用户不能遍历。
- 允许目录最好放在 `/Users/Shared/opencode/...` 这类双方都能访问的位置，或者显式配 ACL。
- 这条路线需要仔细配权限，配错容易变成“看起来隔离、其实没隔离”。

## 6. 验证清单

- [ ] 容器里只挂载一个目录
- [ ] 没有挂载 home、SSH key、Docker socket
- [ ] OpenCode 以非 root 运行
- [ ] server 只监听 `127.0.0.1`，公网入口有认证
- [ ] 用手机远程读一个允许目录外的文件，应失败
- [ ] 用手机远程写一个允许目录外的文件，应失败
- [ ] 检查 `opencode.jsonc` 的 `external_directory` / `edit` / `shell` 规则
- [ ] 确认 `opencode reload` 已生效
- [ ] 泄露 token 后知道如何轮换/重新配对

## 7. 不要做

- 不要只靠 `permissions` 就认为远程只能访问指定目录
- 不要把 OpenCode 端口直接暴露公网
- 不要挂载整个 home 或 `~/.ssh`
- 不要多个项目共用一个 token 还指望目录隔离
- 不要在 16GB 机器上给容器分配 6–8GB，同时开着 Xcode 模拟器

## 8. 关闭已经开启的公网暴露

如果已经运行过 `opencode pair --remote`，OpenCode 会把远程通道记在：

`~/.config/opencode/service.json`

典型内容：

```json
{
  "remoteAccepted": true,
  "port": 49375,
  "password": "...",
  "remote": { "route": "fc73bd5bceb948e8" }
}
```

### 关闭 OpenTunnel

```sh
opencode service stop
cp ~/.config/opencode/service.json ~/.config/opencode/service.json.bak
```

编辑 `~/.config/opencode/service.json`：

```json
{
  "remoteAccepted": false,
  "port": 49375,
  "password": "原来的密码"
}
```

要点：

- `remoteAccepted` 改成 `false`
- 删除整个 `"remote"` 块
- 保留原来的 `port` 和 `password`

然后启动并检查：

```sh
opencode service start
opencode service status
```

状态里应该只剩本地地址，例如：

```text
http://127.0.0.1:49375
```

### 验证公网已经关闭

用原来的隧道域名测试：

```sh
curl -I --max-time 5 https://<旧的-opentunnel-域名>/
```

连接失败、超时，或不再返回 OpenCode 页面，就说明公网入口已经关掉。

### 彻底吊销旧手机

关闭隧道后，旧 token 暂时够不到 server；但以后重新开公网时，旧配对可能仍然有效。要彻底吊销：

1. 修改 `~/.config/opencode/service.json` 里的 `password`
2. 重启服务：

   ```sh
   opencode service restart
   ```

3. 在 Feral 里移除这台电脑，重新配对

### 如果还用了别的隧道

OpenCode 自己的 OpenTunnel 只是其中一种。如果你还额外用了：

- Cloudflare Tunnel：停掉对应的 `cloudflared` 服务
- Tailscale Funnel：

  ```sh
  tailscale funnel off
  ```

- 反向代理 / 端口映射：把 4096 或对应端口的公网入口删掉
