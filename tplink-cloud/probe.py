#!/usr/bin/env python3
"""Проба неофициального облачного API TP-Link: видит ли облако роутер и его статус (в сети / нет).

Только чтение: вход под TP-Link ID и запрос списка устройств. Пароль спрашивается при запуске
и никуда не сохраняется. Запуск: python3 probe.py [--insecure]
"""
import getpass
import json
import ssl
import sys
import urllib.request
import uuid

HOSTS = ["https://wap.tplinkcloud.com", "https://n-wap.tplinkcloud.com", "https://eu-wap.tplinkcloud.com"]
APP_TYPES = ["Kasa_Android", "TP-Link_Tapo_Android", "TP-Link_Tether_Android"]

ctx = ssl.create_default_context()
if "--insecure" in sys.argv:
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE


def call(url, payload):
    req = urllib.request.Request(url, json.dumps(payload).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=15, context=ctx) as r:
        return json.load(r)


def main():
    user = input("TP-Link ID (email): ").strip()
    password = getpass.getpass("Пароль TP-Link ID (не отображается): ")
    terminal = str(uuid.uuid4())
    found = False

    for host in HOSTS:
        for app in APP_TYPES:
            print(f"\n=== {host}  appType={app}")
            try:
                resp = call(host, {"method": "login", "params": {
                    "appType": app, "cloudUserName": user, "cloudPassword": password, "terminalUUID": terminal}})
            except ssl.SSLError as e:
                print(f"  ошибка TLS: {e}\n  можно повторить с --insecure")
                continue
            except Exception as e:
                print(f"  ошибка запроса: {e}")
                continue
            if resp.get("error_code") != 0:
                print(f"  вход не удался: error_code={resp.get('error_code')} msg={resp.get('msg')}")
                continue
            token = resp["result"]["token"]
            print("  вход выполнен")
            try:
                devs = call(f"{host}?token={token}", {"method": "getDeviceList"})
            except Exception as e:
                print(f"  ошибка getDeviceList: {e}")
                continue
            if devs.get("error_code") != 0:
                print(f"  getDeviceList: error_code={devs.get('error_code')} msg={devs.get('msg')}")
                continue
            items = devs.get("result", {}).get("deviceList", [])
            print(f"  устройств: {len(items)}")
            for d in items:
                found = True
                print("  - " + ", ".join(f"{k}={d.get(k)}" for k in (
                    "alias", "deviceName", "deviceModel", "deviceType", "status", "role", "deviceId")))

    print("\nИтог:", "устройства найдены — пришлите вывод (поле status: 1 = в сети, 0 = нет)" if found
          else "устройств не найдено ни в одном варианте")


if __name__ == "__main__":
    main()
