# 08 — Testing Strategy

Use **Swift Testing** (`@Test`, `#expect`/`#require`) for unit and logic tests;
**XCTest/XCUITest** for UI automation (the supported path for UI tests). Design
for testability via protocols so services can be mocked without a live server or
audio hardware.

## What to unit-test (Swift Testing)

### Networking / API (`02`)
- **Request building:** correct `/rest/<method>` path, common params
  (`v/c/f=json`), and per-endpoint params; URL encoding of queries.
- **Auth:** token+salt — `t == md5(password + salt)` for known vectors; salt is
  random per request; API-key path emits the right params; password never
  appears in the URL.
- **Response decoding:** decode `Codable` models from **recorded JSON
  fixtures** (Navidrome responses for `getAlbumList2`, `getArtist`, `getAlbum`,
  `getPlaylists`, `search3`, `getStarred2`, `getOpenSubsonicExtensions`,
  error envelopes). Cover the single-vs-array and string-number quirks.
- **Error mapping:** Subsonic error codes (40/41/50/70/…) map to the right
  `SubsonicError` cases.
- **Pagination:** offset bookkeeping and exhaustion detection.
- **Transcoding params:** original vs transcode produce the expected `stream`
  URL (`format`/`maxBitRate` present/absent).

### Playback logic (`03`)
- **Queue/Up Next:** play-from-index, next/previous, reorder, remove,
  repeat/shuffle behavior — tested against a **mocked engine** (a fake
  conforming to the playback/stream-source protocols), no real audio.
- **Gapless scheduling decisions:** N+1 priming triggers at the right point;
  node role swap; teardown/release ordering (assert via the mock's recorded
  calls).
- **Position throttling:** updates emitted at the configured rate, derived from
  sample time (inject a clock).
- **Seek:** maps to source seek + position/Now Playing update.

### State & integration seams
- **`PlayerModel`** transitions (`PlaybackState` enum) on intent.
- **`NowPlayingCenter`** (`06`): given a `PlayerModel` change, the right
  `nowPlayingInfo` keys/playbackState are produced (test the mapping function,
  not the live `MPNowPlayingInfoCenter`).
- **Artwork cache** (`05`): key-by-id+size, eviction, no full-res reuse for
  thumbnails.

## Mocking approach ✅ (as implemented)

- Seams kept deliberately small:
  - `InMemoryCredentialStore` stands in for the Keychain, so `SubsonicClient`
    is constructible in tests (URL/auth construction asserted on the built
    requests — no network).
  - `PlayerModel` works with **no engine injected**: queue/transport logic is
    synchronous and engine-independent, and `handle(_:)` is internal so tests
    drive `PlaybackEvent`s directly (no `MockPlaybackEngine` needed).
  - `AudioStreamSource` is the decode seam; `DecodeContinuityTests` runs the
    *real* `ProgressiveAudioSource` against synthesized audio instead of
    mocking it.
- **Opt-in live tests** (`LiveDecodeTests`, `NavidromeLiveTests`): run against a
  real server only when `HYDROPHONE_HOST`/`HYDROPHONE_USER`/`HYDROPHONE_PASS`
  are set; skipped otherwise, so no credentials are committed and CI stays
  hermetic. **Known local-verification gap:** `xcodebuild test` does not
  forward the invoking shell's environment into the XCTest runner process on
  at least one dev machine — confirmed via a diagnostic assertion (the test
  process saw a handful of system-injected env vars, none of the
  `HYDROPHONE_*` ones the shell had). Prefixing these variables with
  `TEST_RUNNER_` when invoking `xcodebuild` successfully forwards them to the
  runner on the current toolchain (verified for `NavidromeLiveTests` on
  2026-08-26). Both opt-in suites silently no-op without runner credentials
  rather than fail, so a green `xcodebuild test` locally does **not**
  by itself prove the live paths ran — check the per-test duration (a
  near-zero duration means it skipped) or verify by compiling the client
  source standalone with `swiftc` (inherits the shell environment directly)
  as was done for #22. Wiring the `HydrophoneTests` scheme's Test-action
  environment variables would fix this properly; tracked as a follow-up, not
  yet done.
- **Network-behavior seam** (`NavidromeClientNetworkTests`): a stubbed
  `URLProtocol` (`NavidromeMockProtocol`) registered on a per-test
  `URLSessionConfiguration.ephemeral`, so it never touches the network or
  other tests. Used where request-building assertions alone can't reach the
  behavior — token-cache reuse across calls, expiry-triggered refresh,
  credential-change invalidation, and one-retry-only 401 handling all need a
  full request/response cycle with a controllable server. The suite is
  `@Suite(.serialized)`: its tests share one static mock-protocol state (by
  design — it stands in for one real server across a session), so they'd race
  each other under Swift Testing's default parallel execution.

  The song-index regression for #86 checks the actual outgoing `missing=false`
  query on the first page, two later pages, and a 401 retry. It verifies all
  1,001 fixture records are returned across those pages. The opt-in live
  song-index test also compares the result count with an independent
  `/api/song?_start=0&_end=1&missing=false` response's `X-Total-Count`.

  The same serialized network seam covers `LibraryModel`'s composer roster:
  the first load requests and stores the Navidrome roster, repeated loads are
  cached, and a library reset clears the roster and its loaded state.

