# Bounded finalization review — 6 December 2026

Scope: existing Draft #61 only. Review baseline:
`1eab896de7faec182ab2bedeeb2d576f043327ae`.
This is a source review and qualification record, not installation, distribution,
release, personal accessibility acceptance or authorization for new media writes.
The current PR description carries the exact qualification receipt for the
resulting revision; the baseline receipt below must not be promoted to a new SHA.

## Actual requirements and review boundaries

The live product brief, the Isolation section of the 6 November requirements
register and the retained Isolation-specific requirements were compared with the
original production sources, test sources, workflows and capability matrices.
No replacement registry or foreign task/controller change is introduced.

| Requirement / review area | Source and evidence | Status / remaining boundary |
| --- | --- | --- |
| Independent native Win32/x64 component | SDK pin, project/probe exclusion, native builds and probe-free load/package gates | Software-qualified baseline; no binary delivered |
| Physical/virtual identity | physical_targets.cpp canonical/filesystem/file-ID checks; context_menu.cpp full-selection routing; original alias/null/remote/111-distinct tests | Complete mapping before delegation; third-party commands must obey the SDK target list |
| Read-only Physical Audit | physical_metadata_audit.cpp reader-only classification, UI action routing and original byte/mtime oracles | Audit never starts a writer; physical Properties remains explicit and independently guarded |
| Virtual unknown/partial/no-op | metadata_diff.cpp resolver, shadow registry/write guard, strict/unknown/STYLE cases | Unknown blocks entire mutation; only qualified STYLE skip; no-op is independently checked |
| Raw preservation | Cue token planner plus ID3/FLAC/APEv2 backends, staged physical/virtual postimages and independent byte oracles | Qualified mechanisms only; native FLAC Type-5 writer and MP4/Matroska virtual editing remain excluded |
| Rollback/concurrency | ordered SDK locks, complete source stale check, verified backups, immediate pre-install check, installed-byte/postimage checks and recovery | Best-effort in-process rollback, not a crash/power-loss-atomic filesystem transaction; non-cooperating external writers remain outside the SDK-lock guarantee |
| UIA/MSAA/input lifetime | retained provider instances/generations, native binding/revision snapshots, GUI STA, close/sort/filter/focus/clipboard/no-effect regressions | Automated original-host evidence; personal screenreader acceptance still pending |
| Async scan ownership | shared worker state, cancellation and throttled progress | R1 below is corrected by this delta; native retest required |
| Performance/backpressure | shared-source virtual projections and 111-track benchmark; audit scan progress every 16 results | R2 corrected below; no large-owner-library latency acceptance claimed |
| Configuration / presets | native cfg defaults/apply/reset, malformed geometry/column validation and original column-state runtime tests | Native column-state/parser behavior qualified; Preferences apply/reset is source-reviewed, not a claimed personal native preset/profile round-trip |
| Maintainability / diagnostics | one physical mapper, common trusted selection snapshot, narrow storage adapters, redacted structured logs, test-only probes excluded from ordinary Release | Keep this separation; historical status documents are not current qualification receipts |
| Authentic third-party behavior | real Masstagger 1.9.3 native tests and three-component pinned co-load | Synthetic actual-host evidence only; authenticated ordinary Discogger GUI and user's Masstagger presets remain separate |
| Publication / privacy | source provenance, history triage, publication hold, artifact queries | Zero artifacts; no install, binary delivery, secrets or productive-media test |

### Confirmed review findings

- **R1 — critical asynchronous result ownership:** progress and completion used
  a reusable HWND without a scan identity. A delayed old completion could affect
  a later scan after window reuse. The delta uses a process-wide 64-bit scan
  identity, transports both halves on Win32/x64, and requires completed-worker
  publication before consuming a completion. Progress reads the current state's
  atomic counters. Original-host tests hold a genuine replacement scan, reject
  an intentionally premature correct-token completion, inject the closed scan's
  old token and a high-half-only mismatch, then release the genuine completion.
  They do not claim that Windows actually reused a numeric HWND in that run.
- **R2 — corrected component bulk-selection amplification:** Ctrl+A now
  defers repeated detail/button snapshots and selected-item UIA events until
  completion. Selection revisions and native callbacks still run, preserving
  interruption guards. One root selection-invalidation event follows the live
  detail update. The original 48-file native key regression requires exactly
  two complete snapshots (button/detail), zero for repeated no-op Ctrl+A, and
  rejection of reentrant copy/physical-editor requests during the batch.
  This bounds component snapshot amplification, not all SDK internal work or
  owner-library wall-clock latency.
