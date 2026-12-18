# How tbkeep works

These notes are for developers and anyone who wants to check the fix. Except for the Intel/T2 section, measurements were taken on a 13-inch MacBook Pro (M1, 2020) running macOS 27.

## The hardware

The Touch Bar is a 2170 × 60 OLED panel (Apple codename "summit", driver `AppleSummitLCD`). It is connected over MIPI-DSI to its own display pipe (`dispdfr`, driver `AppleMobileDispH13G-DFR`). Its brightness goes through an `AppleARMBacklight` node called `backlight-dfr`, which covers about 12 to 357 nits.

Read the live brightness with:

```sh
ioreg -r -n backlight-dfr -l | grep CurrentNits
```

## Who sets the brightness

- **CoreBrightness** (`corebrightnessd`) treats the Touch Bar as its own display. Its `CBDisplayType` is 3, while the built-in screen is 0. It has its own auto-brightness module, `CBAutoBrightnessModuleDFR`, which follows the ambient light sensor next to the camera. In a dark room (0 lux) it chose about 15 nits.
- **TouchBarServer** handles idle dimming through `DFRBrightnessClient` (DFRBrightness.framework), in steps:

  | Step | Meaning | When |
  |---|---|---|
  | 1 | Normal | While you type or touch the trackpad |
  | 2 | Dim, about 15% of the level | About 30 s without input |
  | 4 | Off | About 45 s without input |

The dim step is a fraction of the level, so raising the level can't lift the dim stage out of the flicker range. At 100% it is still only about 53 nits.

## What tbkeep changes

Through `BrightnessSystemClient` (CoreBrightness), **for the Touch Bar display only**:

- `DisplayBrightnessAuto` is set to `NO`.
- `DisplayBrightness` is set to `{Brightness: 0.60}`. The value runs from 0 to 1: 0.25 is about 98 nits, 0.60 about 219 nits, and 1.0 about 357 nits.

Through `DFRBrightnessClient`, when the dimming step becomes 2, tbkeep sets step 4 (off) with a 0.2-second fade. TouchBarServer turns the bar back on (step 1) at the next key press or touch, as usual.

The display ID comes from `-[DFRBrightnessClient getDFRDisplayID]` and is cross-checked against `CBDisplayType` on every pass. A display that reports another type is never touched, so the main screen can't be changed by mistake. If `getDFRDisplayID` is missing, tbkeep looks for the display whose type is 3.

## The background job

`~/Library/LaunchAgents/local.tbkeep.plist` starts `tbkeep run` at login.

- Every 2 seconds it re-reads the settings and re-applies the level if anything reset it.
- Every 0.5 seconds it checks the dimming step.
- It also re-applies the level when the Mac wakes.
- It logs to `~/Library/Logs/tbkeep.log`, at most 60 lines per hour per process, including failures.

During sleep or an inactive session, the timer skips enforcement. Overlapping system, screen and session events must all clear before wake recovery.

Settings live in `~/Library/Application Support/tbkeep/`:

- `mode` selects fixed brightness by default. Only Intel/T2 supports explicit `ambient` mode.
- `level` holds a value such as `0.60`, or `auto` when the fix is paused.
- `dim` holds `skip` (Apple silicon), `hold`, `overlay` or `fade` (Intel/T2), or `keep` (native). With no saved setting, Apple silicon uses `skip` and Intel/T2 uses native idle handling.

At startup tbkeep checks required private selectors. If a future macOS removes any of them, `tbkeep run` exits with status 0. The LaunchAgent's `KeepAlive` → `SuccessfulExit = false` rule means it is not restarted, and recovery may require a restart.

## Measurements

| Setting | Measured | Flicker |
|---|---|---|
| Auto-brightness in a dark room (0 lux) | 14.8 nits | Yes |
| 25% | 98 nits | Yes |
| 60% | 219 nits | No |
| 100% | 357 nits | No |
| Dim step at 60% | 32 nits | (skipped by tbkeep) |
| Dim step at 100% | 53 nits | (skipped by tbkeep) |
| Off | panel power off | No |

What we observed:

- The flicker was worse in cold weather. In warm weather it still appeared at low brightness in a dark room.
- The charger made no difference.
- Flicker started after login on the test Mac. We did not isolate the startup event responsible.

## Things that don't help

- `DFRSetStatus()` in DFRFoundation only starts or stops the legacy Touch Bar simulator on current macOS. We checked its disassembly.
- Touch Bar "disabler" apps unload ControlStrip so the bar shows black, but the panel stays powered. Most of them need System Integrity Protection turned off.
- `sudo pkill TouchBarServer` just restarts the server.

## Bug reports

Please include the output of `tbkeep version` (the Mac model and macOS version) and `tbkeep`, and say what you see on the Touch Bar.


## Intel/T2 backend

When no CoreBrightness Touch Bar display is available, match Apple USB HID backlight VID/PID `05ac:8102`, usage `ff12:1`. Report 4 supplies the milli-nit range and automatic mode; report 3 selector 2 sets absolute milli-nits after disabling automatic mode. Writes are checked by readback. Percentages interpolate the reported nit range. Pause/uninstall restore automatic mode, power step 1, and factor 1000.

### Ambient brightness

On Intel/T2, `tbkeep ambient N` saves the floor in `level` and selects `ambient` in `mode`. Every two seconds the agent reads the ambient light sensor. It uses the floor below 10 lux and interpolates logarithmically to full brightness at 1,000 lux. Changes are limited to five percentage points per check unless the floor requires more. Sensor read failures fall back to the floor. The agent leaves the firmware brightness curve unchanged. A plain numeric command always selects fixed brightness, preserving 1.2.0 behavior.

### Idle behavior

The optional Intel/T2 mode `tbkeep dim fade` checks for normal power and full scaling after 59 seconds of inactivity. It sends HID report 1 directly from step 1 to 4, skipping step 2. On input it restores step 1 and factor 1000, then checks the result. A `wake-pending` file lets the agent recover after a restart. Sleep defers restoration until wake. An explicit `dim off` preserves native handling.

The opt-in Intel/T2 mode `tbkeep dim hold` watches HID report 1 between 10 and 180 seconds of inactivity. It checks every 12.5 ms within 600 ms of 30, 45 and 60 seconds and the last observed dim time. Elsewhere it checks every 50 ms initially and every 100 ms after learning the timing. These times only adjust sampling frequency. A hardware transition is required for a write. A changed timeout can briefly expose the dim stage. Timing is learned in memory and resets when the process restarts. It requires a normal reading first. When macOS requests step 2 at factor 150, the agent confirms manual control and rechecks the report and inactivity before requesting step 2 at factor 1000 once. After three consecutive read errors it releases the handle and waits for the next half-second check. It stops polling on dim, off or suspension and never retries a write during the same idle cycle. It issues no wake command. Polling can miss a transition or allow a brief brightness dip. A final race with macOS remains possible because the read and write are separate.

On MacBookPro15,2 with Sequoia 15.8.3, a one-shot probe saw step 2 at 60.02 seconds, confirmed factor 1000 at 60.03 seconds and observed native step 4 at 75.02 seconds. This verifies report values only. Visible flicker and wake behavior need separate testing.

With `tbkeep dim on`, the agent presents a black modal NSTouchBar after 59 seconds without input, just before the fade observed at 60 seconds on MacBookPro15,2. Other systems may have different timing. The overlay leaves hardware power management to macOS. It checks for input every 50 ms while visible and has no timed reveal. Input, sleep, session changes, `dim off` and `auto` dismiss it. If the private AppKit methods are unavailable, native dimming continues.
