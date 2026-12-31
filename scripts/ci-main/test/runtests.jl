# Tests of the changes-only decision (scripts/ci-main/changes.jl).
#
# usage: julia scripts/ci-main/test/runtests.jl
#
# `gh` (`GH`) and `git` (`GIT`) are replaced by functions, so nothing goes to the network:
# the pull request, its commits and files, the label events and the earlier runs are
# described by a table; the diff comes from a throwaway git repository.

using Test

include(joinpath(@__DIR__, "..", "changes.jl"))

const SHA = repeat("c", 40)
const BASE = repeat("b", 40)

"Answers `gh` from a table of (substring of the arguments => output); anything else fails."
function with_gh(f::Function, table)
    real = GH[]
    GH[] = function (args)
        line = join(args, " ")
        for (needle, out) in table
            occursin(needle, line) && return out
        end
        return nothing
    end
    try
        return f()
    finally
        GH[] = real
    end
end

"A repository with a commit `BASE`-like and a following one touching `files`; returns (dir, base, head)."
function repo_with(files)
    dir = mktempdir()
    run(`git -C $dir init -q -b main`)
    run(`git -C $dir config user.email t@t`); run(`git -C $dir config user.name t`)
    write(joinpath(dir, "Project.toml"), "name = \"X\"\n")
    run(`git -C $dir add -A`); run(`git -C $dir commit -q -m base`)
    base = strip(read(`git -C $dir rev-parse HEAD`, String))
    for f in files
        mkpath(dirname(joinpath(dir, f))); write(joinpath(dir, f), "x$(rand())\n")
    end
    run(`git -C $dir add -A`); run(`git -C $dir commit -q -m change`)
    head = strip(read(`git -C $dir rev-parse HEAD`, String))
    return dir, base, head
end

const HEAD = repeat("e", 40)
pr_line(labels; head="docs/something", number=7) = "$number\t$head\t$HEAD\t$(join(labels, ","))\n"
runs_line(base) = "11\t$base\n12\t$(repeat("d", 40))\n"
green_jobs = "call / test (1.10, ubuntu-latest)\tsuccess\ncall / test (1.12, ubuntu-latest)\tsuccess\n"

function table(; labels=[LABEL], head="docs/x", actor="ocots", commits="", files="", base=BASE, jobs=green_jobs)
    return [
        "/pulls --jq" => pr_line(labels; head),
        "issues/7/events" => actor === nothing ? "" : "$actor\n",
        "pulls/7/commits" => commits,
        "pulls/7/files" => files,
        "workflows/CI.yml/runs" => base === nothing ? "" : runs_line(base),
        "actions/runs/11/jobs" => jobs,
        "actions/runs/12/jobs" => "call / test (1.10, ubuntu-latest)\tfailure\n",
    ]
end

@testset "relevant" begin
    @test relevant("tests", "src/A.jl")
    @test relevant("tests", "test/suite/a.jl")
    @test !relevant("tests", "docs/src/index.md")
    @test relevant("docs", "docs/make.jl")
    @test relevant("docs", "src/A.jl")            # docstrings
    @test !relevant("docs", "test/runtests.jl")
    @test relevant("breakage", "ext/E.jl")
    @test !relevant("breakage", "test/a.jl")
    @test !relevant("breakage", "docs/make.jl")
    for s in keys(SCOPES)
        @test relevant(s, "Project.toml")
        @test !relevant(s, "CHANGELOG.md")
        @test !relevant(s, "AGENTS.md")
        @test !relevant(s, ".gitignore")
        @test !relevant(s, ".github/ISSUE_TEMPLATE/bug.yml")
        @test !relevant(s, ".github/ISSUE_TEMPLATE/config.yml")
        @test !relevant(s, ".github/pull_request_template.md")
        @test relevant(s, ".github/workflows/CI.yml")   # unknown: run
        @test relevant(s, ".github/dependabot.yml")
        @test relevant(s, ".github/ISSUE_TEMPLATE")      # the folder itself, not a template
        @test relevant(s, "sub/.github/ISSUE_TEMPLATE/bug.yml")
        @test relevant(s, "newdir/file.jl")
    end
