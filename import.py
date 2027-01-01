"""Private helper embedded in Tern. The subscription address arrives on stdin."""

import sys
import json
import urllib.parse
import urllib.request

try:
    import yaml
except ImportError:
    sys.exit(2)


def read_limited(stream, limit=8 * 1024 * 1024):
    payload = stream.read(limit + 1)
    if len(payload) > limit:
        raise ValueError("Subscription exceeds input limit")
    return payload


class SecureRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urllib.parse.urlsplit(newurl).scheme != "https":
            raise ValueError()
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def same_nodes(original, active):
    # Verge refreshes usage labels separately. Credentials, ordering and real names must still match.
    if len(original) != len(active):
        return False
    for old, new in zip(original, active):
        if old == new:
            continue
        if not any(
            old["name"].startswith(k) and new["name"].startswith(k)
            for k in ("剩余流量", "距离下次", "套餐到期")
        ):
            return False
        if dict(old, name=new["name"]) != new:
            return False
    return True


def verge():
    from pathlib import Path

    base = (
        Path.home()
        / "Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
    )

    def read(path):
        with path.open("rb") as f:
            return yaml.safe_load(read_limited(f))

    profiles = read(base / "profiles.yaml")
    item = next(i for i in profiles["items"] if i["uid"] == profiles["current"])
    if urllib.parse.urlsplit(item["url"]).scheme != "https":
        raise ValueError()
    original = read(base / "profiles" / Path(item["file"]).name)
    active = read(base / "clash-verge.yaml")
    rules = original.get("rules") or []
    if not same_nodes(original["proxies"], active["proxies"]) or (
        rules and active["rules"][-len(rules) :] != rules
    ):
        sys.exit(6)
    prefix = active.get("rules", [])[: len(active.get("rules", [])) - len(rules)]
    active["rules"] = rules
    return active, dict(
        usage=traffic(item.get("extra") or {}),
        sampled=item.get("updated"),
        name=item.get("name") or "Clash Verge",
        address=item["url"],
        prefix=prefix,
    )


# Keep only standalone encrypted resolvers selected in the local Verge config.
# Never import DNS listeners, dialers, paths or URL parameters from a subscription.
NODE_RESOLVERS = {
    "https://223.5.5.5/dns-query",
    "https://dns.alidns.com/dns-query",
    "https://doh.pub/dns-query",
    "tls://223.5.5.5",
    "tls://dns.alidns.com",
    "tls://dot.pub",
    "https://1.1.1.1/dns-query",
    "https://cloudflare-dns.com/dns-query",
    "https://dns.google/dns-query",
    "tls://dns.google",
}


def connection_profile(config):
    dns = config.get("dns")
    servers = []
    if isinstance(dns, dict) and dns.get("enable") is True:
        servers = dns.get("proxy-server-nameserver")
    if not isinstance(servers, list):
        servers = []
    # Strip the legacy verification override. Mihomo must verify resolver certificates.
    endpoints = []
    for server in servers:
        if not isinstance(server, str):
            continue
        endpoint, _, flags = server.partition("#")
        if flags in ("", "skip-cert-verify=true") and endpoint in NODE_RESOLVERS:
            endpoints.append(endpoint)

    def flag(key):
        value = config.get(key)
        return value if isinstance(value, bool) else None

    return {
        "ipv6": flag("ipv6") is not False,
        "concurrent": flag("tcp-concurrent"),
        "unified": flag("unified-delay"),
        "resolvers": list(dict.fromkeys(endpoints)),
    }


def policy(config, rules):
    if not isinstance(rules, list) or not all(isinstance(rule, str) for rule in rules):
        raise ValueError()
    groups = {g["name"] for g in config.get("proxy-groups") or []}
    providers = config.get("rule-providers") or {}
    result = []
    for rule in rules:
        pieces = [x.strip() for x in rule.split(",")]
        target = -2 if pieces[-1] == "no-resolve" else -1
        if pieces[target] in groups:
            pieces[target] = "Route"
        elif pieces[target] not in ("DIRECT", "REJECT", "REJECT-DROP"):
            raise ValueError()
        if pieces[0] == "RULE-SET":
            provider = providers[pieces[1]]
            url = urllib.parse.urlsplit(provider["url"])
            path = url.path.split("/geo/")[-1]
            if url.scheme != "https" or path not in (
                "geosite/cn.mrs",
                "geosite/private.mrs",
                "geosite/geolocation-!cn.mrs",
                "geoip/cn.mrs",
            ):
                raise ValueError()
            pieces[1] = path[:-4].replace("/", "-")
        elif pieces[0] not in (
            "DOMAIN",
            "DOMAIN-KEYWORD",
            "DOMAIN-SUFFIX",
            "IP-CIDR",
            "IP-CIDR6",
            "MATCH",
            "AND",
            "DST-PORT",
            "NETWORK",
            "PROCESS-NAME",
        ):
            raise ValueError()
        result.append(",".join(pieces))
    return result


def traffic(data):
    result = {}
    for key in ("upload", "download", "total", "reset"):
        value = str(data.get(key, "")).strip()
        if (
            value.isascii()
            and value.isdigit()
            and len(value) <= 19
            and int(value) < 2**63
        ):
            result[key] = int(value)
    return result


def main():
    meta = {}
    if "--verge" in sys.argv:
        try:
            config, meta = verge()
        except Exception:
            sys.exit(5)
    else:
        config = download(meta)
    try:
        nodes = config["proxies"]
        if "--mac" in sys.argv:
            rules = config.get("rules") or []
            prefix = meta.pop("prefix", [])
            if "--verge" in sys.argv:
                meta["network"] = connection_profile(config)
            try:
                meta.update(rules=policy(config, rules), prefix=policy(config, prefix))
            except (ValueError, KeyError, IndexError, TypeError):
                meta.update(unsupported=True)
        emit(nodes, meta)
    except Exception:
        sys.exit(4)


def download(meta):
    try:
        url = sys.stdin.buffer.read().decode("utf-8").strip()
        if urllib.parse.urlsplit(url).scheme != "https":
            raise ValueError()
        req = urllib.request.Request(url, headers={"User-Agent": "clash.meta/1.19.35"})
        with urllib.request.build_opener(SecureRedirect()).open(
            req, timeout=20
        ) as response:
            if "--mac" in sys.argv:
                fields = {}
                for part in response.headers.get("Subscription-Userinfo", "").split(
                    ";"
                ):
                    key, _, value = part.partition("=")
                    fields[key.strip().lower()] = value
                meta["usage"] = traffic(fields)
            try:
                payload = read_limited(response)
            except ValueError:
                sys.exit(4)
    except Exception:
        sys.exit(3)
    try:
        return yaml.safe_load(payload)
    except Exception:
        sys.exit(4)


def emit(nodes, meta):
    try:
        if not isinstance(nodes, list) or not nodes or len(nodes) > 10000:
            raise ValueError()
        nodes = [
            n
            for n in nodes
            if isinstance(n, dict)
            and all(
                isinstance(n.get(k), str) and n[k].strip()
                for k in ("name", "server", "type")
            )
        ]
        if not nodes:
            raise ValueError()
        total = 0
        for part in json.JSONEncoder(allow_nan=False).iterencode(
            dict(meta, nodes=nodes) if "--mac" in sys.argv else nodes
        ):
            total += len(part)
            if total > 32 * 1024 * 1024:
                raise ValueError()
            sys.stdout.write(part)
    except Exception:
        sys.exit(4)


if __name__ == "__main__":
    main()
