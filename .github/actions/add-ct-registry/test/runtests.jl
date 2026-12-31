# Tests of general_alone.jl, on a throwaway depot that holds what a cache would restore:
# a fake ct-registry and a fake, empty General; and of add_general.jl, on an empty depot.

using Sockets, Test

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

"Run add_general.jl on an empty depot, with the package server `server` (`nothing`: the default)."
function run_add_general(server)
    depot = mktempdir()
    depots = join([depot; DEPOT_PATH[2:end]], Sys.iswindows() ? ";" : ":")
    script = joinpath(@__DIR__, "..", "add_general.jl")
    cmd = addenv(`$(Base.julia_cmd()) --startup-file=no $script`, "JULIA_DEPOT_PATH" => depots)
    server === nothing || (cmd = addenv(cmd, "JULIA_PKG_SERVER" => server))
    out = IOBuffer()
    p = run(pipeline(ignorestatus(cmd); stdout=out, stderr=stderr))
    return (; ok=success(p), text=String(take!(out)), general=joinpath(depot, "registries", "General"))
end

"""
A package server that lists General, then fails to send it. Returns its URL, the paths it was
asked for, and the server, to close.
"""
function broken_server()
    port, server = listenany(ip"127.0.0.1", 8100)
    asked = String[]
    index = "/registry/23338594-aafe-5451-b93e-139f81909106/" * "0"^40 * "\n"
    @async while isopen(server)
        sock = try accept(server) catch; break end
        @async try
            path = split(readline(sock))[2]
            while !isempty(readline(sock)) end
            push!(asked, path)
            ok = startswith(path, "/registries")
            body = ok ? index : "down"
            write(sock, "HTTP/1.1 $(ok ? "200 OK" : "503 Service Unavailable")\r\nContent-Length: $(sizeof(body))\r\nConnection: close\r\n\r\n$body")
        catch
        finally
            close(sock)
        end
    end
    return "http://127.0.0.1:$port", asked, server
end

@testset "add_general.jl" begin
    @testset "from the package server" begin
        r = run_add_general(nothing)
        @test r.ok
        @test isfile(r.general * ".toml") && !ispath(joinpath(r.general, ".git"))
        @test !contains(r.text, "::warning::")
    end
    @testset "the download fails: a shallow clone" begin
        url, asked, server = broken_server()
        r = run_add_general(url)
        close(server)
        @test r.ok
        @test any(startswith("/registry/"), asked)
        @test contains(r.text, "Attempt 3 of 3") && contains(r.text, "::warning::")
        @test ispath(joinpath(r.general, ".git", "shallow"))
    end
end
