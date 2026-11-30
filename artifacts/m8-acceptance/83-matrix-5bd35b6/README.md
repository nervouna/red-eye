# What the conversation center and scene commands cost on #86

**The shipping product still misses the 40 MiB budget.** Its two 60-second means were 43.65 and 43.24 MiB. Only the build missing *both* sets of features passed twice. The subtractions are not release candidates.

This [#83 experiment](https://github.com/nervouna/red-eye/issues/83#issuecomment-7264920177) compares four cells on the [shipping #86](../86-b96d531/README.md) tree, `5bd35b61d3561e99dabe39d1c0bc4f4216935f1b`. It does not use [the held TextKit 2 candidate](../88-b20f993/README.md). [Machine-readable contrasts, hashes and selected heap counts](results.json).

## What changed between cells

- **A, full/full**: the retained signed #86 product, not a rebuild.
- **B, full/stock**: keep the full center. Omit only the WindowGroup's custom `RedEyeCommands` registration. This loses the app's File/Edit/View/Help commands and shortcuts, its close/quit command replacements, and the bridge from native menu items to SwiftUI Settings. The system menus, actual Settings and Shortcuts scenes, delegate quit safeguard and three native top-level menus remain.
- **C, editor/full**: keep all the menus. The center has the unchanged #86 native composer editor, but not the welcome/timeline, Find, composer footer, attachment chips, completion, activity or other ancillary presentation. Retain the actual draft/selection/focus and height callbacks, offline/context tasks and the first-responder readiness marker.
- **D, editor/stock**: exactly B's scene patch and C's center patch together. The visible library/filter, outer title and pane controls, native split, collapsed Inspector, window/menu registration and full-resolution restoration are the same in all four cells.

| Cell | Center/scene | Signed bundle bytes | SHA-256 of executable used for all observations |
| --- | --- | ---: | --- |
| A | full-full | 6735245 | `d462c700037e4efb54fc32c00236d4b82662077b789c5163b4dbf90c941b7d9c` |
| B | full-stock | 6734909 | `288be7611fbefe1410f4db9c6deccb754bb6efb64e1778101b3411e797490695` |
| C | editor-full | 5678925 | `c77d95f92e5364819cdee65da3d45be93c080dd8374eecfdcc99ee79a40b70a7` |
| D | editor-stock | 5678589 | `cf5723a14faefb3bbbeec7e3031bee72ce73b5abae8d0318736b36558ffa58be` |

The implementer prepared three controls only, with clean tracked source and no commit or PR. The orchestrator independently applied the [scene](controls/stock-scenes.patch) and [center](controls/editor-only.patch) deltas to fresh archived sources, compared them with the worker's inputs, verified the composition, and rebuilt all three with the stock Release builder. Each independent build had the same regular-file byte total as its matching control. Each staged and independently rebuilt bundle passed `codesign --verify --deep --strict`; all tested executables were arm64. Hashes above identify the **frozen measured binaries**, not a bit-for-bit guarantee across build paths. To rebuild the controls: copy the two patches and [build-matrix.sh](controls/build-matrix.sh) into an ignored `build/issue-83-matrix/` directory inside a checkout containing the named base, then run `bash build/issue-83-matrix/build-matrix.sh`. It writes a new scratch export/build for each cell and uses no #88 code.

## Signed-window preflight

Headless, separate from all timings, with fresh synthetic profiles. Only the new process for the exact bundle and its verified accessible window ID were targeted. Every cell opened at 1280 × 800 pt on a 2x display with the sidebar shown, its filter available, and Inspector collapsed. At the existing readiness signal, the genuine “Message composer” was focused and empty. A native accessibility write/readback of `Field note 🧭`, 22 lines, then empty retained focus and measured editor viewport heights **44 → 180 → 44 pt** in all four. The Inspector opened to its empty state and closed; hiding and restoring the sidebar removed and restored its filter. These were AX interactions, not physical keyboard or IME events. No worker or shell was started.

The native Conversation, Workspace and Pi hierarchies before first menu opening were identical across all four, immediately before Window (43/20/48 AX nodes **including** submenu roots and separators). A/C had the custom File, Edit, View and Help marker entries and an enabled native Settings link. B/D lacked those four entries and that link was disabled. Choose Project Folder and Send were present in A/B, absent in C/D. See the [signed observations](interaction/), [product window](interaction/full-full-thumb.jpg) and [double subtraction](interaction/editor-stock-thumb.jpg). Absent functionality was not counted as a pass.

## Stock harness

Apple M1 Pro, arm64 macOS 27.0.1 (26A434), Xcode 27.1 (27A9275), Swift 6.4. Signed Release bundles in sibling directories on one volume. Run from clean shipping main using the unchanged `./scripts/measure-baseline.sh --mode full --app "<exact bundle>" --json-out <report>`. Each invocation had fresh `HOME`, `CFFIXED_USER_HOME`, `PI_CODING_AGENT_DIR` and `PI_CODING_AGENT_SESSION_DIR`. No concurrent GUI inspection, build, sampler or debugger. No allocator or restoration changes. The formal order was A–B–C–D, then D–C–B–A.

Each row is **30 fresh-process launches and a separate 60 s idle observation** (120 footprint samples). The CPU column is the 60 s mean. Every row had zero children. Last column is the actual exit status of `jq -e '.budgets_passed'` on the stock JSON.

| Run | Launch p50 (ms) | Launch p95 (ms) | Mean footprint (MiB) | Mean CPU | jq exit |
| --- | ---: | ---: | ---: | ---: | ---: |
| [A1](reports/A1.json) | 280.34 | 288.08 | 43.65 | 0.0559% | 1 |
| [B1](reports/B1.json) | 264.13 | 271.02 | 41.01 | 0.0475% | 1 |
| [C1](reports/C1.json) | 248.31 | 261.12 | 40.22 | 0.0589% | 1 |
| [D1](reports/D1.json) | 223.06 | 233.45 | 37.78 | 0.0460% | 0 |
| [D2](reports/D2.json) | 229.92 | 244.16 | 38.14 | 0.0576% | 0 |
| [C2](reports/C2.json) | 240.86 | 245.76 | 40.48 | 0.0475% | 1 |
| [B2](reports/B2.json) | 261.62 | 273.11 | 40.97 | 0.0450% | 1 |
| [A2](reports/A2.json) | 304.35 | 314.44 | 43.24 | 0.0528% | 1 |

A1 and both B/C runs missed memory only. **A2 also missed the 300 ms launch gate:** 22 of 30 launches exceeded 300 ms, versus none on A1. These were warm fresh processes, not cold-boot measurements. The data do not explain the slower second product block. The four earlier 3 s warm-ups ([A](reports/As.json), [B](reports/Bs.json), [C](reports/Cs.json), [D](reports/Ds.json)) all exited 0 on the JSON gate; none counts toward the 60 s result. No installed product was replaced; the personal preference checksum matched after the runs, and no Red Eye or Pi RPC process remained.

## What the crossing distinguishes

Positive numbers below are measured reductions in mean physical footprint when omitting features, not predicted savings of a functional implementation. Compare like-for-like within each sweep. The marginal effect averages the two contrasts for that factor, not the four absolute cell means.

| Contrast (MiB) | Forward sweep | Reverse sweep |
| --- | ---: | ---: |
| Remove scene registration, full center (A − B) | 2.64 | 2.27 |
| Remove scene registration, editor center (C − D) | 2.44 | 2.34 |
| Replace center with just the editor, full scenes (A − C) | 3.43 | 2.76 |
| Replace center with just the editor, stock scenes (B − D) | 3.23 | 2.83 |
| Marginal scene reduction | 2.54 | 2.305 |
| Marginal center reduction | 3.33 | 2.795 |
| Interaction (A − B − C + D) | +0.20 | −0.07 |
| Observed joint reduction (A − D) | 5.87 | 5.10 |

The memory contrasts persisted with either level of the other factor; the measured interaction was small and changed sign. This is descriptive, not a proof of independence. Neither single subtraction reached 40 MiB in either sweep. Even the double subtraction's **point** footprint was above 40 MiB after the restoration step: the gate is a **mean**, not an endpoint. Launch interaction was much less stable (−10.61 / +39.73 ms on p95); do not promise a sum of launch or memory wins.

## Separate diagnostics

[49-point traces and vmmap excerpts](traces/) from independent launches, not the formal idle processes. At +15 / +18 / +24 s in MiB: A **31.70 / 47.47 / 47.44**; B **29.22 / 45.03 / 44.99**; C **28.53 / 44.02 / 44.00**; D **26.25 / 41.99 / 41.86**. All four retained one dirty 15.6 MiB `Malloc Large (empty)` at +24 s, absent at +2 s, consistent with the [previous restoration attribution](../83-controls-d8ec94c/README.md). Zero children throughout.

A second set of uninstrumented launches was inspected with `/usr/bin/heap --noContent -s <owned pid>` at about +3 s. Below are **live allocation counts and requested bytes**, not physical footprint.

| Cell | Live allocations | Live bytes | Swift metadata bytes | PropertyList.Element bytes | PlatformItemList.Item array bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| A | 111049 | 15325900 | 2036992 | 835008 | 799744 |
| B | 95984 | 13082060 | 1905920 | 603456 | 184320 |
| C | 92629 | 13010775 | 1676544 | 509280 | 792576 |
| D | 77640 | 10779287 | 1545472 | 277728 | 177152 |

Changing scene registration reduced platform-item array storage by **615,424 bytes** at either center. Changing the center reduced property-list elements by **325,728 bytes** at either scene setting, besides other allocations. This does not make either category the whole cost. Both full-center heaps also had two idle SwiftUI presentation-predicate entries for `ComposerPickerPanel`, versus none in the editor-only centers. These are **not** two observed open panels; their presence does not establish MiB of recoverable memory.

## Next decision

Do not ship a subtraction, rewrite the split or text engine, remove commands, or disable snapshots. A bounded *feature-preserving* follow-up can test the two always-mounted model/thinking presentation modifiers on the existing footer buttons. Keep the visible buttons and their anchor locations, binding, menu routes (including thinking via the model anchor when its own button is absent), actual offline panel and all other center/scene behavior. Test the same option, dismissal/reopen, changes of target, and draft/editor identity before measuring. Only full-product paired results can justify keeping such a change; there is no claim it will close the gap. No product source, application CI/Codex round, PR or release was changed by this diagnostic. #83, #75 and #76 stay open.
