#!/usr/bin/env python3

import json
import os
import pathlib
import sys


def bool_env(name, default):
    value = os.environ.get(name)
    if value is None:
        return default
    return value.lower() in {"1", "true", "yes"}


def load_state(path):
    if not path.exists():
        return {"consistent": False, "apply_count": 0}
    return json.loads(path.read_text(encoding="utf-8"))


def save_state(path, state):
    temporary = path.with_name(f"{path.name}.tmp.{os.getpid()}")
    temporary.write_text(json.dumps(state, separators=(",", ":")), encoding="utf-8")
    os.replace(temporary, path)


def response(state):
    readable = bool_env("FAKE_NETWORK_ADAPTER_READABLE", True)
    actionable = bool_env("FAKE_NETWORK_ADAPTER_ACTIONABLE", True)
    consistent = bool(state.get("consistent", False))
    return {
        "schema": "mihomo-wifi-network-adapter/v1",
        "readable": readable,
        "actionable": actionable,
        "consistent": consistent,
        "state": {
            "kind": "synthetic",
            "generation": int(state.get("apply_count", 0)),
        },
        "summary": "Synthetic adapter state for repository tests.",
    }


def main():
    state_name = os.environ.get("FAKE_NETWORK_ADAPTER_STATE")
    if not state_name:
        return 64
    path = pathlib.Path(state_name)
    state = load_state(path)
    arguments = sys.argv[1:]
    if arguments == ["status"]:
        print(json.dumps(response(state), separators=(",", ":")))
        return 0
    if arguments == ["apply", "--live"]:
        if bool_env("FAKE_NETWORK_ADAPTER_FAIL_APPLY", False):
            return 70
        if not bool_env("FAKE_NETWORK_ADAPTER_READABLE", True):
            return 71
        if not bool_env("FAKE_NETWORK_ADAPTER_ACTIONABLE", True):
            return 72
        state["consistent"] = True
        state["apply_count"] = int(state.get("apply_count", 0)) + 1
        save_state(path, state)
        print(json.dumps(response(state), separators=(",", ":")))
        return 0
    return 64


if __name__ == "__main__":
    raise SystemExit(main())
