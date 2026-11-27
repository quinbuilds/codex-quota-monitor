#!/usr/bin/env python3
import asyncio
import json
import os
import pathlib
import socket
import tempfile
import subprocess
import time
from datetime import datetime

try:
    import websockets
except Exception as exc:
    print(json.dumps({"ok": False, "error": f"missing Python websockets package: {exc}"}))
    raise SystemExit(0)

CODEX = os.environ.get("CODEX_MONITOR_CODEX", "/Applications/Codex.app/Contents/Resources/codex")


def socket_ready(path: pathlib.Path) -> bool:
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(0.5)
            connection.connect(str(path))
        return True
    except OSError:
        return False


async def wait_for_server(process: subprocess.Popen, path: pathlib.Path) -> None:
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("Codex app-server exited during startup.")
        if socket_ready(path):
            return
        await asyncio.sleep(0.2)
    raise RuntimeError("Codex app-server did not open its local socket.")


def pct_left(used):
    return max(0.0, 100.0 - float(used))


def fmt_ts(ts):
    if ts is None:
        return None
    return datetime.fromtimestamp(int(ts)).astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")


async def read_limits():
    with tempfile.TemporaryDirectory(prefix="cq-", dir="/tmp") as directory:
        path = pathlib.Path(directory) / "quota.sock"
        process = subprocess.Popen(
            [CODEX, "app-server", "--listen", f"unix://{path}"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            await wait_for_server(process, path)
            return await request_limits(path)
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


async def request_limits(path):
    async with websockets.unix_connect(str(path), uri="ws://localhost/", compression=None) as ws:
        async def request(message_id, method, params):
            await ws.send(json.dumps({"id": message_id, "method": method, "params": params}))
            while True:
                raw = await asyncio.wait_for(ws.recv(), timeout=15)
                obj = json.loads(raw)
                if obj.get("id") == message_id:
                    return obj

        await request(
            1,
            "initialize",
            {
                "clientInfo": {
                    "name": "codex-quota-monitor",
                    "title": "Codex Quota Monitor",
                    "version": "1.0",
                },
                "capabilities": {
                    "experimentalApi": True,
                    "requestAttestation": False,
                    "optOutNotificationMethods": [],
                },
            },
        )
        await ws.send(json.dumps({"method": "initialized"}))
        account_response = await request(2, "account/read", {"refreshToken": True})
        account = account_response.get("result", {}).get("account") or {}
        response = await request(3, "account/rateLimits/read", None)
        if "error" in response:
            raise RuntimeError(response["error"])
        snapshot = (
            response.get("result", {})
            .get("rateLimitsByLimitId", {})
            .get("codex")
            or response.get("result", {}).get("rateLimits")
            or {}
        )
        primary = snapshot.get("primary") or {}
        secondary = snapshot.get("secondary") or {}
        result = {
            "ok": True,
            "fetchedAt": fmt_ts(time.time()),
            "account": {
                "type": account.get("type"),
                "email": account.get("email"),
                "planType": account.get("planType"),
            },
            "planType": snapshot.get("planType"),
            "limitId": snapshot.get("limitId"),
            "rateLimitReachedType": snapshot.get("rateLimitReachedType"),
            "primary": {
                "label": "Current block",
                "usedPercent": primary.get("usedPercent"),
                "remainingPercent": pct_left(primary["usedPercent"]) if primary.get("usedPercent") is not None else None,
                "windowDurationMins": primary.get("windowDurationMins"),
                "resetsAt": primary.get("resetsAt"),
                "resetsAtLocal": fmt_ts(primary.get("resetsAt")),
            },
            "secondary": {
                "label": "Weekly allotment",
                "usedPercent": secondary.get("usedPercent"),
                "remainingPercent": pct_left(secondary["usedPercent"]) if secondary.get("usedPercent") is not None else None,
                "windowDurationMins": secondary.get("windowDurationMins"),
                "resetsAt": secondary.get("resetsAt"),
                "resetsAtLocal": fmt_ts(secondary.get("resetsAt")),
            },
        }
        return result


def main():
    try:
        print(json.dumps(asyncio.run(read_limits()), indent=2, sort_keys=True))
    except Exception as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
