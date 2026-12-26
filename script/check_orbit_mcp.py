#!/usr/bin/env python3
"""Exercise the signed stdio helper from outside the sandbox against a disposable career."""

import copy
import json
import pathlib
import platform
import select
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
PRODUCT = "An Orbit of My Own"
IDENTIFIER = "com.pandemicsyn.WireQA.An-Orbit-of-My-Own"
SOCKET = pathlib.Path.home() / "Library/Containers" / IDENTIFIER / "Data/.orbit-wire"


def rehearse_skills(call, before):
    """Run the standalone skill examples through the real helper without submitting them."""
    skills = ROOT / ".agents/skills"
    foundry = json.loads((skills / "orbit-mcp/references/foundry.json").read_text())
    assert call("validate_content", pack=foundry)["status"] == "valid"
    test = call("simulate_scenario", pack=foundry, startInDays=0, observeDays=365)
    strong = test["stories"][0]
    foundry["stories"][0]["impacts"][0]["supplyMilliPerDay"] = -50
    assert call("validate_content", pack=foundry)["status"] == "valid"
    weak = call("simulate_scenario", pack=foundry, startInDays=0, observeDays=365,
                baselineId=test["baselineId"])["stories"][0]
    assert strong["viable"] and weak["viable"]
    a, b = strong["markets"][0], weak["markets"][0]
    assert a["baseline"] == b["baseline"]
    assert a["beforeRecovery"]["stock"] < b["beforeRecovery"]["stock"]
    hour = json.loads((skills / "orbit-game-master/references/blue-hour.json").read_text())
    assert call("validate_content", pack=hour)["status"] == "valid"
    report = call("simulate_scenario", pack=hour)["stories"][0]
    outcomes = {branch["ending"]: branch for branch in report["branches"]}
    assert report["viable"] and set(outcomes) == {"green", "lease", "upstairs"}
    assert any(f["canReturn"] and f["net"] > 0 for f in outcomes["green"]["flights"])
    assert all(not b["economy"]["portsWithoutRescue"] for b in outcomes.values())
    assert call("get_universe") == before


def rehearse_career_letters(call, before, request):
    """Rehearse private career conditions from catalog facts alone, never this captain's.

    Run against the licensed guest career: the first, unlicensed fixture has
    no merchant registry or personal stories to name.
    """
    skills = ROOT / ".agents/skills"
    assert "vale" in {job["id"] for job in before["commissions"]}
    assert [story["story"] for story in before["personalStories"]] == ["family", "watch", "belt"]
    private = "Private career conditions are never checked against this captain or awarded in the trial."
    hull = json.loads((skills / "orbit-game-master/references/familiar-hull.json").read_text())
    assert call("validate_content", pack=hull)["status"] == "valid"
    berth, sequel = call("simulate_scenario", pack=hull)["stories"]
    assert len(berth["branches"]) == 7
    assert {b["ending"] for b in berth["branches"] if "ending" in b} == {
        "passed-over", "quiet-season", "crew-first", "buyers-first", "split-shift", "strike-vote"}
    assert all(b["flights"] for b in berth["branches"] if b["action"] == "delivered")
    assert all(private in story["warnings"] and "orders" not in story for story in (berth, sequel))
    # Follow a real ending of a built-in personal story, as listed publicly.
    lives = {story["story"]: story for story in before["personalStories"]}
    assert {story["origin"] for story in lives.values()} == {"ownName", "offWatch", "beltRat"}
    watch = lives["watch"]
    assert "station-kept" in watch["endings"]
    visit = copy.deepcopy(hull["campaigns"][1])
    visit["when"] = {"personal": {"story": "watch", "result": "station-kept"}, "origin": watch["origin"]}
    letter = dict(copy.deepcopy(hull), namespace="qa.familiar-watch", title="A watch remembered", campaigns=[visit])
    assert call("validate_content", pack=letter)["status"] == "valid"
    report = call("simulate_scenario", pack=letter)["stories"][0]
    assert private in report["warnings"] and "orders" not in report
    assert {b["ending"] for b in report["branches"] if "ending" in b} == {"remembered", "collection-kept", "asked-after"}
    # Another origin can never receive that story, so the gate is refused.
    visit["when"]["origin"] = lives["belt"]["origin"]
    refused = request("tools/call", dict(name="validate_content", arguments=dict(pack=letter)))
    assert refused.get("isError") is True and watch["origin"] in refused["content"][0]["text"]
    assert call("get_universe") == before


