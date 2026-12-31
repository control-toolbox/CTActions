# `documentation.yml`: build and deploy the documentation

[← Workflows of control-toolbox](../README.md)

Builds the documentation (`docs/make.jl`, Julia 1.12, `ubuntu-latest`) and deploys it to
`gh-pages`. Optionally, a second pass on a self-hosted GPU runner redeploys it with real
GPU output. On a PR, the build runs only with the `run documentation` label, and deploys
a preview only with `documentation push preview`. Caller: `Documentation.yml`, in every
package with a documentation site.

## Caller

```yaml
# .github/workflows/Documentation.yml
name: Documentation
run-name: "Documentation${{ inputs.pr && format(' #{0}', inputs.pr) || '' }}"

on:
  push:
    branches: [main]
    tags:
      - 'v[0-9]+\.[0-9]+\.[0-9]+'   # v0.26.0 yes, v0.26.0-beta no (CTBase.jl)
  workflow_dispatch:          # by Labels.yml for `run documentation`, by release-tag.yml on a tag, or by hand
    inputs:
      pr:      { required: false, default: '' }
      preview: { required: false, default: 'false' }

jobs:
  call:
    uses: control-toolbox/CTActions/.github/workflows/documentation.yml@main
    with:
      use_ct_registry: true
    secrets:
      SSH_KEY: ${{ secrets.SSH_KEY }}
```

