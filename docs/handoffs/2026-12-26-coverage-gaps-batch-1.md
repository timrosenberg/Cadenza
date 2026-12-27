# Coverage gaps, batch 1

Tim authorized five sub-issues of #177 to run in parallel on 2026-12-26, with
one agent, worktree, branch and PR for each. Each agent stops when its PR is
open. No merge is authorized.

| Issue | Deliverable | Primary file | Depends on |
| --- | --- | --- | --- |
| #178 | Playlist reorder and remove send the right songs and positions | `HydrophoneTests/PlaylistDetailViewTests.swift` | None |
| #180 | An older queue save cannot overwrite a newer one | `HydrophoneTests/PlayQueueTests.swift` | None |
| #181 | Plays are counted at the right time, once | `HydrophoneTests/PlayerQueueTests.swift` | None |
| #182 | WAV and AIFF decode without gaps or clicks | `HydrophoneTests/DecodeContinuityTests.swift` | None |
| #183 | Seeking in untranscoded tracks starts at the right sample | `HydrophoneTests/FlacStreamingTests.swift` | None |

## Overlap

- No two branches own the same test file. #183 uses `FlacStreamingTests` so that
  it stays clear of #182.
- Every branch edits `docs/PROGRESS.md` and `docs/08-testing.md`. Expect a
  conflict in `docs/PROGRESS.md` on each merge after the first. Keep both entries.
- The intent is tests only. A branch that has to change app code says so in its PR.

## Running the checks

The tests run inside the app and share its saved settings, so only one test run
happens at a time. Parallel runs could also set off the artwork cache timeouts
in #174.

## Suggested merge order

#178, #180, #181, #182, #183. Nothing depends on this order. #178 goes first
because it covers the most serious risk and carries this note.

## Not in this batch

#179 and #184 change app code and need Tim's check by hand. #185 and #186 share
`PlaybackService` and start with a decision about automation.
