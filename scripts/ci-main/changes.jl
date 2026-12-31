# Whether a job of CI, Coverage, Breakage or Documentation must run on a push to `main`.
#
# Without the label `ci on main: changes only` on the pull request that was merged, the
# answer is always yes: everything runs, as it always did. With the label, a job runs only
# if the files changed since the last time that job ran and passed on `main` can affect it.
# After a release pull request, whatever the label, the tests and the breakage suite are
# skipped when they passed on the head of the pull request and the merge has the same tree.
# See docs/workflows/ci-on-main.md for the principle and the rules. Stdlib only; needs `gh`
# and `git`.
#
# usage:
#   julia changes.jl --repo OWNER/REPO --sha SHA --scope tests|coverage|breakage|docs
#                    --workflow FILE --job ID [--event push] [--ref refs/heads/main]
#                    [--run-id N] [--dir DIR]
#                    [--versions JSON --runs-on JSON]   the matrix of the job (scope tests)
#                    [--test-args ARGS]                 its tests (scope tests)
#                    [--group G]                        the suite (scope breakage)
#
# Prints `run=true|false`, `base_run=ID` (the run the diff starts from, or the run of the release pull request that stands for this one, if any) and `reason=…`, and appends them to $GITHUB_OUTPUT when set.
# Anything unexpected (no pull request found, no previous green run, a base that is not an
# ancestor, a failing command) answers `run=true`: the safe side is to run.

# `gh`: the standard output, or `nothing` when the command fails; tests replace `GH`.
@isdefined(gh_strip) || include(joinpath(@__DIR__, "..", "shared", "github.jl"))

# The same for `git` in a directory; `nothing` when the command fails.
@isdefined(GIT) || global GIT = Ref{Any}(function (dir, args)
    out = IOBuffer()
    ok = success(pipeline(`git -C $dir $args`; stdout=out, stderr=devnull))
    return ok ? String(take!(out)) : nothing
end)

git(dir, args...) = GIT[](dir, collect(String, args))

"The label on a pull request that asks for the changes-only mode on its merge."
const LABEL = "ci on main: changes only"

"Who may set the label: `CT_CI_CHANGES_ONLY_ACTORS` (comma-separated logins) or this list."
const DEFAULT_ACTORS = ["ocots"]

"The headline of the commit the formatter workflow makes; a pull request made only of it is formatting only."
const FORMAT_COMMIT = "Format .jl files"

"The top-level directories and files whose changes can affect each kind of job."
const SCOPES = Dict(
    "tests" => ["src/", "ext/", "test/", "Project.toml"],
    "coverage" => ["src/", "ext/", "test/", "Project.toml"],
    "breakage" => ["src/", "ext/", "Project.toml"],
    "docs" => ["docs/", "src/", "ext/", "Project.toml"],
)

"The top-level directories that belong to a scope above: a change in one of them leaves the other scopes alone."
const KNOWN_DIRS = ["src/", "ext/", "test/", "docs/"]

"Files that change nothing a job runs: the root documentation and configuration of the repository, and the issue and pull request templates."
const IGNORED = r"^(?:[^/]+\.md|\.gitignore|LICENSE|CITATION\.cff|_typos\.toml|\.markdownlint\.json|\.JuliaFormatter\.toml|formatter\.lock|\.github/ISSUE_TEMPLATE/.+|\.github/pull_request_template\.md)$"

allowed_actors() = filter(!isempty, strip.(split(get(ENV, "CT_CI_CHANGES_ONLY_ACTORS", join(DEFAULT_ACTORS, ",")), ",")))

"""
    relevant(scope, file) -> Bool

Whether a change to `file` (a path from the root) can affect the jobs of `scope`. A file in
one of the scope's directories does; a root file of documentation or configuration, or a
directory that belongs to another scope, or an issue or pull request template, does not;
anything else (the rest of `.github/`, a new top-level directory) does, because we cannot tell.
"""
function relevant(scope::AbstractString, file::AbstractString)
    for p in SCOPES[scope]
        (file == p || startswith(file, p)) && return true
    end
    occursin(IGNORED, file) && return false
    any(d -> startswith(file, d), KNOWN_DIRS) && return false
    return true
