#!/usr/bin/env python3
"""Генератор config.json и config-test.json для sing-box из routes.json и секретов."""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
DEFAULT_ROUTES = HERE.parent / "config" / "routes.json"
DEFAULT_PROXIES = Path("~/.secrets/common/sing-box-proxies.json").expanduser()
DEFAULT_OUT_DIR = Path("~/.sing-box").expanduser()
RULE_KEYS = (
    "domain",
    "domain_suffix",
    "domain_keyword",
    "domain_regex",
    "ip_cidr",
    "rule_set",
    "process_name",
    "process_path",
    "process_path_regex",
    "port",
    "network",
)


def parse_socks_url_file(path: Path) -> tuple[str, int, str | None, str | None]:
    """Читает строку вида user:pass@host:port без вывода секрета наружу."""
    if not path.exists():
        raise FileNotFoundError(f"Не найден файл прокси: {path}")
    raw = ""
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            raw = line
            break
    if not raw:
        raise ValueError(f"Пустой файл прокси: {path}")
    if "://" in raw:
        raw = raw.split("://", 1)[1]
    if "@" in raw:
        userinfo, hostport = raw.rsplit("@", 1)
        if ":" in userinfo:
            user, passwd = userinfo.split(":", 1)
        else:
            user, passwd = userinfo, ""
    else:
        user, passwd, hostport = None, None, raw
    host, port_s = hostport.rsplit(":", 1)
    return host.strip(), int(port_s.strip()), user, passwd


