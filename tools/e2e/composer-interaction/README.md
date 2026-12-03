# Chief Bar and composer interactions

This macOS replay starts the production Runtime in a disposable profile and
mounts Chief Bar through its workspace client. A scripted Claude stdio peer
issues a URL elicitation, a required question and a tool permission request
in separate executions. For each waiting execution the replay checks that
the Bar has one hit region and exposes no request actions. It presses Stop
through the macOS accessibility API and checks that the same execution is
interrupted. The same visit checks
attachment ownership with the Go collector and exercises both Send and Return
before and after shortening an oversized Agent or Chief message. A focused
native editor exercises typing, selection, Undo, Redo and the empty editor
after an accepted send. During a rejected send the replay drives the AppKit
text client through marked text and a Chinese candidate. It checks the native
body, caret and reopened draft after Undo and Redo in `editor-history.json`.
The [Chief input replay](../../../demos/moku-panel-transition/README.md#chief-input-replay)
checks draft recovery from disk and the UTF-16 limits on serialized messages.

The mounted Agent editor accepts a literal `@` in the middle of a draft. The
replay checks the caret after an emoji, the visible Send action and the absence
of a directory list. It continues typing and checks the saved draft and the
exact text part captured at Send in `agent-input.json`. It also resizes the
input to 244 and 720 pt, checks the text and Send button positions, and checks
that the same focused text view keeps its selection.

The driver also calls `workspace:list-known-directories` over protocol 11 and
checks that the Runtime returns an empty JSON array to older desktop clients.

Build the Runtime and desktop modules from the same checkout. Run in a macOS
graphical session with Accessibility access for the native replay helper, under the shared verification leases acquired by the driver.

```sh
python3 tools/e2e/build.py --go ./scripts/go.sh
xcrun swift build --package-path app/macos --product Chief
python3 tools/e2e/composer-interaction/run.py --runtime .build/e2e/chief-runtime --output /private/tmp/chief-composer-results
```

The output includes the observed execution and request IDs in `interruptions.json`,
the service and Dock logs, and the native replay isolation receipt.
