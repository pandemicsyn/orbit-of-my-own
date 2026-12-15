# File rehearsal and shipyard trials

## When a pack contains image data

Prefer your client's Orbit tools when it can pass the parsed JSON directly. For a local draft, the [Python 3 helper](../scripts/rehearse.py) lets you keep the PNG bytes out of the model context. Use it on a Mac for an authorized test, with the same **Game Master** grant the client needs. The captain must have the game running. Check that the path comes from the trusted game’s **Copy MCP configuration** and that the draft is the intended JSON file. Do not use it to get around a permission denial.

Run from the installed `orbit-mcp` skill directory. Set `ORBIT_GAME` to the **command** value from the configuration and `DRAFT` to the draft path. Keep both quoted, including spaces. The script adds `--orbit-mcp` itself.

```sh
python3 scripts/rehearse.py "$DRAFT" --game "$ORBIT_GAME" --validate-only
python3 scripts/rehearse.py "$DRAFT" --game "$ORBIT_GAME" --observe-days 180
```

The second command validates first, then returns `validation` and `simulation` as JSON. For a revision, add `--baseline-id "$BASELINE"` using the previous `simulation.baselineId` and identical `--start-in-days` and `--observe-days`. A new simulation without the ID replaces the last comparison. Validation leaves it intact. Read the structured results locally. Report specific findings without dumping the file, public market snapshot or full transcript into chat. The script cannot propose a pack or reserve a surprise.

## Choose one filing

Inspect `tools/list` and `get_universe` first. The beta.12 release supports `shipLaunch`. Use the other keys only when the running schema lists them. If a field is missing, report the incompatibility and keep the draft intact. Use one filing per pack. Use `"stories": []` for a standalone filing.

- **Series.** Set `shipLaunch.baseHull` to a model with `supportsVariant`. Evaluate comparable flights and the price of fitting the existing hull before recommending a replacement. Check `shipyards` for a conflicting successor and `builderChanges` for a scheduled shutdown.
- **Builder.** Use `builderChange.builder` from `builders[].name`. Check the current dealer network and future withdrawals. Transfer parts to real ports and name a service operator. Compare `stories[].builderChange.comparisons` for each date and hull. Read `factoryPorts`, `usedPorts`, `partsPorts`, `provider`, `serviceCost` and `usedPrice` on both sides. Check the order report separately. A closure can change an appraisal without stopping an approved cargo job.
- **Original ship.** Use a `designClass` hull as `shipDesign.classHull`. A new builder needs `charter.signature` and a `licensedFrom` factory. An existing one uses its registered licence. Check `reservedBay`, `localServiceOnly`, `capabilities` and `burns` before writing job promises. Compare `metres`, `plating` and `cabin` with at least one peer. Choose dealers, cabin preset and credible hull dimensions. Provide real art and measured attachment points. Validate the full pack including its two PNGs. Inspect `stories[].shipDesign.reference` and every entry in `builds`. The stock build is first. A profitable run needs `run.net > 0` and `run.canReturn`. Compare departure dates, fuel, `fullLoadPorts`, net per flight day, fitting costs and `tripsToFundFit`. A faster ship may fly more trips to afford its next hull. A missing estimate or empty departure needs explanation.

The game stamps dates on final approval. Check `packs` for the installed revision and `shipDesigns`, `shipyards` or `builderChanges` for the actual schedule. An approved filing survives disabled stories and later revisions. Never claim it can be undone with a toggle.
