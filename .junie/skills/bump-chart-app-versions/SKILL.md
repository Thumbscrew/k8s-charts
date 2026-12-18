---
name: bump-chart-app-versions
description: Detect stable container image tags newer than chart appVersions, then update charts and publish one branch per chart.
---

# Bump chart app versions

Use this skill when asked to check for or publish updated container versions in this Helm chart repository.

## Safety and scope

- Work from the repository root and use `origin/master` as the base for every update branch.
- Do not proceed if the working tree has staged, unstaged, or untracked changes; report them and ask the user to clean up first.
- By default, do not update charts whose `Maintained` value is `No` in the root `README.md`. If the user asks to include them, pass `--include-unmaintained` to the checker.
- Never overwrite or reuse an existing local or remote update branch. Skip a remote branch already reported by the checker; stop and ask if the remote status is unknown or the corresponding local branch already exists.
- Only use stable numeric tags with the same `v` prefix and the same number of dot-separated components as the current `appVersion`. Ignore prerelease, date, `latest`, architecture, and other non-matching tags.
- Do not push if the hooks fail, the changes include unexpected files, or the branch cannot be based on `origin/master`.

## Workflow

1. Confirm the repository has an `origin` remote and a `master` branch, and that `git status --porcelain --untracked-files=all` is empty. If it is not clean, stop and ask the user to resolve the existing changes.
2. Confirm `git`, `skopeo`, `jq`, and `pre-commit` are available. Fetch the latest master with `git fetch origin master`, switch to local `master` (create it tracking `origin/master` if it does not exist), and fast-forward it with `git pull --ff-only origin master`. Stop if the fast-forward fails.
3. Run `.junie/skills/bump-chart-app-versions/scripts/check-app-versions.sh` from the repository root. Add `--include-unmaintained` only when requested, and pass chart names after the options if the user scoped the request to specific charts. The script prints TSV rows for charts with newer matching tags, including current/new app and chart versions, the proposed branch, maintenance status, and remote-branch status. Registry or remote lookup warnings are reported on stderr; do not treat an unknown lookup result as a confirmed update.
4. For each TSV row, skip it if the remote branch already exists. Stop for that chart if the branch lookup is unknown or if a local branch of the same name already exists. Otherwise create the branch from the fetched base with `git switch -c "<branch>" origin/master`.
5. In that chart's `Chart.yaml`, set `version` to the proposed chart version and `appVersion` to the proposed app version. Preserve the existing YAML quoting style and leave unrelated chart content unchanged.
6. Run `pre-commit run --files "charts/<chart>/Chart.yaml" "charts/<chart>/README.md"`. Review any hook changes, including `helm-docs` output. If a hook only failed because it updated files, rerun the same command after reviewing those changes; stop if the hooks report an error or do not converge. Before proceeding, verify the diff contains only the intended chart metadata and expected generated documentation, and run `git diff --check`.
7. Stage the changed `Chart.yaml` and the chart's generated `README.md` only if it changed. Review the staged diff, then commit with `chore: bump <App> to <appVersion>` (use the application name from the chart description and preserve the `appVersion` exactly, for example `chore: bump Cinny to v5.0.3`). Push with `git push -u origin "<branch>"`.
8. After each successful push, switch back to `master` before handling the next row. After all rows are processed, leave the checkout on `master` and summarize updated charts and their branches, skipped existing branches, and any lookup warnings. If no TSV rows are returned, report that no matching stable updates were found.

## Checker requirements

The checker needs `skopeo`, `jq`, and `git` available. It reads chart metadata from `charts/*/Chart.yaml`, the image repository from `charts/*/values.yaml`, and maintenance status from the root `README.md`. It compares numeric tag components (not lexical string order), bumps the chart version at the corresponding major/minor/patch level, and reports a proposed branch name without the app version's leading `v`.
