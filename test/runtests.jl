using Pkg, Test, RegistryProbe
names = sort([r.name for r in Pkg.Registry.reachable_registries()])
version = pkgversion(RegistryProbe)
println("PROBE version=$version registries=$names files=$(readdir(joinpath(DEPOT_PATH[1], "registries")))")
@test names == (isempty(version.prerelease) ? ["General"] : ["General", "ct-registry"])
