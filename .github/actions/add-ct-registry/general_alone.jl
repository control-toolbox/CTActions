# On a stable release pull request, leaves General, up to date, as the only registry (REL4).
# Skipping ct-registry is not enough: `julia-actions/cache` restores the registries of an
# earlier run, and cannot update them without the SSH key (CTActions#190).
#
# Usage: julia --startup-file=no general_alone.jl
# Fails if another registry remains. On a self-hosted runner the depot is permanent and shared
# with the other jobs: nothing is removed there, a warning says which registries the job sees.

using Pkg

registry_names() = sort!([r.name for r in Pkg.Registry.reachable_registries()])

function general_alone()
    if get(ENV, "RUNNER_ENVIRONMENT", "") != "github-hosted"
        others = filter(!=("General"), registry_names())
        isempty(others) || println("::warning::Stable release pull request, but the permanent depot of this runner also has $(join(others, ", ")): this job does not show that the package works with General alone (REL4).")
        return true
    end
    rm(joinpath(DEPOT_PATH[1], "registries"); recursive=true, force=true)
    # the current General, not the one the package server may serve with a delay
    withenv("JULIA_PKG_SERVER_REGISTRY_PREFERENCE" => "eager") do
        Pkg.Registry.add("General")
    end
    names = registry_names()
    println("Registries: ", join(names, ", "))
    names == ["General"] && return true
    println("::error::Stable release pull request: the registries are $(isempty(names) ? "missing" : join(names, ", ")), General alone is expected (REL4).")
    return false
end

general_alone() || exit(1)