def rehearse_charter(call, before, samples):
    """Find the supplier on the public Wire, then compare both bids on one baseline."""
    skills = ROOT / ".agents/skills"
    filing = json.loads((skills / "orbit-game-master/references/cold-chain.json").read_text())
    assert filing == json.loads((samples / "ColdChain.json").read_text())
    draft = filing["industryCharter"]
    fab = next(plant for plant in before["factories"] if plant["id"] == "arcadia.fab")
    assert {p["commodity"]: p["units"] for p in fab["inputs"]} == {"commodity.silicon": 2, "commodity.metals": 1}
    assert fab["output"] == "commodity.chips" and fab["currentOutputMilliPerDay"] == 100
    shops = {shop["id"]: shop for shop in before["workshops"]}
    assert shops["quiet.gauges"]["output"] == "commodity.bearings"
    assert {"needle.hall", "lantern.tools"} == {plan["id"] for plan in before["settlements"]}
    lanes = {route["id"]: route for route in before["routes"]}
    assert all(lanes[plan["constructionLane"]]["withdrawn"] for plan in before["settlements"])
    bulk = [lanes[lane] for plan in before["settlements"] for lane in plan["fullShiftLanes"]]
    assert {shipment["id"] for shipment in bulk} == {"lantern.rations", "lantern.charge", "lantern.overhaul"}
    assert all(shipment["withdrawn"] for shipment in bulk)
    assert {b["station"] for b in draft["bids"]} <= {gate["destination"] for gate in before["passengerRoutes"]}
    assert {s["b"] for s in before["starliners"] if s["a"] == "station.ceres-mining-one"} >= {"station.vesta-quiet-works"}
    source = next(port for port in before["ports"] if port["station"] == draft["supplier"])
    feed = next(price for price in source["market"] if price["commodity"] == draft["input"])
    assert feed["baseSupplyMilliPerDay"] > feed["baseDemandMilliPerDay"]
    assert call("validate_content", pack=filing)["status"] == "valid"
    snapshot = call("simulate_scenario", pack=filing)
    report = snapshot["stories"][0]
    test = report["industryCharter"]
    assert report["viable"] and test["conditionalOnFunding"] and len(test["bids"]) == 2
    for bid in test["bids"]:
        assert bid["openingDay"] > 180 and bid["operatingSeats"] > bid["baselineSeats"]
        assert all(bid[run]["net"] > 0 and bid[run]["canReturn"] for run in ("delivery", "feed", "export"))
        assert not bid["economy"]["portsWithoutRescue"]

    def ice(trial):
        first = trial["bids"][0]
        return next(row for row in first["economy"]["markets"]
                    if row["commodity"] == trial["commodity"] and row["station"] == first["station"])

    draft["bids"][0]["batchesMilliPerDay"] = 40
    slower = call("simulate_scenario", pack=filing, baselineId=snapshot["baselineId"])["stories"][0]["industryCharter"]
    assert ice(test)["baselineStock"] == ice(slower)["baselineStock"]
    assert ice(test)["finalStock"] > ice(slower)["finalStock"]
    assert test["bids"][1] == slower["bids"][1]
    assert before == call("get_universe")


