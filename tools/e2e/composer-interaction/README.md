# Fieldless Claude questions in Chief Bar

This macOS replay starts the production Runtime in a disposable profile and
connects a mounted Chief Bar through its normal workspace client. A local
Claude stdio peer supplies two URL elicitations. The replay presses the public
Decline and Cancel buttons through the shared native replay helper. The helper queries and presses the mounted buttons through the macOS accessibility API. It
checks the original thread, distinct executions, displayed question and native
response for each, then waits for the service to finish that execution. An
ordinary required question and a tool permission exercise their original answer
and tool-use identities. The same visit reopens persisted drafts, checks
attachment ownership with the Go collector and exercises both Send and Return
before and after shortening an oversized Agent or Chief message. A focused
native editor exercises typing, selection, Undo, Redo and the empty editor
after an accepted send. During a rejected send the replay drives the AppKit
text client through marked text and a Chinese candidate. It checks the native
body, caret and reopened draft after Undo and Redo in `editor-history.json`.

The Agent editor loads directories from the local Runtime. The profile has
1,024 single-line Claude histories. The replay changes one history between
visits, selects the matching folder with Tab and checks the UTF-16 caret.
It also resizes the mounted input to 244 and 720 pt, checks the text and Send
button positions, and retains the same focused text view and selection.
`completion.json` records elapsed time from inserting each `@` to observing
the candidate button with a nonempty accessibility frame in the mounted Dock.
The panel sits offscreen and the observation is polled every 10 ms.

Build the Runtime and desktop modules from the same checkout. Run in a macOS
graphical session with Accessibility access for the native replay helper, under the shared verification leases acquired by the driver.

```sh
python3 tools/e2e/build.py --go ./scripts/go.sh
xcrun swift build --package-path app/macos --product Chief
python3 tools/e2e/composer-interaction/run.py --runtime .build/e2e/chief-runtime --output /private/tmp/chief-fieldless-results
```

The output includes the observed public identities in `responses.json`, the
peer's stdio frames in `native-responses.jsonl`, the service and Dock logs, and
the native replay isolation receipt. The peer uses local scripted responses.
