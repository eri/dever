# Development notes

The details that used to sit in the README: how projects, repository modes and previews behave, how data is kept fresh, and how Dever photographs itself for development. Setting up the OAuth apps is in [SETUP.md](SETUP.md).

## Building

`swift build` and `./scripts/build-app.sh` compile MLX, the runtime of Local Intelligence
(docs/on-device-ai.md), and its Metal shaders; the shaders need Xcode's Metal Toolchain
(`xcodebuild -downloadComponent MetalToolchain`). A first build takes about two and a half minutes
more than before. `build-app.sh` copies the packages' resource bundles into `Contents/Resources`, MLX's
`default.metallib` among them, and stops if it is missing.

`DEVER_LOCAL_MODEL=<folder>` points the app or `swift test` at a copy of the model's files
(`mlx-community/gemma-4-e4b-it-4bit` at the revision Dever pins), used as if Dever had downloaded them;
`RealLocalModelTests` run only with it.

## Connecting accounts (no API keys)

| Service | Method | Lifetime |
|---|---|---|
| Slack | OAuth through the team's "Dever" app (user token `xoxp`) | Never expires |
| Linear | OAuth + PKCE through the team's "Dever" app | 24 h, renewed automatically |
| GitHub | Device Flow (enter a code) or reuse `gh auth token` | Never expires |

"Connect" opens the default browser; the app receives the authorization on `http://localhost:47321`.
Setting up the OAuth apps (once, by an admin): [docs/SETUP.md](SETUP.md).

Tokens are stored in the macOS Keychain (`io.github.eri.dever`), projects in `~/Library/Application Support/Dever/projects.json`.

## Projects

- **New project**: creates (or links) the `<prefix><slug>` channel and the Linear project; detects existing ones with the same name.
- **Import from Slack**: lists channels following the naming convention and suggests the matching Linear project.
- **Import from Linear**: lists projects and suggests the matching channel.
- A project without both a Slack channel **and** a Linear project is flagged ⚠️ incomplete.
- **Repository mode** (asked during onboarding, changeable in Settings → Repositories): *one repository for
  everything* (a workspace repository every project follows; the editor has no repository step),
  *repositories per project* (each project picks one or several) or *both* (a project follows the workspace
  repository unless it picks its own). Pull requests and pipeline runs add up across a project's repositories,
  and rows name the repository when there is more than one. Switching modes loses nothing: a project's own
  repositories stay saved while the single mode ignores them. Imports in the per-project and mixed modes link a
  repository named like the project.
- **Preview environment** (optional, needs a GitHub repository): the project follows the preview of one pull request,
  chosen in the editor ("Preview" step); "Not needed" on the project page hides the panel until one is picked.
  The panel sits above Delivery and shows the PR, the state (not deployed, deploying, updating,
  live, failed, deleted), the deployed products (App, Back office, Client Hub: each chip opens the front, its mark folds in the
  API's health, probed with a HEAD request on `pr-<N>-<target>.<domain>`, the domain being `preview.domain` in `config/dever.json`). Deploy (one click, or with
  options from the More menu), redeploy, protect and delete post the team's own commands as PR comments
  (`/preview [--nb-api-pods=N] [--nb-app-pods=N] [--prod] [--autoscale] [--keep]`, `/delete-preview`); the state is
  read back from the workflows' result comments and runs, refreshed with the overview (every two minutes in the background, every minute on screen) and every 30 s
  after a command until the workflow answers.

## Done projects

