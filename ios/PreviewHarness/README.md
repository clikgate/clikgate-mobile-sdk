# iOS preview harness

Draws in-app message previews for the preview service with the SDK's own renderer: the same layout engine, block
components, places and overlay host an app runs, in-process in the iOS Simulator. The preview service's renderer
runner calls it; you only run it by hand to try it.

```
bin/clikgate-ios-preview-harness describe
bin/clikgate-ios-preview-harness render --jobs <batch>
```

Each job folder in `<batch>` holds `job.json` and `files/`; the harness writes `out/result.json` and
`out/frame-N.png` (or `out/error.json`). Both variants are drawn: `swiftui` hosts the place in SwiftUI as
`ClikgatePlace` does, `uikit` puts it in a UIKit view.

**Simulators.** Bottom sheets, dialogs and full-screen messages take the simulator's screen, so each phone's jobs
run on a simulator of that phone's size. Boot an iPhone SE (3rd generation) and a 430-point iPhone and name them:

```
export CLIKGATE_IOS_PREVIEW_SIMULATORS="iphone_se=<udid>,iphone_large=<udid>"
```

A job on a simulator of another size ends with `error.json` (`device_mismatch`). For a quick try of inline messages
without a simulator: `CLIKGATE_IOS_PREVIEW_DESTINATION="platform=macOS,variant=Mac Catalyst"`.

The renderer version it describes is the SDK version and the commit it was built from, so every runner of a pinned
version draws with the same code.