end

@testset "job_of" begin
    @test job_of("call / test (1.10, ubuntu-latest, x64)", "test")
    @test job_of("test", "test")
    @test !job_of("call / test-gpu (1)", "test")
    @test !job_of("call / retest", "test")
end

@testset "decide" begin
    dir, base, head = repo_with(["docs/src/a.md"])
    d(tbl; kw...) = with_gh(() -> decide("o/r", head; scope="tests", workflow="CI.yml", job="test", dir, kw...), tbl)

    @testset "everything runs unless asked" begin
        @test d(table(); event="pull_request").run
        @test d(table(); ref="refs/tags/v1").run
        @test d(table(labels=String["x"], base=base)).run                 # no label
        @test occursin("no label", d(table(labels=String["x"], base=base)).reason)
        @test d(table(head="release/v1.0.0", base=base)).run              # release PR
        @test occursin("release", d(table(head="release/v1.0.0", base=base)).reason)
        @test d(table(actor="someone", base=base)).run                    # wrong actor
        @test occursin("may not", d(table(actor="someone", base=base)).reason)
        @test d(table(actor=nothing, base=base)).run
        @test d([("nothing", "")]).run                                     # no PR found
        @test d(table(base=nothing)).run                                   # no green run
    end

    @testset "changes only" begin
        r = d(table(base=base))                       # docs/ changed, scope tests
        @test !r.run
        r = with_gh(() -> decide("o/r", head; scope="docs", workflow="CI.yml", job="test", dir), table(base=base))
        @test r.run
        @test occursin("docs/src/a.md", r.reason)
    end

    @testset "the base is a run where the job really passed" begin
        @test d(table(base=base, jobs="call / test (1.10)\tskipped\n")).run     # skipped run: not a base
        @test d(table(base=base, jobs="call / test (1.10)\tfailure\n")).run     # failed run
        @test d(table(base=base, jobs="call / other\tsuccess\n")).run           # the job did not run there
        @test !d(table(base=base, jobs="call / test (1.10)\tsuccess\ncall / test (1.12)\tskipped\n")).run
    end

    @testset "the base must be an ancestor" begin
        @test d(table(base=repeat("a", 40))).run
    end

    @testset "formatting only" begin
        fmt = table(commits="Format .jl files\nFormat .jl files\n", files="src/A.jl\next/E.jl\n")
        @test !with_gh(() -> decide("o/r", head; scope="tests", workflow="CI.yml", job="test", dir), fmt).run
        for (c, f) in (("Format .jl files\nfix bug\n", "src/A.jl\n"),      # another commit
                       ("Format .jl files\n", "src/A.jl\nREADME.md\n"),     # not only .jl
                       ("", "src/A.jl\n"))
            t = table(commits=c, files=f)
            @test with_gh(() -> decide("o/r", head; scope="tests", workflow="CI.yml", job="test", dir), t).run
        end
        # the label and the actor still count
        @test with_gh(() -> decide("o/r", head; scope="tests", workflow="CI.yml", job="test", dir),
                      table(labels=String[], commits="Format .jl files\n", files="src/A.jl\n")).run
        @test with_gh(() -> decide("o/r", head; scope="tests", workflow="CI.yml", job="test", dir),
                      table(actor="someone", commits="Format .jl files\n", files="src/A.jl\n")).run
    end

    @testset "the baseline run is reported" begin
        @test d(table(base=base)).base_run == "11"
        @test d(table(commits="Format .jl files\n", files="src/A.jl\n", base=base)).base_run == "11"
        @test d(table(labels=String[], base=base)).base_run == ""
        # formatting only, but nothing to start from: run
        @test d(table(commits="Format .jl files\n", files="src/A.jl\n", base=nothing)).run
    end

    @testset "a change that matters" begin
        dir2, base2, head2 = repo_with(["src/A.jl"])
        r = with_gh(() -> decide("o/r", head2; scope="tests", workflow="CI.yml", job="test", dir=dir2), table(base=base2))
        @test r.run
    end
