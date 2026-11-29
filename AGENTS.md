# mise-xcode

A mise plugin, written in Lua, that selects Xcode versions and installs missing ones with xcodes. mise runs plugins on Lua 5.1, so the code and its tests stay within Lua 5.1.

- `hooks/`: the entry points mise calls, such as `PreInstall` and `EnvKeys`.
- `lib/`: `xcode.lua` finds and selects Xcode, `install.lua` downloads and sets it up.
- `tests/`: run with `mise run test`.

Before calling a change done, run `mise run test` and `mise run lint`, and both must pass.

mise's `http` functions can't run inside `pcall` in Lua 5.1. Call them outside it, and wrap only what comes after, such as decoding. The fake Mac behaves the same way, so tests catch it.

## Tests

Tests check what people using the plugin can see: what a hook returns, what it prints, the commands it runs, and its errors. They keep passing when the code is reorganized and fail when that behavior breaks.

- Run hooks the way mise does, with `world:hook("PreInstall", ctx)`. Don't test private helpers. Rules that read best as a table of examples, such as the ways a version can be written, can be tested through the module function that holds them.
- `tests/support/mac.lua` fakes mise's modules and the Mac behind them, and fails on commands it doesn't know. When the plugin needs a new command, model what it does on a real Mac. Never add a hook, flag or export just so a test can reach it.
- Write expected values by hand from the requirement, never copied from the code's output.
- Add a test only when it catches a credible mistake the existing tests miss.
- A bug fix starts with a test that fails for that bug. If no practical test can show it, say how the fix was checked instead.
- Check that a new test can fail: break the behavior it protects, watch it fail, then restore the code.
- No real network, downloads, timers or sleeps.

Downloading a real Xcode and signing in to Apple aren't tested here, since they need an Apple ID. The fake Mac covers how the plugin drives them.

## Writing

The plugin's messages and the README are read by people and agents alike, and what serves one serves the other: plain, short and exact.

- Say what to do, not how the plugin works inside, and don't claim more than we know. "Should" and "may" are often right.
- An error says what went wrong, such as "Failed to download Xcode 27.2.0 (27B52) with `xcodes`.", then what to do on the next line. Name Xcode as version and build, and put commands, options and paths in backticks.
- Messages don't use contractions. The README does.
- Never write "Xcodes", which reads as the xcodes tool. Don't start a sentence with a lowercase name such as mise or xcodes.
- Keep "platforms" and "components" for those options.
- When a message changes, update its tests, and its heading in the README's Troubleshooting, which quotes errors exactly.
