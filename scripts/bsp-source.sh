#!/usr/bin/env bash
# Print the selected Zhiyu repository URL for a package manager.
set -euo pipefail

source=${BSP_PACKAGE_SOURCE:-github}
repository=${PACKAGE_REPOSITORY:-PickaxeHit/linux-zhiyu-pkgs}
case "${1:-}" in
    debian) release=repo-apt; registry=$release ;;
    arch) release=repo-pacman; registry=$release ;;
    fedora) release=; registry=repo-rpm ;;
    void) release=repo-xbps; registry=$release ;;
    nixos) release=nix-cache-index; registry=nix-cache ;;
    *) echo "Unknown BSP package manager: ${1:-}" >&2; exit 2 ;;
esac

case "$source" in
    github)
        if ! [[ $repository =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$ ]] ||
            [[ ${repository#*/} == . || ${repository#*/} == .. ]]; then
            echo 'Invalid GitHub package repository. Use owner/repo.' >&2
            exit 2
        fi
        if [[ -n $release ]]; then
            printf 'https://github.com/%s/releases/download/%s/\n' "$repository" "$release"
        else
            printf 'https://github.com/%s/releases/download/\n' "$repository"
        fi
        ;;
    gitlab)
        if [[ $repository == PickaxeHit/linux-zhiyu-pkgs ]]; then
            project=89690577
        elif [[ $repository =~ ^[1-9][0-9]*$ ]]; then
            project=$repository
        elif [[ $repository =~ ^([A-Za-z0-9_][A-Za-z0-9_.-]*/)+[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
            # Resolve a readable project path to an ID because APT unescapes %2F.
            if ! project=$(curl -fsS --connect-timeout 10 --max-time 30 \
                    "https://gitlab.com/api/v4/projects/${repository//\//%2F}" |
                    jq -er '.id | select(type == "number" and . > 0)'); then
                echo "Could not resolve public GitLab project: $repository" >&2
                exit 2
            fi
        else
            echo 'Invalid GitLab package repository. Use namespace/project or a numeric project ID.' >&2
            exit 2
        fi
        printf 'https://gitlab.com/api/v4/projects/%s/packages/generic/%s/1/\n' "$project" "$registry"
        ;;
    *) echo "Unknown BSP package source: $source" >&2; exit 2 ;;
esac