A project is marked as done by hand, never by Dever: the rail tile's menu, the editor's recap, the project page, or the
"Mark as done" Dever proposes on the Overview row and the project page once every issue has shipped (by the Delivery
board's own rules, `ProjectCompletion.everyIssueShipped`) or its Linear project is Completed. A project without a Linear
project is never proposed. The confirmation lists what Dever will do in the tools, each line ticked and untickable: move
the Linear project to Completed when it is not, delete a preview that still runs (the team's `/delete-preview`). Nothing
in Slack, nothing else on GitHub. A line that fails is said and can be tried again; the project is done either way, and
"Undo" stays ten seconds.

A done project leaves the rail and the list and joins "Done", folded under the Overview's list. Its page is read only
(what shipped, what was left, the channel; no "Start here", no status change, no reply, no agent start), reads once when
opened, and offers "Reopen project", which puts it back as it was (the question offers to move Linear back to its previous
status, off by default). It is not refreshed and sends no alert, except one thing: its channel is looked at every ten
minutes for a message that names you, which shows under "Done", counts in "for you", notifies (Settings › Notifications)
and offers to reopen. One word everywhere: "Done". "Remove from Dever" is the other thing: it forgets the project.
The model is `Project.doneAt`; the rules are `Model/ProjectCompletion.swift` (pure, tested), the writes `Model/CompletionStore.swift`.

## Coding agents

"Start with <agent>" on an issue opens the user's preferred coding agent (Claude Code or Codex, asked at the first start; Settings › Agents) in the user's own tool (desktop app or terminal, Settings › Agents)
on a worktree of the issue's branch, with a short brief filled in and not sent. The first start on a repository asks where
its clone is (checked by its `origin` remote, then remembered; Settings › Agents lists them); the worktree goes beside the
clone, in `.dever/worktrees`, unless the branch is already checked out somewhere. "Connect" in Settings › Agents has the agent install Dever's plugin (hooks that post to
a listener on the loopback interface); the issue then shows its agent working, waiting or finished, from memory only. The same plugin gives the agent three read-only
tools (`get_issue`, `get_thread`, `get_pull_requests`) answered by Dever over that listener, while its sessions are shown (Settings › Agents).
`DEVER_TEST_REAL_TOOLS=1 swift test --filter RealTools` installs and removes the plugin with the tools on the Mac, each in
a configuration folder made for the test. The audit, the decisions and the plan: [docs/agents-integration.md](agents-integration.md).

## Data freshness

How Dever loads, caches and refreshes what it shows, the freshness budget of each kind of data, and the
checklist every feature answers (what it reads, writes and invalidates, its budget, its loading state):
[docs/data-freshness.md](data-freshness.md). The short rules are in [CLAUDE.md](../CLAUDE.md).

Unit tests for the data layer (the resource cache, pull request matching, checks): `swift test`.

To see what a refresh costs, run with `DEVER_TRACE_REQUESTS=1`: every request to Slack, Linear and GitHub
is printed to stderr with its status, size and duration, and the running total.

## Dever Canary

`CANARY=1 ./scripts/build-app.sh` builds `build/Dever Canary.app`: the app with made-up data, to see every
state without a project in progress (a project with agents waiting, finished and at work, a proposal to
review, the agents' board, plan usage, the Releases screen in the middle of a week). It is a separate app: its own bundle identifier, settings, Keychain
entry and folder (`~/Library/Application Support/Dever Canary`), and a yellow mark. It sends nothing to Slack,
Linear or GitHub and listens to no agent. See `Sources/Dever/Support/Canary.swift`.

## Screenshots for development

Dever can photograph its own window, without screen-recording permission:

```bash
DEVER_SNAPSHOT_DIR=/tmp/dever-shots ./build/Dever.app/Contents/MacOS/Dever
```

It opens Overview, the first project and Settings in dark then light mode, saves one PNG per screen, and quits.
Add `DEVER_SNAPSHOT_ONBOARDING=1` to capture the onboarding stages too (`DEVER_SNAPSHOT_STAGE=name|connect|repositories|channels|intelligence|project` for that stage alone), and `DEVER_SNAPSHOT_WAIT=0` to capture the loading state.
`DEVER_SNAPSHOT_PROJECT=1` captures the second project instead of the first.
`DEVER_SNAPSHOT_DELIVERY=busy` (or `grab`, `done`, `agent`) fills the Delivery panel with a made-up project, to capture every situation;
`DEVER_SNAPSHOT_AGENT_MENU=1` opens the "Start with" menu of the tile (`agent` scene) or of the issue page; the launch argument
`-agentPreferred claudeCode` (or `codex`, `ask`, `""` for never asked) gives that run a preferred agent without saving it, `DEVER_SNAPSHOT_AGENT_USAGE=1` shows a made-up plan usage instead of asking Codex, and `DEVER_SNAPSHOT_AGENT_SESSION=working|waiting|finished|stale`
puts a made-up agent session on the `agent` scene's issue (`finished` adds the agent's proposal) and captures the agents' board as `agents-{dark,light}.png` (a capture run starts no listener and asks no tool).
The board only lists sessions on an issue of a followed project, so its states are captured with Dever Canary: `DEVER_SNAPSHOT_DIR=… "build/Dever Canary.app/Contents/MacOS/Dever"` shows an agent waiting, one to review and one at work; add `DEVER_SNAPSHOT_AGENT_SESSION=quiet` for the board with no session, which lists the issues ready to start.
The Releases screen runs on made-up data in Dever Canary (a Monday of QA) and is captured there as `releases-{dark,light}.png`; in a capture run of
either app `DEVER_SNAPSHOT_RELEASES=qa|open|go|loading` picks the moment of the week (`open`: a Thursday with little on staging and no QA tag,
`go`: Tuesday evening with the release pull request open, `loading`: nothing read yet; `live` in Dever itself: the real screen, read from GitHub); `DEVER_SNAPSHOT_RELEASES_SHOW=tickets|board|ask|search` opens
a project's tickets under its tile, unfolds what is on board, opens the message drafted to ask for a go, or searches what shipped. See `Sources/Dever/Support/ReleaseDemo.swift`.
`DEVER_SNAPSHOT_WORKTREES=1` puts one made-up worktree, merged and clean, on the first project: the line that proposes to remove it sits under its Delivery panel (`DEVER_SNAPSHOT_SCROLL_END=1` to see it).
`DEVER_SNAPSHOT_ISSUE=1` opens the first project's first issue and saves `issue-{dark,light}.png` plus a `-end` capture
scrolled to the comments; add `DEVER_SNAPSHOT_CHOICE=Status` (or `Priority`, `Assignee`) to open that chip's list, and
`DEVER_SNAPSHOT_TRIAGE=1` to write the issue's current priority back and show the confirmation line.
Connection states, without touching the Keychain: `DEVER_SNAPSHOT_DISCONNECTED=slack,linear,github` runs as if those
tools had never been connected, `DEVER_SNAPSHOT_UNAUTHORIZED=linear` as if the service rejected the token,
`DEVER_SNAPSHOT_FAILING=github,slack=offline` as if calls failed (a 503, or no network), and
`DEVER_SNAPSHOT_CONNECTING=linear` shows that tool mid-connection on the project page.
Preview panel states from sample data (PR #4714, no network): `DEVER_SNAPSHOT_PREVIEW=live|behind|conflict|deploying|failed|deleted|merged|notdeployed|none`
(`none`: no pull request linked); add `DEVER_SNAPSHOT_PREVIEW_OPTIONS=1` for the deploy options row, `DEVER_SNAPSHOT_PREVIEW_MENU=1` for its ⋯ menu open, and
`DEVER_SNAPSHOT_SHEETS=1 DEVER_SNAPSHOT_SCREENS=0 DEVER_SNAPSHOT_STEP=preview` for the editor's step.
Editor pages: `DEVER_SNAPSHOT_STEP=name|slack|linear|github|preview|ready` opens that step's question, `DEVER_SNAPSHOT_PHASE=detail`
its second page, `DEVER_SNAPSHOT_CHOICE=create|existing` picks that answer, `DEVER_SNAPSHOT_DETECT=1` names the project after
one of your channels so a match is found, and `DEVER_SNAPSHOT_SHEET_THEME=light` captures sheets in light mode.
Repository modes: `DEVER_SNAPSHOT_REPO_MODE=single|perProject|mixed[:owner/name]` runs under that mode (and workspace
repository), `DEVER_SNAPSHOT_REPOS=owner/a,owner/b` gives the first project those repositories, and
`DEVER_SNAPSHOT_UNLINK=slack,linear,github,preview` runs as if the captured project had not linked those tools
(nothing is written back). `DEVER_SNAPSHOT_SCROLL_END=1` adds each main screen scrolled to its end (`settings-dark-end.png` shows the Repositories section).
On-device intelligence: `DEVER_SNAPSHOT_INTELLIGENCE=available|notReady|off|unsupported` runs as if the Mac's model were in
that state and shows every feature's interface (Settings › Intelligence included); with `DEVER_SNAPSHOT_GALLERY=1` it adds
`generated-{dark,light}.png`, generated text in each of its states, and with `DEVER_SNAPSHOT_SUMMARIES=1`
`summaries-{dark,light}-{waiting,landing-0…5,landed}.png`: a rail of made-up long messages whose summaries land one after the other.
`DEVER_SNAPSHOT_LOCAL_MODEL=absent|downloading|interrupted|checking|noRoom|damaged|installed` stands in for Local
Intelligence's files (Settings › Intelligence and the onboarding stage); nothing is downloaded or removed.
With `DEVER_SNAPSHOT_OVERVIEW_DEMO=busy` the Overview's long mention shows as its summary (as its start with
`DEVER_SNAPSHOT_INTELLIGENCE=off`; without the variable the Mac's own model writes it).
Done projects: `DEVER_SNAPSHOT_DONE=list|list-open|mention|undo|confirm|reopen` with `DEVER_SNAPSHOT_OVERVIEW_DEMO=busy` adds two
done projects to the demo (one row there already proposes "Mark as done"): `list` the Done list folded, `list-open` unfolded,
`mention` with a message that names you, `undo` the "Undo" bar, `confirm` and `reopen` the two questions as
`done-{confirm,reopen}-{dark,light}.png` (add `DEVER_SNAPSHOT_SCROLL_END=1` when the list is below the fold). Without the
Overview demo, `DEVER_SNAPSHOT_DONE=page` (or `page-mention`) shows the captured project as a done one, best with
`DEVER_SNAPSHOT_DELIVERY=done` for made-up issues. `DEVER_SNAPSHOT_RAIL=1` shows the tile menu with "Mark as done…".
`DEVER_SNAPSHOT_WHY=1` with `DEVER_SNAPSHOT_DELIVERY=busy` opens the failed checks' card on the "Start here" tile; `DEVER_SNAPSHOT_WHY=open` with
`DEVER_SNAPSHOT_ISSUE=1` shows a made-up failed pull request on the issue page with its card open.
`DEVER_SNAPSHOT_LOCAL_CHOSEN=0|1` stands in for the saved answer (Gemma 4 chosen or not), so the stage's two pictures can be captured without changing preferences.
`DEVER_SNAPSHOT_ONBOARDING=1 DEVER_SNAPSHOT_STAGE=intelligence` with each value of `DEVER_SNAPSHOT_INTELLIGENCE` captures the onboarding's
Intelligence stage in that state; with `unsupported` the stage is not part of the flow, and the capture shows the first-project
stage and five progress marks.
Nothing is written back in these runs.

## Onboarding

New users (no project yet) start with a short welcome: their display name, connecting Slack, Linear and GitHub
(with what each one is used for), where the code lives (the repository mode, with GitHub), the channel prefix, what the Mac's own model does
(where the Mac can run it), then a first project. Reopen it from Help → Welcome to Dever….

Every stage opens with the same head (`StageHead` in `OnboardingView.swift`): a glyph and the stage's name in lime
(Welcome, Accounts, Repositories, Slack channels, Enable Local Intelligence, Projects), the headline, and one sentence
of 15 pt muted text that says why it is asked. The sentence is left out where the stage has no room for it at the
smallest window (Repositories, whose rows say it). Under the head: rows, at most one line of reassurance, one action.
