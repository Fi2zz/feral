#!/usr/bin/env python3
"""挑一台能装的物理 iPhone，把它的 UDID 打到 stdout。

  python3 tools/pick-device.py            # 自动挑：优先开发通道已连上的，其次已配对的
  python3 tools/pick-device.py 42         # 按名字/UDID 指定（make run DEVICE=42 走的就是这里）

Makefile 用这个脚本代替原来对 devicectl 表格的 awk：
现在的表格里 Identifier 列带 "(UDID)" 后缀，模拟器条目也混在一起，按列切很容易切空。
"""

import json
import os
import subprocess
import sys
import tempfile

PLATFORM = "iOS"
DEVICE_TYPE = "iPhone"


def load_devices():
    fd, path = tempfile.mkstemp(suffix=".json")
    os.close(fd)
    try:
        subprocess.run(
            ["xcrun", "devicectl", "list", "devices", "--json-output", path],
            check=True,
            capture_output=True,
        )
        with open(path, encoding="utf-8") as f:
            return json.load(f).get("result", {}).get("devices", [])
    finally:
        os.unlink(path)


def describe(device):
    hardware = device.get("hardwareProperties", {})
    connection = device.get("connectionProperties", {})
    name = device.get("deviceProperties", {}).get("name", "")
    return {
        "name": name,
        "udid": hardware.get("udid", ""),
        "identifier": device.get("identifier", ""),
        "platform": hardware.get("platform", ""),
        "device_type": hardware.get("deviceType", ""),
        "reality": hardware.get("reality", ""),
        "model": hardware.get("marketingName") or hardware.get("productType", ""),
        "tunnel": connection.get("tunnelState", ""),
        "pairing": connection.get("pairingState", ""),
    }


def is_physical_iphone(device):
    return (
        device["platform"] == PLATFORM
        and device["device_type"] == DEVICE_TYPE
        and device["reality"] == "physical"
        and bool(device["udid"])
    )


def main():
    query = sys.argv[1].strip() if len(sys.argv) > 1 else ""
    if query.lower() in ("auto", "-", ""):
        query = ""

    try:
        candidates = [d for d in (describe(x) for x in load_devices()) if is_physical_iphone(d)]
    except subprocess.CalledProcessError as error:
        detail = error.stderr.decode("utf-8", "replace").strip()
        print(f"devicectl 列不出设备：{detail}", file=sys.stderr)
        return 1

    if query:
        # UDID 全等优先，其次名字/核心设备 identifier 的大小写不敏感匹配。
        exact = [d for d in candidates if d["udid"] == query]
        loose = [
            d
            for d in candidates
            if query.lower() in (d["name"].lower(), d["identifier"].lower())
        ]
        picked = exact or loose
        if not picked:
            known = "、".join(f'{d["name"]}({d["udid"]})' for d in candidates) or "一台都没有"
            print(f'没找到叫 "{query}" 的物理 iPhone。可用的：{known}', file=sys.stderr)
            return 1
    else:
        if not candidates:
            print(
                "没有识别到物理 iPhone：插上线、解锁手机、点「信任」，再跑 make device-list 看看",
                file=sys.stderr,
            )
            return 1
        # 开发通道连上的排前面；都断开时就先给已配对的那台，让 xcodebuild 自己去报具体问题。
        candidates.sort(key=lambda d: 0 if d["tunnel"] == "connected" else 1)
        picked = candidates

    chosen = picked[0]
    if chosen["tunnel"] != "connected":
        print(
            f'注意：{chosen["name"]} 已配对但开发通道是断开的，'
            "装不上就解锁手机、重插线，或看 make device-list",
            file=sys.stderr,
        )
    print(chosen["udid"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
