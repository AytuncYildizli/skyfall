# Security

Skyfall's security story is a boundary, not a service: one Mac, one model,
nothing leaving it except model downloads.

## The local-only boundary

- **Inference is local.** The model runs in-process through `liblitert-lm.dylib`
  (Apple Neural Engine decode, GPU vision encoder). There is no server, no
  HTTP client and no subprocess on the hot path; the only network use is the
  onboarding download of the model files.
- **Loopback only.** Anything that could talk to an inference endpoint is
  pinned to loopback or in-process; a non-loopback endpoint is rejected.
- **Nothing leaves the machine.** Screen frames, prompts, transcripts and
  action logs stay on the Mac. The app never appears in its own screen
  captures (both panels are `.sharingType .none`).

## Permissions

| Permission | Why | If denied |
|---|---|---|
| Accessibility | Walk the frontmost app's AX tree | `--tree-file` fixtures still work; the live tree does not |
| Screen Recording | Capture frames for vision grounding | Vision grounds nothing; the tree path still works |
| Microphone | The voice path (optional) | Typed requests still work |

## Model integrity

- Every downloaded artifact is verified against the SHA-256 pinned in
  `config/models.lock` (onboarding) or `config/runtime.lock` (release builds);
  a mismatch deletes the file and reports.
- The app bundle is Developer ID signed with the hardened runtime and
  notarized; `spctl --assess` + `stapler validate` on a downloaded DMG prove
  the bundle and its ticket (docs/RELEASING.md, "Verifying a downloaded
  build").

## Confirmation gate

Irreversible words in a task or an element label (`delete`, `submit`,
`empty trash`, …) set `needs_confirmation`; the cascade reports it and never
auto-acts, whatever the confidence.

## Reporting

Open an issue, or email the maintainer for anything you would rather not
disclose publicly. Reports about the model boundary (an endpoint that leaves
loopback, a frame that leaves the machine, a download whose checksum is not
verified) are the most interesting ones.