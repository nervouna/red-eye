# Remaining idle cost after the native menu change

The [working menu implementation and five formal baselines](../84-e1ddaf8/README.md) are the product result. The following are separate **nonshipping** diagnostics against the same `e1ddaf8` source, on the same M1 Pro. Each ran alone, targeting only its own executable in a synthetic profile. The window, full-resolution restoration, and genuine first-responder editor were retained. No product, test, user preference, or measurement script was changed.

| Diagnostic | +15 s footprint | +18 s footprint | Interpretation |
| --- | ---: | ---: | --- |
| [Unmodified candidate](../84-e1ddaf8/default-trace.json) | 31.52 MiB | 47.30 MiB | Reference |
| [Hide sidebar by preference](../84-e1ddaf8/hidden-sidebar-trace.json) | 30.05 MiB | 45.84 MiB | Not an acceptable default |
| [Bare composer control](bare-editor.json) | 30.17 MiB | 45.97 MiB | Kept the actual product editor, native input callbacks, reporting point, offline catalog task, window chrome and other panes. Replaced only its surrounding notice/command/popover/footer view tree with the editor and a height spacer. The missing controls make it nonfunctional. |
| [Stock scene command groups only](no-scene-items.json) | 29.47 MiB | 45.28 MiB | In a separate build of the full UI, omitted only the WindowGroup's custom SwiftUI `.commands` modifier. Left the standard system menus and delegate's three new native roots installed, but lost application entries and Settings routing. Not acceptable. |

Both additional controls were preflighted with actual native text readback at 1280 × 800 @2x, then sampled separately via `proc_pid_rusage`. At +24 s each retained a single 15.6 MiB dirty empty large allocation. These are point-in-time contrasts, not values to add together, guarantees for an equivalent functional implementation, or 60-second means.

[Size-optimized compilation](Osize-full.json), by itself, was not a fix either. Identical complete product source; compiled with `swift build -c release -Xswiftc -Osize`, packaged with identical resources, stripped/signed and strictly verified. The signed bundle dropped from 6,736,429 to 6,015,133 bytes, but a stock 30-launch / 60 s run gave p95 **290.74 ms**, **43.49 MiB**, 0.0457% CPU and zero children. No production build setting was changed.

## Live heap attribution

Collected `/usr/bin/heap --noContent -s <owned PID>` about 3 s after the native editor reported ready, from separate uninstrumented launches (not during a formal measurement). The control is the existing [minimal SwiftUI WindowGroup + AppKit text editor with ordinary restoration](../83-controls-d8ec94c/README.md). [Counts and allocated bytes for top differences](heap-summary.json). Do **not** equate requested live heap bytes with total physical footprint.

- Product: 113,384 live allocations / 15,769,993 bytes; minimal editor: 52,268 / 6,829,470. Swift metadata contributed ~2,149 vs ~699 KiB; SwiftUI PropertyList elements ~823 vs ~24 KiB; platform-item arrays ~781 vs ~137 KiB.
- Omitting just the remaining custom scene groups lowered platform-item arrays to ~180 KiB and property-list elements to ~597 KiB. The bare input control retained ~774 KiB of platform-item arrays, but lowered property-list elements to ~518 KiB. The source cuts localize costs; they do not establish that implementing those features more cheaply will recover all those bytes.
- The residual is spread across ordinary allocations. Do not remove editing affordances or the sidebar, replace system menus, disable window restoration snapshots, change allocator policy, or install a timed cleanup to satisfy the budget. A scoped production follow-up should first isolate genuinely dormant SwiftUI/scene construction behind stable owners and measure the complete signed candidate under the original contract.