def rehearse_shipyards(call, before, samples, binary):
    # These copies run through stdio, including the atlas and its checksums.
    clipper = json.loads((samples / "Northlight.json").read_text())
    clipper["namespace"] = "qa.vesper"
    design = clipper["shipDesign"]
    assert any(h["id"] == design["classHull"] and h["designClass"] for h in before["hulls"])
    assert call("validate_content", pack=clipper)["status"] == "valid"
    snapshot = call("simulate_scenario", pack=clipper, observeDays=180)
    record = snapshot["stories"][0]
    trial = record["shipDesign"]
    assert record["viable"] and trial["hull"] == "hull.design.qa.vesper"
    assert len(trial["builds"]) == 9 and trial["builds"][0]["profitableReturns"] > 0
    assert all(len(build["departures"]) == 3 * len(design["dealers"]) for build in trial["builds"])
    assert {build["hold"] for build in trial["builds"]} == {12, 16, 24}
    assert not any(key in json.dumps(snapshot) for key in ('"png"', '"plates"', '"wallet"', '"seed"'))
    # Send the same drawing from a file, using the installed skill's public
    # stdio workflow. The original baseline also works across helper processes.
    skills = ROOT / ".agents/skills"
    helper = skills / "orbit-mcp/scripts/rehearse.py"
    with tempfile.TemporaryDirectory(prefix="OrbitDrawing-") as folder:
        file = pathlib.Path(folder) / "Draft with artwork.json"
        file.write_text(json.dumps(clipper))
        args = [sys.executable, helper, file, "--game", binary]
        replay = json.loads(subprocess.check_output(
            [*args, "--observe-days", "180", "--baseline-id", snapshot["baselineId"]], timeout=60))
        assert replay["validation"]["namespace"] == clipper["namespace"] and replay["simulation"] == snapshot
        assert json.loads(subprocess.check_output([*args, "--validate-only"], timeout=30)) == {
            "validation": replay["validation"]
        }
    failure = json.loads((skills / "orbit-game-master/references/last-shift.json").read_text())
    assert failure == json.loads((samples / "MeridianClosure.json").read_text())
    assert call("validate_content", pack=failure)["status"] == "valid"
    report = call("simulate_scenario", pack=failure)["stories"][0]
    changes = report["builderChange"]["comparisons"]
    # The trial must report every factory model at both the withdrawal
    # and the closure, even as the builder adds ships to its line.
    builder = failure["builderChange"]["builder"]
    models = sorted(h["id"] for h in before["hulls"] if h["builder"] == builder)
    dates = sorted({c["day"] for c in changes})
    assert report["viable"] and len(dates) == 2 and "hull.bastion" in models
    for day in dates:
        assert sorted(c["hull"] for c in changes if c["day"] == day) == models
    last = dates[-1]
    assert any(c["proposed"]["factoryPorts"] == ["station.earth-luna-gateway"]
               for c in changes if c["day"] < last and c["hull"] == "hull.mule")
    for c in changes:
        if c["day"] == last:
            assert not c["proposed"]["factoryPorts"]
            assert c["proposed"]["partsPorts"] and c["proposed"]["usedPrice"] < c["baseline"]["usedPrice"]
    assert before == call("get_universe")


