# Codex Quota Monitor

A macOS menu-bar utility that displays remaining Codex usage and reset times. The Swift/AppKit app presents quota data from a Python helper that queries the local Codex app-server. In live mode, it can also read local thread and goal statistics.

## Build and try the demo

On macOS with Xcode Command Line Tools:

```sh
bash build.sh
open -n CodexTokenMonitor.app --args --demo
```

Demo mode uses the bundled fictional quota fixture and skips the app-server and local Codex state. The menu bar shows `18% block / 56% week` for the fixture. The percentages and window lengths in live mode come from the app-server.

## Use live data

Install the helper requirements into the same Python 3 environment the app uses. By default the app looks for Python in common Homebrew and system locations. To choose an interpreter explicitly, start the built executable from a terminal:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
CODEX_MONITOR_PYTHON="$PWD/.venv/bin/python" \
  ./CodexTokenMonitor.app/Contents/MacOS/CodexTokenMonitor
```

The helper defaults to the Codex executable bundled in the desktop app. Set `CODEX_MONITOR_CODEX` to point to another installed Codex executable. Each request uses a dedicated local socket and closes the helper app-server afterward.

Live mode uses the local authenticated Codex session. Its details can include your account email, and the app reads local SQLite state for thread and goal diagnostics. Use demo mode when sharing your screen or capturing images.

Run `bash install.sh` to build a copy in `~/Applications`. The script preserves an existing installation.
