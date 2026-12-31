# GitHub workflows of control-toolbox

How the control-toolbox organization runs GitHub Actions across its repositories. Read
this before creating a repository, before adding or editing a workflow, or when
wondering why a workflow is (or is not) present in a package.

Two repositories go with this documentation:
[`CTActions`](https://github.com/control-toolbox/CTActions), the central workflow
library (this repository), and
[`CTAppTemplate.jl`](https://github.com/control-toolbox/CTAppTemplate.jl), the template
a new package starts from.

## The philosophy

The rules behind all of it, with their exceptions and a checklist for a change, are in
**[Principles](principles.md)**.

### Centralize, then call

A control-toolbox repository **does not define its CI logic**. The logic lives once in
`CTActions`, as **reusable workflows** (`on: workflow_call`). Every package ships only
thin **callers** that delegate to them:

```yaml
# .github/workflows/CI.yml, in any package
jobs:
  call:
    uses: control-toolbox/CTActions/.github/workflows/ci.yml@main
    with:
      runs_on: '["ubuntu-latest", "macos-latest", "windows-latest"]'
      use_ct_registry: true
    secrets:
      SSH_KEY: ${{ secrets.SSH_KEY }}
```

- **Single source of truth.** A CI fix or an action bump is made once in `CTActions`;
  every repository picks it up on its next run, since callers pin `@main`.
- **Thin, declarative callers.** A caller only says *which* shared workflow to call, on
  *which events*, with *which inputs and secrets*. No step logic.
- **Consistency.** Every package tests, builds its docs, formats and spell-checks the
  same way.
- **Easy onboarding.** A new repository copies the callers from the template and
  inherits the whole pipeline.

| Layer | Location | File name | Example |
| --- | --- | --- | --- |
| **Reusable** (the logic) | `CTActions/.github/workflows/` | `kebab-case.yml` | `ci.yml` |
| **Caller** (the trigger) | `<package>/.github/workflows/` | `PascalCase.yml` | `CI.yml` |

Callers reference a reusable workflow by its full path, pinned to `@main`:
`control-toolbox/CTActions/.github/workflows/<name>.yml@main`.

**Pinning another ref does not freeze everything.** A caller pinned to a tag or a commit
of CTActions gets that version of the workflow it names, but not of what that workflow
uses in turn: the reusable workflows call `guard.yml`, `pr-status.yml`,
`select-gpu-runner.yml` and the actions `add-ct-registry` and `prune-caches` at `@main` (a `uses:` takes no
expression), and check out the scripts at `ctactions_ref`, `main` by default. To freeze
a pipeline, pin the caller **and** pass `ctactions_ref` the same commit: the scripts and
the top workflow are then frozen, the four nested pieces still follow `main`. CTActions
has no version yet ([Principles](principles.md#10-stable-interfaces)).

### Expensive checks are opt-in, through labels

Running the full matrix (CI on three OSes and GPU runners, breakage against every
downstream package, a documentation build) on every push to every PR is slow and
wasteful. Expensive workflows therefore run on a pull request only when it carries a
**trigger label** (`run ci github-runner`, `run documentation`, `run breakage`, …), and
always on `push` to `main` and on tags. The guard, the `types:` list and the label
vocabulary are in [Labels](conventions/labels.md).

### The organization acts as one, through CTActions

A few workflows are not called by packages: they run in `CTActions` itself, on a
schedule, for the whole organization (the self-hosted runners, the `[compat]` prune).
When one of them must write to other repositories, it does so as the organization's
GitHub App, [`ct-prune-compat`](conventions/github-app.md), never with a personal
token. A release acts as a second App,
[`ct-release`](conventions/github-app.md#ct-release-the-app-of-the-releases), whose key
lives in the environments of the packages: only the jobs a person approves (in supervised
mode) can use it.

## By theme

Where to read, for each theme: how to use it (guide), how each piece behaves (reference),
why it is built so (design), and what tests it.

| Theme | Guide | Reference | Design | Tests |
| --- | --- | --- | --- | --- |
| Pull requests: labels, dispatch, statuses, `main` | [pull-requests](guides/pull-requests.md) | [label-dispatch](workflows/label-dispatch.md), [guard](workflows/guard.md), [superseded runs](workflows/superseded-runs.md), [ci on main](workflows/ci-on-main.md), [labels](conventions/labels.md) | [pull-request triggers](design/pull-request-triggers.md) | `label-dispatch-tests`, `guard-tests`, `ci-main-tests` |
| Tests and runners | [testing](guides/testing.md) | [ci](workflows/ci.md), [ci-gpu](workflows/ci-gpu.md), [select-gpu-runner](workflows/select-gpu-runner.md), [coverage](workflows/coverage.md), [trim](workflows/trim.md), [runners](conventions/runners.md) | [tests and runners](design/testing-runners.md) | `add-ct-registry-tests`, `select-gpu-tests`, `trim-tests`; the rest lint only |
| Documentation | [documentation](guides/documentation.md) | [documentation](workflows/documentation.md), [preview cleanup](workflows/documentation-preview-cleanup.md) | [documentation](design/documentation.md) | lint only |
| Breakage | [breakage](guides/breakage.md) | [breakage-suite](workflows/breakage-suite.md) | [breakage](design/breakage.md) | `breakage-tests` |
| Dependencies (`[compat]`) | [dependencies](guides/dependencies.md) | [compat-helper](workflows/compat-helper.md), [compat-prune](workflows/compat-prune.md) | in [compat-prune § Why](workflows/compat-prune.md#why) | `compat-prune-tests` |
| Release | ct-agents [guide](https://github.com/control-toolbox/ct-agents/blob/main/guides/release.md) | [release](workflows/release.md), [release-gate](workflows/release-gate.md), [release-tag](workflows/release-tag.md), [the `release.jl` CLI](tools/release-cli.md) | ct-agents [design](https://github.com/control-toolbox/ct-agents/blob/main/design/release.md), [who acts in a release](design/release-identities.md) | `release-tests` |
| Housekeeping | [housekeeping](guides/housekeeping.md) | [formatter](workflows/formatter.md), [spell-check](workflows/spell-check.md), [update-readme](workflows/update-readme.md), [auto-assign](workflows/auto-assign.md), [add-to-project](workflows/add-to-project.md) | in the guide (*Why*) | `update-readme-tests`; the rest lint only |
| The organization: Apps, secrets, self-hosted runners | [recipes](recipes.md) | [GitHub Apps](conventions/github-app.md), [secrets](conventions/secrets.md), [runner maintenance](workflows/occidata-runner-maintenance.md), [watchdog](workflows/occidata-runner-watchdog.md), [repositories](repositories.md) | [GitHub Apps § Why an App](conventions/github-app.md#why-an-app) | lint only |

Across all themes: [Principles](principles.md). Every workflow passes `lint-workflows.yml`.

## The workflows

### Reusable workflows (called by packages)

| Workflow | Caller | Role | Runs on a PR |
| --- | --- | --- | --- |
| [`ci.yml`](workflows/ci.md) | `CI.yml` | Test suite over a Julia × OS × arch matrix, on GitHub-hosted or self-hosted (GPU) runners | label `run ci <runner>` |
| [`ci-gpu.yml`](workflows/ci-gpu.md) | `CI.yml` | `ci.yml` on `kkt`, or `occidata` if `kkt` is offline; pushes to `main` and tags | push |
| [`label-dispatch.yml`](workflows/label-dispatch.md) | `Labels.yml` | Starts the workflow of the label just added (`workflow_dispatch`), so that the runs of different labels accumulate on the pull request | every pull request |
| [Superseded runs](workflows/superseded-runs.md) | `ci.yml`, `documentation.yml`, `breakage-suite.yml`, `trim.yml` | On a pull request, a new run cancels the previous one of the same workflow; nothing is cancelled on `main` or tags | declared in the four, nothing to add in a package |
| [`guard.yml`](workflows/guard.md) | `ci.yml`, `coverage.yml`, `breakage-suite.yml`, `documentation.yml` | Whether the jobs below run: no on a pull request that is not open; on `main`, the label `ci on main: changes only` | called by the four above |
| [`select-gpu-runner.yml`](workflows/select-gpu-runner.md) | `ci-gpu.yml`, `documentation.yml` | Picks `kkt` unless offline, else `occidata`; for the docs, only an idle runner, else none | called by the two above |
| [`trim.yml`](workflows/trim.md) | `Trim.yml` | The package still compiles with `juliac --trim=safe`: its program `test/trim/consumer.jl` is compiled, run, and compared with `julia` | every PR that touches the paths of the caller |
| [`coverage.yml`](workflows/coverage.md) | `Coverage.yml` | Test suite with coverage, uploaded to Codecov | no (push and tags) |
| [`documentation.yml`](workflows/documentation.md) | `Documentation.yml` | Build and deploy the documentation; optional GPU upgrade pass; opt-in PR previews | label `run documentation` |
| [`documentation-preview-cleanup.yml`](workflows/documentation-preview-cleanup.md) | `DocPreviewCleanup.yml` | Remove the previews of closed PRs from `gh-pages` | on close |
| [`breakage-suite.yml`](workflows/breakage-suite.md) | `Breakage.yml` | Test the downstream packages (derived from the `Project.toml` files) against the PR, report once (one comment per group, an artifact); on a release PR, check REL1 against the run on the base | label `run breakage`; push to `main` |
| [`formatter.yml`](workflows/formatter.md) | `Formatter.yml` | JuliaFormatter (BlueStyle), as an automatic PR | no (nightly) |
| [`spell-check.yml`](workflows/spell-check.md) | `SpellCheck.yml` | Spell check with `typos` | every PR |
| [`release-gate.yml`](workflows/release-gate.md) | `ReleaseGate.yml` | The gate of a release PR: `REL1`–`REL7` (number, changelog, diff, something to release, run labels, General alone, REL6 on every PR); required by `release.jl ready` before a release PR is merged | every PR (passes at once when the version does not change) |
| [`release.yml`](workflows/release.md) | `Release.yml` | A release from its request (`.releases/vX.toml`, by `release.jl facts` and `request`) to its close, without an agent waiting: the tracking issue, the release PR once `main` is green, the checks, the merge (`release.jl merge`), the registration, the close; the privileged jobs in an Environment (approval in supervised mode) with the App `ct-release` | `release.jl request` (a release manager); then the end of the checks, the tag, hourly |
| [`release-tag.yml`](workflows/release-tag.md) | `ReleaseTag.yml` | Tag the merge commit of a release PR, create its GitHub release, run the documentation on the tag | push to `main` touching `Project.toml` |
| [`compat-helper.yml`](workflows/compat-helper.md) | `CompatHelper.yml` | PRs widening `[compat]` to new releases | no (daily) |
| [`update-readme.yml`](workflows/update-readme.md) | `UpdateReadme.yml` | Regenerate `README.md` from a template and the organization's shared texts | no (weekly) |
| [`auto-assign.yml`](workflows/auto-assign.md) | `AutoAssign.yml` | Assign new issues and PRs to a maintainer | on open |
| [`add-to-project.yml`](workflows/add-to-project.md) | `AddToProject.yml` | Add new issues and PRs to the organization's project board | on open |

### Workflows that run in CTActions

| Workflow | Role | Trigger |
| --- | --- | --- |
| [`compat-prune-monthly.yml`](workflows/compat-prune.md) | The organization's `[compat]` prune (logic: reusable `compat-prune.yml`): one PR per repository, one tracking issue in CTActions | monthly (1st, 04:00 UTC), by hand |
| [`compat-prune-tests.yml`](workflows/compat-prune.md#tests) | Self-test of the prune: its test suite, then a real dry-run audit | PR or push touching it, by hand |
| [`release-tests.yml`](workflows/release-gate.md#tests) | Self-test of the release tool (`scripts/release`) on Julia 1.10, 1.12, 1.13 | PR or push touching it, by hand |
| [`guard-tests.yml`](workflows/guard.md#testing-a-change) | Self-test of `guard.yml`: `run` follows the state of the pull request | PR touching it, by hand |
| [`label-dispatch-tests.yml`](workflows/label-dispatch.md#testing-a-change) | Self-test of the mapping label → workflow of `label-dispatch.yml` | PR or push touching it, by hand |
| [`ci-main-tests.yml`](workflows/ci-on-main.md#testing-a-change-to-this-mechanism) | Self-test of the changes-only decision (`scripts/ci-main`) | PR or push touching it, by hand |
| [`add-ct-registry-tests.yml`](workflows/ci.md#what-it-does) | Self-test of the action `add-ct-registry` on a stable release: General alone remains | PR or push touching it, by hand |
| [`prune-caches-tests.yml`](workflows/ci.md#what-it-does) | Self-test of the action `prune-caches`, which deletes the previous caches | PR or push touching it, by hand |
| [`select-gpu-tests.yml`](workflows/select-gpu-runner.md#rules) | Self-test of the GPU runner choice (`scripts/select-gpu`) | PR or push touching it, by hand |
| [`trim-tests.yml`](workflows/trim.md#tests) | Self-test of the check with juliac (`scripts/trim`), and of `trim.yml` on a small package | PR or push touching it, by hand |
| [`breakage-tests.yml`](workflows/breakage-suite.md#tests) | Self-test of the breakage report (`scripts/breakage`) | PR or push touching it, by hand |
| [`update-readme-tests.yml`](workflows/update-readme.md#how-it-is-built) | Self-test of the README generation (`scripts/update-readme`) | PR or push touching it, by hand |
| [`shared-tests.yml`](principles.md) | Self-test of the code shared by the tools (`scripts/shared`); the tests of each tool also run on a change there | PR or push touching it, by hand |
| `lint-workflows.yml` | actionlint on every workflow (expressions, inputs and secrets of reusable workflows, runner labels from `.github/actionlint.yaml`, shellcheck on `run:` scripts) | PR or push touching `.github/`, by hand |
| [`occidata-runner-maintenance.yml`](workflows/occidata-runner-maintenance.md) | Clean the `occidata` self-hosted runner (git config, caches, logs, TeXLive) | weekly (Mon 02:30 UTC), by hand |
| [`occidata-runner-watchdog.yml`](workflows/occidata-runner-watchdog.md) | Restart, over SSH, the `occidata` runner jobs that stopped | daily (03:15 UTC), by hand |

### Workflows that live in a package

TagBot (every package), `setup-repo` (template), JOSS, probes, targeted and cron CI,
benchmarks: see [Workflows defined in a package](workflows/per-repo.md).

## The rest of this documentation

| Page | Content |
| --- | --- |
| [Principles](principles.md) | The rules CTActions follows (centralize, scripts decide, tests, facts, ensure, least privilege, …), how they map to DRY, KISS, YAGNI, SOLID, their exceptions, and a checklist for a change |
| [Labels](conventions/labels.md) | Label-gated triggers: the `if:` guard, the `types:` list (no `opened`), the label vocabulary |
| [Runners](conventions/runners.md) | GitHub-hosted and self-hosted runners: `occidata` (GPU on demand), `kkt`, `pinwheel`; the split CI |
| [Secrets and registries](conventions/secrets.md) | Every secret, who uses it; `ct-registry` and `SSH_KEY` |
| [GitHub Apps](conventions/github-app.md) | `ct-prune-compat`: what it is, how to use it in a new workflow, how to extend it; `ct-release`, the App of [`release.yml`](workflows/release.md) |
| [Who acts in a release](design/release-identities.md) | Design record: the identities of a release (`GITHUB_TOKEN`, the App `ct-release`, a release manager's token, a person), why each, what it costs, and the plan that changed when the registration bot refused the App |
| [Repositories](repositories.md) | Which repository has which workflow, and why |
| [Recipes](recipes.md) | A new repository, an organization-wide change, the checklist |