On a pull request, [label-dispatch](label-dispatch.md) starts it for `run documentation`,
with `preview=true` when the pull request also carries `documentation push preview` (and
again when that label is added afterwards). A caller still on `pull_request` guards the job
on `run documentation`, rerunning it when `documentation push preview` is added
([Labels](../conventions/labels.md#the-guard)).

## Inputs and secrets

| Input | Default | Meaning |
| --- | --- | --- |
| `use_ct_registry` | `false` | Add `ct-registry` (needs `SSH_KEY`) |
| `gpu_runner` | `''` | Labels of a self-hosted GPU runner for the upgrade pass (JSON array, e.g. `'["occidata"]'`), or `auto`: `kkt` unless it is offline, else `occidata` ([details](#choosing-the-gpu-runner)); empty disables it |
| `gpu_timeout_minutes` | `120` | Timeout of the upgrade pass; budget for a cold build |
| `timeout_minutes` | `60` | Timeout of the GitHub-hosted `build` job; raise it for a docs build that runs many examples on a cold cache |

| Secret | |
| --- | --- |
| `SSH_KEY` | for `ct-registry` |

The deployment uses `GITHUB_TOKEN`. `DOCUMENTER_KEY` is declared as an optional secret;
no caller passes it today (see the note in [Secrets](../conventions/secrets.md)).

## Cache of the compiled code

The job `build` keeps `~/.julia/compiled` in a cache. By default Julia compiles package
images for the processor it runs on, and rejects them on a processor that lacks one of its
features; the GitHub-hosted runners have several processors, so a cache found with its exact
key could be rejected almost entirely, and the installation took 27 minutes instead of 20
seconds on OptimalControl.jl. The job therefore sets `JULIA_CPU_TARGET: haswell` (AVX2),
which is part of the key of the cache.

Measured on 14 runners (CTActions#192), with 253 packages: images compiled for the processor
of the runner were accepted on another one only when it was the same model (two models with
the same name for Julia, `graniterapids`, were not compatible, so the name of the processor
in the key would not be enough). Images for `haswell` were accepted on all the runners, with
the same compilation time and size as before; an image with several targets, as in the
official binaries of Julia, took 60 % more time and 23 % more space.

The caches of the artifacts and of the compiled code are saved at the end of the job, and the
previous ones of the same branch and Julia version are then deleted (action
`.github/actions/prune-caches`): their keys hold the hash of the `Project.toml` files, so
every change of these files saves a new set, and the caches of a repository are limited to
10 GB (CTActions#196). A build on a tag restores the caches of `main` and saves none: only
another run on the same tag could restore them.

## Tags and `stable`

DocumenterVitepress decides from the tags of the local clone whether a release is the latest
one, and so whether it deploys to `stable` and to the aliases (`v1`, `v1.2`). The checkout is
shallow and has no other tag than the one being built, so both jobs fetch the tags (one
commit each, not the history). Without them, the patch of an older version (`v0.3.1` once
`v0.4.0` is out) would replace `stable`.

## PR previews

Deploying a preview of every PR build fills `gh-pages` with `previews/PR<n>` directories
nobody looks at. The workflow therefore passes `DOCUMENTER_PUSH_PREVIEW` to `make.jl`:
`"true"` only when the pull request asks for it, with the label `documentation push
preview` (a dispatched run receives `preview=true`; a `pull_request` run reads the label).
A dispatched run is not a `pull_request` event, which Documenter needs to deploy a preview:
the workflow sets `GITHUB_EVENT_NAME=pull_request` and `GITHUB_REF=refs/pull/<pr>/merge`
for the build ([label-dispatch](label-dispatch.md#what-the-reusable-workflows-do-with-pr)).
The caller's `make.jl` reads it:

```julia
# docs/make.jl
DocumenterVitepress.deploydocs(;
    repo=repo_url * ".git",
    devbranch="main",
    push_preview=get(ENV, "DOCUMENTER_PUSH_PREVIEW", "false") == "true",
)
```

`run documentation` alone builds the docs on the PR without deploying anything; with
`documentation push preview` as well, the build deploys the preview; the preview label
alone does nothing. A `make.jl` that still hardcodes `push_preview=true` ignores the
variable. Previews are removed once the PR is closed, by
[`documentation-preview-cleanup.yml`](documentation-preview-cleanup.md).

## GPU upgrade pass

With `gpu_runner` set, a second job `build-gpu` runs on that runner, on push and tags only
(never on a PR):

- `build` (GitHub-hosted) always runs first and deploys, unchanged: publishing never
  depends on a self-hosted box being online;
- `build-gpu` starts only once `build` has published (`needs: build`), and with
  `continue-on-error: true` it never fails the workflow: on success it redeploys the same
  site with real GPU output; on failure or a long SLURM queue, the published site stays.

This is *publish then upgrade*, not *attempt GPU then fall back*: a documentation job both
builds and deploys (`deploydocs` runs inside `make.jl`), so a single job cannot fall back,
and putting a self-hosted box on the critical path of publishing would be a reliability
regression. `build-gpu` runs its builds through `$OCCIDATA_GPU_RUN`, moves `TMPDIR`
off the node's `/tmp`, re-runs the build scripts of the docs environment (a persistent
depot can miss a package's build output, e.g. KNITRO.jl's `deps/deps.jl`), and retries
once after purging `compiled/`.

Used by OptimalControl.jl (`gpu_runner: '["occidata"]'`, `gpu_timeout_minutes: 180`,
CTActions#71, OptimalControl.jl#885) and CTSolvers.jl (`gpu_runner: '["kkt"]'`); both
move to `gpu_runner: 'auto'`.

### Choosing the GPU runner

`gpu_runner: 'auto'` adds a job `select-gpu` between `build` and `build-gpu`
([`select-gpu-runner.yml`](select-gpu-runner.md), `when_busy: 'skip'`): `kkt` if it is
online and idle, else `occidata` if it is online and idle, else **no GPU pass** for this
run: the site published by `build` stays, as when the pass fails. A pass is not queued for
a busy runner, since a queued pass holds the concurrency group of the caller (see
[ordering](#ordering-the-deployments)) and the runs of the next commits would wait for it
(CTActions#174). The caller passes the secrets `CT_RUNNERS_CLIENT_ID` and
`CT_RUNNERS_PRIVATE_KEY`; without them the fallback is used, and waited for. Size
`gpu_timeout_minutes` for the fallback (a cold `occidata` build takes ~38 min).

### Ordering the deployments

With a GPU pass, an older run's `build-gpu`, finishing long after a newer `build`, must
not redeploy older content over it. A concurrency group per ref queues the runs; on a PR
(no GPU pass) cancelling the older run is safe and saves time:

```yaml
# .github/workflows/Documentation.yml of a caller that sets gpu_runner
concurrency:
  group: documentation-${{ github.ref }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
```

While a run is in progress, GitHub keeps only the newest pending run of the group: a
burst of merges builds the first and the last commit. Tags carry their own ref and never
wait for `main`. Queuing rather than cancelling on `main` avoids killing a Julia process
on the self-hosted runner (see [Labels](../conventions/labels.md#the-types-list-without-opened)).

The group is held by the whole run, GPU pass included. A pass queued for a busy runner
would therefore make the next runs wait, their CPU `build` too, possibly for hours (a
queued job has no timeout of its own). That is why `select-gpu` skips the pass when no
GPU runner is online and idle ([choosing the GPU runner](#choosing-the-gpu-runner)). A run
that is stuck anyway (a runner taken between the choice and the start of the pass) can be
cancelled by hand: its `build-gpu` has not started, so no process is killed. A queued job
may ignore `gh run cancel`; `gh api -X POST repos/<repo>/actions/runs/<id>/force-cancel`
ends it.

## Superseded runs

On a pull request, a new run cancels the previous one of the same workflow and pull request;
nothing is cancelled on `main` or on a tag. See [Superseded runs](superseded-runs.md).

## On a push to `main`: the label `ci on main: changes only`

The first job, `changes`, decides whether the jobs of this workflow run on a push to `main`.
Without the label `ci on main: changes only` on the merged pull request they always run;
with it, they run only if a changed file can affect them. The input `ctactions_ref`
(default `main`) is the ref of CTActions whose scripts `changes` runs, to test a change. See
[CI on `main`](ci-on-main.md).