## Current suite (Swift Testing, 272 test cases; 288 executions including parameters)

One suite per area, named after what it covers. `CLAUDE.md` sets the bar for
adding a test: it guards against data loss, a playback or sync failure, a leaked
password or login, or a bug that already happened. The 2026-12-26 audit applied that rule to the whole suite
(see `PROGRESS.md`). Extend an existing test before adding a new one.

The opt-in suites are `LiveDecodeTests`, `NavidromeLiveTests` and
`ComposerSongLiveTests`. They pass without running when no server is configured.

`CredentialScopedCacheTests` covers the cache shared by both library walks and
the login token: reuse, credential changes, coalescing, invalidation, and late
completions. The suites for each walk check only their own wiring.

`EndpointGoldenTests` is the one place that pins request parameters.

`KeychainCredentialStoreTests` saves, replaces, loads, and clears a fake login in
the real Keychain (#179). It uses a new throwaway service name each run, and
stops before any Keychain call if that name could be the real one. It deletes its
item even when it fails. **Never run a test against `app.hydrophone.credentials`:**
that is the saved login. A second test checks that the app still uses that name,
without touching the Keychain.

The app is the test host, so it starts up during every test run. Debug builds
notice this and start with an empty in-memory login, so the host never looks up
the saved login or connects to the real server (#196). A third test checks this.
The live tests are not affected: they build their own login from the environment.

`FlacStreamingTests` streams a generated FLAC file through the real decoder in
small chunks. It checks that decoding does not stop partway. It also checks that
a seek in an untranscoded track starts on the exact frame, using a seek point
inside a decoded buffer.

`DecodeContinuityTests` streams generated audio through the real decoder in small
chunks. AAC is checked for jumps between samples. WAV and AIFF are lossless, so
every decoded sample must match the original, at full length and in buffers of
about one second. The WAV and AIFF chunks end partway through audio frames.

`PlayerQueueTests` checks when a play is counted (#181): at half of a short
track, at 4 minutes of a long one, once per play, and never under 30 seconds. It
turns play reporting on through the in-memory argument domain, so the saved
`scrobbleEnabled` setting does not affect the result and is not changed. The
report stream ends only when no report is still being sent, so a count of zero
is final.

`PlayQueueTests` covers saving and restoring the play queue. One test holds an
older save open, skips to the next track, and checks that the newer save still
lands last. It was observed failing with the wait between saves removed.

`ReadAheadFeedTests` hands the download loop 4 MB of data at once, with a pretend
decoder and playback position (#185). Decoding must stay within about 17 seconds
of playback, the download must resume at about 8 seconds, and every byte must be
decoded in order. It does not cover how `PlaybackService` measures the audio
still waiting, or a real server or audio engine.

`QueueEditingTests` covers edits to Up Next. It also covers dropping several
songs that arrive out of order: into an empty Up Next, into the middle of a
filled one, and onto a playlist. The tests call the functions the drop handlers
call, and check the final queue or the song IDs in the playlist request. They do
not perform a drag, so they would not notice a handler that stopped calling its
function.

`LibrarySyncStatusTests.swift` extends `ConnectionModelNativeFeaturesTests` and
holds the stubbed server at each stage of a cold sync, a warm sync, and a server
scan. It checks the reported status at each stage, that it never blinks out
between stages, and that failure, disconnect, and a replaced connection all
leave it correct.

`PlaylistDetailViewTests` hosts the real playlist page against a stubbed server
and edits it through the row menu. It checks that late metadata cannot undo a
removal. It also checks the request each edit sends, in a playlist that holds
the same song twice: removing sends the chosen position, and Move Down sends
every song in the new order.

`TrackTableHeaderTests` renders the AppKit table and header, drives the same
divider drag loop as a user, and verifies that widening one column preserves
its neighbors while expanding the document width. It also guards horizontal
overflow scrolling and column-picker reconciliation.

`TrackTableAutosizeTests` double-clicks real rendered header dividers. An
offscreen-widest-row case proves the same target width is reached from both a
too-narrow and too-wide starting width without creating its row view. A normal
FLAC case guards compact Quality-badge fitting, and a last case guards per-view
width restoration after recreating the table.

`LibraryModelComposerSongsTests` covers native-to-`Song` metadata parity,
work joins and source ordering, a 600-song/two-page composer with zero
`getSong` calls across repeat loads, and current favorite timestamps overriding
stale native records. `NativeSongMappingTests` covers sparse records, native
zero/empty values matching Subsonic omission semantics, partial ReplayGain,
invalid dates, unrepresentable durations, and individual credit names.
The request and metadata regressions were observed failing before the
corresponding fixes.

`LibraryModelGenrePaginationTests` uses a serialized URL-protocol seam to
verify that a 1,003-song genre requests exact `(count, offset)` pages `(500, 0)`,
`(500, 500)`, and `(500, 1000)`, preserves order, and stops there. It also
verifies that a short first page makes exactly one request. Both were observed
failing against the former 100-song request.

`SubsonicAllSongsTests` drives real Subsonic envelopes through a serialized
`URLProtocol` seam. It covers exact page exhaustion and response ordering,
no gaps/duplicate ids, credential snapshots, stale `LibraryModel` completions,
scan invalidation, repeated-page progress guards,
random-sample fallback for rejected, empty, or later-failing walks, and
first-page/partial-library publication before delayed later pages finish, and
retrying after both a later page and the random fallback fail.

`TrackTableLargeLibraryTests` renders the real AppKit-backed track table and
covers saved-sort precedence and a deep saved scroll offset that waits through
partial rows before restoring.
Regressions cover user-scroll cancellation of a pending restore (gesture/
scroller and legacy mouse notifications), plus selected-song/playback identity
through incoming sorted pages and final Work metadata enrichment.

`ColumnBrowserSelectionTests` renders the shared column-browser pane and
sends a complete AppKit mouse-down/up click to each All row. It verifies
that an existing selection clears and another item remains selectable.
The original nil-tag implementation was observed failing the reset assertion;
the concrete empty-string tag passes.

`ColumnBrowserLibraryTests` hosts the complete browser against a hermetic HTTP
fixture: 1,003 songs with an artist/album/composer absent from the first 500
rows, a 503-track composer, real cascading pane clicks, restored genre and
downstream selections after view recreation, delayed A → B → A responses,
and All Genres during an outstanding request. The stale-A regression failed
with the original genre-name-only guard and passes with the request generation
guard. Its selection defaults are isolated, and standard browser table preferences are saved and restored.
An injected `AppModel` graph supplies the required environment without changing
process environment variables, configuring shared artwork/media services, or
restoring a server queue. Normal launch still performs the
same startup wiring through `AppModel`'s convenience initializer.

Artwork-test fixtures drain their cache work before invalidating the URL
session and removing temporary files. Teardown stops holding both current
and newly arriving protocol requests, drops its cache ownership, and awaits
release by active workers. This fixes the reproduced full-suite crash from
an artwork retry creating a task in an already-invalidated session; production
artwork scheduling remains unchanged.

`ComposerSongLiveTests` requires `HYDROPHONE_COMPOSER_LIVE=1` in addition to
the three connection variables above, and a library with 500+ Bach and
Beethoven tracks. It counts the actual resolution requests, checks a cached
repeat, then makes separate verification-only `getSong` requests for three
rows per composer to compare metadata and artwork bytes (not merely an
HTTP-200 placeholder). It logs counts, timings, and mismatch field names,
not credentials or track ids; failed cache comparisons do not dump rows.
Run this suite serially (`-parallel-testing-enabled NO`), without a second
app doing a cold index walk; a no-op without its opt-in environment is not
live evidence.

`ConnectionModelNativeFeaturesTests` covers #26's native-feature-detection
probe and library invalidation on disconnect or changed credentials. Same seam as
`NavidromeClientNetworkTests` (a stubbed `URLProtocol`, `@Suite(.serialized)`)
but with its own mock-protocol type (`ConnectionProbeMockProtocol`) so the two
suites' shared static state can't race each other — this suite has to stub
both `SubsonicClient`'s `/rest/...` calls and `NavidromeClient`'s native ones
in the same test, since `ConnectionModel` drives both.

The connection-probe, composer-song, genre-pagination, and WorkInfo mock
protocols explicitly mark their asynchronous `startLoading` task closures
`@Sendable [self]`; the protocol types already conform to
`@unchecked Sendable`, with shared mutable response state isolated in actors.
This keeps the full suite compiling with Swift 6.3.3.

`ArtworkCacheTests` uses its own ephemeral URLSession and temporary disk
directory to verify visible requests are not queued behind speculative work,
obsolete prefetch windows are replaced or cleared, shared visible loads are
not cancelled, alternate per-song fetch ids retain album-identity reuse, and
cache reuse and measured-size selection remain correct.

Both artwork suites share `artworkBecomes`, which waits up to 30 seconds and
returns as soon as the work is done (#174). To check that something was **not**
requested, `ArtworkCacheTests` waits for the cache to finish all its work instead
of pausing for a fixed time.

`ArtworkLifecycleTests` hosts real `ArtworkView` instances in offscreen AppKit
windows while stubbing only HTTP. Rendered regressions prove placeholder-to-
ready observation, the exact bounded-recovery request count, nil-to-value and
old-to-new fetch-id transitions under one cache identity, stale request/session
retirement in memory and on disk, and two visible consumers joining one held
prefetch request. These deterministic tests do not replace the real-server
artwork check.

`ExpandedTrackColumnsTests` drives the real AppKit table-sort delegate path
and verifies missing Date Added, Last Played, Plays, and Sample Rate values
remain last in both ascending and descending order.

`WorkMovementTrackColumnsTests` covers #46's ascending/descending sorting and
saved native-column filtering/restoration across capability transitions,
including edits made while native columns are hidden.

`TrackTableKeyboardTests` covers Return/Enter, Space, and the #77 Get Info
shortcut: ⌘I works with Caps Lock on or off. The Caps Lock case
was verified failing before the modifier-filter fix and passing afterward.

`ListScrollMemoryTests` hosts a real SwiftUI List/AppKit table to cover saved
row restoration after recreation, continued scrolling without snap-back,
unchanged selection, delayed row loading, first/missing saved IDs, returning
to the top, and row insertions before the saved artist. All four tests fail
when the native bridge is replaced with `scrollPosition(id:)`, which does
not report/restore this List's rows on the verified macOS runtime.

`SongPresentationTests` covers unchanged and same-ID changed publication,
session reset, per-collection sort reuse, and browser dependency/cascade
results. `TrackTableLargeLibraryTests` also recreates Songs around an unrelated
table and verifies the model-owned sort is reused, plus same-ID metadata
updates. The native browser pane keeps the existing real mouse-click suite;
an added test drives arrow selection and Space and checks native type-select
strings. Live timing evidence for #157 is recorded separately in
`157-songs-navigation-measurements.md`; these correctness tests do not assert
machine-dependent timing limits or imply the performance target has passed.

## UI tests (XCUITest) ⏳ (target not yet created)

- Planned smoke flows: configure server (mocked via launch-argument stub),
  browse a library, play a track, scrub, next/previous, create/reorder a
  playlist, search.
- Interim: end-to-end flows have been verified by driving the real app
  (computer-use) against a live Navidrome — see `PROGRESS.md`.

## Manual verification checklist (hardware-dependent)

These can't be fully automated — verify by hand each release. Status as of
2026-07-07:
- [x] Now Playing widget shows correct title/artist/album/artwork + elapsed
      (M3/M7, live-verified).
- [x] Media keys (F7/F8/F9) and Control Center transport control the app
      (hardened + verified during the M7 media-keys pass).
- [x] **Gapless**: Abbey Road medley, human-confirmed seamless (2026-07-03).
- [x] Output-device switch mid-track recovers cleanly (USB DAC, 2026-07-05).
- [x] Route changes: pinned-device vanish → fallback, replug → re-pin
      (2026-07-05). AirPods specifically untested; same recovery path.
- [x] App doesn't sleep/App-Nap mid-track (`beginActivity` held during
      playback; long sessions observed without throttling).
- [x] State restoration: relaunch restores section, panel/browser visibility,
      browser selections, table sort, and scroll offset (2026-07-07).
- [x] Light/Dark verified (dark in daily use; light via per-app Aqua
      override, 2026-07-07). VoiceOver semantics verified via the AX API
      (sliders expose value + increment/decrement; favorite buttons expose
      state-aware labels + AXPress); keyboard: table arrows/⏎, letter
      type-select, Space play/pause from focused track tables and Lists, ⌘F,
      transport and view shortcuts. Remaining by hand: increased-contrast and
      reduce-transparency spot checks (system-settings toggles), a full
      VoiceOver listening pass.
- [ ] Liquid Glass appearance on macOS 26 — **blocked on a Tahoe machine**
      (dev machine runs macOS 15); standard-controls-only design means low
      risk. Clean native look on Sequoia verified.
- [x] Memory stable over a long listening session — leak audit 2026-07-07:
      zero app-code leaks; footprint declines during playback.

## CI 🔶 (unit job ✅)

- ✅ Unit tests run on every push to `main` and every PR:
  `.github/workflows/tests.yml` (macOS 15 runner, newest installed Xcode
  selected at runtime, `CODE_SIGNING_ALLOWED=NO`; `LiveDecodeTests`
  self-skip without env credentials).
- ⏳ Build the signed MAS artifact in a release job (see `07`) —
  `scripts/release.sh`/`publish.sh` remain local.
- (Adjacent: `.github/workflows/pages.yml` deploys the website on release —
  see `07`.)
