# Tests of the check with juliac (scripts/trim/check.jl): the reading of the configuration
# and of the texts, then the whole check on the package in `fixture/` and on copies of it
# broken in one way each. Needs the current release of Julia, a C compiler and General.
#
# usage: julia scripts/trim/test/runtests.jl

using Test

include(joinpath(@__DIR__, "..", "check.jl"))

const FIXTURE = joinpath(@__DIR__, "fixture")

"A copy of the fixture, with `edits` (`file => (old => new)`) applied."
function broken(edits...)
    root = joinpath(mktempdir(), "package")
    cp(FIXTURE, root)
    for (file, edit) in edits
        path = joinpath(root, file)
        text = read(path, String)
        @assert occursin(first(edit), text)
        write(path, replace(text, edit))
    end
    return root
end

"Exit code and output of the script on `root`."
run_check(root) = begin
    script = joinpath(@__DIR__, "..", "check.jl")
    out = IOBuffer()
    cmd = addenv(`$(Base.julia_cmd()) --startup-file=no --color=no $script $root`, "GITHUB_ACTIONS" => "true")
    process = run(pipeline(ignorestatus(cmd); stdout=out, stderr=out))
    return process.exitcode, String(take!(out))
end

message(f) =
    try
        f()
        "no failure"
    catch e
        e isa Failure ? e.message : rethrow()
    end

@testset "trim" begin
    @testset "configuration" begin
        config = read_config(FIXTURE)
        @test config.name == "TrimFixture"
        @test config.args == ["word"] && length(config.comparable) == 1
        @test config.last_line == "end of the program"

        root = broken()
        rm(joinpath(root, CONFIG))                 # the file is optional
        config = read_config(root)
        @test isempty(config.args) && isempty(config.comparable)
        @test config.last_line == "" && config.advice == ""

        @test occursin("unknown key `arg`", message(() -> read_config(broken(CONFIG => ("args" => "arg")))))
        @test occursin("`pattern` and `with`", message(() -> read_config(broken(CONFIG => ("with =" => "by =")))))
        @test occursin("no name", message(() -> read_config(broken("Project.toml" => ("name = \"TrimFixture\"" => "")))))
        root = broken()
        rm(joinpath(root, PROGRAM))
        @test occursin("no program", message(() -> read_config(root)))
        @test occursin("no Project.toml", message(() -> read_config(mktempdir())))
    end

    @testset "log of JuliaC" begin
        @test refused("Verifier error #1: unresolved call\n  x\nError #2: y\n") == 2
        @test refused("an Error #1 inside a line\nERROR: no\n") == 0
        text = shown("before\nsetenv(`julia`, [\"TOKEN=abc\"])\nafter")
        @test !occursin("abc", text)
        @test startswith(text, "before\n[command not shown") && endswith(text, "\nafter")
    end

    @testset "the two texts" begin
        rules = [r"^(\w+) →.*$"m => s"\1", r"Cannot call \w+" => s"Cannot call f"]
        @test comparable("Err → Main.f, file:3\nCannot call g on", rules) == "Err\nCannot call f on"
        @test first_difference("a\nb\n", "a\nb\n") === nothing
        @test first_difference("a\nb\n", "a\nc\n") == (2, "b", "c")
        @test first_difference("a", "a\nb") == (2, "(no line)", "b")
        @test first_difference("a\nb", "a") == (2, "b", "(no line)")
        @test last_line("a\nend\n") == "end" && last_line("") == ""
    end

    @testset "the whole check" begin
        @testset "passes" begin
            code, out = run_check(FIXTURE)
            code == 0 || println(out)
            @test code == 0
            @test occursin("OK: no refused call, and the same text as `julia` (4 lines)", out)
            @test !occursin("::error", out)
        end

        @testset "the same text only with the rule" begin
            code, out = run_check(broken(CONFIG => ("^run by" => "^never")))
            @test code == 1
            @test occursin("First difference, line 2", out)
            @test occursin("FAILED: the compiled program does not print the same text", out)
            @test occursin("Advice of the fixture.", out)
            @test occursin("::error title=juliac --trim=safe::", out)
        end

        @testset "a refused call" begin
            # a value of unknown type, chosen at run time: the compiler would fold a constant
            call = "TrimFixture.double(dot([1.0, 2.0], [3.0, 4.0]))"
            code, out = run_check(broken(PROGRAM => (call => "Any[1.0, args][length(args)]")))
            @test code == 1
            @test occursin(r"FAILED: \d+ call\(s\) refused", out)
        end

        @testset "a program that fails" begin
            code, out = run_check(broken(PROGRAM => ("return 0" => "return 3")))
            @test code == 1
            @test occursin("FAILED: the compiled program stopped with an error", out)
        end

        @testset "a program that stops early" begin
            code, out = run_check(broken(PROGRAM => ("end of the program" => "too early")))
            @test code == 1
            @test occursin("FAILED: the program did not run to its end", out)
        end
    end
end
