# Tests of general_alone.jl, on a throwaway depot that holds what a cache would restore:
# a fake ct-registry and a fake, empty General.

using Test

const SCRIPT = joinpath(@__DIR__, "..", "general_alone.jl")

function fake_registry(depot, name, uuid)
    dir = mkpath(joinpath(depot, "registries", name))
    write(joinpath(dir, "Registry.toml"), "name = \"$name\"\nuuid = \"$uuid\"\nrepo = \"https://example.com/$name.git\"\n\n[packages]\n")
    # read-only, like the objects of a git clone (Windows refuses to delete such a file)
    chmod(write_file(joinpath(dir, "object")), 0o444)
end
write_file(path) = (write(path, "x"); path)

function run_script(runner; extra_depot=nothing)
    depot = mktempdir()
    fake_registry(depot, "ct-registry", "11111111-1111-1111-1111-111111111111")
    fake_registry(depot, "General", "23338594-aafe-5451-b93e-139f81909106")
    # the depots of the Julia installation too: they hold the compiled Pkg (Julia >= 1.11)
    depots = join([depot; something(extra_depot, String[]); DEPOT_PATH[2:end]], Sys.iswindows() ? ";" : ":")
    out = IOBuffer()
    cmd = addenv(`$(Base.julia_cmd()) --startup-file=no $SCRIPT`,
                 "JULIA_DEPOT_PATH" => depots, "RUNNER_ENVIRONMENT" => runner)
    p = run(pipeline(ignorestatus(cmd); stdout=out, stderr=stderr))
    return (; ok=success(p), text=String(take!(out)), registries=joinpath(depot, "registries"))
end

@testset "general_alone.jl" begin
    @testset "GitHub-hosted: the restored registries are replaced by General" begin
        r = run_script("github-hosted")
        @test r.ok
        @test contains(r.text, "Registries: General\n")
        @test !ispath(joinpath(r.registries, "ct-registry"))
        @test !ispath(joinpath(r.registries, "General", "object"))
        @test any(startswith("General"), readdir(r.registries))
    end
    @testset "GitHub-hosted: a registry left in another depot fails" begin
        other = mktempdir()
        fake_registry(other, "ct-registry", "11111111-1111-1111-1111-111111111111")
        r = run_script("github-hosted"; extra_depot=other)
        @test !r.ok
        @test contains(r.text, "::error::")
        @test ispath(joinpath(other, "registries", "ct-registry"))
    end
    @testset "$(repr(runner)): nothing is removed, a warning" for runner in ("self-hosted", "")
        r = run_script(runner)
        @test r.ok
        @test contains(r.text, "::warning::") && contains(r.text, "ct-registry")
        @test ispath(joinpath(r.registries, "ct-registry", "object"))
        @test ispath(joinpath(r.registries, "General", "object"))
    end
end
