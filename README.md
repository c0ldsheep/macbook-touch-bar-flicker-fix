# MacBook Pro Touch Bar Flickering Fix

**Version 1.3.1 adds `tbkeep dim hold` for Intel/T2 Macs.** If the Touch Bar works while you type but flashes for about 15 seconds when you stop, see [Flicker after a minute](#flicker-after-a-minute). The Intel idle modes still need testing on more Macs.

**A workaround for white flashes and flicker on the MacBook Pro Touch Bar.** It's free and open source, takes about 5 minutes, and needs no admin password.

![MacBook Pro Touch Bar flickering: white flashes on the right side of the Touch Bar in a dark room](docs/touchbar-flicker.gif)

*The problem, filmed in a dark room: the right side of the Touch Bar keeps flashing white.*

## Is this your problem?

You probably have the same problem if several of these are true:

- The Touch Bar **flashes white** or flickers, often on the **right side**.
- It's worse in a **dark room** or at night.
- It's worse when it's **cold** (winter, air conditioning) and rare when it's warm.
- It **stops when the Touch Bar goes fully black** after you stop typing.
- It **stops if you shine a phone flashlight at the camera** above the screen.
- There's **no flicker on the login screen** after a restart, but it starts a few seconds after you log in.
- **Plugging in the charger makes no difference.**

## The fix in one sentence

Low brightness can trigger flicker on a worn Touch Bar. tbkeep holds a fixed brightness or, on Intel/T2, adjusts it to ambient light above a minimum you choose.

## Install

1. Open **Terminal**: press `Cmd + Space`, type `Terminal`, then press `Return`.
2. Copy these three lines, paste them into Terminal and press `Return`:

   ```sh
   git clone https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix.git
   cd macbook-touch-bar-flicker-fix
   ./install.sh
   ```

   If a window asks to install the **command line developer tools**, click **Install**. Wait until it finishes, then paste the three lines again. These are free Apple tools that build the program on your own Mac.

3. Look for `Background job: running`. The helper starts at login. If your Mac shows a different result, check `tbkeep status` before changing settings.

**Updating from 1.2.0?** Open Terminal in your original project folder and run `git pull --ff-only && ./install.sh`. Check `tbkeep version` afterward. Your brightness stays fixed unless you choose adaptive mode. On Intel, old `dim on` settings had no effect in 1.2.0. Choose a mode below to enable the new behavior.

If Terminal can't find `tbkeep`, run `"$HOME/Library/Application Support/tbkeep/tbkeep" status`. You can replace `status` with any command below.

**Optional: find the best level for your Touch Bar.** Every Touch Bar is a little different. Run `tbkeep try` and answer `y` or `n` at each step. It saves the lowest level that doesn't flicker, plus a little extra for cold days.

## Flicker after a minute

Check the **Backend** line in `tbkeep`. If it says **Intel/T2 USB HID**, try these steps with version 1.3.1. They only change what happens while you're away from the keyboard.

1. Run `tbkeep dim hold`. When macOS starts dimming the bar, the helper keeps it at your brightness instead. About 15 seconds later, macOS switches the bar off as usual.
2. Leave the keyboard and trackpad alone for 90 seconds. Then move the trackpad and check that the controls come back. Try again after closing and reopening the lid.
3. If it still flashes, try `tbkeep dim fade`. At about 59 seconds without input, the helper switches the bar straight off. This only helps if your bar starts dimming after 59 seconds.
4. `tbkeep dim on` shows a black overlay at 59 seconds instead. One tester still saw flashing with it, so try the other two first. It uses a private Apple feature that may be unavailable on some versions.
5. Use `tbkeep dim off` to return to normal dimming. **If the bar stays dark, run `tbkeep auto`** to restore native brightness and power. If that fails, restart and report what happened.

Why two modes? Macs differ. One tester's bar starts dimming at 45 seconds, another's at 60. `dim fade` uses a 59-second timer, so it is too late for a Mac that dims earlier. `dim hold` reacts when dimming actually starts. All the Intel modes are optional while we test them. [Share your results](docs/INTEL-TESTING.md) even if the fix only partly works.

On **Apple silicon**, keep using `tbkeep dim on`. It watches for macOS to start dimming, so the Intel timer doesn't apply.

## Optional adaptive brightness on Intel/T2

Run `tbkeep ambient 60` to keep the active Touch Bar at or above 60% and brighten it as the room gets lighter. The helper checks the light sensor every two seconds while active. If the sensor can't be read, it uses your minimum. Run `tbkeep 60` to return to fixed brightness. Use `tbkeep auto` to give control back to macOS without a minimum.

## Everyday commands

Brightness values range from 5 to 100. A fresh install uses 60% fixed brightness on both platforms.

| Command | What it does |
|---|---|
| `tbkeep ambient 50` | Adjusts to room light above a 50% minimum on Intel/T2 |
| `tbkeep 50` or `tbkeep fixed 50` | Holds brightness at 50% |
| `tbkeep try` | Tests fixed levels and saves the first flicker-free level plus a small margin |
| `tbkeep auto` | Pauses the fix and restores native automatic brightness and idle behavior |
| `tbkeep uninstall` | Restores native control and removes tbkeep |

### Idle behavior

| Command | Intel/T2 | Apple silicon |
|---|---|---|
| `tbkeep dim fade` | Requests a direct fade to black after 59 seconds | Unavailable |
| `tbkeep dim hold` | Keeps your brightness when macOS starts dimming, then lets macOS switch the bar off about 15 seconds later. Works whenever your Mac starts dimming | Unavailable |
| `tbkeep dim on` | Shows an instant black overlay after 59 seconds. macOS handles hardware sleep | **Default.** Requests off when macOS starts dimming |
| `tbkeep dim off` | **Default.** Keeps native dimming and sleep | Keeps native dimming and sleep |

The Intel idle modes are experimental. A brief fade may still trigger flicker. Hold keeps the bar lit at your level for those 15 seconds instead of dimming it. The overlay changes the displayed content and leaves power management to macOS.

### Diagnostics and help

| Command | What it shows |
|---|---|
| `tbkeep` or `tbkeep status` | Current mode, saved level, idle behavior, brightness and background job status |
| `tbkeep light` | Intel/T2 light sensor reading and target for the saved percentage |
| `tbkeep check` | Whether tbkeep detects the Touch Bar |
| `tbkeep version` | Version and Mac model |
| `tbkeep help` | Available commands |

## Why does this happen?

The Touch Bar has its own OLED screen. On our M1, the light sensor near the camera told macOS to dim the bar in a dark room. The flashes appeared at low brightness and stopped at higher levels. This also explains why shining a flashlight at the sensor helped temporarily.

A worn panel or its electronics could explain this pattern. We haven't identified a failed component. Other causes are possible, especially if your bar flashes at every brightness.

## What we tested

We tested on a 13-inch MacBook Pro (M1, 2020) running macOS 27. Intel support was tested by [@tanner02](https://github.com/tanner02) on a MacBookPro15,2 (13-inch, 2018/2019, T2) running macOS 15.8.2.

**1. We watched it in different situations.** That's the checklist at the top: dark vs. bright room, cold vs. warm, charger vs. battery, login screen vs. after login, and a flashlight on the camera.

**2. We measured the Touch Bar's brightness inside macOS.** In a dark room macOS had set it to about 15 nits. With a flashlight on the sensor it went up to the maximum.

**3. We set the brightness ourselves and watched for flicker.**

| Touch Bar brightness | Flicker? |
|---|---|
| About 15 nits (what macOS picks in a dark room) | Yes |
| 98 nits | Yes |
| 219 nits | **No** |
| 357 nits (maximum) | **No** |
| Off (fully black) | **No** |

**4. We measured what happens when you stop typing.** On the original M1 test Mac, after about 30 seconds macOS dims the Touch Bar to about 15% of its brightness. After about 45 seconds it turns it off. Even at maximum brightness that dim stage is only about 53 nits, which is in the flicker zone. On that Mac, tbkeep requests off as soon as it detects dimming. Intel/T2 uses a separate [idle timer](#idle-behavior).

**5. We put the controls back on the right.** At 60% on the M1, the previously flashing side remained usable with buttons restored. This was a visual check on one Mac.

## The downsides (please read)

- **Higher brightness can increase OLED wear and battery use.** Static icons can leave a faint image. Choose the lowest comfortable level that avoids flicker.
- **It's brighter in the dark.** The Touch Bar no longer dims itself in a dark room.
- **It hides the problem, it doesn't repair it.** The screen may get worse with time. If the flicker comes back (often in winter), raise the level, for example with `tbkeep 80`.
- **It uses hidden macOS settings.** A future macOS update could change them. Check the bar after updates. If it behaves unexpectedly, try `tbkeep auto` and restart. Private interfaces can change or disappear.
- **Earlier brightness tests covered** a 13-inch MacBook Pro (M1, 2020) on macOS 27, and an Intel MacBookPro15,2 (T2) on macOS 15.8.2. Other Touch Bar MacBook Pros from 2018 to 2022 may work. If yours doesn't, please [open an issue](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues) and paste the output of `tbkeep version`.

## Other things you can try

- **Flashlight trick (temporary):** shine your phone's flashlight at the camera above the screen.
- **Turn on a room light.** macOS then makes the Touch Bar brighter by itself.
- **Keep the Mac warm.** Don't let air conditioning blow on it. Don't use a hair dryer, because heat can damage the battery.
- **If the problem started recently**, try a restart and check whether it happens in Safe Mode. Avoid tools that ask you to disable System Integrity Protection.

## Repair options

Ask a technician to check the Touch Bar and its connections. If the panel has failed, replacing it or the top case may be necessary. If your battery also needs service, ask whether the quote includes a new Touch Bar. Service options vary by model.

- **Independent repair shops** can often replace just the Touch Bar screen for less, usually with an aftermarket or used part.
- **Take a video first.** The flicker may not show in a warm, bright shop, and Apple's diagnostics may not detect it.
- **Back up your Mac** before any repair.

## Questions

**Why is my Touch Bar flickering?**
Low brightness was the trigger on our test Mac. See [Why does this happen?](#why-does-this-happen)

**Is my MacBook going to die?**
Flickering alone does not predict a Mac failure. Keep regular backups.

**Is it a virus?**
This symptom alone is not evidence of malware. The brightness test cannot rule out unrelated security issues.

**Is tbkeep safe?**
Read the [source](tbkeep.m) and [installer](install.sh). The helper runs locally without an admin password. It checks the Touch Bar display type before writing brightness. Intel idle modes use elapsed time since input, without recording what you type. The main risks are listed [above](#the-downsides-please-read).

**Does it work on Intel MacBook Pros?**
Intel/T2 brightness support started in 1.2.0. The 2016 and 2017 T1 models remain unsupported. See [Intel testing](docs/INTEL-TESTING.md) for current limitations and how to help.

**How do I turn it off?**
`tbkeep auto` pauses it. `tbkeep uninstall` removes it completely.

**How does it work, technically?**
See [docs/TECHNICAL.md](docs/TECHNICAL.md).

## Search terms

MacBook Pro Touch Bar flickering, Touch Bar flashing white, Touch Bar white flashes on the right side, Touch Bar flicker fix, Touch Bar blinking, Touch Bar glitching, Touch Bar flickers in the dark, Touch Bar flickers when cold, Touch Bar flickers when dimming, Touch Bar flickers after a minute, M1 MacBook Pro Touch Bar flicker, M2 MacBook Pro Touch Bar flicker, Intel T2 MacBook Pro Touch Bar flicker, MacBook Pro 2016 2017 2018 2019 2020 2022 Touch Bar flickering, A1706, A1707, A1989, A1990, A2159, A2141, A2251, A2289, A2338.

## Contributors and acknowledgements

- [@c0ldsheep](https://github.com/c0ldsheep) created tbkeep and tested the original M1 workaround.
- [@tanner02](https://github.com/tanner02) implemented Intel/T2 brightness support, adaptive brightness, the fade, overlay and hold idle modes, wake recovery, installer checks and related diagnostics in [his fork](https://github.com/tanner02/macbook-touch-bar-flicker-fix).
- [@Jianan-Li](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/1) opened the Intel installation report. [@kkindasara](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/1#issuecomment-6688313237) tested 1.2.0 on a MacBookPro15,4.
- [@CartoonChess](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/1#issuecomment-7672754100) documented the 60 seconds of normal operation followed by 15 seconds of flashing, then [tested every 1.3.0 mode](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/1#issuecomment-7732662536). [@beassaw-collab](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/2) independently reported flicker during idle dimming and [found that some Macs start dimming at 45 seconds](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/2#issuecomment-7705457332), before the 1.3.0 timer.
- [@kkindasara](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/1#issuecomment-7809964184) confirmed that `dim fade` stops the idle flashing on a MacBookPro15,4 and reported a short flash when opening the lid.
- [@f-io](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/2#issuecomment-7777507420) suggested watching the dimming step instead of a fixed timer, and shared [an Apple silicon variant](https://github.com/f-io/mbp-flicker-fix).

## License

[MIT](LICENSE). Not affiliated with Apple. MacBook Pro and Touch Bar are trademarks of Apple Inc. Use at your own risk.
