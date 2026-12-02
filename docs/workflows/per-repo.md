# Workflows defined in a package

[← Workflows of control-toolbox](../README.md)

A few workflows hold their own logic in a package instead of calling CTActions: an
upstream action with nothing to factor out, a one-shot bootstrap, or experiments specific
to one package.

| Workflow | Where | Why it is not centralized |
| --- | --- | --- |
| `TagBot.yml` | every package | Thin wrapper over `JuliaRegistries/TagBot@v1`, an upstream action: nothing to factor. Triggered by an `issue_comment` from `JuliaTagBot` (registration) or `workflow_dispatch`; uses `GITHUB_TOKEN` and `DOCUMENTER_KEY` (`ssh:`) |
| `setup-repo.yml` | CTAppTemplate.jl only | One-shot bootstrap: renames the package, regenerates the UUID, sets authors and assignees, opens a setup PR. Meaningful only on a fresh copy of the template |
| `JOSS.yml` | OptimalControl.jl only | Compiles the JOSS paper under `joss/` |
| `CPUProbe.yml`, `GPUProbe.yml` | CTFlows.jl, CTSolvers.jl | Capability probes, see [below](#probes) |
| `DocsProbes.yml` | OptimalControl.jl | Documentation probes, see [below](#documentation-probes) |
| `CITargeted.yml` | CTFlows.jl | By hand: a subset of the tests (`tests`: file globs) on a chosen self-hosted runner (`kkt` or `occidata`), to iterate on one failing file. Calls `ci.yml` with `test_args` |
| `CronIntegration.yml` | CTFlows.jl | Weekly (Monday 03:00 UTC): the slow end-to-end tests excluded from regular CI (`test_args: 'cron'`), on GitHub-hosted runners and `occidata`; opens an issue on failure. Calls `ci.yml` |
| `CronJuMP.yml`, `CronOptimalControl.yml`, `CronOptimalControlScalarized.yml`, `CronComparison.yml`, `CronModelingToolkit.yml`, `cron-reusable.yml` | OptimalControlProblems.jl | One weekly workflow per test scope, with optional GPU coverage and report artifacts. Calls `ci.yml`/`ci-gpu.yml`; the package workflow handles the issue transitions |
| `benchmark-reusable.yml`, `benchmarks-orchestrator.yml` | CTBenchmarks.jl only | Benchmark orchestration specific to that repository |

`CTDirect.jl`'s former `GPU.yml` (label `run GPU`) predates the split CI and has been
replaced by it ([Runners](../conventions/runners.md#split-ci)).

## Probes

The word covers two kinds of probe, with **opposite contracts**. Read the one that applies:
applying the wrong one turns a diagnostic into a failing build, or a stale page into a
passing one.

| | Capability probe | Documentation probe |
| --- | --- | --- |
| Location | `probe/{cpu,gpu,…}/` | `docs/probes/` |
| Checks | what works (solver × model, device) | a claim of a documentation page that the docs build cannot execute |
| Outcome | **always succeeds**, prints a ✓/⚠/✗ matrix; diagnostic only, gates nothing | **fails** when the claim no longer holds |
| Runner | `probe/*/probe_*.jl`, each activates its folder | `docs/probes/run.jl`, docs environment, one process per probe |
| Workflow | `CPUProbe.yml`, `GPUProbe.yml` | `DocsProbes.yml`: on request, and weekly with an issue on failure |
| Packages | CTFlows.jl, CTSolvers.jl (and CTDirect.jl's `probe/shape`) | OptimalControl.jl |

### Capability probes

A package whose documentation states what works (which solver accepts which model, what
runs on a GPU) backs those statements with a **probe** rather than with tests, which would
fail the CI for what is a capability, not a bug. A probe always succeeds and prints a
capability matrix; it is diagnostic only and gates nothing. Same layout in every package:

| Path | Content |
| --- | --- |
| `probe/common.jl` | Helpers: a cell runs one experiment in `try/catch`, records warnings, and is marked ✓ (works and correct), ⚠ (runs, but wrong, not converged, or warned) or ✗ (throws); a matrix printer |
| `probe/cpu/probe_cpu.jl`, `probe/cpu/Project.toml` | CPU experiments; the script activates its folder and `dev`s the repository, so it measures the working tree |
| `probe/gpu/probe_gpu.jl`, `probe/gpu/Project.toml` | Device experiments; without a functional device every cell reports the error it really raises |
| `probe/README.md` | How to run, and the latest known results with their date and machine |
| `.github/workflows/CPUProbe.yml`, `GPUProbe.yml` | `ubuntu-latest` and a self-hosted GPU runner; label `run probe` or `workflow_dispatch` |

Judge a numerical result against a well-conditioned problem with an analytic solution:
solvers stop at a tolerance and may relax bounds by about that tolerance, so on a badly
conditioned problem a correct solve can look wrong (CTSolvers, MadNLP on GPU). On
`occidata`, the GPU step needs the `$OCCIDATA_GPU_RUN` prefix
([Runners](../conventions/runners.md#occidata-a-gpu-on-demand)).

### Documentation probes

A documentation page states things the docs build cannot execute: the error raised when a
package is **not** loaded (the build loads them all), behaviour in another environment, the
absence of output, an external link, the current behaviour of a known upstream bug. A
documentation probe checks one such claim and **fails on purpose** when it stops holding,
typically when the upstream bug is fixed; the page (its caveat) and the probe are then
updated.

| Path | Content |
| --- | --- |
| `docs/probes/<page>_<topic>.jl` | One probe per page or section: the header names the page, the claim and, for a known bug, the issue; it starts with `include("common.jl")` and checks each claim with `check(cond, claim)` |
| `docs/probes/common.jl` | Helpers shared by the probes |
| `docs/probes/run.jl` | Runs every probe (or those matching an argument) in a fresh Julia process with the docs environment; exits non-zero if one fails |
| `docs/probes/README.md` | What a probe is for, how to run and write one |
| `.github/workflows/DocsProbes.yml` | `ubuntu-latest`; label `run probe`, `workflow_dispatch`, and a weekly schedule |

The probes stay out of the documentation build and out of the regular CI: they are slow
(fresh processes, temporary environments), and a failure does not mean the site is wrong to
build. Only the **weekly run** opens an issue, labelled `probe-failure` and only if none is
open: an upstream fix reaches the docs through a release of a dependency, not through a change
in the package, so the failure is a to-do ("this page can drop its caveat"), not a broken
build. A run on a pull request or by hand is read in its own run.