end

"The pull request merged as `sha`: `(number, head_ref, head_sha, labels)`, or `nothing`."
function merged_pr(repo, sha)
    out = gh("api", "repos/$repo/commits/$sha/pulls", "--jq",
             "[.[] | select(.merged_at != null and .merge_commit_sha == \"$sha\")] | .[0] // empty | " *
             "\"\\(.number)\\t\\(.head.ref)\\t\\(.head.sha)\\t\\([.labels[].name] | join(\",\"))\"")
    (out === nothing || isempty(strip(out))) && return nothing
    number, head, head_sha, labels = split(rstrip(out, '\n'), '\t'; limit=4)
    return (; number=parse(Int, number), head_ref=String(head), head_sha=String(head_sha), labels=String.(split(labels, ',')))
end

"The login that last put `LABEL` on the pull request, or `nothing`."
function labeler(repo, pr)
    out = gh("api", "repos/$repo/issues/$pr/events", "--paginate", "--jq",
             ".[] | select(.event == \"labeled\" and .label.name == \"$LABEL\") | .actor.login")
    out === nothing && return nothing
    logins = filter(!isempty, strip.(split(out, '\n')))
    return isempty(logins) ? nothing : last(logins)
end

"Whether the pull request holds only formatter commits and changes only `.jl` files."
function format_only(repo, pr)
    commits = gh("api", "repos/$repo/pulls/$pr/commits", "--paginate", "--jq",
                 ".[] | .commit.message | split(\"\\n\") | .[0]")
    files = gh("api", "repos/$repo/pulls/$pr/files", "--paginate", "--jq", ".[].filename")
    (commits === nothing || files === nothing) && return false
    heads = filter(!isempty, strip.(split(commits, '\n')))
    names = filter(!isempty, strip.(split(files, '\n')))
    return !isempty(heads) && all(==(FORMAT_COMMIT), heads) && !isempty(names) && all(endswith(".jl"), names)
end

"Whether the job `name` reported by the API is the workflow job `id` (`id`, `id (matrix…)`, `caller / id (…)`)."
job_of(name::AbstractString, id::AbstractString) = occursin(Regex("(^| / )" * id * "( |\$)"), name)

"""
    matrix_cells(job, versions, runs_on) -> Vector{String}

The names GitHub gives to the cells of the job `job` of `ci.yml`, from its inputs `versions`
and `runs_on` (JSON arrays; an element of `runs_on` is a label or an array of labels):
`test (1.13, ubuntu-latest)`. Empty when an input is not of that form.
"""
function matrix_cells(job, versions, runs_on)
    element = r"\[[^\[\]]*\]|\"[^\"]*\""
    function elements(json)
        m = match(r"^\s*\[(.*)\]\s*$"s, json)
        (m === nothing || !isempty(strip(replace(m[1], element => ""), [' ', '\n', '\t', ',']))) && return String[]
        return [join((x[1] for x in eachmatch(r"\"([^\"]*)\"", e.match)), ", ") for e in eachmatch(element, m[1])]
    end
    return ["$job ($v, $r)" for v in elements(versions) for r in elements(runs_on)]
end

"The name of a job without its callers: `test (1.13, kkt)` for `test-gpu-kkt / test (1.13, kkt)`."
inner_name(name::AbstractString) = String(last(split(name, " / ")))

