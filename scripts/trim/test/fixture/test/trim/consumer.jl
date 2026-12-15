# The program of the fixture. Its second line differs when it is compiled: the rule
# `comparable` of trim.toml makes the two texts the same.
using TrimFixture: TrimFixture
using LinearAlgebra: dot

const COMPILED = Base.generating_output()       # true when the compiler evaluates it

function @main(args::Vector{String})::Cint
    println(Core.stdout, "argument: ", isempty(args) ? "none" : args[1])
    println(Core.stdout, "run by ", COMPILED ? "the compiled program" : "julia")
    println(Core.stdout, "double: ", TrimFixture.double(dot([1.0, 2.0], [3.0, 4.0])))
    println(Core.stderr, "a warning")
    println(Core.stdout, "end of the program")
    return 0
end
