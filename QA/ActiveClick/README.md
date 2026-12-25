# Active-window destructive click check (QA only, never shipped)

This checks one thing: a single deliberate click on a destructive plate key
acts exactly once when the test host is the active app and its window is
key. In an inactive app, AppKit holds off that click on a SwiftUI destructive
button. `aDeliberateClickAnswersItsKeyAsThePlatformAllows` pins the inactive
case.

`ActiveClickCheck.swift` is an extension of `GameDialogTests` that reuses
that file's private helpers. It compiles only when both `SILENT_PREVIEW`
and `ORBIT_ACTIVE_CHECK` are set.

## Guards

The check reports **unavailable** (an expected failure: the test passes and
the result file says why), and shows or activates nothing, when:

- the host bundle identifier is outside `dev.orb.activecheck.*`, or
- the console session is locked, not on the console, or not logged in.

Otherwise it does the following:

1. Finds the footer key's point by clicking a standard key, one deliberate
   in-process click at a time.
2. If the host isn't already active, records an inactive baseline click on
   a destructive key.
3. Shows one destructive decision.
4. Requests cooperative activation of this host with `NSApp.activate()` and
   waits at most 2 s for `NSApp.isActive && window.isKeyWindow`. During the
   wait it dispatches only the app's own AppKit-defined events (activation
   and window changes), never user input. If activation doesn't happen, it reports unavailable;
   macOS may decline a background test host, which is a legitimate result.
5. Clicks the key once and expects one press. Only if the plate has closed,
   it clicks the same (now bare) point again and expects no second press.
6. Closes the window and, if the test activated the host, hides it, which
   hands activation back.

It uses no AppleScript, accessibility privileges or system-wide events.
Clicks are `NSEvent`s posted to and dequeued from this app's own queue, then
sent to its own window. There is no save data and no audio; `ConsoleSound`
is silent without a window id. Hover isn't checked: plate keys change no
visual on hover; they only show a help tooltip.

## Run

Optional, and never part of a normal test run: nothing compiles this file
unless you append it yourself, and only in a throwaway copy. It is the one
QA check that asks for activation, so run it by hand, on an unlocked GUI
session you are willing to let the test host take focus in for a few
seconds. Never in the checkout you develop in, and never alongside a game you
are playing (the host is a separate `dev.orb.activecheck.*` app with its own
container, but it does take focus).

Each run starts from a fresh temporary copy made with `mktemp`, so it never
edits your tree and never shares a path with another run; Derived Data lives
inside that copy.

```sh
repo=~/src/orbit-of-my-own            # your checkout: its working tree is never changed
rev=origin/main                       # the candidate to check (must contain QA/ActiveClick)
git -C "$repo" fetch origin           # (fetch only updates remote-tracking refs)
copy="$(mktemp -d -t orbit-activecheck)"
git -C "$repo" archive "$rev" | tar -x -C "$copy"
cd "$copy"
cat QA/ActiveClick/ActiveClickCheck.swift >> SpaceTraderTests/GameDialogTests.swift
xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$copy/DerivedData" -jobs 3 \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILENT_PREVIEW ORBIT_ACTIVE_CHECK' \
  'PRODUCT_BUNDLE_IDENTIFIER=dev.orb.activecheck.$(PRODUCT_NAME:rfc1034identifier)' \
  ENABLE_APP_SANDBOX=YES ORBIT_RELEASE_VERSION= \
  '-only-testing:SpaceTraderTests/GameDialogTests/activeCheckDestructiveClickActsOnceInAnActiveKeyWindow()' test
cat ~/Library/Containers/dev.orb.activecheck.An-Orbit-of-My-Own/Data/tmp/ActiveClickCheck/result.txt
cd - && rm -rf "$copy"                # the copy is the only thing changed
```

`rev` can be any branch, tag or commit that has `QA/ActiveClick`; for an older
revision, append the file from a newer copy instead. Since beta 24 the test
file has a single `Asked` helper class (the hangar's is `HangarQuestion`), so
the appended extension compiles as is; no renaming step is needed.
`ORBIT_RELEASE_VERSION=` keeps the updater off even if that variable is
exported in your shell, and `ENABLE_APP_SANDBOX=YES` keeps the host in its
container (the result is read back from there). Run it from a shell without
exported build-setting overrides. Run one active check at a time: they share the
`dev.orb.activecheck.An-Orbit-of-My-Own` container, and each run rewrites its
`result.txt` from `STARTED`. Reading that file is the only access to the
container; macOS may ask once whether Terminal may read another app's data.

Keep the trailing `()` in `-only-testing`: that is how xcodebuild selects a
Swift Testing function.

## Reading the result

`result.txt` starts with `STARTED` and lists the session state, the key
point, the inactive baseline (`events=[]` means it was held off), `isActive`
and `key` before the click, the events after the click (and after the second
click, if one was made), and a final `RESULT` line: `acted once` or
`did not act once`. Any `UNAVAILABLE` line gives the reason nothing ran.

The test fails in two cases:

- the footer key wasn't found (the file then ends at the session line), or
- the host was active and key and the click didn't act exactly once.
