#!/usr/bin/env python3
"""Exercise the signed stdio helper from outside the sandbox against a disposable career."""

import json
import pathlib
import select
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
PRODUCT = "An Orbit of My Own"
IDENTIFIER = "com.pandemicsyn.WireQA.An-Orbit-of-My-Own"
SOCKET = pathlib.Path.home() / "Library/Containers" / IDENTIFIER / "Data/.orbit-wire"


def exercise(binary):
    pack = json.loads((ROOT / "Examples/CeresInspection.json").read_text())
    booking = dict(requestId="commission-042", scope="system", withinGameYears=100,
                   count=1, lastingOutcomes="approved-only")
    with subprocess.Popen([binary, "--orbit-mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as client:
        def request(method, params):
            request.counter += 1
            body = dict(jsonrpc="2.0", id=request.counter, method=method, params=params)
            client.stdin.write(json.dumps(body).encode() + b"\n")
            client.stdin.flush()
            if not select.select([client.stdout], [], [], 30)[0]:
                client.kill()
                raise TimeoutError(method)
            reply = json.loads(client.stdout.readline())
            assert reply["id"] == request.counter, reply
            return reply["result"]

        request.counter = 0

        def call(name, **arguments):
            result = request("tools/call", dict(name=name, arguments=arguments))
            assert not result.get("isError"), result
            assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
            return result["structuredContent"]

        try:
            assert request("initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                              clientInfo=dict(name="OrbitQA", version="1")))["serverInfo"]["name"] == "orbit"
            client.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
            assert len(request("tools/list", {})["tools"]) == 5
            before = call("get_universe")
            assert before["wireOpen"] and before["access"] == "World Builder"
            assert call("validate_content", pack=pack)["status"] == "valid"
            preview = call("simulate_scenario", pack=pack)["stories"][0]
            assert preview["viable"] and preview["qualifiedRoute"] != preview["alternateRoute"]
            receipt = call("commission_surprise", **booking)
            assert set(receipt) == {"id", "withinGameYears", "acceptedAt", "status"}
            assert receipt["status"] == "queued" and receipt == call("commission_surprise", **booking)
            assert before == call("get_universe")
            assert preview == call("simulate_scenario", pack=pack)["stories"][0]
            # This final proposal signals to the native test that the client is done.
            assert call("install_content_pack", pack=pack)["status"] == "awaiting_captain_review"
        finally:
            client.stdin.close()
            if client.wait(timeout=5):
                raise RuntimeError("MCP helper did not exit normally")
        assert not client.stdout.read(), "Unexpected output after final reply"


def main():
    with tempfile.TemporaryDirectory(prefix="OrbitWire-") as directory:
        derived = pathlib.Path(directory)
        binary = derived / f"Build/Products/Debug/{PRODUCT}.app/Contents/MacOS/{PRODUCT}"
        initial = SOCKET.stat().st_ino if SOCKET.exists() else None
        build = [
            "xcodebuild", "-quiet", "-project", "SpaceTrader.xcodeproj", "-scheme", "SpaceTrader",
            "-configuration", "Debug", "-destination", "platform=macOS", "-derivedDataPath", directory,
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG SILENT_PREVIEW ORBIT_WIRE_CHECK",
            "PRODUCT_BUNDLE_IDENTIFIER=com.pandemicsyn.WireQA.$(PRODUCT_NAME:rfc1034identifier)",
            "-only-testing:SpaceTraderTests/AgentLinkTests/externalClient()", "test",
        ]
        with subprocess.Popen(build, cwd=ROOT) as host:
            deadline = time.monotonic() + 360
            while host.poll() is None and time.monotonic() < deadline:
                if binary.exists() and SOCKET.exists() and SOCKET.stat().st_ino != initial:
                    exercise(binary)
                    break
                time.sleep(0.2)
            else:
                host.terminate()
                raise RuntimeError("The isolated test did not open its Wire connection")
            if host.wait(timeout=75):
                raise RuntimeError("The game did not restore and publish the accepted commission")
        print("All five tools passed. One surprise survived disconnection, restore and a century of game time.")


if __name__ == "__main__":
    main()
