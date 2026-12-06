# Icons — audit and design system

Scope: every `Image(systemName:)`, `systemImage:`, `symbol:` argument and non-ASCII glyph in
`Sources/Dever/Views`, read in the code and checked on the Canary build in both modes. Before
this pass, 133 symbols were drawn at 12 sizes and 5 weights (32 size and weight pairs). The same
state had up to nine drawings: "done" was a green circle, a lime circle, a lime seal, a green
seal, a grey outline or a bare tick depending on the screen; "waiting on you" had nine. One
glyph also carried several meanings (`circle.lefthalf.filled` was "in progress" and
"Appearance", `slider.horizontal.3` "Edit project" and "View", `clock.fill` "running" in blue
and "waiting too long" in amber), and lime, the action colour, marked success on eight screens.

Gallery: `DEVER_SNAPSHOT_DIR=<dir> DEVER_SNAPSHOT_SCREENS=0 DEVER_SNAPSHOT_GALLERY=1 ./build/Dever.app/Contents/MacOS/Dever`
writes `icons-dark.png` and `icons-light.png` (every state at every size, muted, with its tone;
every object glyph; the logos) next to `buttons-*.png`.

## The rules

1. **A state is one round mark.** Every status is an SF Symbol in a circle, coloured by its
   tone: filled when there is a verdict, an outline when there is nothing yet (to do, absent,
   not linked). Screens map their own states onto `StatusGlyph` and draw `StatusMark`; no
   screen names a status symbol or a status colour itself.
2. **Green is success, lime is action.** `Soot.lime` colours what can be clicked, the
   selection and "you" (a mention). It never marks a state.
3. **Logos in their brand colours, everywhere.** Slack in its four colours, Linear in its
   indigo, GitHub in the ink (its mark is monochrome). No glyph stands in for a logo.