end

@testset "matrix_cells" begin
    @test matrix_cells("test", "[\"1.10\",\"1.13\"]", "[\"ubuntu-latest\", \"macos-latest\"]") ==
          ["test (1.10, ubuntu-latest)", "test (1.10, macos-latest)", "test (1.13, ubuntu-latest)", "test (1.13, macos-latest)"]
    @test matrix_cells("test", "[\"1\"]", "[[\"kkt\"]]") == ["test (1, kkt)"]
    @test matrix_cells("test", "[\"1\"]", "[[\"self-hosted\", \"kkt\"]]") == ["test (1, self-hosted, kkt)"]
    for bad in ("", "[]", "ubuntu-latest", "[1.10]", "[{\"group\": \"g\"}]", "[\"a\", x]")
        @test isempty(matrix_cells("test", "[\"1\"]", bad))
        @test isempty(matrix_cells("test", bad, "[\"ubuntu-latest\"]"))
    end
end

@testset "caller_test_args" begin
    f(v) = caller_test_args("jobs:\n  a:\n    with:\n      test_args: $v\n")["a"]
    @test f("'GPU'") == f("\"GPU\"") == f("GPU") == f("'GPU' # note") == "GPU"
    @test f("''") == ""
    for v in ("\${{ x }}", "'\${{ x }}'", "", "|", ">-", "*anchor", "'it''s'")
        @test f(v) === nothing
    end
    @test isempty(caller_test_args("on:\n  push:\n"))
end

