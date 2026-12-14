# tbkeep 1.3.0 · Intel Touch Bar idle controls

If your Intel Touch Bar flashes for about 15 seconds after you stop typing, try `tbkeep dim fade`. If the brief fade still flashes, try `tbkeep dim on` for a black overlay. Use `tbkeep dim off` to restore native dimming. Both modes are experimental and assume idle dimming begins around 60 seconds.

- Upgrading from 1.2.0 keeps the existing fixed level. Intel uses native idle behavior until you choose a mode. Apple silicon keeps its existing dim-skip behavior.
- Intel/T2 owners can choose `tbkeep ambient 60` to follow room light above a 60% minimum. Use `tbkeep 60` to switch back to fixed brightness.
- The helper retries failed wake attempts and defers work while the screen, Mac or session is asleep. The installer backs up the previous installation during an update.
- If the Touch Bar stays dark, run `tbkeep auto`. If necessary, restart. Please read the [Intel test guide](INTEL-TESTING.md) before trying these modes.

Thanks to [@tanner02](https://github.com/tanner02) for the Intel implementation, @CartoonChess and @beassaw-collab for the idle reports, and @Jianan-Li and @kkindasara for the initial Intel report and testing.

Builds for both CPU architectures and simulations on Apple silicon are covered by `bash tests/run.sh`. Physical Intel idle timing, overlay behavior and sleep recovery still need confirmation.
