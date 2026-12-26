# Captain’s mail and industrial change

## Play The Family Business

Open **System Wire → books → Story packs → The Family Business**. Review the story and choose **Install pack**. The install is optional. You can also [import the same JSON](Packages/SpaceTraderKit/Sources/GameContent/Resources/FamilyBusiness.json) into a different career. An existing captain with a completed freight delivery gets Lea’s letter immediately. A new captain can take the first freight job from Ceres to Mars to open it.

**Installation changes the career.** Arcadia Machine Works goes to half shifts when the letter arrives. A decision or a missed deadline can change the business permanently. Once a story starts, switching its pack off preserves the original terms and deadlines. A captain who wants a quiet trial can use an [agent rehearsal](ORBIT_MCP.md#rehearse-a-draft) before installing.

- Open **System Wire → Inbox** for dated messages, contacts, decisions and the latest industrial status. Earlier dispatches retain their receipts after the news archive rolls over.
- Use **Review job** at the pickup port or plot a flight there. Compare cargo, fuel, net and the loaded arrival margin. Loading alone leaves the offer open. Signing at departure locks the contract.
- Deliver the requested load, decline at a free berth, or let the deadline pass. A delivery at the exact cutoff wins. Declining closes all bids in that dispatch. Missing the deadline can have a different result.
- Check the exchange for the affected raw material or product, the freight board for work and Cabin for crew transfers. The exchange, withdrawn postings, relief loads and arrival receipts link back to the correspondence.

For a quick playtest in the optional [Mac preview](BUILDING.md#optional-dock-tour-for-mac), select **Window → Try Another Captain → The Family Business**. Jump to the request, the bids or arbitration. Inspect the works after a sale, a worker buyout or a missed deadline. These six temporary captains make no changes to the main career.

<details>
<summary>All three assignments and eight endings</summary>

| Dispatch | Delivery | Decline | Miss |
| --- | --- | --- | --- |
| Lea’s pump, 540 days | Two Machinery from Mars to Ceres reopen the family boat and invite competing bids. | Keel finances the repair and acquires the works. | The boat goes to the breakers and the works close. |
| Two bids, 460 days | Take eight Iron Ore from Ceres to Mars for Lea to reach arbitration. Take two Mail Pods for Maia instead to sell the works to Keel. | The workers remain on half shifts. | The creditors close the works. |
| Arbitration, 540 days | Take two Machinery from Mars to Earth-Luna. The crew buys the works and restores full shifts. | Keel exercises its option. | The permit expires and production stops. |

The family and Keel bids draw from one decision. Only the signed winner receives a payment. Each decision records the specific job, date, journey and receipt where applicable. An author can distinguish the two Keel buyouts and the bridge loan even though all three leave the same operator.

</details>

## Write a campaign

Use a [v1 Wire pack](ORBIT_CONTENT.md#write-a-pack). Include `"stories": []` for a campaign-only pack. An author can mix rotating news and personal mail. Stories and campaigns share the namespace and a limit of 12 total. There can be at most four campaigns and 16 steps across one pack. Copy the [complete sample](Packages/SpaceTraderKit/Sources/GameContent/Resources/FamilyBusiness.json) to get started. The [validator](Packages/SpaceTraderKit/Sources/GameCore/CampaignValidation.swift) reports the offending field.

### Introductions

Give each campaign an `id`, a `title` of up to 78 characters, an array of 1–8 `contacts` and 1–8 ordered `steps`. A contact has a unique local `id`, a `name` of up to 48 characters and a `role` of up to 72. An optional `artwork` names a checked PNG in the pack’s `assets`. The game supplies an illustration when omitted.

The Wire needs to be open. Every supplied condition in the optional `when` object must also hold. Omit unrelated conditions. This example contacts a captain who has done work on an established lane and let a supplier qualification expire.

```json
{
  "when": {
    "deliveries": 5,
    "deliveredLane": "mine-overhaul",
    "award": { "program": "ceres.airlocks", "reason": "expired" }
  }
}
```

| Condition | Meaning |
| --- | --- |
| `deliveries` | At least 1–10,000 completed contracts across the career. |
| `origin` | One of `beltRat`, `courier`, `dockworker`, `corporate`, `offWatch`, `ownName`. |
| `deliveredLane` | A standing freight ID from the catalog, matched against the captain’s permanent work record. |
| `award` | A known supplier `program` and a `reason` of `qualified`, `declined` or `expired`. |
| `ending` | An earlier `campaign` in the same pack and one of its named endings as `result`, for example `{"campaign":"pump","result":"sold"}`. |
| `paidTrips` | At least 1–10,000 lifetime paid trips. Jobs, public cabin flights, first spot sales of an arrival and Belt shifts each count once per trip. |
| `collected` | A hull ID from `get_universe` for a model the game supplies. Pack-launched series and designs are not accepted yet. The captain has registered that model, including one since traded in. |
| `commission` | A private customer `id` from `get_universe` `commissions`. Without `deliveries`, the customer has offered the work. With `deliveries` from 1 to that commission's `limit`, at least that many runs are complete. |
| `personal` | A built-in personal `story` (`family`, `watch` or `belt`) and one of its named endings as `result`. Read the endings from `get_universe` `personalStories`. |

### Follow a captain's own history

The last four conditions read the captain's private career. The game checks them locally when that fact changes, such as after an arrival, a purchase, a postcard, a Belt shift, a decision or a missed deadline. Each fact only grows, so a campaign introduced once stays valid after a save, a trade-in or a long absence. Validation and rehearsal use the catalog alone. They never report whether this captain qualifies, owns a model, has heard from a customer or reached an ending.

A campaign that uses `paidTrips`, `collected`, `commission` or `personal` cannot change an industrial site. The same rule applies to any later campaign that depends on its `ending`. Once any installed revision gates a campaign privately, it stays private: later revisions get no industry and the same sealed rehearsals, even with a public gate. A later revision can make a public campaign private if it also removes the campaign's industry. A run that has already started keeps its original revision. Otherwise public industry would reveal when a private condition held. Use letters and private jobs instead. Earlier conditions keep their existing powers, and existing packs are unaffected.

```json
{
  "when": {
    "collected": "hull.mule",
    "commission": { "id": "vale", "deliveries": 1 },
    "paidTrips": 30
  }
}
```

[A Familiar Hull](.agents/skills/orbit-game-master/references/familiar-hull.json) writes to a captain who flew for Imani Vale and later bought a Mule. A sequel follows one of its endings a year later. Follow a personal story the same way, for example `{"personal":{"story":"watch","result":"station-kept"},"collected":"hull.petrel"}` writes to a former Navy captain whose old watchmate kept the station, once they own a Petrel. Use an ending listed in `personalStories`. Each story reaches only its own origin, so an `origin` that conflicts with it, such as `beltRat` with `watch`, is rejected. The same applies to a commission that only one origin can earn, such as `family`, whether the conflict comes from `origin` or from another origin's story. A build without that story rejects the reference. The captain sees each condition in **Review pack** before installing, along with a note that the private checks run on the Mac.

The first qualifying instant pins the edition, even with a delayed first message. Use a stable namespace and campaign ID to prevent replays. A newer revision can add another campaign gated by an earlier ending. Leave the original ID and referenced ending in the updated definitions. A disabled pack skips future introductions. Started campaigns finish on their pinned revision.

### Steps and outcomes

The first step opens the correspondence. Give every step a distinct `id`, a contact ID in `sender`, a `message` of up to 600 characters, a window of 60–3,650 game `days`, one or two `jobs`, and both `declined` and `missed` outcomes. Optional `delayDays` runs from eligibility or the previous decision and accepts 0–36,500. Optional `industry` on the step takes effect as the letter opens.

Each job has a distinct local `id`, a `name` of up to 64 characters, its own contact in `sender`, `origin`, `destination`, `commodity`, `quantity`, base `payment` and a `delivered` outcome. Use IDs from `get_universe`. Both ports must trade that commodity. Between 1 and 80 items must fit the two warehouses and at least one stock hull. The maximum payment is the lesser of 25,000 cr and twice the origin’s base unit price times quantity plus 900 cr. The optional `bonus` ranges from zero to half the base. Delivery within half the window earns the full bonus. Delivery within three quarters earns half, rounded down.

Every outcome carries a `message` and exactly one of `next` or `ending`. A `next` must name a later step. Every step must be reachable. Both competing jobs can point at the same follow-up. An ending can be referenced by future introductions. An optional `industry` applies at settlement. No outcome directly grants money, teleports a ship or overrides a market price.

### What changes in the economy

An industry change names a `site`, `status` and optional `owner`. For example, `{"site":"arcadia.works","status":"acquired","owner":"Keel Consolidated"}` puts the works on three-quarter shifts. A new owner’s name is required for `acquired`. Use `operating` for full shifts, `reduced` for half shifts and `closed` for zero. A later change replaces the current rate and keeps the dated history.

| Site | Port | Feed → output | Replacement load comes from |
| --- | --- | --- | --- |
| `arcadia.works` | Mars | Iron Ore → Machinery | Earth-Luna |
| `helios.forge` | Mercury | Iron Ore → Machinery | Earth-Luna |
| `aerostat.farms` | Venus | Water → Food | Earth-Luna |
| `gateway.mills` | Earth-Luna | Iron Ore → Machinery | Mercury |
| `callisto.ice` | Callisto | Water → Propellant Cells | Mars |

The [site catalog](Packages/SpaceTraderKit/Sources/GameContent/Industries.swift) assigns part of a port’s existing production and consumption to each company. After the first change, real inventory, reserved space and available inputs limit its daily batches. Other local business continues. A closure withdraws ordinary unsigned inbound orders for the input and outbound orders for the product. A replacement import can post at the next board refresh when the port needs it. A closure or reduction increases passenger demand for 180 days. Signed freight, confirmed passengers and independently funded calls keep their terms.

## Orders during a disruption

Open **Orders → Route**, edit a stop and look for **If terms fail under orders**. Each leg has its own permission. The game checks the live quote before paying for cargo or fuel.

| Choice | What the captain approves |
| --- | --- |
| Conservative | Stop and report when the approved departure or sale cannot proceed. Keep unsold cargo aboard. |
| Flexible | Retry daily for 1–30 days per wait. Respect the original departure cutoff. Withdrawn jobs stop. A signed delivery pays once while an extra spot load waits for a buyer. |
| Adaptive | Try one explicitly named spot load if the primary departure fails. Use the same burn, fuel reserve and total cap. Require the backup’s own unit ceiling, sale floor and minimum net. Start empty with no passenger commitment. Only the final leg of a [saved plan](VOYAGE_MANIFESTS.md) can use a backup. |

Later legs keep their dates. If a delay makes one impossible, the captain gets a report. A failed route returns to ordinary dock time, including remaining wall time while away. Reviewing a stopped launch never restarts it. Completing an itinerary and concluding a limit buy still pause for handoff. **Pause** freezes the universe across quit and relaunch.

## Reproduce the checks

```sh
swift test --package-path Packages/SpaceTraderKit --filter 'CampaignTests|CareerConditionTests|RouteResponseTests'
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --family-business
```

The survey starts from the same dockworker career in three worlds. It compares five futures at the repair deadline and continues each one through the first Mule purchase with a 3,500 cr reserve. The seat count covers all posted passenger parties at Mars. Net per flight day covers subsequent voyages to fund the upgrade, excluding the initial story and any dates spent waiting.

For a disposable test fixture, append `--sample /tmp/orbit-family.json` with an unused filename. The report saves a paused copy at Ceres with both bids open. Load it through a test repository in a separate app sandbox. The report never reads the player’s save or overwrites an existing file.
