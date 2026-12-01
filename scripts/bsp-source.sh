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
        if [[ $1 == fedora && ( $repository == PickaxeHit/linux-zhiyu || $repository == PickaxeHit/linux-zhiyu-next ) ]]; then
            printf 'https://raw.githubusercontent.com/%s/rpm-repodata/fedora/\n' "$repository"
        elif [[ -n $release ]]; then
            printf 'https://github.com/%s/releases/download/%s/\n' "$repository" "$release"
        else
            printf 'https://github.com/%s/releases/download/\n' "$repository"
        fi
        ;;
    gitlab)
        printf 'https://gitlab.com/api/v4/projects/89690577/packages/generic/%s/1/\n' "$registry"
        ;;
    *) echo "Unknown BSP package source: $source" >&2; exit 2 ;;
esac
