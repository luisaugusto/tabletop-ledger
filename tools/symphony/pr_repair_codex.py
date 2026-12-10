#!/usr/bin/env python3
"""Launch a repair worker with no configured MCP servers or plugins."""

import json
import os
import re
import subprocess

BASE = [
    "codex",
    "--disable", "plugins",
    "--disable", "plugin_hooks",
    "--disable", "enable_mcp_apps",
    "--disable", "codex_apps_mcp_2026_07_28",
    "--disable", "agent_message_board_mcp",
    "-c", 'shell_environment_policy.inherit="core"',
]


def effective_servers(args):
    result = subprocess.run(
        [*args, "mcp", "list", "--json"], check=True, timeout=20,
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    )
    servers = json.loads(result.stdout)
    if not isinstance(servers, list) or not all(
        isinstance(s, dict)
        and isinstance(s.get("name"), str)
        and re.fullmatch(r"[A-Za-z0-9_-]+", s["name"])
        and isinstance(s.get("enabled"), bool)
        for s in servers
    ):
        raise ValueError("unexpected MCP inventory")
    return servers


def main():
    try:
        args = BASE[:]
        for server in effective_servers(BASE):
            args += ["-c", f'mcp_servers.{server["name"]}.enabled=false']
        if any(s["enabled"] for s in effective_servers(args)):
            raise ValueError("MCP still enabled")
    except (subprocess.SubprocessError, OSError, ValueError):
        raise SystemExit("Cannot verify MCP isolation for the PR repair worker.") from None
    os.execvp(args[0], [*args, "app-server"])


if __name__ == "__main__":
    main()
