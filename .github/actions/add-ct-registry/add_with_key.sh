#!/usr/bin/env bash
# Adds General and ct-registry on a GitHub-hosted runner, with the SSH key of the organization
# ($SSH_KEY), and leaves git set up to reach GitHub over SSH in the rest of the job.
#
# Same effect as julia-actions/add-julia-registry, except for General: that action clones its
# whole git history (40 s on Linux, 110 s on Windows, about 620 MB compressed), the package
# server sends the current state in a few seconds (CTActions#196). No clean-up at the end of
# the job, unlike that action: the machine is thrown away. Hence not for a self-hosted runner.
#
# On Windows, Git's own OpenSSH must come first in the PATH (ci.yml).
set -euo pipefail

# General first, before git uses SSH: it needs no key.
julia --startup-file=no "$(dirname "${BASH_SOURCE[0]}")/add_general.jl"
depot=$(julia --startup-file=no -e 'print(DEPOT_PATH[1])')

eval "$(ssh-agent -s)" > /dev/null
{ echo "SSH_AUTH_SOCK=$SSH_AUTH_SOCK"; echo "SSH_AGENT_PID=$SSH_AGENT_PID"; } >> "$GITHUB_ENV"
printf '%s\n' "$SSH_KEY" | tr -d '\r' | ssh-add -
unset SSH_KEY
mkdir -p ~/.ssh
ssh-keyscan github.com >> ~/.ssh/known_hosts 2> /dev/null
git config --global url."git@github.com:".insteadOf https://github.com/

[ -d "$depot/registries/ct-registry" ] ||
  git clone --quiet git@github.com:control-toolbox/ct-registry.git "$depot/registries/ct-registry"
julia --startup-file=no -e 'using Pkg; println("Registries: ", join(sort!([r.name for r in Pkg.Registry.reachable_registries()]), ", "))'
