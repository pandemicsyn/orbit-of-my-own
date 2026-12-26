# Audio for authored ships and missions

A content author can already give a new ship an engine, ventilation and instruments by choosing a cabin in the hull declaration. A mission can rely on the usual mail, Wire and transaction sounds. Neither needs a recording. The [local Mac MCP helper](../../ORBIT_MCP.md) accepts Wire stories with existing cues. Series launches inherit the parent’s cabin. In builds that support [original designs](../../ORBIT_SHIPYARDS.md#propose-an-original-ship), an author can put a cabin preset directly in `shipDesign`.

## How the game sounds today

[ShipDesign.Cabin](../../Packages/SpaceTraderKit/Sources/GameCore/ShipDesign.swift) is a Swift enum with string IDs. Omitting the cabin on a factory model uses its builder’s default. Omitting it in a Wire design copies the class hull’s sound. An explicit `"cabin": "builder"` on a chartered ship uses the licensed factory’s house sound. To give a new packet the Swift’s sound, set `cabin: .courier` on its design. The [hull catalog](../../Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift) already does this for the Swift.

| Cabin value | Sound in the current fleet |
| --- | --- |
| `builder` | The maker’s house sound. Meridian’s Mule, Caldera’s Massif and Pelagic’s Sounding use this. Kite defaults to the original packet drive. |
| `twoSeat`, `courier`, `touring` | Pipit, Swift, Petrel |
| `lightFreight`, `medium`, `coldChain` | Cicada, Caravel, Skiff |
| `openFrame`, `carrier` | Yoke, Gantry |
| `shuttle`, `jumper` | Tern, Manta |
| `gasCarrier`, `gasDepot` | Narwhal, Leviathan |
| `express`, `lineFreight`, `diplomatic` | Shrike, Bastion, Albatross |

[SoundScene](../../SpaceTrader/Audio/SoundScene.swift) resolves what the captain can hear. A ship for sale does not change the room sound. A Starliner passenger hears the terminal until departure and a separate liner cabin while travelling. Each of the nine ports has its own ambience and radio signature.

The [recorded radio](README.md#radio-and-cabin-voices) uses game facts that already exist. An imported hull inherits physical sounds from its cabin and load. The voice library covers the original passengers, named messages and built-in Wire events. A custom industry collapse can reuse the economic effects of a strike without playing a line about crane crews. A character borrowing a passenger portrait gets no private aside under the wrong name. MCP authors do not need an ElevenLabs account or a network connection at playback.

[SpaceAudio](../../Packages/SpaceTraderKit/Sources/SpaceAudio/Atmosphere.hpp) synthesizes the drive, harmonics, filtered pressure noise and stereo ventilation. A Swift drive starts at 73.42 Hz, a Cicada at 55 Hz and a Yoke at 38.89 Hz. Individual profiles also change the motor level, low rumble, air and brightness. The [mixer](../../Packages/SpaceTraderKit/Sources/SpaceAudio/SpaceAudio.cpp) adds occasional instrument sounds and applies the player’s real-time mix. Speeding up a trip leaves the pitch and cadence alone.

## Import a cabin

[The copper fin](../../ArtSource/Studies/Fleet/Art/vesper/filing.json) selects `"cabin": "courier"` inside `shipDesign`. The resulting Vesper shares the Swift’s sound regardless of who owns it or whether the agent is connected. The running MCP tool schema lists the supported names. Unknown preset names fail at validation. The [sound tests](../../SpaceTraderTests/SoundTests.swift) check explicit, inherited and licensed sound families.

## Future event cues

The next two examples are proposals. Current packs cannot set arbitrary `audio` objects.

An event author can rely entirely on game defaults. For a bulletin that merits a distinct notification, the author could suggest an existing cue.

```json
{
  "id": "event.ceres.shift-change",
  "audio": {
    "version": 1,
    "onBulletin": "wire",
    "onLetter": "message"
  }
}
```

Resolve `wire` to `STWire` and `message` to `STMessage`. A bulletin or letter must actually be issued and relevant. The fields provide no way to trigger a notification independently. The game owns payment, rejection, order stops, docking and the authority’s radio call. Keep the existing priority rules and the single offline summary. A preview, reload or second window cannot replay an event.

## Giving a ship its own sound

For the first importer, reuse the IDs above and accept no raw mixer settings. After listening tests, a second version could add a few relative adjustments to a preset. For example, a survey packet might have a slightly slower drive and stronger air handling.

```json
{
  "id": "hull.sparrow-survey",
  "audio": {
    "version": 2,
    "cabin": "courier",
    "driveSemitones": -2,
    "airflowScale": 1.08
  }
}
```

This needs engine work. Decode and validate the file off the audio thread, derive an immutable profile and crossfade on boarding. Start with a small tested range, such as ±3 semitones and 0.85–1.15 times the original airflow. These are proposed design limits. Keep master gain, muting, idle bleeps, notification priority and quiet mode under player control. A new engine character like a rhythmic compressor may justify another synthesizer layer. A voiced passenger line needs recorded or synthesized speech and a caption. Neither is a requirement for ordinary content.

## Acceptance checks for a future importer

- Expose supported preset and cue names to the author. Return a field-level error for an unknown name, version, extra field or out-of-range number. Omitted fields inherit the defaults. Use a builder fallback for an already installed hull whose optional profile becomes unavailable.
- Accept data only. No arbitrary files, network addresses, executable code or callback names. Resolve audio before publishing a catalog revision. Never block the sound callback on content loading.
- Render a short local audition through the same mixer as [the listening copies](README.md#listening-copies). Check the new cabin at both ends of the Engine ↔ Airflow control, at low volume, during a handoff and under mute.
- Test that a stopped order outranks a bulletin, a paused game stays quiet, a preview has no gameplay side effects and replacing an audio preset leaves prices, fuel, deadlines and save data unchanged. Extend the existing [sound suite](../../SpaceTraderTests/SoundTests.swift).