4. **A panel's header carries the tool's logo, or nothing.** Glyphs that only repeated the
   title (the preview's globe, the issue page's card glyphs, the Slack aside's) are gone.
5. **Objects and actions are outlines in one colour** (ink or muted), at the size and weight
   of the label beside them; fill is for an active state only (a pin that is on). Weights stop
   at semibold.
6. **One meaning, one drawing; one drawing, one meaning.** `Glyph` lists every object and
   action once.

## Tones (`StatusTone`)

No new colour: existing tokens, named by what they mean.

| Tone | Token | Means |
|---|---|---|
| success | `Theme.positive` | done and verified: checks pass, shipped, live, ready to merge, agent finished |
| failure | `Theme.negative` | broken or past due: checks fail, preview down, due date passed |
| attention | `Theme.chart3` | the viewer's move: agent asks, changes requested, review asked of them, ticket to move, long wait |
| active | `Theme.chart2` | moving without the viewer: waiting for a review, running, deploying, agent at work |
| started | `Soot.ink` | started, no verdict: in progress without a pull request |
| neutral | `Soot.muted` | nothing to say yet, and any state that is old (`StatusMark(muted: true)`) |

`Theme.chart1` (teal) stays for charts: the Delivery bar. `Theme.muted` no longer tints glyphs.

## States (`StatusGlyph`)

| State | Symbol | Tone | Replaces |
|---|---|---|---|
| done | `checkmark.circle.fill` | success | lime circle, lime and green seals, grey outline, bare tick |
| failed | `xmark.circle.fill` | failure | |
| alert | `exclamationmark.circle.fill` | failure | red triangles |
| warning | `exclamationmark.circle.fill` | attention | amber triangles, `clock.badge.exclamationmark`, amber `clock.fill` |
| question | `questionmark.circle.fill` | attention | `questionmark.bubble.fill`, the board's drawn "?" badge |
| changesRequested | `arrow.uturn.backward.circle.fill` | attention | |
| move | `arrow.right.circle.fill` | attention | bare `arrow.triangle.merge` ("merged, ticket not moved") |
| quiet | `moon.circle.fill` | attention | `moon.fill` |
| review | `eye.circle.fill` | attention | bare blue `eye.fill`: a review asked of the viewer is their move |
| waiting | `hourglass.circle.fill` | active | bare `hourglass`, `clock`, blue `clock.fill` |
| working | `ellipsis.circle.fill` | active | the lime breathing dot |
| started | `circle.lefthalf.filled` | started | |
| draft | `pencil.circle.fill` | neutral | `pencil.line` |
| blocked | `lock.circle.fill` | neutral | bare `lock.fill`, `hand.raised.fill` |
| todo | `circle` | neutral | |
| absent | `circle.dashed` | neutral | `circle.dotted` (not deployed) |
| unlinked | `link.circle` | neutral | bare `link` |

Two other drawings were tried for the states that move or wait, and set aside: plain dots
(calm, but "waiting" and "working" only differ in the words beside them) and a progress pie
(Linear's own language, and the fraction is not obvious). The symbols stay, one size larger.

Loading has no glyph: it is a skeleton (`ProjectStatus.loading.glyph == nil`).

The Linear state of an issue (`StateDot`) and its priority (`PriorityGlyph`) keep Linear's own
drawing: they are Linear's data, and already round.

## Sizes (`StatusSize`)

| Size | Points | Where |
|---|---|---|
| inline | 15 | in a line of text, a chip, a badge (the agent's corner) |
| row | 18 | at the head of a list row |
| large | 28 | the one state of a large card or a summary (the issue to start with, "All 22 shipped"): it leads the card |

Nothing under 15 pt. A contact sheet of the marks at 10, 12, 13, 14, 16, 18 and 22 pt, on both
grounds, at 1x and 2x, settled it: at 10 pt the symbol inside the circle (the clock, the back
arrow, the lock, the pencil, the link) is a smudge; at 12 pt it reads on a Retina display and
not on a 1x one; from 14 pt it reads on both. In the app, 14 and 16 still felt small for the
eye, the hourglass, the pencil and the lock, so every size went one step up. Every mark sits in
a slot 2 pt wider than itself so labels beside it line up. "Waiting" is an hourglass, because
the clock's face fills in on a 1x display and leaves a dark disc with a dot. Object glyphs are
at least 10 pt.

## Objects and actions (`Glyph`)

Refresh `arrow.clockwise` · Edit `pencil` · View options `slider.horizontal.3` · Mark as done
`checkmark.circle` · Reopen `arrow.uturn.backward` · Remove `trash` · Pin `pin` · Copy
`doc.on.doc` · Add `plus` · More `ellipsis` · Expand `arrow.up.left.and.arrow.down.right` · Close
`xmark` · Open in another app `arrow.up.right` · Go to `arrow.right` · Back `chevron.left` · Show
more `chevron.right` · Open a menu `chevron.down` · Pick `chevron.up.chevron.down` · Search
`magnifyingglass` · Overview `square.grid.2x2` · Agents `terminal` · Repository `shippingbox` ·
Pull request `arrow.triangle.pull` · Merged `arrow.triangle.merge` · Branch
`arrow.triangle.branch` · Staging `testtube.2` · Preview `globe` · Channel `number` · Mention
`at` · Intelligence `sparkles` · Due date `calendar` · Unassigned
`person.crop.circle.badge.questionmark` · On this Mac `laptopcomputer` · Stays local `lock` ·
Appearance `paintpalette` · Offline `wifi.slash` · Stop merging `snowflake` · Go
`hand.thumbsup` · Production `paperplane` · Release `tag`.

On the Releases screen a stage is its glyph in a 28 pt circle: outlined ahead, filled in the ink
while it is under way (started, never lime), and the done mark once passed, backed by the ground so
the track line never shows through the tick.

## What changed, by screen

- **Overview.** Health, the status column ("On track", "CI failing", "Past due date", "#318
  waiting 4d"), "Unreachable" and the Done rows draw `StatusMark`. The release line names each
  environment in words: the lime seal before "Prod", the blue test tube before "Staging" and the
  grey arrow before "Next prod" are gone, so each environment shows one mark, its checks'.
  "Add many from Slack / Linear" carry the tools' logos instead of `#` and a checklist. A
  project's shipped bar turns green when everything is shipped, not lime.
- **Project page.** Delivery's situations are all round (the bare eye, hourglass, merge and lock
  of the "Next" list joined the circles); "Review requested" is amber, the viewer's move; "All shipped" is the large done mark; the Shipped fold
  lost its tick (the word and the count say it); shipped rows show a muted done mark. "Completed
  in Linear" is green, not lime. "Edit project" is a pencil. The Preview header has no globe.
- **Preview.** Phases map onto the states (`PreviewPhaseGlyph.glyph`): partly down and drifting
  are `warning`, deleting is a muted `waiting`, deleted and not deployed are both `absent`.
- **Pull request chips.** The kind (open, merged, draft) is an outline object glyph in the
  muted ink; the pipeline is a 15 pt mark (it was 10 pt).
- **Agents.** The same marks on the board's corner badge, in Delivery and on the issue page:
  question, done, working ("…", breathing while live, muted once quiet), to do before it
  starts.
- **Issue page.** Signals use the marks (late due date, blocked, CI failed muted once its copy is
  old); the card headers lost their glyphs.
- **Settings, onboarding, editor.** Connected accounts, the onboarding's connect step and the
  editor's set rows are green, not lime; Overview's section uses the rail's grid glyph,
  Appearance a palette.
- **Everywhere.** Linear's logo is indigo; `ServiceKind.symbol` and the dead
  `ProjectStatus.symbol` / `tint` are gone; every glyph weight is semibold at most and every
  glyph is at least 10 pt.

The audit's first draft also listed "↗" and "⋯" as text characters next to their symbols: the
characters only appear in comments; the interface already draws the symbols.

## Adding an icon

- A state: map it onto a `StatusGlyph` and draw `StatusMark(glyph, size:)`. If no state fits,
  add one to `StatusGlyph` (and it shows up in the gallery), never a one-off symbol.
- An object or an action: use its `Glyph` case, at the label's size and weight. A new object
  gets a case, checked against the list above so no drawing means two things.
- A tool: `BrandLogo(service:)`, never a glyph.
- `IconSystemTests` checks that every name exists on macOS 14, that no state is drawn under
  15 pt, and that one drawing has one meaning.
