#!/usr/bin/env python3

import json
import os
import re
import socketserver
import sys
from http.server import BaseHTTPRequestHandler
from urllib.parse import unquote, urlparse


SOCKET_PATH = sys.argv[1]
FAIL_DELAY_PROBES = os.environ.get("FAKE_MIHOMO_FAIL_DELAY_PROBES") == "1"
UNREACHABLE_PATTERN = re.compile(os.environ.get("FAKE_MIHOMO_UNREACHABLE_PATTERN", r"a^"))
DEFAULT_DELAYS = {
    "PRIMARY_NODE": 40,
    "WIFI-A::A_US_1": 35,
    "WIFI-A::A_US_2": 40,
    "WIFI-A::A_SG_1": 25,
    "WIFI-A::A_EU_1": 45,
    "WIFI-B::B_US_1": 20,
    "WIFI-B::B_SG_1": 30,
    "WIFI-B::B_JP_1": 50,
}
DELAYS = {**DEFAULT_DELAYS, **json.loads(os.environ.get("FAKE_MIHOMO_DELAYS_JSON", "{}"))}


def selector(members):
    return {"type": "Selector", "all": members, "now": members[0]}


def original_state():
    return {
        "PRIMARY_NODE": {"type": "Socks5"},
        "PRIMARY_SELECTOR_GROUP": selector(["PRIMARY_NODE"]),
    }


def runtime_state():
    state = {name: {"type": "Socks5"} for name in DEFAULT_DELAYS}
    state.update(
        {
            "__WIFI_SWITCH_PRIMARY__": selector(["PRIMARY_NODE"]),
            "__WIFI_SWITCH_A_US__": selector(["WIFI-A::A_US_1", "WIFI-A::A_US_2"]),
            "__WIFI_SWITCH_A_SG__": selector(["WIFI-A::A_SG_1"]),
            "__WIFI_SWITCH_A_OTHER__": selector(["WIFI-A::A_EU_1"]),
            "__WIFI_SWITCH_B_US__": selector(["WIFI-B::B_US_1"]),
            "__WIFI_SWITCH_B_SG__": selector(["WIFI-B::B_SG_1"]),
            "__WIFI_SWITCH_B_OTHER__": selector(["WIFI-B::B_JP_1"]),
            "__WIFI_SWITCH_ACTIVE__": selector(
                [
                    "__WIFI_SWITCH_PRIMARY__",
                    "__WIFI_SWITCH_A_US__",
                    "__WIFI_SWITCH_A_SG__",
                    "__WIFI_SWITCH_A_OTHER__",
                    "__WIFI_SWITCH_B_US__",
                    "__WIFI_SWITCH_B_SG__",
                    "__WIFI_SWITCH_B_OTHER__",
                ]
            ),
        }
    )
    return state


STATE = {"proxies": original_state()}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, _format, *_args):
        return

    def send_json(self, status, payload):
        body = b"" if status == 204 else json.dumps(payload, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/version":
            self.send_json(200, {"version": "fixture"})
            return
        if parsed.path == "/proxies":
            self.send_json(200, {"proxies": STATE["proxies"]})
            return
        if parsed.path == "/connections":
            active = STATE["proxies"].get("__WIFI_SWITCH_ACTIVE__", {}).get("now")
            selected = STATE["proxies"].get(active, {}).get("now") if active else None
            chains = [selected, active] if selected and active else []
            self.send_json(200, {"connections": [{"id": "synthetic-connection", "chains": chains}]})
            return
        if parsed.path.startswith("/proxies/") and parsed.path.endswith("/delay"):
            encoded_name = parsed.path[len("/proxies/") : -len("/delay")].rstrip("/")
            name = unquote(encoded_name)
            if FAIL_DELAY_PROBES or UNREACHABLE_PATTERN.search(name):
                self.send_json(504, {"error": "synthetic delay timeout"})
            elif name in STATE["proxies"] and name in DELAYS:
                self.send_json(200, {"delay": DELAYS[name]})
            else:
                self.send_json(404, {"error": "proxy not found"})
            return
        self.send_json(404, {"error": "not found"})

    def do_PUT(self):
        parsed = urlparse(self.path)
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length) or b"{}")
        if parsed.path == "/configs":
            if str(body.get("path", "")).endswith("runtime-config.yaml"):
                STATE["proxies"] = runtime_state()
            else:
                STATE["proxies"] = original_state()
            self.send_json(204, {})
            return
        if parsed.path.startswith("/proxies/"):
            group = unquote(parsed.path[len("/proxies/") :])
            node = body.get("name")
            proxy = STATE["proxies"].get(group)
            if proxy and node in proxy.get("all", []):
                proxy["now"] = node
                self.send_json(204, {})
            else:
                self.send_json(400, {"error": "invalid selection"})
            return
        self.send_json(404, {"error": "not found"})


class UnixHTTPServer(socketserver.UnixStreamServer):
    allow_reuse_address = True


if os.path.exists(SOCKET_PATH):
    os.unlink(SOCKET_PATH)
server = UnixHTTPServer(SOCKET_PATH, Handler)
try:
    server.serve_forever()
finally:
    server.server_close()
    if os.path.exists(SOCKET_PATH):
        os.unlink(SOCKET_PATH)
