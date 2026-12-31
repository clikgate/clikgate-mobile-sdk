# Guidance fixtures

Signed guidance messages (tooltip, spotlight, coach marks) and the answers of the guidance routes, produced by the
Clikgate API's own code in a test run. Nothing here is written by hand.

## What is here

`index.json` holds:

- `generated_at`: use it as "now" in tests.
- `public_keys`: the shared test keys of `../signing`.
- `messages`: per kind (`tooltip`, `tooltip_auto`, `spotlight`, `coach_marks`) the id, version, format, screen and
  anchor names.
- `manifest`: the guidance list as served (`status`, `etag`, `body_text`) and the status of a not-modified answer.
- `engage_manifest`: the in-app messages list of the same app, which carries one message of its own.
- `switch_off`: the answer once guidance is switched off for the app.
- `anchors`: the answers to an anchor report with a test key and with a live key.
- `events`: a batch of guidance events and the API's answer to it.

Read every `body_text` as bytes and verify signatures over the `signed` strings as they stand.

## Regenerating

See `../rich-push-fixtures/README.md`: one generator writes both folders.
