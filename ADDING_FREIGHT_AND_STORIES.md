# Adding freight and recurring customers

For a portable sequence with competing bids, named contacts and consequences, start with [a JSON campaign](ORBIT_CAMPAIGNS.md#write-a-campaign). For an ordinary job, edit the shipping catalog. For a recurring customer, add an introduction, commission and follow-up message in the content package. The simulator handles board eligibility, settlement, correspondence and restoration.

## 1. Give each load a permanent ID

Add a standing request to `ShippingNetwork.orders` in [ShippingNetwork.swift](Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift). The following example is a small cargo lot alongside the existing ten-unit request.

```swift
FreightLane(
    "Arcadia coolant", id: "arcadia-coolant.small", from: ceres, to: mars,
    cargo: water, quantity: 8, payment: 980, days: 718,
    earlyDays: 608, earlyBonus: 130, priorityDays: 528, priorityBonus: 310
)
```

- Keep IDs unique across standing work, private jobs and [Wire response orders](Packages/SpaceTraderKit/Sources/GameContent/WorldStories.swift). Use letters, numbers, dots, dashes and underscores. Reuse a static `FreightLaneID` constant when several definitions refer to the same lane.
- Keep the ID across copy edits and balance changes. Give a new route, cargo or issuer its own ID. Generated variants can include a stable station ID, as with Family overflow. Never use a translated name or an array index.
- Never give a withdrawn lane's ID to other work. Signed jobs and cargo in saves still use it, and a public posting's market terms are checked against the kind of work that ID names.
- Add `requires: [.secureMail]` for a certified mail job. A [new ship](ADDING_SHIPS.md#qualify-a-new-specialist) can qualify without editing this lane. The optional `requiredHull` is available for a deliberate model-exclusive commission.
- A posting combines the issuer, lane ID and posting time. Wire orders include the issuing event ID. The next edition is a new offer even when the words and rate are identical.

### Give a passenger a consignment

Add `passenger: .init(.joIbarra, fare: 360, request: …, arrival: …)` to a lane, as in [Relief engineer](Packages/SpaceTraderKit/Sources/GameContent/StartingShips.swift). This adds the passenger berth requirement. The posted payment includes the fixed fare. Set the fare above zero and below the base payment. Prices, cargo and deadlines stay on the lane. The fare takes no hold space, and bonuses apply to the freight portion. A charter counts as one delivery.

Give each person a permanent numeric ID, a portrait key, a name, a trade and a short bio in [PassengerProfile.swift](Packages/SpaceTraderKit/Sources/GameContent/PassengerProfile.swift). Add the profile to `all` and package its [portrait](ArtSource/Passengers/PROMPTS.md). Keep published numbers assigned to the same people. A saved booking uses the number regardless of how you arrange the portraits or sort the cast.

Keep the request and arrival lines on the charter. The bio helps writers and artists and stays out of saves and the game UI. Unrecognized or missing IDs show a generic silhouette. A change to dialogue or portrait preserves a waiting order. A changed passenger or fare requires a fresh approval. Once the ship leaves, its signed manifest fixes the terms.

## 2. Write an introduction and a follow-up

In [CaptainStories.swift](Packages/SpaceTraderKit/Sources/GameContent/CaptainStories.swift), append these entries to `ShippingNetwork.milestones` in story order. The introduction below is for an independent captain who has delivered the original Arcadia job and visited Mars. The follow-up waits for the private shipment in step 3.

```swift
.init("dispatch.intro",
      when: .all([.origin(.ownName), .delivered(.arcadiaCoolant), .visited(mars)]),
      authorityAt: mars,
      message: .init("Dispatch", "First call", "Ready for another load, {callsign}?")),
.init("dispatch.thanks", when: .completed("dispatch"),
      message: .init("Dispatch", "Delivered", "The tug is back in service."))
```

The optional `authorityAt` uses that station’s portrait. The log inserts the captain’s callsign when it displays the message. Put prerequisites before their dependents. Multiple milestones can unlock on the same arrival.

| Condition | When it succeeds |
| --- | --- |
| `.origin(.ownName)` | The license has that background. |
| `.visited(venus)` | The captain has visited, including by Starliner. |
| `.deliveries(2, at: earth)` | Two jobs have settled at Earth-Luna. Use `nil` for two at any one port. |
| `.delivered(.lunarTugReserve)` | The specified lane has paid out at least once. |
| `.repaired(.beltThreeSpares)` | The delivery actually shortened the outage. |
| `.received("dispatch.intro")` | The introduction was earned. Reading it is optional. |
| `.completed("dispatch")` | All allocations in the commission were delivered. |
| `.all([...])` or `.any([...])` | Combine prerequisites or provide another route into a storyline. |

## 3. Supply the private work

Append to `commissions` in [MerchantRegistry.swift](Packages/SpaceTraderKit/Sources/GameContent/MerchantRegistry.swift). Every job listed under one commission draws from its shared limit. A lapsed offer spends nothing.

```swift
.init("dispatch", sender: "Dispatch", unlockedBy: "dispatch.intro", limit: 1, lanes: [
    FreightLane("Lunar tug reserve", id: "dispatch.reserve", from: mars, to: earth,
                cargo: cells, quantity: 8, payment: 1_320, days: 700,
                earlyDays: 410, earlyBonus: 180, priorityDays: 240, priorityBonus: 300),
])
```

This title deliberately matches a standing request. The private job earns the new dispatch message. Finch still requires her original lane or the normal repeat-customer threshold.

## 4. Check the career

```sh
swift test --package-path Packages/SpaceTraderKit \
  --filter 'FreightIdentityTests|StoryDefinitionTests|MerchantCareerTests|ScheduledTradingTests|ShipOwnershipTests|RefineryTests'
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --network --ships --events
```

The [customer test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/StoryDefinitionTests.swift) demonstrates the new commission in a disposable catalog. The [identity tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/FreightIdentityTests.swift) cover ambiguous titles, duplicate IDs, renaming, repricing and a stopped order. The [catalog checks](Packages/SpaceTraderKit/Sources/GameCore/FreightValidation.swift) run at scenario assembly and restore.

A signed flight carries the original payout and deadlines. On restore, unsigned postings take the current terms on the original board clock. A scheduled departure with changed terms stops before spending. Review it in **Orders → Log** and approve it again. A change to the title alone allows the plan to continue. Removing a standing request closes its unsigned postings. A ship already carrying that load still gets paid and keeps the delivery on its record. Keep definitions referenced by milestones, private commissions and Wire orders in the catalog.

Completed work stays with the captain after old receipts and Wire editions expire. Newly authored milestones can recognize past work once on restore. Keep IDs for published story steps and customer relationships stable. A new station network or incompatible save format needs an explicit release decision. See [save recovery](BUILDING.md#save-recovery).

## 5. Make a project permanent

[North Cut](Packages/SpaceTraderKit/Sources/GameContent/CeresRefinery.swift) is a worked example. The signed career catalog indexes one [project](Packages/SpaceTraderKit/Sources/GameCore/StationProject.swift) per participating station. The same definition supplies the captain’s invitation, private commissions and handover messages to `ShippingNetwork.registry(projects:)`. Keep the anonymous economy fixture independent.

- Publish a stable project ID and keep stage order and IDs stable. Each job spends one allocation. Multiple lanes on the same job let suppliers compete for it. A handover message depends on completion of that job and unlocks the next one.
- Set a positive input rate in thousandths per day and a positive integer output ratio. Both goods need local market rules. The export starts here, carries the product and has its own permanent lane ID. Register it on the project only. The board includes it after the final receipt, subject to ordinary demand and availability.
- The station stores dated handover receipts. Their count drives construction. Never derive progress from the current ship, the last twelve flights or an open Wire article. A signed job keeps its frozen price. A forecast can advance a copy of the plant without touching the captain.
- Give the [working berth](SpaceTrader/Presentation/CeresMine.swift) and [project report](SpaceTrader/Presentation/StationProjects.swift) the same stage artwork and placement. Supply the invitation text, stage names, status guidance and a local recipe for the new site. Confirm [both economic and visual behavior](BUILDING.md#north-cut-checks), especially a full store, a dry line, a gated export and the first midnight.

## 6. Write a personal letter

[Personal letters](Packages/SpaceTraderKit/Sources/GameContent/Correspondence.swift) are ordinary milestones with a `contact`. They offer no work and need no reply. Use the nine fixed contact IDs from `Correspondent.cast`: `dad`, `kit` and `rue` for Under My Own Name, `tamsin`, `del` and `ada` for Off Watch, and `ren`, `luz` and `imani` for Belt Rat. The three earlier licenses share four general letters with variants for each origin. The UI resolves a sender with `CaptainRecord.correspondent(for:catalog:)` and the portrait with `Correspondent.portrait`. Imani uses the Ceres trade authority portrait (`character.ceres.trade-authority`). Everyone else uses `character.contact.<id>`.

- **Career facts.** `.witnessed(kinds, at:)` matches the first built-in Wire story of a kind since the license. Pack and commissioned editions never count, because a letter can't vouch for their facts. `.acquired(tier)` matches the first hull of that tier or above, new or used. `.jobs(n)` counts lifetime deliveries. `.seasons(n)` counts Wire editions. `.after(letter, seasons:)` waits a number of editions after another message. `.called(port, season:)` needs an arrival at a port in or after an edition. Use `nil` for the captain's home port. Combine these with `.origin`, `.received` and `.completed`.
- **Durable quotes.** `CareerMemory` keeps one copy of the first story of each kind and the first hull of each tier. It also keeps the edition count and the latest edition of an arrival at each port. Tokens read from that copy, so a letter is unchanged after the Wire archive rolls over. Use `{callsign}`, `{home}`, `{port}`, `{goods}`, `{headline}`, `{lead}` and `{ship}`. `{lead}` gives the calendar days from the letter's date to the start of the story as `later today`, `tomorrow` or `in 3 days`. Write `starting {lead}` rather than a date that could turn into stale advice. A letter delivered after the story began never uses its `{lead}` text. The same sender reports the event as history instead, with a version written for the mediator's letter. Use `{lead}` only for strikes, whose history text is specific. Describe a story as its bulletin does, not as its later update does.
- **Variants.** The first variant whose condition holds when the letter arrives is kept by its ID in the log entry. Never reuse a variant ID. Adding or reordering variants doesn't change a delivered letter. Use variants to remember optional work such as Family overflow or Imani's water shares. A later choice never rewrites an older letter.
- **Order and pacing.** List a letter after every letter it references. Gate each relationship letter on a different fact so that a first trade up, a strike or a long absence does not deliver a stack of messages at once. A follow-up to the same event can wait with `.after(first, seasons: 1)`, as each large-ship letter does after the trade-up letter. Letters can't see a campaign's outcome, so don't settle a contact's future that a campaign may decide. The personal arcs decide whose boat is sold, who skippers or teaches, whether Tamsin stays in service and whose tug survives. A letter may mention family work or a boat in a queue, but not who owns or skippers it. Never quote the captain's record, such as on-time passengers or intact cargo, unless a condition proves it.

Careers from before letters remember their collection, Wire stories that haven't started yet and the current edition on restore. Earlier log entries take that edition, and visits before the upgrade count as edition zero. A newly authored `.witnessed` letter can still recognize a story the captain already remembers. After the story begins, its `{lead}` text gives way to the history version. An offline jump skips repeated Wire cycles only when no further edition could deliver a letter. The [correspondence tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/CorrespondenceTests.swift) cover each origin during the same strike, an archive rollover, a reload, a split clock, an upgraded career, a letter added after a walkout began and the first trade up and large ship.