def ensure_proxies_file(proxies_path: Path) -> dict[str, Any]:
    """Читает ~/.secrets/common/sing-box-proxies.json или создаёт минимальный шаблон."""
    if not proxies_path.exists():
        proxies_path.parent.mkdir(parents=True, exist_ok=True)
        starter = {
            "isp-main": {
                "enabled": True,
                "type": "socks-from-url-file",
                "path": "~/.secrets/common/socks-proxy-url.txt",
                "detour": None,
            }
        }
        proxies_path.write_text(
            json.dumps(starter, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        os.chmod(proxies_path, 0o600)
        print(f"[ок] создан конфиг прокси: {proxies_path} (права 600)")
        return starter
    cfg = json.loads(proxies_path.read_text(encoding="utf-8"))
    # Сначала настроили VPN, а SOCKS5 добавили позже: подхватываем его без правки файла.
    socks_file = proxies_path.parent / "socks-proxy-url.txt"
    if "isp-main" not in cfg and socks_file.exists():
        cfg["isp-main"] = {"type": "socks-from-url-file", "path": str(socks_file)}
    return cfg


def build_outbounds(
    proxies_cfg: dict[str, Any],
) -> tuple[list[dict[str, Any]], set[str], list[str], list[str]]:
    """Собирает outbounds, активные теги и серверы для исключения из TUN."""
    outbounds: list[dict[str, Any]] = []
    active_tags: set[str] = {"direct"}
    server_ips: list[str] = []
    server_domains: list[str] = []

    for tag, spec in proxies_cfg.items():
        if not isinstance(spec, dict) or not spec.get("enabled", True):
            continue
        ptype = spec.get("type")
        if ptype == "socks-from-url-file":
            url_file = Path(str(spec["path"])).expanduser()
            host, port, user, passwd = parse_socks_url_file(url_file)
            ob: dict[str, Any] = {
                "type": "socks",
                "tag": tag,
                "server": host,
                "server_port": port,
            }
            if user is not None:
                ob["username"] = user
                ob["password"] = passwd or ""
        else:
            ob = {k: v for k, v in spec.items() if k != "enabled" and v is not None}
            ob["tag"] = tag
            host = str(ob.get("server", ""))

        if spec.get("detour"):
            ob["detour"] = spec["detour"]
        else:
            ob.pop("detour", None)

        if host:
            try:
                ip_obj = ipaddress.ip_address(host)
                cidr = f"{ip_obj}/32" if ip_obj.version == 4 else f"{ip_obj}/128"
                if cidr not in server_ips:
                    server_ips.append(cidr)
            except ValueError:
                if host not in server_domains:
                    server_domains.append(host)

        outbounds.append(ob)
        active_tags.add(tag)

    outbounds.append({"type": "direct", "tag": "direct"})
    return outbounds, active_tags, server_ips, server_domains


def fetch_rule_sets(rule_sets: dict[str, str], rules_dir: Path) -> None:
    """Скачивает .srs базы маршрутизации в ~/.sing-box/rules/."""
    rules_dir.mkdir(parents=True, exist_ok=True)
    for tag, url in rule_sets.items():
        dst = rules_dir / f"{tag}.srs"
        tmp = rules_dir / f"{tag}.srs.tmp"
        print(f"[загрузка] {tag} <- {url}")
        req = urllib.request.Request(url, headers={"User-Agent": "sing-box-setup/1.0"})
        with urllib.request.urlopen(req, timeout=25) as resp:
            data = resp.read()
        if not data:
            raise RuntimeError(f"Пустой ответ при загрузке {url}")
        tmp.write_bytes(data)
        tmp.replace(dst)
        print(f"  [ок] {dst} ({len(data)} байт)")


def build_config(
    routes_cfg: dict[str, Any],
    proxies_cfg: dict[str, Any],
    out_dir: Path,
    mode: str,
) -> dict[str, Any]:
    """Формирует итоговый словарь конфигурации sing-box 1.14.x."""
    outbounds, active_tags, server_ips, server_domains = build_outbounds(proxies_cfg)

    default_ob = routes_cfg.get("default_outbound", "isp-main")
    if default_ob not in active_tags:
        raise ValueError(
            f"default_outbound '{default_ob}' не найден среди активных выходов: {sorted(active_tags)}"
        )

    rules_dir = out_dir / "rules"
    available_rule_sets = routes_cfg.get("rule_sets", {})
    used_rule_sets: set[str] = set()

    dns_cfg = routes_cfg.get("dns", {})
    direct_dns_ip = dns_cfg.get("direct_server", "77.88.8.8")
    proxy_dns_ip = dns_cfg.get("proxy_server", "1.1.1.1")
    proxy_dns_detour = "isp-main" if "isp-main" in active_tags else default_ob

    dns_servers: list[dict[str, Any]] = [
        {"tag": "dns-direct", "type": "udp", "server": direct_dns_ip},
    ]
    if proxy_dns_detour == "direct":
        dns_servers.append({"tag": "dns-proxy", "type": "https", "server": proxy_dns_ip})
    else:
        dns_servers.append(
            {
                "tag": "dns-proxy",
                "type": "https",
                "server": proxy_dns_ip,
                "detour": proxy_dns_detour,
            }
        )

    dns_rules: list[dict[str, Any]] = []
    direct_domains: list[str] = []
    direct_domain_suffixes: list[str] = []
    for item in routes_cfg.get("rules", []):
        if item.get("enabled", True) and item.get("outbound") == "direct":
            direct_domains.extend(item.get("domain", []))
            direct_domain_suffixes.extend(item.get("domain_suffix", []))
    if server_domains:
        direct_domains.extend(server_domains)

    dns_ru_sets = [t for t in ("geosite-category-ru", "geosite-yandex") if t in available_rule_sets]
    if routes_cfg.get("auto_ru_direct", True) and dns_ru_sets:
        dns_rules.append({"rule_set": dns_ru_sets, "server": "dns-direct"})
        used_rule_sets.update(dns_ru_sets)
    if direct_domains or direct_domain_suffixes:
        dr: dict[str, Any] = {"server": "dns-direct"}
        if direct_domains:
            dr["domain"] = sorted(set(direct_domains))
        if direct_domain_suffixes:
            dr["domain_suffix"] = sorted(set(direct_domain_suffixes))
        dns_rules.append(dr)

    dns_final = "dns-direct" if default_ob == "direct" else "dns-proxy"

    tun_cfg = routes_cfg.get("tun", {})
    exclude_cidr = list(tun_cfg.get("exclude_cidr", []))
    for cidr in server_ips:
        if cidr not in exclude_cidr:
            exclude_cidr.append(cidr)

    inbounds: list[dict[str, Any]] = []
    if mode == "tun":
        tun_inbound: dict[str, Any] = {
            "type": "tun",
            "tag": "tun-in",
            "address": tun_cfg.get("address", ["172.19.0.1/30"]),
            "stack": tun_cfg.get("stack", "gvisor"),
            "auto_route": bool(tun_cfg.get("auto_route", True)),
            "strict_route": bool(tun_cfg.get("strict_route", False)),
            "route_exclude_address": exclude_cidr,
        }
        iface_name = str(tun_cfg.get("interface_name", "utun99")).strip()
        if iface_name:
            tun_inbound["interface_name"] = iface_name
        inbounds.append(tun_inbound)
    inbounds.append(
        {
            "type": "mixed",
            "tag": "mixed-in",
            "listen": routes_cfg.get("mixed_listen", "127.0.0.1"),
            "listen_port": int(routes_cfg.get("mixed_port", 1088)),
        }
    )

    route_rules: list[dict[str, Any]] = [
        {"action": "sniff"},
        {"protocol": "dns", "action": "hijack-dns"},
    ]
    if routes_cfg.get("block_quic", False):
        route_rules.append({"protocol": "quic", "action": "reject"})
    route_rules.extend(
        [
            {"ip_is_private": True, "outbound": "direct"},
            {"ip_cidr": ["100.64.0.0/10"], "outbound": "direct"},
        ]
    )
    if server_ips:
        route_rules.append({"ip_cidr": server_ips, "outbound": "direct"})
    if server_domains:
        route_rules.append({"domain": server_domains, "outbound": "direct"})

    for item in routes_cfg.get("rules", []):
        if not item.get("enabled", True):
            continue
        target_ob = item.get("outbound")
        if target_ob not in active_tags:
            print(
                f"[пропуск] правило ({item.get('comment', target_ob)}): выход '{target_ob}' выключен или не задан"
            )
            continue
        r: dict[str, Any] = {}
        for k in RULE_KEYS:
            val = item.get(k)
            if val:
                r[k] = val
                if k == "rule_set":
                    used_rule_sets.update(val)
        if r:
            r["outbound"] = target_ob
            route_rules.append(r)

    if routes_cfg.get("auto_ru_direct", True):
        ru_sets = [
            t for t in ("geosite-category-ru", "geosite-yandex", "geoip-ru") if t in available_rule_sets
        ]
        if ru_sets:
            route_rules.append({"rule_set": ru_sets, "outbound": "direct"})
            used_rule_sets.update(ru_sets)

    rule_set_defs: list[dict[str, Any]] = []
    for tag in sorted(used_rule_sets):
        srs_path = rules_dir / f"{tag}.srs"
        if not srs_path.exists():
            raise FileNotFoundError(
                f"Не найдена локальная база {srs_path}. Запусти с флагом --fetch-rules."
            )
        rule_set_defs.append(
            {
                "tag": tag,
                "type": "local",
                "format": "binary",
                "path": str(srs_path),
            }
        )

    route_block: dict[str, Any] = {
        "default_domain_resolver": "dns-direct",
        "auto_detect_interface": True,
        "rules": route_rules,
        "rule_set": rule_set_defs,
        "final": default_ob,
    }
    if mode == "tun":
        route_block["find_process"] = True

    return {
        "log": {
            "level": "info",
            "timestamp": True,
        },
        "dns": {
            "servers": dns_servers,
            "rules": dns_rules,
            "final": dns_final,
        },
        "inbounds": inbounds,
        "outbounds": outbounds,
        "route": route_block,
    }


def find_sing_box_bin() -> str:
    for cand in ("/opt/homebrew/bin/sing-box", "/usr/local/bin/sing-box", shutil.which("sing-box") or ""):
        if cand and Path(cand).exists():
            return cand
    raise FileNotFoundError("Бинарь sing-box не найден. Установи: brew install sing-box")


def verify_with_sing_box(cfg: dict[str, Any]) -> None:
    """Проверяет конфиг через `sing-box check` во временном файле без утечки секретов."""
    sb = find_sing_box_bin()
    fd, tmp_name = tempfile.mkstemp(prefix="singbox-check-", suffix=".json")
    os.close(fd)
    tmp_path = Path(tmp_name)
    try:
        os.chmod(tmp_path, 0o600)
        tmp_path.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        proc = subprocess.run([sb, "check", "-c", str(tmp_path)], capture_output=True, text=True)
        out = (proc.stdout + "\n" + proc.stderr).strip()
        if proc.returncode != 0:
            raise RuntimeError(f"sing-box check завершился с кодом {proc.returncode}:\n{out}")
        if out:
            print(f"[предупреждение sing-box check]\n{out}")
        else:
            print("[ок] sing-box check пройден без ошибок и предупреждений")
    finally:
        tmp_path.unlink(missing_ok=True)


def main() -> int:
    ap = argparse.ArgumentParser(description="Сборка конфига sing-box из routes.json")
    ap.add_argument("--routes", type=Path, default=DEFAULT_ROUTES)
    ap.add_argument("--proxies", type=Path, default=DEFAULT_PROXIES)
    ap.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    ap.add_argument("--mode", choices=("tun", "test"), default="tun")
    ap.add_argument("--fetch-rules", action="store_true", help="Обновить все .srs базы (недостающие скачиваются сами)")
    ap.add_argument("--no-check", action="store_true", help="Не запускать sing-box check")
    args = ap.parse_args()

    routes_cfg = json.loads(args.routes.read_text(encoding="utf-8"))
    proxies_cfg = ensure_proxies_file(args.proxies)
    args.out_dir.mkdir(parents=True, exist_ok=True)

    rules_dir = args.out_dir / "rules"
    rule_sets = routes_cfg.get("rule_sets", {})
    if not args.fetch_rules:
        rule_sets = {t: u for t, u in rule_sets.items() if not (rules_dir / f"{t}.srs").exists()}
    if rule_sets:
        fetch_rule_sets(rule_sets, rules_dir)

    cfg = build_config(routes_cfg, proxies_cfg, args.out_dir, args.mode)
    if not args.no_check:
        verify_with_sing_box(cfg)

    out_name = "config.json" if args.mode == "tun" else "config-test.json"
    out_path = args.out_dir / out_name
    out_path.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.chmod(out_path, 0o600)
    print(f"[ок] записан {out_path} (mode={args.mode}, rules={len(cfg['route']['rules'])})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
