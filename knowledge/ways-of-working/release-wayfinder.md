---
type: Guide
title: Release Wayfinder
description: Package tags, preparation, publication order, the read-only preflight, release gates, native distribution and partial recovery.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: releasing
    title: Release Wayfinder
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/docs/releasing.md
---

The public repository is `btwld/wayfinder`. All Dart packages use the
`concepta.dev` publisher.

# Packages and tags

| Package | Purpose | Publication tag | Workflow |
| --- | --- | --- | --- |
| `wayfinder` | Core Profile validation library | `wayfinder-core-v<version>` | `publish-wayfinder.yml` |
| `wayfinder_cli` | `wayfinder` command and MCP server | `wayfinder-v<version>` | `publish-wayfinder-cli.yml` |
| `wayfinder_embeddings` | Reusable retrieval library | `wayfinder_embeddings-v<version>` | `publish-wayfinder-embeddings.yml` |
| `wayfinder_drift` | SQLite storage and sqlite-vec search | `wayfinder_drift-v<version>` | `publish-wayfinder-drift.yml` |
| `wayfinder_objectbox` | Persistent ObjectBox embedding store | `wayfinder_objectbox-v<version>` | `publish-wayfinder-objectbox.yml` |

The application retains `wayfinder-v` tags and native archive names for installer
compatibility. The core uses a distinct tag namespace so independent library
releases cannot collide with application releases. Profile releases follow that
package's own policy; see the
[Profile change checklist](change-a-profile.md#profile-changes).

# Format-3 rollout window

Wayfinder 0.4 reads format 2. Projects that still use 0.4 must pin Bitwild
to `6890664959cad82da01bc4d9baeaf210d819055c` at `profiles/bitwild`.
Run `wayfinder get` with 0.4 and commit the lock and installed skills.

Wayfinder 0.5 requires format 3. Review every use of `sibling_directory`.
Update each Profile source and all parent references to format 3. Run
`wayfinder upgrade` with 0.5 and commit the lock and installed skills.
Replace any Q8_0 model override with the matching F16 model. Run
`wayfinder index <bundle>` for each saved index that used Q8_0.

The default branch supplies the plugin skills as soon as a merge changes
the plugin version. Coordinate the plugin, runtime and project pins during
the rollout. Native publication requires a separate manual run.

# Prepare a release

The [compatibility contract](../../docs/stability.md) names the public surfaces and
support/migration boundaries.

Preparation does not publish. Publish changed core, embeddings and storage
dependencies before the CLI, then resolve the CLI from hosted dependencies
outside the workspace and run its publish dry run. An unchanged dependency does
not need another release. `tool/ci/verify-workspace-floors.py` keeps each
sibling floor at the sibling's own version and fails while a depended-on
package has unreleased changes on a version pub.dev already has.
A changelog collects those changes under `# Unreleased`, or under
`# <version> (unreleased)` once the version is raised; the script reads both.
The preparation change renames either heading to `# <version>`.

CI requires the CLI pubspec, `wayfinderVersion`, and
`.claude-plugin/plugin.json` to stay aligned. Bump them together with the CLI
changelog.

The plugin does not follow the GitHub release. Claude Code installs it from
this repository's default branch, because `.claude-plugin/marketplace.json`
sets `"source": "./"`. It refreshes the plugin when the version in
`.claude-plugin/plugin.json` changes, whatever the release flag says. Merging
a version bump therefore moves plugin users to the new skills, while
`wayfinder update` and the installers keep them on the latest published
runtime. Run the publication order below right after that merge, so the
runtime ships with the skills.

## Stable application release

Use the [release command](../../tool/ci/release.py) when the CLI is the only
package changing. Publish changed libraries first using the order below.
With Python 3.10 or newer, Git, stable Dart and a signed-in GitHub CLI that
returns dispatch URLs, prepare the next stable version locally.

```sh
python3 -B tool/ci/release.py prepare 0.5.1
```

Substitute the chosen version throughout. Preparation checks that the CLI,
runtime and plugin agree and that `# Unreleased` has release notes. Review
the four changed files and merge the preparation PR. Use a clean checkout of
that exact commit on `main` for the remaining steps.

```sh
python3 -B tool/ci/release.py verify 0.5.1
```

This optional rehearsal waits for push CI, checks the standalone hosted CLI
and starts or reuses manual native CI. It stops before tagging. The hosted
graph must have stable versions. Logs are under `.context/release/<commit>/`.
Use the [read-only preflight](#release-preflight) to avoid starting CI.

Once approved for both public channels, run the following command once.

```sh
python3 -B tool/ci/release.py publish 0.5.1
```

The command runs the same gates, pushes only the application tag with the
maintainer's Git credentials and waits for the tag workflow and pub.dev.
It supplies both CI run IDs to native distribution and checks the final
GitHub release after all three public installers pass. Keep the terminal
open. No additional publishing credential is stored in Actions.

For a failed workflow, inspect the linked run and retry the failed step in
Actions. For native CI rerun the entire matrix. For an expired artifact,
start a new manual CI run. Run the same command again with the same version
and commit. It reuses existing runs and never moves a tag. If `main` has
advanced, stop and use [partial recovery](#partial-recovery).

## Publication order

Each package publication workflow first requires successful push/main source
CI for the exact tagged commit. Passing PR candidate CI alone does not satisfy
that gate. Each workflow also derives its sibling dependencies from the
workspace pubspecs and requires their exact prepared versions on pub.dev,
excluding retracted versions. If this gate trips, publish the missing siblings
first and rerun the workflow on the same immutable tag.
Upload reruns skip an occupied package version, including a retracted one:
retraction does not free its version number. A retracted sibling still fails
the dependency gate and needs a new usable version before dependents publish.

For a hosted-only release, stop after step 4. Native publication also requires
the three-platform checks and a separate manual dispatch.

1. Merge the preparation change and verify a successful push to `main` for
   that exact commit. For native distribution also require successful builds
   on all three supported platforms.
2. Publish `wayfinder-core-v<version>`, then
   `wayfinder_embeddings-v<version>` at the same checked commit and wait for
   each package to become available on pub.dev. Then publish
   `wayfinder_drift-v<version>` and `wayfinder_objectbox-v<version>` after
   their embeddings sibling becomes available on pub.dev. Skip any package
   that did not change.
3. Outside the workspace, resolve the CLI with hosted dependencies (no path
   overrides), analyze it and run `dart pub publish --dry-run`.
4. Publish `wayfinder-v<version>` at the same checked commit and wait for CLI
   package publication.
5. Start [native distribution](#native-distribution) manually. Check the
   public installer result for the published version.

## Release preflight

Before publication, run the read-only preflight against the clean prepared
commit. It reads public pub.dev metadata and, when supplied, the source CI
run through `gh`; it never creates tags, uploads packages, or dispatches a
workflow:

```sh
python3 tool/ci/release-preflight.py \
  --ci-run-id <successful-source-CI-run-id> \
  --output .context/release-preflight.json
```

The tool requires Python 3.10 or later and Git. Reading a CI run requires `gh`;
the opt-in hosted check also requires Dart. The report distinguishes **passed**,
**blocked** prerequisites, and **failed**
checks. Exit `0` means this preflight passed, `2` means a prerequisite/check is
still missing, and `1` means an actual check failed. A successful PR run is
candidate evidence, not release-eligible source CI: release preparation needs
a successful `ci.yml` **push on `main`** in `btwld/wayfinder` for the exact
checked commit. A run for another repository, workflow or SHA cannot supply
that evidence. Do not use a green older SHA or local Mac checks in its place.
The native distribution workflow reuses this same CI eligibility check before
downloading artifacts; a successful PR or feature-branch push cannot replace
release-eligible push/main CI.

The CLI's sibling floors name the prepared core, embeddings and storage versions.
Until those versions exist on pub.dev, the hosted-dependency and hosted-CLI
gates are **blocked**, not a successful workspace simulation or a demonstrated
CLI defect. Follow the publication order above; a workspace `dart pub publish
--dry-run` checks that local package, not the not-yet-published hosted graph.

Once the changed siblings are published, finish the hosted check with:

```sh
python3 tool/ci/release-preflight.py \
  --ci-run-id <successful-source-CI-run-id> \
  --hosted-cli-check \
  --output .context/release-preflight.json
```

Sibling names and prepared versions come from the requested root's workspace
and member pubspecs at the captured commit. That same mapping drives the
pub.dev availability gate and hosted graph verification; live metadata edits
cannot change what is checked. Invalid committed metadata is reported with
the completed gates, and dirty source still requires a rerun.

The opt-in check stages only regular files read from the captured immutable
Git commit, not the live CLI worktree, in a
fresh temporary directory **outside the workspace**, removes only its
`resolution: workspace`, refuses overrides and pre-existing resolution/build
state, and runs `dart pub get`, `dart pub deps --json`, analysis and `dart pub
publish --dry-run`. The dependency graph must contain hosted siblings, not
workspace/path/Git copies. The preflight accepts the repository's plain
top-level pubspec layout and refuses ambiguous alternate layouts rather than
trying to parse arbitrary YAML. Output is saved at the requested path and
command logs beside it in `<report-stem>.logs/`; the temporary package is
removed. HEAD identity and tracked/untracked source state are rechecked before
staging and before reporting success; edits or a new HEAD require a rerun.
This is a stale-source check, not an adversarial filesystem transaction.
Run without `--output` to print only the report.

A passing preflight is not release completion. All-platform native inputs,
the authorized publication tasks and pinned/public installer verification
remain separate gates. The source CI runs the preflight's offline unit tests,
not this necessarily blocked release-stage command while its own run is pending.

## Release gates

Run contributor checks, native builds and the CLI/MCP installer checks before
tagging. Test activation order, cleanup previews and rollback in disposable
installations. Native archives carry both installers so a managed runtime can
pin an older release while keeping the same activation protocol. `wayfinder update` offers only stable `wayfinder-v` releases, so
a suffixed prerelease never reaches it.
The public installers install GitHub's latest release, so publishing a stable
release makes it the default at once; verify before dispatching. Only
application releases may be GitHub's latest release: the installers refuse any
other tag, and the other packages publish no GitHub releases. CI and `wayfinder update` pin a version with
`WAYFINDER_VERSION`. Publish tags at the exact checked commit. Never rename binaries across versions or
overwrite published archives.

`wayfinder_cli` belongs to `concepta.dev` and its pub.dev GitHub publishing
configuration accepts `btwld/wayfinder` tags matching
`wayfinder-v{{version}}`. The core package accepts
`wayfinder-core-v{{version}}`, and `wayfinder_embeddings` accepts
`wayfinder_embeddings-v{{version}}`. For the first `wayfinder_drift` and
`wayfinder_objectbox` releases, run the same source CI and hosted sibling gates
before publishing with `dart pub publish` under the same publisher. Then enable
GitHub publishing for `wayfinder_drift-v{{version}}` and
`wayfinder_objectbox-v{{version}}` in each package's settings. GitHub tag
creation using the built-in
workflow token must not be relied on to trigger publication. Each publish
workflow recognizes an already-published version and skips upload.

# Native distribution

Only a manual dispatch publishes binaries. A tag push publishes the CLI to
pub.dev and does not start native distribution.

1. Wait for **CI** to pass on the push to `main`. Record the run ID.
2. In Actions, select **CI** and **Run workflow** on `main` at that commit.
   This run first checks the push result. Each platform tests retrieval,
   the relocated CLI and MCP server, and installation without Dart.
   Linux and macOS also install the pinned 0.4.0 archive, update to the new
   build and roll back. The test checks that the old Q8_0 index survives
   the update and explicit reindexing restores search with F16.
   The `verify-archives` job validates the manifests and checksums and uploads
   one `wayfinder-distribution` artifact. Record this second run ID.
3. After step 4 of the [publication order](#prepare-a-release), open
   [Distribute Wayfinder native release](../../.github/workflows/distribute-wayfinder.yml)
   on `main`. Enter the push run ID in `ci_run_id` and the manual CI run ID in
   `verification_run_id`. Use the numbers after `/actions/runs/` in the run URLs.

The checkout, application tag and both CI runs must identify the same commit.
The [release check](../../tool/ci/verify-native-release.py) requires a successful
manual run with all three platform jobs and archive verification in one attempt.
If a platform fails, rerun all jobs or start a new manual CI run.
If the artifact expires, run manual CI again at the tagged commit.
Do not move a published tag when `main` advances.

The read-only preparation job checks the hosted CLI version, the artifact
digest and the contents of all three archives. Only the publication job has
write access. It downloads the same artifact by ID and verifies it again.

The cli_pkg/Grinder entry point is `wayfinder-deploy-github`. Its adapter retains complete native libraries,
model, licenses and checksums; cli_pkg's default executable archive is insufficient.
The publisher verifies the existing tag and marks only suffixed versions as
prereleases. GitHub uses its built-in `GITHUB_TOKEN` with `contents: write`.

Homebrew is not a distribution channel. The release publishes no formula.

Native GitHub publication and public installer verification are separate
dependent jobs. A failed job can be retried without republishing packages or
replacing release assets. Reruns verify existing
release bytes and refuse to overwrite mismatches. Distribution runs the local
installers with `WAYFINDER_VERSION` pinned to the published version on Linux,
macOS and Windows. Each job checks indexing, search and reuse of the index.
The separate **Verify public Wayfinder installation** workflow runs on Ubuntu
for installer changes and weekly. Dispatch it on macOS or Windows to check the
published archives independently. The **Installer scripts** workflow
checks Windows PowerShell 5.1 and PowerShell 7 on installer pull requests.

# Partial recovery

If only some channels finished, continue from the failed job. Do not recreate
tags, replace published archives or republish a version that pub.dev already
has. The GitHub publisher exits successfully when the existing release bytes
match; a mismatch requires a new version. If public verification fails after
publishing, publish a fixed higher version: the installers resolve GitHub's
latest release, so it supersedes the broken one for every new install. A
published release cannot be demoted — an immutable release accepts edits only to
its title and notes. Deleting the release is the only way to withdraw it, and the tag name cannot be
reused afterwards.

Automated pub.dev publication uses OIDC for every package.

Pass the real publish `dart pub publish --force` and nothing else. `--force`
answers the confirmation a workflow cannot and uploads whenever there are no
errors, so a package whose pins draw constraint-width warnings still publishes.
`--ignore-warnings` belongs only on a `--dry-run`, where warnings are otherwise
fatal; pub rejects it on a real publish with exit 64 before uploading anything.