"""
    caller_test_args(workflow) -> Dict{String,Union{String,Nothing}}

The `test_args` that each top-level job of a workflow file (its text) gives to the workflow it
calls: `""` when it gives none, `nothing` when it is not a plain value on one line (an
expression, for example), since what it was in a past run cannot be told.
"""
function caller_test_args(workflow::AbstractString)
    callers = Dict{String,Union{String,Nothing}}()
    injobs, job = false, nothing
    for line in eachline(IOBuffer(workflow))
        startswith(lstrip(line), "#") && continue
        if occursin(r"^\S", line)
            injobs, job = occursin(r"^jobs:\s*(#.*)?$", line), nothing
        elseif injobs && (m = match(r"^  ([A-Za-z0-9_-]+):\s*(#.*)?$", line)) !== nothing
            job = String(m[1])
            callers[job] = ""
        elseif job !== nothing && (m = match(r"^      test_args:\s*(.*)$", line)) !== nothing
            v = match(r"^(?:'([^']*)'|\"([^\"\\]*)\"|([A-Za-z0-9_./-]+(?: [A-Za-z0-9_./-]+)*))\s*(?:#.*)?$", m[1])
            value = v === nothing ? nothing : something(v[1], v[2], v[3])
            callers[job] = value === nothing || occursin("\${{", value) ? nothing : String(value)
        end
    end
    return callers
end

"The tree of a commit, or `nothing`."
function tree_of(repo, sha)
    out = gh("api", "repos/$repo/git/commits/$sha", "--jq", ".tree.sha")
    return out === nothing || isempty(strip(out)) ? nothing : strip(out)
end

"The jobs of a run that were not skipped, as `(name, conclusion)`, or `nothing` when they cannot be read."
function executed_jobs(repo, run)
    out = gh("api", "repos/$repo/actions/runs/$run/jobs?per_page=100", "--paginate", "--jq",
             ".jobs[] | \"\\(.name)\\t\\(.conclusion)\"")
    out === nothing && return nothing
    jobs = [(String(n), String(c)) for (n, c) in (split(l, '\t') for l in split(out, '\n'; keepempty=false))]
    return filter(j -> last(j) != "skipped", jobs)
end

"""
    proven_on_pr(repo, sha, pr; scope, workflow, cells, test_args, group) -> (; run, reason)

Whether the release pull request `pr`, merged as `sha`, has already run and passed what this
job would run: `run` is the id of a run on its head that proves it, or `nothing`, and `reason`
says why. The proof needs all of these:

- the merge commit has the tree of the head of the pull request;
- scope `tests`: every cell of `cells` ran, called with the same `test_args`, and its latest
  outcome is `success`. The job that calls has another name on a pull request
  (`test-gpu-kkt`, `test-gpu-main` on `main`), and two callers may share a cell with
  different tests, so `test_args` is read in the workflow file for the caller of each job;
- scope `breakage`: the latest run that left the report of `group` has nothing but successes.

Only the runs dispatched on the branch count: they check out the head itself, where a
`pull_request` run checks out a merge with the `main` of that time.
"""
function proven_on_pr(repo, sha, pr; scope, workflow, cells=String[], test_args="", group="")
    no(reason) = (; run=nothing, reason)
    scope in ("tests", "breakage") || return no("the scope $scope always runs after a release")
    merge, head = tree_of(repo, sha), tree_of(repo, pr.head_sha)
    (merge === nothing || head === nothing) && return no("cannot read the trees of the merge and of the pull request")
    merge == head || return no("the merge does not have the tree of the head of the pull request")
    out = gh("api", "repos/$repo/actions/workflows/$workflow/runs?head_sha=$(pr.head_sha)&event=workflow_dispatch&per_page=100",
             "--jq", ".workflow_runs[] | select(.head_branch == \"$(pr.head_ref)\") | .id")
    out === nothing && return no("cannot read the runs of the pull request")
    runs = sort!(parse.(Int, split(out)); rev=true)
    if scope == "breakage"
        isempty(group) && return no("the group of the suite is not known")
        for run in runs
            found = gh("api", "repos/$repo/actions/runs/$run/artifacts?per_page=100", "--paginate", "--jq",
                       ".artifacts[] | select(.name == \"breakage-$group\" and (.expired | not)) | .name")
            (found === nothing || isempty(strip(found))) && continue
            jobs = executed_jobs(repo, run)
            jobs === nothing && return no("cannot read the jobs of run $run")
            ran = [(n, c) for (n, c) in jobs if job_of(n, "break") || job_of(n, "report")]
            any(((n, _),) -> job_of(n, "report"), ran) && all(((_, c),) -> c == "success", ran) &&
                return (; run, reason="the suite `$group` passed there (run $run)")
            return no("the suite `$group` did not pass on the pull request (run $run)")
        end
        return no("no report of the suite `$group` on the head of the pull request")
    end
    isempty(cells) && return no("the matrix of the job is not known")
    file = gh("api", "repos/$repo/contents/.github/workflows/$workflow?ref=$(pr.head_sha)", "-H", "Accept: application/vnd.github.raw")
    file === nothing && return no("cannot read $workflow on the pull request")
    callers = caller_test_args(file)
    same_tests(name) = get(callers, first(split(name, " / ")), nothing) == test_args
    left, proof = Set(cells), Int[]
    for run in runs
        isempty(left) && break
        jobs = executed_jobs(repo, run)
        jobs === nothing && return no("cannot read the jobs of run $run")
        for cell in collect(left)
            outcomes = [c for (n, c) in jobs if inner_name(n) == cell && same_tests(n)]
            isempty(outcomes) && continue
            all(==("success"), outcomes) || return no("`$cell` did not pass on the pull request (run $run)")
            delete!(left, cell)
            push!(proof, run)
        end
    end
    isempty(left) || return no("`$(first(sort!(collect(left))))` did not run on the head of the pull request with the same test_args")
    return (; run=maximum(proof), reason="$(length(cells)) job(s) passed there (run $(join(sort!(unique(proof)), ", ")))")
