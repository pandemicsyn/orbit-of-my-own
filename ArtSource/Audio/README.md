# Sound for An Orbit of My Own

The Cicada’s drive has a low 55 Hz hum. Its upper harmonics carry the same motion on smaller speakers. Filtered brown noise supplies the rumble through the hull, with a separate fan and soft circulation from the left and right vents. The cabin drifts in real time even at ×100. Each ship has its own drive speed, pressure and airflow.

A few instruments on the flight deck bleep quietly during long stretches of cruise. Turn off **Idle bleeps** to keep the continuous cabin, keys and alerts. Choose **Quiet mode** for just the engine and ventilation.

Open **Sound mix** from the speaker on the license or the clock strip, or press **⌘,**. **Preview cabin** plays the ship while docked, while paused or before signing. Closing the panel returns to the game. During a flight the fader adjusts the live cabin directly. A captain waiting for a Starliner hears the terminal until departure.

| Control | What you hear |
| --- | --- |
| Ambience | Cabin or port, including working equipment |
| Engine ↔ Airflow | A continuous change from drive resonance to broad, softer ventilation in the cabin |
| Idle bleeps | Occasional short sounds from the cabin instruments. Both Ambience and Interface affect their level |
| Interface | Short digital key presses, panel changes, transactions, launch and docking |
| Alerts | Prices, stopped plans, mail, relevant Wire reports, a return summary and each port's radio signature |
| Music | Slow, overlapping notes with independent swells. Off by default |
| Quiet mode | Just the continuous room or cabin. Discrete machinery, interface, alerts and music drop out |
| Mute all | All audio fades out. The levels and quiet preference are retained |

Levels persist on this device independently of the captain's save. No sound changes the outcome of a trade. Arrival messages remain readable in the flight statement or the Starliner concourse. Each port sends a distinct radio data burst paired with written dialogue.

## Adding content

A ship can inherit a maker’s cabin sound or select another preset in its design. See [Audio for authored ships and missions](CONTENT.md) for the current IDs, the proposed JSON exchange and examples of sounds that would need new work.

## Listening copies

Run from the repository root using Xcode's command-line tools. The app synthesizes its own audio and does not load these review files. All sounds are original, with no external recordings, model service or additional runtime.

```sh
mkdir -p build/Sound
src=Packages/SpaceTraderKit/Sources/SpaceAudio
xcrun clang++ -std=c++17 -O3 -I"$src/include" \
  ArtSource/Audio/Listen.cpp "$src"/*.cpp -o build/Sound/listen
(cd build/Sound && ./listen)
```

| Recording | Listening guide |
| --- | --- |
| `Cruise.wav` | 45 seconds aboard the Cicada at the default mix. Listen for a pair of bleeps near 9 seconds and a single bleep near 40 seconds |
| `Engine-and-Air.wav` | The same flight with Idle bleeps off |
| `Console.wav` | 12 seconds of typing and navigation, transactions, pause and resume, alerts, mail, Wire, summary and the Arcadia and Ceres radio calls |
| `Ceres-to-Mars.wav` | A condensed 32-second mix. Load at Ceres, depart at 8.24 s, receive a price alert at 15.17 s and dock at Arcadia at 23.4 s |
| `Cabins.wav` | 112 seconds. Eight seconds each for Cicada, Swift, Skiff, Mule, Caravel, Gantry, Massif, Sounding, Pipit, Petrel, Yoke, Tern, Manta and Starliner at identical settings |

These are scripted listening examples rendered through the same mixer as the game. The condensed journey brings the cues closer together for review.

## Implementation

- [SpaceAudio](../../Packages/SpaceTraderKit/Sources/SpaceAudio) is an isolated C++17 SwiftPM target. A fixed 48 kHz stereo generator separates real time from the trade clock. [Atmosphere.hpp](../../Packages/SpaceTraderKit/Sources/SpaceAudio/Atmosphere.hpp) contains the timbres. [Cues.cpp](../../Packages/SpaceTraderKit/Sources/SpaceAudio/Cues.cpp) synthesizes the reusable one-shots once per process. Volume changes and crossfades are applied per sample.
- The console uses short, gated pulse waves and frequency-shift keying. Only ship and dock machinery have room reflections. The cabin has a separate instrument voice, with six sounds and no immediate repeats. It first plays after 7–15 seconds and then at intervals of 21–46 seconds. A foreground action or alert fades it out in 5 ms and keeps the next three seconds clear. Changing location or silencing the cabin restarts the wait.
- [SoundOutput.swift](../../SpaceTrader/Audio/SoundOutput.swift) prepares the sound bank off the main thread. AVAudioEngine adapts the source to the output device. The render callback has one consumer and no locks, allocation, file access or simulation calls. iPad uses an ambient audio session and releases it after fading out.
- [SoundScene.swift](../../SpaceTrader/Audio/SoundScene.swift) follows the captain, with a profile for each of the thirteen hulls plus the liner. A new hull inherits its builder's sound unless it has its own tuning. [GameSound.swift](../../SpaceTrader/Audio/GameSound.swift) chooses one foreground window and coalesces repeated input. A changed offline checkpoint can play one summary at most.
- [DockSound.swift](../../SpaceTrader/Audio/DockSound.swift) follows the visible crane, pump, rail and industrial cycles. Reduced motion suppresses those animation cues. Quotes, registry backdrops and dealer previews cannot operate the real berth.

See the [verification steps](../../BUILDING.md#sound-checks) for automated and listening tests.