def exercise(binary):
    pack = json.loads((ROOT / "Examples/CeresInspection.json").read_text())
    samples = ROOT / "Packages/SpaceTraderKit/Sources/GameContent/Resources"
    family = json.loads((samples / "FamilyBusiness.json").read_text())
    launch = json.loads((samples / "LastCaravel.json").read_text())
    # A new namespace ensures the game cannot use its bundled sample in place of this draft.
    family["namespace"] = "qa.arcadia"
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
                raise TimeoutError(f"No reply to {params.get('name', method)} within 30 seconds")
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
            tools = request("tools/list", {})["tools"]
            assert len(tools) == 7
            for tool in tools:
                fields = tool["inputSchema"]["properties"]
                if "pack" in fields:
                    assert "industryCharter" in fields["pack"]["properties"]
            before = call("get_universe")
            assert before["wireOpen"] and before["access"] == "World Builder"
            # The unlicensed fixture names no private customers or personal stories.
            assert before["commissions"] == [] and before["personalStories"] == []
            assert call("get_game_master") == {"active": False, "guestOpen": False}
            denied = request("tools/call", dict(name="commission_episode", arguments=dict(requestId="test", theme="energy")))
            assert denied.get("isError") is True
            rehearse_skills(call, before)
            rehearse_shipyards(call, before, samples, binary)
            rehearse_charter(call, before, samples)
            assert call("validate_content", pack=pack)["status"] == "valid"
            preview = call("simulate_scenario", pack=pack)["stories"][0]
            assert preview["viable"] and preview["qualifiedRoute"] != preview["alternateRoute"]
            plant = next(site for site in before["industries"] if site["id"] == "arcadia.works")
            assert plant["capacityPercent"] == 100 and "changedAt" not in plant
            assert plant["currentOutputMilliPerDay"] == plant["outputMilliPerDay"]
            assert not before["shipyards"]
            caravel = next(model for model in before["hulls"] if model["id"] == launch["shipLaunch"]["baseHull"])
            assert caravel["supportsVariant"] and caravel["availability"] == "standard"
            assert caravel["bridge"] == "medium" and caravel["requiredPaidTrips"] == 40
            ore_ship = next(h for h in before["hulls"] if h["id"] == "hull.massif")
            assert ore_ship["bridge"] == "large" and ore_ship["endorsement"] == "Bulk ore"
            cold = ["commodity.helium", "commodity.methane"]
            for model, capacity in [("narwhal", 84), ("leviathan", 210)]:
                hull = next(h for h in before["hulls"] if h["id"] == "hull." + model)
                bay = hull["reservedBay"]
                assert bay["capacity"] == capacity and bay["storage"] == "cryogenic"
                assert bay["accepts"] == cold and hull["bridge"] == "large"
            for port in before["ports"]:
                assert sorted(row["commodity"] for row in port["market"]
                              if row.get("storage") == "cryogenic") == cold
            assert all("trainingRemaining" not in h and "collected" not in h for h in before["hulls"])
            assert call("validate_content", pack=launch)["status"] == "valid"
            series = call("simulate_scenario", pack=launch)
            pairs = series["stories"][0]["shipLaunch"]
            assert pairs["originalUsedBefore"] - pairs["originalUsedAfter"] == caravel["price"] * 12 // 100
            assert len(pairs["rangeChecks"]) == 3 * len(caravel["dealers"]) * (len(before["ports"]) - 1)
            assert all(not route["originalReachable"] or route["successorReachable"] for route in pairs["rangeChecks"])
            assert any("originalWithDrive" in pair and "withDrive" in pair for pair in pairs["crossings"])
            assert any(pair["successor"]["net"] > 0 and pair["successor"]["returnPossible"]
                       for pair in pairs["crossings"])
            assert series == call("simulate_scenario", pack=launch, baselineId=series["baselineId"])
            assert before == call("get_universe")
            assert call("validate_content", pack=family)["status"] == "valid"
            study = call("simulate_scenario", pack=family, observeDays=365)
            outcomes = study["stories"][0]["branches"]
            assert len(outcomes) == 10
            closure = next(choice for choice in outcomes if choice.get("ending") == "breakers")
            assert "belt-smelter" in closure["economy"]["lostPostings"]
            assert "relief.arcadia.works" in closure["economy"]["newPostings"]
            assert call("simulate_scenario", pack=family, baselineId=study["baselineId"]) == study
            # Edit one payment. The alternate must use the same initial clock and quoted ships.
            family["campaigns"][0]["steps"][0]["jobs"][0]["payment"] -= 50
            revised = call("simulate_scenario", pack=family, baselineId=study["baselineId"])
            original = outcomes[0]["flights"][0]
            adjusted = revised["stories"][0]["branches"][0]["flights"][0]
            assert original["hull"] == adjusted["hull"] and original["net"] - adjusted["net"] == 50
            receipt = call("commission_surprise", **booking)
            assert set(receipt) == {"id", "withinGameYears", "acceptedAt", "status"}
            assert receipt["status"] == "queued" and receipt == call("commission_surprise", **booking)
            assert before == call("get_universe")
            assert preview == call("simulate_scenario", pack=pack)["stories"][0]
            # The native test accepts the proposal, reloads and switches to a
            # fresh signed captain with an energy-only standing agreement.
            assert call("install_content_pack", pack=family)["status"] == "awaiting_captain_review"
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                grant = request("tools/call", dict(name="get_game_master", arguments={})).get("structuredContent", {})
                if grant.get("guestOpen"):
                    break
                time.sleep(0.25)
            assert grant.get("themes") == ["energy"] and grant["remaining"] == 2
            # The guest career is licensed, so its catalog names commissions and personal stories.
            rehearse_career_letters(call, call("get_universe"), request)
            assert call("get_game_master") == grant
            sample = json.loads((ROOT / ".agents/skills/orbit-game-master/references/reserve.json").read_text())
            assert call("validate_content", pack=sample)["status"] == "valid"
            assert call("simulate_scenario", pack=sample)["stories"][0]["viable"]
            contribution = dict(requestId="guest-check", theme="energy", pack=sample)
            sealed = call("commission_episode", **contribution)
            assert set(sealed) == {"agreement", "id", "status"} and sealed["status"] == "queued"
            assert call("commission_episode", **contribution) == sealed
            assert call("get_game_master")["remaining"] == 1
            assert not call("get_game_master")["guestOpen"]
            assert call("install_content_pack", pack=family)["status"] == "awaiting_captain_review"
        finally:
            client.stdin.close()
            if client.wait(timeout=5) and sys.exc_info()[0] is None:
                raise RuntimeError("MCP helper did not exit normally")
        assert not client.stdout.read(), "Unexpected output after final reply"


def main():
    with tempfile.TemporaryDirectory(prefix="OrbitWire-") as directory:
        derived = pathlib.Path(directory)
        binary = derived / f"Build/Products/Debug/{PRODUCT}.app/Contents/MacOS/{PRODUCT}"
        initial = SOCKET.stat().st_ino if SOCKET.exists() else None
        build = [
            "xcodebuild", "-quiet", "-project", "SpaceTrader.xcodeproj", "-scheme", "SpaceTrader",
            "-configuration", "Debug", "-destination", f"platform=macOS,arch={platform.machine()}", "-derivedDataPath", directory,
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
        print("All seven tools, the six skill examples, file rehearsal, competing workshop bids and shipyard trials passed. A revised campaign went through captain review. Its closure and a hidden commission survived disconnection, restore and a century of game time.")


if __name__ == "__main__":
    main()
