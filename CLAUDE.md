# Installation Instructions for Claude Code

When a user asks you to install this tool, follow these steps:

## 1. Download the script

```bash
mkdir -p ~/.local/bin
curl -fsSL https://raw.githubusercontent.com/shufanli/vpn-auto-switch/main/vpn-auto-switch.sh -o ~/.local/bin/vpn-auto-switch.sh
chmod +x ~/.local/bin/vpn-auto-switch.sh
```

## 2. Verify it works

```bash
~/.local/bin/vpn-auto-switch.sh --status
```

If it shows "Error: Cannot connect to mihomo API", the user needs to have Clash Verge Rev running.

## 3. Add SessionStart hook to Claude Code settings

Read the user's `~/.claude/settings.json`, then **merge** (not replace) the following hook into it:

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

## 4. Start it now

```bash
~/.local/bin/vpn-auto-switch.sh --daemon
```

## 5. Confirm to user

Tell the user:
- The script is installed and running
- It will auto-start on every new Claude Code session
- Check status anytime with: `vpn-auto-switch.sh --status`
- View logs at: `/tmp/vpn-auto-switch.log`
