# `trim.yml`: compilation with `juliac --trim=safe`

[← Workflows of control-toolbox](../README.md)

Checks that a package still compiles with `juliac --trim=safe`, on the current release of
Julia. The package keeps a program, `test/trim/consumer.jl`, that uses what must compile; the
workflow compiles it, counts the calls the compiler refuses, runs it, and compares its text
with the one of `julia`. Caller: `Trim.yml`. GitHub-hosted, no label, one to two
minutes, mostly the compilation of the package.

It is a stricter test of type stability than JET on what the program covers, error paths
included: a call whose types are not known is refused, and a program can compile and still
print something else.

## Caller

```yaml
# .github/workflows/Trim.yml
name: Trim

on:
  pull_request:
    paths:
      - 'src/**'
      - 'test/trim/**'
      - 'Project.toml'
      - '.github/workflows/Trim.yml'
  workflow_dispatch:

jobs:
  call:
    uses: control-toolbox/CTActions/.github/workflows/trim.yml@main
```

The filter on the paths is in the caller, since a reusable workflow cannot hold one. A
package may also run it on pushes to `main` and tags.

## Inputs

| Input | Default | Meaning |
| --- | --- | --- |
| `package` | `'.'` | Folder of the package in the repository |
| `julia_version` | `'1'` | Version of Julia that compiles the program |
| `ctactions_ref` | `'main'` | Ref of CTActions the script is checked out from |

## The program

`test/trim/consumer.jl` defines `@main`, is a correct program under `julia` too, and returns
0 when all is well: another exit status is a failure. `stdout` and `stderr` are compared
separately. Two habits of compiled programs: print
on `Core.stdout`, whose type the compiler knows, and tell a caught exception apart by `isa`
before displaying it. It loads the package and standard
libraries only, with nothing to declare. Its text must not depend on the run (no time, no path, no address).

## What is specific to a package

In `test/trim/trim.toml`, optional, every key too. It is a file of the package and not inputs
of the workflow, so that a run by hand reads it as well. An unknown key fails the check.

| Key | Default | Meaning |
| --- | --- | --- |
| `args` | `[]` | Arguments of the program. A value known at run time only keeps the compiler from computing the result itself |
| `last_line` | none | Last line of the program on `stdout`: the check fails if it is not reached |
| `advice` | none | Printed when the check fails: where to look first |
| `[[comparable]]` | none | A rule, `pattern` (a regular expression; `^` and `$` are the ends of a line) and `with` (its replacement, `\1` for a group), applied to both texts before they are compared, in the order of the file. For the differences that are by design |

```toml
args = ["word"]
last_line = "end of the program"

# a compiled program has no names of functions to read
[[comparable]]
pattern = 'Cannot call \w+ on object'
with = "Cannot call (function) on object"
```

## When it runs, and what red means

- **Not to be required for a merge.** JuliaC and the trimming are experimental: a new release
  of Julia can refuse a program that did not change.
- **On a pull request**, the run is red when the check fails.
- **On any other event** (by hand, `main`, a tag), the job is red and the run green: a release
  waits for green runs on the commit of `main` it starts from.
- **Not on a release pull request** (`release/…`): it changes no code, and `release.jl`
  merges it only if every job that ran passed.
- On a pull request, a new run cancels the previous one ([superseded runs](superseded-runs.md)).

## How it is built

[`scripts/trim/check.jl`](../../scripts/trim/check.jl) does everything, in temporary
environments; by hand:

```
julia --startup-file=no scripts/trim/check.jl [folder of the package]
```

- **The version of JuliaC is fixed** in the script, for all the packages: the options and the
  log of JuliaC are read here.
- **The refused calls are counted in the log**: JuliaC can link a program and report success
  with some.
- **JuliaC never runs with `--verbose`**, and an output is cut where it quotes a
  command with its environment: both show the whole environment of the job.
- **JuliaC compiles for the current processor only** (`JULIA_CPU_TARGET=native`). By default it
  targets several, and compiles the package a second time for them: 162 s instead of 78 s for
  OptimalControlModels.jl, 38 s instead of 27 s for CTBase.jl (4 cores, nothing compiled
  before).
- **No cache**: it would help only when the sources did not change, and take its share of the
  10 GB of caches of the repository.
- The environment must load the package of the folder, not another version: this is checked.
- The packages come from General: `ct-registry` is not added.

## Tests

[`trim-tests.yml`](../../.github/workflows/trim-tests.yml) runs
`julia scripts/trim/test/runtests.jl` (the configuration, the log, the comparison, then the
whole check on a small package and on copies of it broken in one way each: a text that
differs, a refused call, an error, an early stop), and calls `trim.yml` itself on that package.