end

"""
    last_green(repo, workflow, job, sha, run_id; proven=_ -> nothing) -> Union{NamedTuple,Nothing}

`(; sha, run)`: the head commit, and the id, of the latest push run of `workflow` on `main` in which a job `job` ran and
every such job passed (none failed or was cancelled). A run whose jobs were all skipped does
not count: it reports success without having tested anything, unless `proven(head)` gives the
run of the release pull request merged as `head` that passed them. `run` is then that one: it
has the breakage baseline, even if the copy of it on `main` failed. The run `run_id` (the current
one) and the commit `sha` are left out.
"""
function last_green(repo, workflow, job, sha, run_id; proven=_ -> nothing)
    runs = gh("api", "repos/$repo/actions/workflows/$workflow/runs?branch=main&event=push&status=completed&per_page=30",
              "--jq", ".workflow_runs[] | \"\\(.id)\\t\\(.head_sha)\"")
    runs === nothing && return nothing
    for line in split(strip(runs), '\n')
        isempty(line) && continue
        id, head = split(line, '\t')
        (head == sha || id == string(run_id)) && continue
        jobs = gh("api", "repos/$repo/actions/runs/$id/jobs?per_page=100", "--jq",
                  ".jobs[] | \"\\(.name)\\t\\(.conclusion)\"")
        jobs === nothing && continue
        concl = [String(c) for (n, c) in (split(l, '\t') for l in split(strip(jobs), '\n') if !isempty(l)) if job_of(n, job)]
        isempty(concl) && continue
        (any(==("failure"), concl) || any(==("cancelled"), concl)) && continue
        any(==("success"), concl) && return (; sha=String(head), run=parse(Int, id))
        stand_in = all(==("skipped"), concl) ? proven(head) : nothing
        stand_in === nothing || return (; sha=String(head), run=stand_in)
    end
    return nothing
end

