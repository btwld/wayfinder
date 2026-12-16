---
type: Decision
title: Ration hosted runners
description: Automatic Linux checks, manual three-platform verification and distribution, draft and non-code skips, and the knowledge job.
status: stable
generated:
  by: claude-code/opus-5-5
  at: 2026-12-10T18:40:53Z
sources:
  - id: contributing
    title: Contributing to Wayfinder
    resource: https://github.com/btwld/wayfinder/blob/be8b909cb15ba794544f0803aac975ae48e060bf/docs/contributing.md#hosted-runner-policy
---

# Decision

Automatic source and native checks run on Linux to limit compute usage.
Manually dispatch **CI** to verify native sources and archives on Linux x64,
macOS ARM64 and Windows x64 together.
The dispatch checks for successful push/main CI on the exact commit before
scheduling the matrix. It skips the regular workspace, release-tool,
ObjectBox and knowledge jobs. A separate manual dispatch publishes native
binaries after both CI runs pass for the tagged commit.
See [Release Wayfinder](release-wayfinder.md#native-distribution).
The separate installer-script workflow checks PowerShell 7 and Windows
PowerShell 5.1 on installer pull requests. Public installer verification runs
automatically on Linux and supports manual macOS/Windows smoke tests against
the published release. These installer checks do not replace source tests or
verification of new native artifacts on those platforms.

Pull-request workflows use exactly `opened`, `synchronize`, `reopened`, and
`ready_for_review`. A draft pull request runs zero jobs: classification,
heavy work, light work, and the required check all stay skipped.
`ready_for_review` runs the suite once the pull request is ready. A ready
pull request whose diff is only non-code (documentation outside
`docs/schemas/`, readmes, licenses, issue and pull-request templates, and
non-build assets) skips the heavy jobs. The required check still runs and
succeeds. Schemas, examples, Profile skill text, version snapshots, and
test fixtures stay with the code jobs, because CI reads them.
The `knowledge` job is not classified: it runs on every ready pull request
and every push, because it is the only job that reads `knowledge/` and
Markdown links. It needs no model.
Classification, the required check, and POSIX installer lint use
`ubuntu-slim`. Package tests, native retrieval, `native-objectbox` and the `knowledge`
job stay on `ubuntu-latest`.

No pull request schedules a `macos-*` runner. Each manual distribution checks
the published version on Linux, macOS and Windows. The standalone public
install workflow also accepts manual requests for one platform.

# Rejected

* Checking only Linux after publication left macOS and Windows downloads and
  installer behavior untested until a maintainer dispatched extra workflows.

* Pausing macOS and Windows native verification left no way to check all
  three new archives together before a release.
* The push run alone cannot supply the three archives. Only manual CI
  builds and verifies all three together.
