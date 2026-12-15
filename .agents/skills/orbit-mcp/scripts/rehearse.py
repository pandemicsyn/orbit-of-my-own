#!/usr/bin/env python3
"""Validate a local Wire pack and optionally rehearse it through the game's stdio MCP helper."""

import argparse
import json
from pathlib import Path
import select
import subprocess
import sys

MAX_PACK_BYTES = 1_048_576


def run(client, draft, args):
    sequence = 0

    def send(**message):
        encoded = json.dumps(dict(jsonrpc="2.0", **message), ensure_ascii=False, allow_nan=False,
                             separators=(",", ":")).encode("utf-8")
        client.stdin.write(encoded + b"\n")
        client.stdin.flush()

    def request(method, **params):
        nonlocal sequence
        sequence += 1
        send(id=sequence, method=method, params=params)
        if not select.select([client.stdout], [], [], 60)[0]:
            raise TimeoutError("Orbit did not answer " + method)
        line = client.stdout.readline(2_000_000)
        if not line:
            raise RuntimeError("The Orbit helper closed the connection.")
        reply = json.loads(line)
        if reply.get("id") != sequence or "result" not in reply:
            raise RuntimeError(reply.get("error", {}).get("message", "Unexpected MCP reply"))
        return reply["result"]

    def read(name, **options):
        if name not in ("validate_content", "simulate_scenario"):
            raise ValueError("Only validation and rehearsal are supported.")
        if name not in tools:
            raise RuntimeError("This game does not offer " + name)
        result = request("tools/call", name=name, arguments=dict(pack=draft, **options))
        if result.get("isError") or "structuredContent" not in result:
            raise RuntimeError(next((part["text"] for part in result.get("content", []) if "text" in part),
                                    "Orbit could not check this pack."))
        return result["structuredContent"]

    init = request("initialize", protocolVersion="2025-11-25", capabilities={},
                   clientInfo=dict(name="orbit-skill-rehearsal", version="1"))
    if init["serverInfo"]["name"] != "orbit":
        raise RuntimeError("Expected the Orbit MCP helper.")
    send(method="notifications/initialized")
    tools = {tool["name"]: tool for tool in request("tools/list")["tools"]}
    schema = tools["validate_content"]["inputSchema"]["properties"]["pack"]
    if set(draft).difference(schema["properties"]):
        raise ValueError("The pack uses fields outside this game's schema. Check tools/list.")
    checked = read("validate_content")
    if checked.get("status") != "valid":
        raise RuntimeError("Orbit did not confirm validation.")
    result = {"validation": checked}
    if not args.validate_only:
        options = dict(startInDays=args.start_in_days, observeDays=args.observe_days)
        if args.baseline_id:
            options["baselineId"] = args.baseline_id
        result["simulation"] = read("simulate_scenario", **options)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pack", type=Path, help="A local JSON draft, up to 1 MiB")
    parser.add_argument("--game", type=Path, required=True, help="Absolute command path from Copy MCP configuration")
    parser.add_argument("--validate-only", action="store_true", help="Keep the current baseline and skip simulation")
    parser.add_argument("--baseline-id", help="An existing simulation baseline from this game session")
    parser.add_argument("--start-in-days", type=int, default=0)
    parser.add_argument("--observe-days", type=int, default=365)
    args = parser.parse_args()
    program = args.game
    if (not program.is_absolute() or program.name != "An Orbit of My Own"
            or program.parent.parts[-2:] != ("Contents", "MacOS") or program.parents[2].suffix != ".app"):
        parser.error("Use the executable path from the game's MCP configuration.")
    if args.validate_only and args.baseline_id:
        parser.error("A baseline ID needs a simulation.")
    if not (0 <= args.start_in_days <= 3650 and 30 <= args.observe_days <= 730):
        parser.error("Start within 0–3650 days and observe 30–730 days.")
    if not args.pack.is_file() or args.pack.suffix.lower() != ".json":
        parser.error("Choose a JSON draft.")
    with args.pack.open("rb") as file:
        data = file.read(MAX_PACK_BYTES + 1)
    if len(data) > MAX_PACK_BYTES:
        parser.error("The pack exceeds 1 MiB.")
    draft = json.loads(data)
    if not isinstance(draft, dict) or "namespace" not in draft or "stories" not in draft:
        parser.error("Supply the pack object itself.")
    with subprocess.Popen([program, "--orbit-mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as client:
        try:
            result = run(client, draft, args)
        finally:
            client.stdin.close()
            try:
                client.wait(timeout=3)
            except subprocess.TimeoutExpired:
                client.kill()
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, KeyError, RecursionError) as error:
        sys.exit("Rehearsal failed. " + str(error))
