#!/usr/bin/env python3
"""Статус устройства в облаке TP-Link (неофициальный API, как у приложений Kasa/Tapo).

Вызов: pinghome-tplink.py <deviceId>; логин и пароль — в TPLINK_USER и TPLINK_PASSWORD.
Код выхода: 0 — в сети, 1 — не в сети, 2 — ошибка (облако недоступно, вход не удался, устройство не найдено).
Токен, идентификатор клиента и список устройств (на CACHE_AGE секунд) хранятся в STATE_DIR.
Запускать под flock: дома проверяются параллельно, а запрос к облаку нужен один на всех.
"""
import json
import os
import sys
import time
import urllib.request
import uuid

URL = os.environ.get("TPLINK_URL") or "https://wap.tplinkcloud.com"
STATE = os.environ.get("STATE_DIR") or "/var/lib/pinghome"
CACHE_AGE = 30


def call(url, payload):
    req = urllib.request.Request(url, json.dumps(payload).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


def read(name):
    try:
        with open(os.path.join(STATE, name)) as f:
            return f.read().strip()
    except OSError:
        return ""


def write(name, text):
    path = os.path.join(STATE, name)
    fd = os.open(path + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


def login():
    # Постоянный terminalUUID, чтобы TP-Link не считал каждый вход новым устройством.
    terminal = read("tplink-uuid")
    if not terminal:
        terminal = str(uuid.uuid4())
        write("tplink-uuid", terminal)
    r = call(URL, {"method": "login", "params": {
        "appType": "Kasa_Android", "cloudUserName": os.environ["TPLINK_USER"],
        "cloudPassword": os.environ["TPLINK_PASSWORD"], "terminalUUID": terminal}})
    if r.get("error_code") != 0:
        raise RuntimeError(f"вход не удался: {r.get('error_code')} {r.get('msg')}")
    write("tplink-token", r["result"]["token"])
    return r["result"]["token"]


def devices():
    try:
        if time.time() - os.path.getmtime(os.path.join(STATE, "tplink-devices.json")) < CACHE_AGE:
            return json.loads(read("tplink-devices.json"))
    except (OSError, ValueError):
        pass
    token, r = read("tplink-token"), {}
    for _ in range(2):
        token = token or login()
        r = call(f"{URL}?token={token}", {"method": "getDeviceList"})
        if r.get("error_code") == 0:
            status = {d["deviceId"]: d.get("status") for d in r["result"].get("deviceList", [])}
            write("tplink-devices.json", json.dumps(status))
            return status
        token = ""
    raise RuntimeError(f"список устройств: {r.get('error_code')} {r.get('msg')}")


def main():
    try:
        status = devices().get(sys.argv[1])
    except Exception as e:
        print(f"облако TP-Link: {e}", file=sys.stderr)
        return 2
    if status is None:
        print("облако TP-Link: устройство не найдено", file=sys.stderr)
        return 2
    return 0 if status == 1 else 1


if __name__ == "__main__":
    sys.exit(main())
