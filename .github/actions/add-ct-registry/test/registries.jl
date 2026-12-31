# After the action add-ct-registry, in a job of its own: both registries are there, they can be
# updated, and Pkg installs a package of each (CTBase from its git repository, through the
# access to GitHub that the action set up).

using Pkg, Test

@testset "General and ct-registry" begin
    names = sort!([r.name for r in Pkg.Registry.reachable_registries()])
    @test names == ["General", "ct-registry"]
    # from the package server, not a clone of the whole history
    @test !ispath(joinpath(DEPOT_PATH[1], "registries", "General", ".git"))
    Pkg.Registry.update()
    Pkg.activate(; temp=true)
    Pkg.add("Example")
    Pkg.add(; url="https://github.com/control-toolbox/CTBase.jl")
    deps = [p.name for p in values(Pkg.dependencies())]
    @test "Example" in deps && "CTBase" in deps
end
