# Rich push fixtures

Signed notification designs, pushes and answers that the Clikgate API's own code produced, for every SDK to test against.
Nothing here is written by hand: the designs are created, published, signed and sent through the API's real routes in a
test run, and the answers are recorded as the phone receives them.

## What is here

- `index.json`: `generated_at` (use it as "now" in tests; designs are valid from then for 90 days), the app ids,
  the signing `public_keys` (the shared test keys of `../signing`), the `event_schema` that every stored event must fit,
  and the list of `cases`.
- `cases/<name>.json`: one case each. A case holds the design answer exactly as served (`design.path`,
  `design.query`, `design.status`, `design.body_text`, `design.etag`, `design.cache_control`), the push as each
  sender delivers it (`push.apns`, `push.fcm_ios`, `push.fcm_android`), the clean-up or update pushes where the
  case has them (`push.cleanup`), its ids (`ids`), and `expect`: `rich`, or the reason the notification falls back
  to its plain text (`wrong_app`, `signature_invalid`). `expect` may differ per platform
  (`{"ios": …, "android": …}`). The revoked-key cases also carry the organisation's notice and
  `expect_after_revocation`.
- `assets/<sha256>`: the pictures the designs name, byte for byte as the API serves them.

The cases cover every layout, buttons, a carousel, a countdown, Remind me later, the clean-up and update pushes,
an A/B variant sent from a business's own server, test mode, a design for another app, a changed design, and a
revoked signing key (signed by that key alone, and signed by the backup key as well).

Read `design.body_text` as bytes and verify the signature over the `signed` string as it stands. Do not re-serialise it.

## Regenerating

The files come from a generator kept with the API's build tooling. It needs a checkout of the API with its test
services running, and writes this folder and `../guidance-fixtures`. Ids, times and signatures change on every run,
so commit the whole folder together and never edit a file by hand.
