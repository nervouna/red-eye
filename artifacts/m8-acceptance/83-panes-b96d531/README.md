# Where the residual idle cost is not concentrated

The accepted product is [#86 at `b96d531`](../86-b96d531/README.md), tree-identical to merged main `5bd35b61d3561e99dabe39d1c0bc4f4216935f1b`. This is additional #83 attribution, **not another set of 60-second acceptance runs**. Serial, separate launches on the same M1 Pro/macOS 27.0.1: fresh home, CF preferences, Pi agent and session directories each time; default 1280 × 800 pt @2x, library visible, Inspector collapsed, production first responder and reporting point. All three signed controls first passed separate native text write/readback and geometry checks. No app was installed, no real preference changed, and no Red Eye/Pi RPC remained.

| One change, relative to the complete #86 | Physical footprint at +15 s | At +18 s | At +24 s |
| --- | ---: | ---: | ---: |
| [Shipping product](product.json) | 31.56 MiB | 47.36 MiB | 47.27 MiB |
| [Omit just the welcome stage](no-welcome.json) | 30.44 MiB | 46.25 MiB | 46.17 MiB |
| [Use fixed-width panes in place of split measurement](fixed-panes.json) | 30.95 MiB | 46.74 MiB | 46.59 MiB |
| [Keep the editor fixed at its 44 pt minimum](fixed-editor.json) | 31.05 MiB | 46.84 MiB | 46.72 MiB |

Each counterfactual was separately built with the stock Release builder. Apply one zero-context patch at a time to the named source tree with `git apply --unidiff-zero`: [welcome](without-welcome.patch), [split host](fixed-panes.patch), [editor measurement](fixed-editor.patch). The first loses project choice/recents/starters, the second lacks the native resizable split/reading-identity boundary, and the third deliberately cannot grow to fit long input. **None may ship.** The +18 s differences were about 1.11, 0.62 and 0.52 MiB. They are isolated point samples, not additive or guaranteed savings in a functional design. Each had zero children and one dirty 15.6 MiB `Malloc Large (empty)` region at +24 s after the normal restoration capture. The current evidence does not justify rewriting the split or cutting the welcome stage to get several MiB.

## A concrete native editor issue

[Never-ordered AppKit probe](NativeTextSystems.swift): a default `NSTextView(frame:)` on this host starts with an `NSTextLayoutManager` (TextKit 2), still present after normal container configuration. Asking for `view.layoutManager` to run the legacy height measurement makes `textLayoutManager` become nil; the same happened for an explicitly modern editor. [Never-ordered production workspace](ProductEditor.swift) on unmodified merged code: the real blank composer was already in compatibility mode at 44 pt, twenty lines grew to 180 pt, and replacing them with one character returned to 44 pt. Same first responder, dormant session. This is native offscreen insertion, not a physical key. Only the coordinator's height measurement reads the legacy manager in this editor.

Retaining native text layout while still measuring wrapped text, deletion, trailing newlines and IME at changing widths is a narrower next experiment than replacing the window architecture. The fixed-height numbers above are **not** a measurement of such a repair. A real full-featured candidate must keep height, scroll and selection correct and be independently measured. The original 40 MiB ceiling remains in force.
