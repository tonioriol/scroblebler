Please make it simple, elegant and NEVER overengineer. I want straightforward implementation that any human can read sequentially.

use conventional commit format with a SINGLE LINE MESSAGE. DO NOT COMMIT UNLESS REQUESTED. run tests before committing.

Always ask yourself if what you are about to commit is the best way to do it? Best long term maintainable clean architecture? AND SIMPLEST possible way to achieve the goal. not the implementation but the architecture.

system has BSD sed: `sed -i '' 's/old/new/g'`

## Build & Run (no Xcode project)

```sh
# Run tests
make test

# Build build/Scroblebler.app (add CONFIGURATION=release for a universal release build)
make app

# Check signature, architectures and minimum macOS of the built app
make verify

# Launch the fresh build
pkill -f "Scroblebler.app" 2>/dev/null; sleep 1
open build/Scroblebler.app

# Tail logs (real-time)
log stream --predicate 'subsystem == "com.tonioriol.scroblebler"' --info --debug

# Show recent logs (last N minutes/seconds)
log show --predicate 'subsystem == "com.tonioriol.scroblebler"' --info --debug --last 5m

# Filter logs by keyword
log show --predicate 'subsystem == "com.tonioriol.scroblebler"' --info --debug --last 5m 2>&1 | grep -i "backfill\|error\|scrobble"
```

The launch commands above also kill the installed app, and the build shares its database (`~/Library/Application Support/Scroblebler`), preferences and Launch at Login, and activates itself on launch. To check UI without that, render the views in an off-screen `NSWindow` from a temporary, uncommitted test run under `CFFIXED_USER_HOME` (as `make test` does). That variable doesn't redirect `UserDefaults`: `.standard` (so `Defaults.shared` too) and `UserDefaults(suiteName:)` still write to the real `~/Library/Preferences`, `.standard` under the test runner's domain. Clicks only reach SwiftUI after `orderFrontRegardless()` at off-screen coordinates, which doesn't take focus.
