# tbkeep 1.3.1 · Intel Touch Bar dim hold

If your Intel Touch Bar still flashes for about 15 seconds after you stop typing, even with 1.3.0, try `tbkeep dim hold`. When macOS starts dimming the bar, tbkeep keeps it at your brightness instead. About 15 seconds later macOS switches the bar off as usual. Hold doesn't use a timer, so it also works on Macs that start dimming at 45 seconds instead of 60.

- **New: `tbkeep dim hold`** (Intel/T2, opt-in). It watches the Touch Bar's own dimming signal while you're idle and acts only when macOS starts dimming. It sends no power or wake commands.
- **Why:** 1.3.0's `dim fade` waits for 59 seconds. On a Mac that dims at 45 seconds that is too late, and one tester still saw flashing in every 1.3.0 mode.
- **Ambient mode** now pauses while the bar is dimmed or off, so it never brightens a sleeping bar.
- **Safer updates:** the installer checks that the new background job keeps running before it removes the backup, and restores the previous version if it doesn't.
- **More recovery:** brief read errors no longer stop the hold. `tbkeep auto` saves "auto" only after the Touch Bar accepts it. Closing Terminal during `tbkeep try` restores your previous settings. If uninstall can't restore the bar, it restarts the helper instead of half-removing it.
- **Unchanged:** `tbkeep 60` still means fixed brightness, Intel keeps native idle behavior until you choose a mode, and Apple silicon brightness and idle behavior are the same as in 1.3.0.

Thanks to [@tanner02](https://github.com/tanner02) for implementing hold and the other fixes in his fork, [@f-io](https://github.com/f-io) for suggesting the dim-signal approach, [@beassaw-collab](https://github.com/beassaw-collab) for finding the 45-second timing, [@CartoonChess](https://github.com/CartoonChess) for testing every 1.3.0 mode, and [@kkindasara](https://github.com/kkindasara) for confirming `dim fade` and reporting the lid-open flash.

`bash tests/run.sh` builds both CPU architectures and runs simulated tests, including hold at 45 and 60 seconds. On an Intel MacBookPro15,2, Tanner saw the hold take effect 10 ms after macOS started dimming, and macOS still switched the bar off on time. Whether this removes the visible flashing on other Intel Macs still needs your reports.