"""
    decide(repo, sha; scope, workflow, job, event="push", ref="refs/heads/main", run_id=0, dir=".",
           versions="", runs_on="", test_args="", group="") -> (; run::Bool, reason::String, base_run::String)

Whether the job must run. See the file header for the rules, in order. `base_run` is the id
of the run the diff starts from, or of the run of the release pull request that stands for
this one (empty when there is none): a skipped Breakage run copies its baseline from it.
"""
function decide(repo, sha; scope, workflow, job, event="push", ref="refs/heads/main", run_id=0, dir=".",
                versions="", runs_on="", test_args="", group="")
    answer(run, reason; base_run="") = (; run, reason, base_run)
    (event == "push" && ref == "refs/heads/main") || return answer(true, "not a push to main: everything runs")
    pr = merged_pr(repo, sha)
    pr === nothing && return answer(true, "no merged pull request found for $sha: everything runs")
    is_release(p) = startswith(p.head_ref, "release/")
    evidence(commit, p) = proven_on_pr(repo, commit, p; scope, workflow, test_args, group, cells=matrix_cells(job, versions, runs_on))
    if is_release(pr)
        proof = evidence(sha, pr)
        what = "PR #$(pr.number) is a release PR ($(pr.head_ref))"
        proof.run === nothing && return answer(true, "$what: this job runs, because $(proof.reason)")
        return answer(false, "$what with the tree of this commit, and $(proof.reason)"; base_run=string(proof.run))
    end
    LABEL in pr.labels || return answer(true, "PR #$(pr.number) has no label `$LABEL`: everything runs")
    who = labeler(repo, pr.number)
    (who !== nothing && who in allowed_actors()) ||
        return answer(true, "the label was set by $(something(who, "nobody found")), who may not: everything runs")
    # a run on `main` skipped after a release is green on the strength of the release PR
    proven(head) = (p = merged_pr(repo, head); p !== nothing && is_release(p) ? evidence(head, p).run : nothing)
    green = last_green(repo, workflow, job, sha, run_id; proven)
    green === nothing && return answer(true, "no earlier green run of `$job` on main: everything runs")
    base, base_run = green.sha, string(green.run)
    format_only(repo, pr.number) &&
        return answer(false, "PR #$(pr.number) holds only `$FORMAT_COMMIT` commits on .jl files: nothing to run"; base_run)
    git(dir, "merge-base", "--is-ancestor", base, sha) === nothing &&
        return answer(true, "the last green base $(base[1:7]) is not an ancestor of $(sha[1:7]): everything runs")
    changed = git(dir, "diff", "--name-only", base, sha)
    changed === nothing && return answer(true, "cannot diff $(base[1:7])..$(sha[1:7]): everything runs")
    files = filter(!isempty, strip.(split(changed, '\n')))
    hit = filter(f -> relevant(scope, f), files)
    isempty(hit) && return answer(false, "since $(base[1:7]), no change can affect `$job` ($(length(files)) files, scope $scope)"; base_run)
    return answer(true, "since $(base[1:7]), $(length(hit)) of $(length(files)) files can affect `$job` (e.g. $(first(hit)))"; base_run)
end

function main(args)
    opt(name, default=nothing) = (i = findfirst(==("--$name"), args); i === nothing ? default : args[i+1])
    repo, sha, scope = opt("repo"), opt("sha"), opt("scope")
    workflow, job = opt("workflow"), opt("job")
    if any(isnothing, (repo, sha, scope, workflow, job)) || !haskey(SCOPES, scope)
        println(stderr, "usage: changes.jl --repo OWNER/REPO --sha SHA --scope $(join(sort(collect(keys(SCOPES))), '|')) --workflow FILE --job ID")
        return 2
    end
    d = decide(repo, sha; scope, workflow=basename(workflow), job, event=opt("event", "push"),
               ref=opt("ref", "refs/heads/main"), run_id=parse(Int, opt("run-id", "0")), dir=opt("dir", "."),
               versions=opt("versions", ""), runs_on=opt("runs-on", ""), test_args=opt("test-args", ""), group=opt("group", ""))
    println("run=$(d.run)"); println("base_run=$(d.base_run)"); println("reason=$(d.reason)")
    out = get(ENV, "GITHUB_OUTPUT", "")
    isempty(out) || open(out, "a") do io
        println(io, "run=$(d.run)"); println(io, "base_run=$(d.base_run)"); println(io, "reason=$(d.reason)")
    end
    summary = get(ENV, "GITHUB_STEP_SUMMARY", "")
    isempty(summary) || open(summary, "a") do io
        println(io, "**ci on main** — `$job`: ", d.run ? "runs" : "skipped", " — ", d.reason)
    end
    return 0
end

abspath(PROGRAM_FILE) == (@__FILE__) && exit(main(ARGS))
