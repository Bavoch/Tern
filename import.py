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
    config = download(meta)
    try:
        nodes = config["proxies"]
        if "--mac" in sys.argv:
            rules = config.get("rules") or []
            try:
                meta.update(rules=policy(config, rules))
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
