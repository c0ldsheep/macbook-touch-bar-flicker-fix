# Does the Intel Touch Bar stop flashing when you step away?

This is a voluntary test for Intel/T2 owners with tbkeep 1.3.1. If flashing is uncomfortable, stop immediately. You can report timing without filming it.

## Before you start

Run `tbkeep version` and `tbkeep`. Continue only if the version says **1.3.1** and the backend says **Intel/T2 USB HID**. Note your current level and dim setting. If you see “paused”, select a comfortable fixed level before testing.

Keep Terminal open. **If the bar stays dark, run `tbkeep auto`** using the physical keyboard. If that fails, restart and report the problem. Skip further tests until the bar recovers.

## Try one change at a time

| Command | What to look for |
|---|---|
| `tbkeep dim hold` | When the bar would normally dim, does it stay at your brightness and then switch off about 15 seconds later, without flashing? |
| `tbkeep dim fade` | After about 59 seconds with no input, does the bar go dark without 15 seconds of flashing? |
| `tbkeep dim on` | Does the black overlay help? (One tester still saw flashing with it.) |
| `tbkeep dim off` | Returns to normal macOS dimming with your saved brightness. |

1. Leave the keyboard and trackpad untouched for 90 seconds. Note roughly when the bar would start dimming or flashing (for example 45 or 60 seconds). If the main screen sleeps first, mention that in your report.
2. Use the trackpad. Check that buttons reappear and respond. Repeat once using a physical key to wake the bar.
3. If both worked, close the lid, reopen it, unlock the Mac and check the controls again.
4. Return to your preferred mode. Use `tbkeep dim off` to keep 1.2.0 idle behavior.

## Share the result

Reply on [issue #1](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/1) or [issue #2](https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix/issues/2). A brief report is enough.

- Mac model, macOS version and tbkeep version
- Mode and brightness tested
- Time before dimming or flashing, if any
- Controls returned on trackpad, key press and lid reopen (yes/no for each)
- Any recovery step needed
- If a mode didn't help, the last few idle lines from the log. This command prints only tbkeep's own messages:

  ```sh
  grep -E "hold|fade|overlay|wake" ~/Library/Logs/tbkeep.log | tail -5
  ```

Share only the relevant output. Leave out your Terminal prompt, account name, serial number, UUID, screenshots of personal content and full logs.
