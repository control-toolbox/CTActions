# Checks that a package compiles with `juliac --trim=safe`: compiles its program
# `test/trim/consumer.jl`, counts the calls the compiler refuses, runs the program, and
# compares its text with the one of `julia` (docs/workflows/trim.md). Run by trim.yml, or by
# hand:
#
#   julia --startup-file=no scripts/trim/check.jl [folder of the package]
#
# What is specific to a package is in its `test/trim/trim.toml`, optional.

using Pkg: Pkg
using TOML: TOML

const JULIAC_VERSION = "0.3.12"
const PROGRAM = joinpath("test", "trim", "consumer.jl")
const CONFIG = joinpath("test", "trim", "trim.toml")

"The check failed: the message is the verdict, shown on the page of the pull request."
struct Failure <: Exception
    message::String
end
fail(message) = throw(Failure(message))

# ---------------------------------------------------------------------------------------
# What the package says
# ---------------------------------------------------------------------------------------

struct Config
    name::String                                   # of the package, from its Project.toml
    args::Vector{String}                           # arguments of the program
    last_line::String                              # last line of the program; empty: not checked
    advice::String                                 # printed when the check fails
    comparable::Vector{Pair{Regex,SubstitutionString{String}}}
end

const KEYS = ("args", "last_line", "advice", "comparable")

"The configuration of the package in `root`. An unknown key is an error, not ignored."
function read_config(root::String)
    project = joinpath(root, "Project.toml")
    isfile(project) || fail("no Project.toml in $root")
    name = get(TOML.parsefile(project), "name", nothing)
    name === nothing && fail("$project has no name: not a package")
    isfile(joinpath(root, PROGRAM)) || fail("$name has no program $PROGRAM")
    file = joinpath(root, CONFIG)
    toml = isfile(file) ? TOML.parsefile(file) : Dict{String,Any}()
    for key in keys(toml)
        key in KEYS || fail("unknown key `$key` in $CONFIG (known: $(join(KEYS, ", ")))")
    end
    rules = map(get(toml, "comparable", [])) do rule
        Set(keys(rule)) == Set(("pattern", "with")) ||
            fail("a rule `comparable` of $CONFIG has the keys `pattern` and `with`")
        # `^` and `$` are the ends of a line
        Regex(rule["pattern"], "m") => SubstitutionString(rule["with"])
    end
    return Config(
        name,
        get(toml, "args", String[]),
        get(toml, "last_line", ""),
        get(toml, "advice", ""),
        rules,
    )
end

# ---------------------------------------------------------------------------------------
# Reading the log and the two texts
# ---------------------------------------------------------------------------------------

"The log of JuliaC without the lines that quote a command: they hold the whole environment."
function shown(log::String)
    hide(line) = occursin("setenv(", line) ? "[command not shown: it holds the environment]" : line
    return join(map(hide, eachline(IOBuffer(log))), '\n')
end

"Number of calls refused by the compiler: JuliaC can link a program and report success with some."
refused(log::String) = count(r"^(?:Verifier error|Error) #"m, log)

"The text once the rules `comparable` of the package are applied, in their order."
comparable(text::String, rules) = foldl(replace, rules; init=text)

"The first line where the two texts differ, `(number, compiled, interpreted)`, or `nothing`."
function first_difference(compiled::String, interpreted::String)
    a, b = split(compiled, '\n'), split(interpreted, '\n')
    a == b && return nothing
    n = min(length(a), length(b))
    i = something(findfirst(i -> a[i] != b[i], 1:n), n + 1)
    return i, get(a, i, "(no line)"), get(b, i, "(no line)")
end

last_line(text::String) = last(split(chomp(text), '\n'))

# ---------------------------------------------------------------------------------------
# The check
# ---------------------------------------------------------------------------------------

julia(project, args...) = `$(Base.julia_cmd()) --startup-file=no --project=$project $args`

# Output and success of a command, without an exception: the message of a failed process can
# quote its whole environment.
function capture(cmd::Cmd)
    out = IOBuffer()
    process = run(pipeline(ignorestatus(cmd); stdout=out, stderr=out))
    return String(take!(out)), success(process)
end

"Compile, run and compare the program of the package in `root`; throw a `Failure` or return the number of lines."
function check(root::String, config::Config)
    dir = mktempdir()
    juliac, env, exe = joinpath(dir, "juliac"), joinpath(dir, "env"), joinpath(dir, "consumer")
    program = joinpath(root, PROGRAM)

    println("Julia $VERSION, JuliaC $JULIAC_VERSION, $(config.name) in $root")
    Pkg.activate(juliac)
    Pkg.add(; name="JuliaC", version=JULIAC_VERSION)
    Pkg.activate(env)
    Pkg.develop(; path=root)

    # a stale environment would test another version of the package
    path, ok = capture(julia(env, "-e", "using $(config.name); print(pathof($(config.name)))"))
    ok || (println(path); fail("$(config.name) does not load"))
    loaded = last_line(path)
    ispath(loaded) && realpath(loaded) == realpath(joinpath(root, "src", config.name * ".jl")) ||
        fail("the environment loads $loaded, not the $(config.name) of $root")

    # never `--verbose`: JuliaC then prints its commands with the whole environment
    options = ["--output-exe", "consumer", "--project", env, "--trim=safe", "--experimental"]
    command = julia(juliac, "-e", "using JuliaC; JuliaC.main(ARGS)", "--", options..., program)
    log, ok = capture(Cmd(command; dir))           # the executable goes to the current folder
    println(shown(log))
    n = refused(log)
    n == 0 || fail("$n call(s) refused by `juliac --trim=safe`")
    ok && isfile(exe) || fail("JuliaC did not compile the program")

    compiled, ok = capture(`$exe $(config.args)`)
    ok || (println(compiled); fail("the compiled program stopped with an error"))
    interpreted, ok = capture(julia(env, program, config.args...))
    ok || (println(interpreted); fail("the program stopped with an error under `julia`"))
    isempty(config.last_line) || last_line(interpreted) == config.last_line ||
        fail("the program did not run to its end, the line `$(config.last_line)`")

    difference = first_difference(
        comparable(compiled, config.comparable), comparable(interpreted, config.comparable)
    )
    if difference !== nothing
        i, a, b = difference
        println("First difference, line $i:\n  compiled: ", repr(a), "\n  julia:    ", repr(b))
        fail("the compiled program does not print the same text as `julia`")
    end
    return countlines(IOBuffer(interpreted))
end

"Exit code: 0 when the package passes, 1 when it does not."
function main(args)
    advice = ""
    try
        root = abspath(isempty(args) ? "." : args[1])
        config = read_config(root)
        advice = config.advice
        lines = check(root, config)
        println("\nOK: no refused call, and the same text as `julia` ($lines lines)")
        return 0
    catch e
        e isa Failure || rethrow()
        println("\nFAILED: ", e.message)
        isempty(advice) || println(advice)
        haskey(ENV, "GITHUB_ACTIONS") && println("::error title=juliac --trim=safe::", e.message)
        return 1
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && exit(main(ARGS))