- **R3 — corrected native information-tip binding:** LVN_GETINFOTIPW verifies
  the native key against the current displayed provider generation and returns
  only that cached row's tooltip. Original native callback tests reject invalid
  and valid-other-model keys at both row positions and prove restoration.

R1–R3 are corrected within the existing audit path, with no new productive
writer. Resulting exact-SHA native CI and artifact evidence is recorded in
PR61. After that receipt passes, the source is ready for the separate personal
gates below; no further feature development is justified before that feedback.
A terminal source handback is conditional on that exact CI receipt, not this
source statement alone.

## Qualified baseline and immutable partner combination

The actual baseline source above has 11 successful workflows / 17 jobs and
zero uploaded artifacts. Its receipt is in PR61. Important run IDs:

| Gate | Exact baseline run |
| --- | --- |
| SDK original-host Win32/x64 | 47634886736 |
| Isolated virtual writer Win32/x64 | 47634886738 |
| Three-component original co-load Win32/x64 | 47634886702 |
| Genuine Masstagger 1.9.3 Win32/x64 | 47634886743 |
| Full-length 111-track synthetic mix | 47634886709 |
| Fast qualification / probe-free candidate load | 47634886711 / 47634886722 |

The combination builds Discogger
`e67f9c97423e2f5a7736e91b3399ac531e05d844`, Studio
`bcf5d456cdf86fae7d986849468d78f9edb5e995`, and SDK template
`31a35947a7527826c2199491692802e3ce3d8bd7`.
The actual independent partner runs were re-read: Discogger 44274898756 PASS;
Studio Core/foobar runs 44289347342 and 44289347361 PASS.
These are immutable tested partner versions, not a claim about moving partner
Draft heads. Discogger PR26 was observed at
`b4284d4408eb615c06526ab55b12c6d2af5db029` during this review; that newer
source is not imported or silently covered by the pinned co-load receipt.
No foreign source or branch is changed to obtain this combination.

Source and actual log review confirms physical alias/null/remote boundaries,
strict/blocking/rollback, genuine Masstagger physical non-no-op and embedded-Cue
no-write/direct-guard outcomes, Discogger real SDK physical write/no-op,
native column restoration, light/dark tooltip lifecycle, virtual timing
native/MSAA default Discard and actual Enter-no-commit. This does not turn a
central OAuth health result into authenticated native GUI acceptance.

## Separate personal acceptance — NOT RUN

Before personal runtime acceptance, a separately authorized reproducible
candidate delivery must identify exact tested bytes and hashes. Current runner
binaries are ephemeral and have not been uploaded or installed. Do not rebuild
an arbitrary replacement and call it accepted.

On an explicitly authorized disposable profile/fixture copy, record host
architecture/version, screenreader/product version, DPI, theme and exact
candidate hashes, then check:

1. Native Tab/Shift+Tab order and read-only Audit row/detail announcements.
   Select first/last rows, multi-select, sort/filter, hide/restore/minimize,
   close/reopen and verify that stale results cannot target another file.
   Test Ctrl+A/Ctrl+C and ensure editing shortcuts stay local to text controls.
2. Light/dark and 100/125/150/200-percent DPI: readable row/status/detail,
   no clipped essential actions, window/column settings survive close/reopen.
   Actual multi-monitor geometry remains a personal runtime check.
3. Explicit physical Properties opens only the intended physical file(s);
   cancel it. A read-only audit, focus, scroll, filter or copy must never open
   it implicitly. Do not apply a real-media write for this acceptance.
4. Ordinary genuine Masstagger/user preset workflow and exact profile
   round-trip, only after an authorized non-private/disposable preset/profile
   copy exists. The current synthetic tests do not establish this outcome.
5. Native virtual review announces physical versus virtual scope, blocking
   differences, qualified skips and Discard/Cancel clearly. Enter/Escape must
   not commit unexpectedly. Any future productive-write/rollback exercise
   needs its own concrete authorization and recoverable disposable media.
6. Authenticated Discogger ordinary GUI/account behavior is a distinct partner
   gate; central OAuth health and SDK co-load are not substitutes.

No owner-media access, installation, binary publication or personal PASS is
recorded here. Do not ask again for the already granted bounded finalization
window; the distinct personal tests above remain unperformed.

## Completion rule

Require R1–R3 exact native CI and update the own Draft qualification receipt.
Once source is ready for the separate personal gates, stop feature work and
report terminal source handback to Portfolio through the existing task result;
Portfolio coordinates pause and any later route. At 8 December 2026 12:39 MEZ,
start no further development block/publication. Preserve the last actually
qualified SHA separately from any unqualified live HEAD. No controller,
assignment, foreign task/claim or branch change belongs to this product work.
