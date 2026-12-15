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
    return parse_config(name, joinpath(root, CONFIG))
end

function parse_config(name::String, file::String)
    toml = isfile(file) ? TOML.tryparsefile(file) : Dict{String,Any}()
    toml isa TOML.ParserError && fail("$CONFIG is not valid TOML, line $(toml.line)")
    for key in keys(toml)
        key in KEYS || fail("unknown key `$key` in $CONFIG (known: $(join(KEYS, ", ")))")
    end
    args = get(toml, "args", String[])
    all(arg -> arg isa String, args) && args isa Vector || fail("`args` of $CONFIG is a list of strings")
    for key in ("last_line", "advice")
        get(toml, key, "") isa String || fail("`$key` of $CONFIG is a string")
    end
    rules = get(toml, "comparable", [])
    rules isa Vector || fail("the rules of $CONFIG are written `[[comparable]]`")
    return Config(
        name, args, get(toml, "last_line", ""), get(toml, "advice", ""), map(parse_rule, rules)
    )
end

function parse_rule(rule)
    rule isa Dict && Set(keys(rule)) == Set(("pattern", "with")) && all(v -> v isa String, values(rule)) ||
        fail("a rule `comparable` of $CONFIG has two strings, `pattern` and `with`")
    try
        # `^` and `$` are the ends of a line
        return Regex(rule["pattern"], "m") => SubstitutionString(rule["with"])
    catch e
        return fail("the pattern `$(rule["pattern"])` of $CONFIG is not a regular expression")
    end
end

# ---------------------------------------------------------------------------------------
# Reading the log and the two texts
# ---------------------------------------------------------------------------------------

"""
The output of a command, to print: cut where it quotes a command with its environment, which
holds secrets. Cut to the end, since the quoted command can itself have several lines.
"""
function shown(text::String)
    i = findfirst("setenv(", text)
    i === nothing && return text
    return text[1:prevind(text, first(i))] * "[cut: a command with its whole environment]"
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

"What a command printed, on each stream, and how it ended."
struct Output
    out::String
    err::String
    ok::Bool
    ending::String
end

# Without an exception: the message of a failed process can quote its whole environment. The
# two streams are kept apart: merged, the order of their lines would change from run to run.
function capture(cmd::Cmd)
    out, err = IOBuffer(), IOBuffer()
    process = run(pipeline(ignorestatus(cmd); stdout=out, stderr=err))
    signal = process.termsignal
    ending = signal == 0 ? "exit code $(process.exitcode)" : "signal $signal"
    return Output(String(take!(out)), String(take!(err)), success(process), ending)
end

function show_output(output::Output)
    for text in (output.out, output.err)
        isempty(text) || println(chomp(shown(text)))
    end
    return nothing
end

"Fail if the two runs do not print the same text on `stream`, once the rules are applied."
function compare(stream::String, compiled::String, interpreted::String, rules)
    difference = first_difference(comparable(compiled, rules), comparable(interpreted, rules))
    difference === nothing && return nothing
    i, a, b = difference
    println("First difference on $stream, line $i:")
    println("  compiled: ", repr(shown(String(a))))
    println("  julia:    ", repr(shown(String(b))))
    return fail("the compiled program does not print the same text as `julia`")
end

"Compile, run and compare the program of the package in `root`; throw a `Failure` or return the number of lines."
function check(root::String, config::Config)
    name, rules = config.name, config.comparable
    dir = mktempdir()
    juliac, env, exe = joinpath(dir, "juliac"), joinpath(dir, "env"), joinpath(dir, "consumer")
    program = joinpath(root, PROGRAM)

    println("Julia $VERSION, JuliaC $JULIAC_VERSION, $name in $root")
    Pkg.activate(juliac)
    Pkg.add(; name="JuliaC", version=JULIAC_VERSION)
    Pkg.activate(env)
    Pkg.develop(; path=root)

    # a stale environment would test another version of the package
    loaded = capture(julia(env, "-e", "using $name; print(pkgdir($name))"))
    loaded.ok || (show_output(loaded); fail("$name does not load ($(loaded.ending))"))
    folder = last_line(loaded.out)
    ispath(folder) && realpath(folder) == realpath(root) ||
        fail("the environment loads $name from $folder, not from $root")

    # never `--verbose`: JuliaC then prints its commands with the whole environment
    println("\nCompiling the program")
    options = ["--output-exe", "consumer", "--project", env, "--trim=safe", "--experimental"]
    command = julia(juliac, "-e", "using JuliaC; JuliaC.main(ARGS)", "--", options..., program)
    # JuliaC compiles for several processors by default, hence the package a second time; for
    # this one only, it uses what is already compiled. A call is refused for its types, not
    # for the processor.
    log = withenv("JULIA_CPU_TARGET" => "native") do
        capture(Cmd(command; dir))                 # the executable goes to the current folder
    end
    show_output(log)
    n = refused(log.out) + refused(log.err)
    n == 0 || fail("$n call(s) refused by `juliac --trim=safe`")
    log.ok && isfile(exe) || fail("JuliaC did not compile the program ($(log.ending))")

    println("Running the compiled program")
    compiled = capture(`$exe $(config.args)`)
    compiled.ok || (show_output(compiled); fail("the compiled program failed ($(compiled.ending))"))
    println("Running the program with julia")
    interpreted = capture(julia(env, program, config.args...))
    interpreted.ok ||
        (show_output(interpreted); fail("the program failed under `julia` ($(interpreted.ending))"))
    isempty(config.last_line) || last_line(interpreted.out) == config.last_line ||
        fail("the program did not run to its end, the line `$(config.last_line)`")

    compare("stdout", compiled.out, interpreted.out, rules)
    compare("stderr", compiled.err, interpreted.err, rules)
    return countlines(IOBuffer(interpreted.out)) + countlines(IOBuffer(interpreted.err))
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
