#!/usr/bin/env bash

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../../../.." && pwd)"
charts_root="$repo_root/charts"
readme="$repo_root/README.md"
include_unmaintained=false
requested_charts=()

usage() {
    printf 'Usage: %s [--include-unmaintained] [chart-name ...]\n' "${0##*/}"
}

warn() {
    printf 'Warning: %s\n' "$*" >&2
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 2
}

while (($#)); do
    case "$1" in
        --include-unmaintained)
            include_unmaintained=true
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --*)
            die "Unknown option: $1"
            ;;
        *)
            requested_charts+=("$1")
            ;;
    esac
    shift
done

for dependency in git jq skopeo awk; do
    command -v "$dependency" >/dev/null 2>&1 || die "Required command not found: $dependency"
done

[[ -d "$charts_root" ]] || die "Could not locate charts directory at $charts_root"
[[ -f "$readme" ]] || die "Could not locate repository README at $readme"
git -C "$repo_root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "Not inside a Git working tree: $repo_root"

for requested_chart in "${requested_charts[@]}"; do
    [[ -f "$charts_root/$requested_chart/Chart.yaml" ]] || die "Unknown chart: $requested_chart"
done

read_yaml_scalar() {
    local key="$1"
    local file="$2"
    local value

    value="$(awk -v key="$key" '$1 == key ":" { $1 = ""; sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+#.*/, ""); print; exit }' "$file")"
    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"
    printf '%s' "$value"
}

version_greater_than() {
    local left="$1"
    local right="$2"
    local index
    local -a left_parts right_parts

    IFS='.' read -r -a left_parts <<< "$left"
    IFS='.' read -r -a right_parts <<< "$right"
    for ((index = 0; index < ${#left_parts[@]}; index++)); do
        if ((10#${left_parts[index]} > 10#${right_parts[index]})); then
            return 0
        fi
        if ((10#${left_parts[index]} < 10#${right_parts[index]})); then
            return 1
        fi
    done
    return 1
}

maintenance_status() {
    local chart="$1"
    local status

    status="$(awk -F'|' -v chart="$chart" '$2 == chart { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $5); print $5; exit }' "$readme")"
    if [[ -z "$status" ]]; then
        printf 'Unknown'
    else
        printf '%s' "$status"
    fi
}

printf 'chart\tcurrent_appVersion\tnew_appVersion\tcurrent_chart_version\tnew_chart_version\tbranch\tmaintained\texisting_remote_branch\n'

for chart_dir in "$charts_root"/*; do
    [[ -d "$chart_dir" && -f "$chart_dir/Chart.yaml" ]] || continue
    chart="${chart_dir##*/}"

    if ((${#requested_charts[@]})); then
        selected=false
        for requested_chart in "${requested_charts[@]}"; do
            if [[ "$chart" == "$requested_chart" ]]; then
                selected=true
                break
            fi
        done
        [[ "$selected" == true ]] || continue
    fi

    chart_yaml="$chart_dir/Chart.yaml"
    values_yaml="$chart_dir/values.yaml"
    current_app="$(read_yaml_scalar appVersion "$chart_yaml")"
    current_chart_version="$(read_yaml_scalar version "$chart_yaml")"
    repository="$(read_yaml_scalar repository "$values_yaml")"
    maintained="$(maintenance_status "$chart")"

    if [[ "$maintained" == No && "$include_unmaintained" != true ]]; then
        warn "Skipping $chart because README.md marks it unmaintained (use --include-unmaintained to include it)"
        continue
    fi

    if [[ ! "$current_app" =~ ^v?[0-9]+(\.[0-9]+){0,2}$ ]]; then
        warn "Skipping $chart: appVersion '$current_app' is not a stable numeric version with up to three components"
        continue
    fi
    if [[ ! "$current_chart_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        warn "Skipping $chart: chart version '$current_chart_version' is not a three-component numeric version"
        continue
    fi
    if [[ -z "$repository" ]]; then
        warn "Skipping $chart: could not read image.repository from values.yaml"
        continue
    fi

    current_tag_version="${current_app#v}"
    IFS='.' read -r -a current_parts <<< "$current_tag_version"
    tag_prefix=''
    [[ "$current_app" == v* ]] && tag_prefix='v'
    tag_pattern="^${tag_prefix}[0-9]+"
    for ((component = 1; component < ${#current_parts[@]}; component++)); do
        tag_pattern+='\.[0-9]+'
    done
    tag_pattern+='$'

    tags_json="$(skopeo list-tags "docker://$repository" 2>/dev/null)" || {
        warn "Could not list tags for $chart image $repository"
        continue
    }
    tags="$(jq -r '.Tags[]? // empty' <<< "$tags_json" 2>/dev/null)" || {
        warn "Could not parse tag list for $chart image $repository"
        continue
    }

    best_tag=''
    best_version="$current_tag_version"
    while IFS= read -r tag; do
        [[ "$tag" =~ $tag_pattern ]] || continue
        candidate_version="${tag#v}"
        if version_greater_than "$candidate_version" "$best_version"; then
            best_tag="$tag"
            best_version="$candidate_version"
        fi
    done <<< "$tags"

    [[ -n "$best_tag" ]] || continue

    IFS='.' read -r -a new_parts <<< "$best_version"
    bump_component=0
    for ((component = 0; component < ${#current_parts[@]}; component++)); do
        if ((10#${new_parts[component]} > 10#${current_parts[component]})); then
            bump_component="$component"
            break
        fi
    done

    IFS='.' read -r -a chart_parts <<< "$current_chart_version"
    chart_major=$((10#${chart_parts[0]}))
    chart_minor=$((10#${chart_parts[1]}))
    chart_patch=$((10#${chart_parts[2]}))
    case "$bump_component" in
        0)
            ((chart_major += 1))
            chart_minor=0
            chart_patch=0
            ;;
        1)
            ((chart_minor += 1))
            chart_patch=0
            ;;
        *)
            ((chart_patch += 1))
            ;;
    esac
    new_chart_version="$chart_major.$chart_minor.$chart_patch"
    branch_version="${best_tag#v}"
    branch="bump-$chart-$branch_version"

    remote_branch='unknown'
    if git -C "$repo_root" ls-remote --exit-code --heads origin "refs/heads/$branch" >/dev/null 2>&1; then
        remote_branch='yes'
    else
        git_status=$?
        if ((git_status == 2)); then
            remote_branch='no'
        else
            warn "Could not determine whether remote branch $branch exists"
        fi
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$chart" "$current_app" "$best_tag" "$current_chart_version" "$new_chart_version" "$branch" "$maintained" "$remote_branch"
done
