# Adds General from the package server: its current state in a few seconds, not the clone of its
# whole git history. Pkg falls back to git by itself only when the server does not answer or
# does not list General; when the download fails, it throws. Hence the retries, then a shallow
# clone from GitHub, which Pkg can update.
#
# Usage: julia --startup-file=no add_general.jl

using Pkg

has_general() = any(r -> r.name == "General", Pkg.Registry.reachable_registries())

function add_general(; attempts=3, wait=5)
    for k in 1:attempts
        try
            # `eager`: the latest state the server knows, not one it may serve with a delay
            withenv(() -> Pkg.Registry.add("General"), "JULIA_PKG_SERVER_REGISTRY_PREFERENCE" => "eager")
            has_general() && return true
        catch e
            println("Attempt $k of $attempts to get General from the package server failed: ", sprint(showerror, e))
        end
        k < attempts && sleep(wait)
    end
    println("::warning::General could not be downloaded from the package server: cloning it from GitHub.")
    dir = joinpath(mkpath(joinpath(DEPOT_PATH[1], "registries")), "General")
    rm(dir; recursive=true, force=true)
    run(`git clone --quiet --depth 1 https://github.com/JuliaRegistries/General.git $dir`)
    return has_general()
end

add_general() || error("General is missing")