@testset "release pull request" begin
    versions, ubuntu, kkt = "[\"1.10\",\"1.13\"]", "[\"ubuntu-latest\"]", "[[\"kkt\"]]"
    cpu = "test-cpu / test (1.10, ubuntu-latest)\tsuccess\ntest-cpu / test (1.13, ubuntu-latest)\tsuccess\ntest-gpu-kkt\tskipped\n"
    gpu = "test-gpu-kkt / test (1.10, kkt)\tsuccess\ntest-gpu-kkt / test (1.13, kkt)\tsuccess\ntest-cpu\tskipped\n"
    suite = "packages / plan\tsuccess\npackages / break (A, o, test, latest)\tsuccess\npackages / report\tsuccess\napplications\tskipped\n"
    callers = """
        on:
          push:
        jobs:
          test-cpu:
            uses: ci.yml
            with:
              runs_on: '["ubuntu-latest"]'
          test-gpu-kkt:   # GPU
            uses: ci.yml
            with:
              test_args: 'GPU'
          test-extended:
            with:
              test_args: extended suite  # a comment
          test-scope:
            with:
              test_args: \${{ needs.scope.outputs.test_args }}
        """
    # runs 21 (CPU) and 22 (GPU) of the tests, 31 of the suite, on the head of the PR
    function release(; head="release/v1.0.0", tree="t1", file=callers, runs="21\n22\n", cpu=cpu, gpu=gpu,
                     suite=suite, artifact="breakage-packages\n", pr_labels=String[], extra=[])
        return Pair{String,Any}[extra...,
            "commits/$SHA/pulls" => pr_line(pr_labels; head),
            "git/commits/$SHA" => "t1\n", "git/commits/$HEAD" => tree,
            "contents/.github/workflows/CI.yml?ref=$HEAD" => file,
            "CI.yml/runs?head_sha=$HEAD" => runs, "Breakage.yml/runs?head_sha=$HEAD" => "31\n",
            "runs/21/jobs" => cpu, "runs/22/jobs" => gpu, "runs/31/jobs" => suite,
            "runs/31/artifacts" => artifact]
    end
    tests(tbl; runs_on=ubuntu, versions=versions, scope="tests", test_args="") = with_gh(tbl) do
        decide("o/r", SHA; scope, workflow="CI.yml", job="test", versions, runs_on, test_args)
    end
    breakage(tbl; group="packages") = with_gh(tbl) do
        decide("o/r", SHA; scope="breakage", workflow="Breakage.yml", job="break", group)
    end

    @testset "skipped when the same tree passed" begin
        r = tests(release())
        @test !r.run && r.base_run == "21" && occursin("run 21", r.reason)
        r = tests(release(); runs_on=kkt, test_args="GPU")            # another caller there, `test-gpu-main` here
        @test !r.run && r.base_run == "22"
        r = breakage(release())
        @test !r.run && r.base_run == "31"           # the baseline is carried from it
        @test !tests(release(pr_labels=[LABEL])).run # the label changes nothing
    end

    @testset "any missing piece runs the job" begin
        @test tests(release(tree="t2")).run
        @test occursin("tree", tests(release(tree="t2")).reason)
        @test tests(release(tree=nothing)).run
        @test tests(release(file=nothing)).run
        @test tests(release(file="jobs:\n")).run                         # unknown caller
        @test tests(release(); test_args="extended").run                # other tests than the PR's
        @test tests(release(); runs_on=kkt).run
        @test tests(release(cpu=replace(cpu, "test-cpu" => "test-scope"))).run   # an expression
        @test tests(release(runs=nothing)).run
        @test tests(release(runs="")).run
        @test tests(release(cpu=nothing)).run
        @test tests(release(); runs_on="[[\"occidata\"]]").run          # another runner
        @test tests(release(); versions="[\"1.10\",\"1.12\"]").run        # another version
        @test tests(release(); runs_on="").run                          # unknown matrix
        @test tests(release(tree="t2", pr_labels=[LABEL])).run
        for c in ("failure", "cancelled", "null", "skipped")
            @test tests(release(cpu=replace(cpu, "(1.13, ubuntu-latest)\tsuccess" => "(1.13, ubuntu-latest)\t$c"))).run
            @test breakage(release(suite=replace(suite, "report\tsuccess" => "report\t$c"))).run
        end
        @test breakage(release(artifact="")).run                        # expired, or another group
        @test breakage(release(); group="").run
        for scope in ("coverage", "docs")
            @test tests(release(); scope).run
        end
    end

    @testset "the latest outcome counts" begin
        failed = replace(cpu, "success" => "failure")
        @test tests(release(gpu=failed)).run                            # 22 is after 21
        # another caller with the same cells and other tests neither proves nor hides
        other = replace(cpu, "test-cpu" => "test-extended")
        @test tests(release(cpu=failed, gpu=other)).run
        @test tests(release(cpu=other, gpu="")).run
        @test !tests(release(gpu=other)).run
        @test !tests(release(gpu=other); test_args="extended suite").run
        @test !tests(release(cpu=failed, gpu=cpu)).run
    end

    @testset "a run skipped after a release is a base" begin
        dir, base, head = repo_with(["docs/src/a.md"])
        after(; kw...) = with_gh([
            "commits/$head/pulls" => "8\tdocs/x\t$HEAD\t$LABEL\n",
            "issues/8/events" => "ocots\n",
            "runs?branch=main" => "41\t$base\n",
            "runs/41/jobs" => "test-cpu / test\tskipped\n",
            "commits/$base/pulls" => pr_line(String[]; head="release/v1.0.0"),
            "git/commits/$base" => "t1\n",
            release(; kw...)...]) do
            decide("o/r", head; scope="tests", workflow="CI.yml", job="test", dir, versions, runs_on=ubuntu)
        end
        r = after()
        @test !r.run && r.base_run == "21"         # the run of the PR, which has the artifacts
        @test after(tree="t2").run                                      # skipped, and nothing proves it
    end
end

@testset "command line" begin
    @test main(String[]) == 2
    @test main(["--repo", "o/r", "--sha", SHA, "--scope", "nope", "--workflow", "CI.yml", "--job", "test"]) == 2
end
