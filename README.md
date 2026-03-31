# VPN Auto-Switch for Claude Code

Clash Verge (mihomo) 节点自动切换脚本。当 VPN 节点超时或被封导致 Claude Code API 报错时，自动切换到可用节点，避免任务中断。

## 工作原理

- 每 15 秒检测 `api.anthropic.com` 的连通性
- 连续 2 次失败后，自动切换到延迟最低的可用节点
- 连续 3 个节点都不行，自动切换到下一个订阅 Profile
- 节点恢复后自动记录日志

**切换耗时约 25 秒**（2 次超时检测 + 切换 + 验证）。

## 环境要求

- macOS / Linux
- [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev)（mihomo 内核）
- curl、python3（系统自带）

## 快速安装

把这个链接发给你的 Claude Code，说 **"帮我装一下这个脚本"** 即可：

```
https://github.com/shufanli/vpn-auto-switch
```

或者手动安装：

```bash
# 下载脚本
curl -fsSL https://raw.githubusercontent.com/shufanli/vpn-auto-switch/main/vpn-auto-switch.sh -o ~/.local/bin/vpn-auto-switch.sh
chmod +x ~/.local/bin/vpn-auto-switch.sh
```

## 使用方法

```bash
# 后台启动（推荐）
vpn-auto-switch.sh --daemon

# 查看状态
vpn-auto-switch.sh --status

# 停止
vpn-auto-switch.sh --stop

# 前台运行（调试用）
vpn-auto-switch.sh
```

## 配合 Claude Code 自动启动

在 `~/.claude/settings.json` 中添加 SessionStart hook，每次新会话自动启动：

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "pgrep -f 'vpn-auto-switch.sh' >/dev/null 2>&1 || ~/.local/bin/vpn-auto-switch.sh --daemon",
            "timeout": 5,
            "statusMessage": "Starting VPN auto-switch..."
          }
        ]
      }
    ]
  }
}
```

## 自定义配置

所有参数通过环境变量配置，均为可选（自动检测）：

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `MIHOMO_API` | 自动检测 | mihomo RESTful API 地址 |
| `MIHOMO_SECRET` | 空 | mihomo API 密码 |
| `TEST_URL` | `https://api.anthropic.com` | 连通性测试目标 |
| `TEST_TIMEOUT` | `8` | 单次检测超时（秒） |
| `CHECK_INTERVAL` | `15` | 检测间隔（秒） |
| `MAX_CONSECUTIVE_FAILS` | `2` | 连续失败几次触发切换 |
| `MAX_NODE_FAILS` | `3` | 换几个节点不行就切 Profile |

示例：

```bash
# 如果 mihomo 设了密码
MIHOMO_SECRET=my-secret vpn-auto-switch.sh --daemon

# 缩短检测间隔
CHECK_INTERVAL=10 vpn-auto-switch.sh --daemon
```

## 日志

日志位于 `/tmp/vpn-auto-switch.log`：

```
[10:37:22] ✗ Anthropic API unreachable (fail 1/2), current: 柬埔寨01｜原生ip｜专线
[10:37:33] ✗ Anthropic API unreachable (fail 2/2), current: 柬埔寨01｜原生ip｜专线
[10:37:34] → Switching to: 美国01
[10:37:38] ✓ Switch successful: 美国01
```

## 自动检测说明

脚本会自动检测以下内容，无需手动配置：

- **mihomo API 地址**：从 Clash Verge 配置文件读取，或探测 9097/9090/7890 端口
- **数据目录**：自动适配 macOS / Linux / Windows
- **订阅 Profiles**：从 `profiles.yaml` 解析所有远程订阅
- **代理组**：检测第一个 Selector 类型的代理组
- **信息节点过滤**：自动跳过"续费""流量""到期"等非代理节点

## License

MIT
