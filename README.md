[中文](README_CN.md) | English

# zig-release

Failed commands print a local log path on stderr. Run `zig-release logs` to list logs, `logs --last` to read the latest, `logs --open` to open their folder, or `logs --clean` to clear this tool's logs across projects. Logs include the working directory; review before sharing.

Cross-platform release tool for Zig projects. Generates a changelog, bumps the version and creates a local Git tag. Pushing requires `--push`.

Run **`zig-release plan`** in your project root to preview the next patch release. This writes `.zig-release/plan.json` without committing or tagging.

Build with Zig 0.17.1; Git is required at runtime. Run `zig build` here and add `zig-out/bin` to `PATH` for standalone CLI use.

[CLI walkthrough](docs/01-快速开始.md) · [Local build dependency](docs/02-已有项目接入指南.md) · [Reviewed release example](docs/05-三工具联合发布指南.md) (guides in Chinese). Use a fresh temporary Git repository for the [sample](examples/minimal-release/), not this repository. For the build dependency below, place the entry inside `.dependencies` and supply a pinned commit and its Zig package hash.

## Usage in Your Project

### 1. Add dependency

`build.zig.zon`:

```zig
.@"zig-release" = .{
    .url = "https://github.com/topaihub/zig-release/archive/{COMMIT_HASH}.tar.gz",
    .hash = "...",
},
```

### 2. Add release step

`build.zig`:

```zig
const release_dep = b.dependency("zig-release", .{});
const zig_release = @import("zig-release");
zig_release.addReleaseStep(b, release_dep, .{});
```

To specify a repo URL or a custom config path:

```zig
zig_release.addReleaseStep(b, release_dep, .{
    .repo_url = "https://github.com/yourname/yourproject",
    .config_path = "zig-release.json",
});
```

### 3. Release

```bash
zig build release -- patch    # v1.0.0 -> v1.0.1
zig build release -- minor    # v1.0.0 -> v1.1.0
zig build release -- major    # v1.0.0 -> v2.0.0
zig build release -- 2.5.0    # specify version directly
```

### Reviewed release plan

Run these commands from the project root with the three CLIs on `PATH`:

```sh
zig-release plan --bump patch
zig-wiki report --release-plan .zig-release/plan.json
# Review and commit documentation, then build and verify for this exact plan.
zig-publish build --release-plan .zig-release/plan.json
zig-publish verify --release-plan .zig-release/plan.json
zig-release finalize --plan .zig-release/plan.json --yes
```

`plan` writes a new file and refuses to overwrite an existing plan. Keep
`.zig-release/` out of version control. It records full commit IDs, the changed
paths and each commit's trailers. The first `base_ref` defaults to `null`. The
report and changelog preview cover the pinned code scope. Later commits may
change only `docs/` and `wiki/`.

Use `type(scope): subject`, a body with `why:`, `what:` and `contract:`, and
trailers `Change-Class`, `Docs-Impact`, `Release-Note`, `Affected` and
`Verification`. Repeat `Affected` or `Verification` as needed. A breaking
commit uses `!` and a `BREAKING CHANGE` migration trailer. Incomplete commits
can appear in a plan but prevent finalization.

`Docs-Impact: update` requires adding or modifying a Markdown page under
`wiki/active/` in that same commit. `Affected` is checked against the entire
release diff. In both workflows, `Release-Note: no` excludes a commit from the
changelog, not from review. Valid types with `Release-Note: yes` but no
configured section appear under **Other changes**.

`finalize` recomputes the plan from Git, requires a clean worktree and runs
`zig-wiki check` and `zig-publish verify --release-plan <path>`. A standalone
`zig-publish verify` only checks structure; it does not replace a matching
build receipt. Finalization never rebuilds artifacts. After `--yes`, the
release commit and tag are local unless you also pass `--push`. The legacy
positional workflow requires interactive confirmation unless disabled by `reviewedOnly`.

Run `python tests/release_flow.py` with all three built CLIs on `PATH` to
verify the handoff in disposable Git repositories.

## Configuration

If `zig-release.json` exists in the project root, `zig-release` loads it and merges it with built-in defaults.

Example:

```json
{
  "types": [
    { "type": "feat", "section": "✨ New Features" },
    { "type": "fix", "section": "🐛 Bug Fixes" },
    { "type": "docs", "section": "📝 Documentation" }
  ],
  "header": "# Changelog\n\nAll notable changes to this project will be documented in this file.\n\n",
  "tagPrefix": "v",
  "changelogFile": "CHANGELOG.md",
  "commitUrlFormat": "https://github.com/yourname/yourproject/commit/{{hash}}",
  "compareUrlFormat": "https://github.com/yourname/yourproject/compare/{{previousTag}}...{{currentTag}}",
  "issueUrlFormat": "https://github.com/yourname/yourproject/issues/{{id}}",
  "userUrlFormat": "https://github.com/{{user}}",
  "releaseCommitMessageFormat": "chore(release): {{currentTag}}",
  "issuePrefixes": ["#"],
  "versionFiles": [
    {
      "path": "src/version.zig",
      "pattern": "pub const version = \"{{version}}\";"
    }
  ],
  "skip": {
    "changelog": false
  }
}
```

### Config fields

- `types`: changelog grouping based on conventional commit type
- `header`: text written at the top of a new changelog file
- `tagPrefix`: release tag prefix, default `v`
- `initialBase`: optional full lowercase commit SHA (40 or 64 hex digits) for the first **reviewed** release; see below
- `reviewedOnly`: boolean, default `false`. When `true`, rejects interactive releases (including explicit versions) and also requires `zig-wiki report --release-plan <path>` to exit successfully before `finalize` writes anything. Still review the report yourself. No arguments show help.
- `changelogFile`: dedicated changelog file path, default `CHANGELOG.md`
- `commitUrlFormat`: commit link template
- `compareUrlFormat`: release heading compare link template
- `issueUrlFormat`: issue reference link template
- `userUrlFormat`: user mention link template
- `releaseCommitMessageFormat`: release commit message template
- `issuePrefixes`: issue prefixes to recognize, default `["#"]`
- `versionFiles`: additional version-bearing files to update using a literal `pattern` with `{{version}}`
- `skip.changelog`: skip changelog file writes

## What It Does

1. Gets current version from latest git tag
2. Calculates new version
3. Generates `CHANGELOG.md` from git log (grouped by conventional commits, with configurable sections and links)
4. Shows preview and asks for confirmation
5. Updates `CHANGELOG.md`
6. Updates version in `build.zig.zon`
7. Optionally updates additional configured `versionFiles`
8. Creates a local Git commit and tag
9. Pushes both to `origin` when `--push` is supplied

## Commit Categories

| Prefix | Category |
|--------|----------|
| `feat` | ✨ New Features |
| `fix` | 🐛 Bug Fixes |
| `docs` | 📝 Documentation |
| `refactor` | ♻️ Refactoring |
| `perf` | ⚡ Performance |
| `ci` | 👷 CI/CD |
| `chore` | 🔧 Other |

## First Release

A first release cannot lower the package version in `build.zig.zon`. Choose an explicit initial version if needed. Interactive releases recheck the worktree, HEAD and base tag after confirmation.

When no prior git tag exists, `zig-release` automatically detects this as a first release:

- Version starts from `0.0.0` and bumps according to the specified strategy (e.g., `patch` → `0.0.1`)
- By default the changelog considers all non-merge commits up to `HEAD`, subject to note and section rules
- No synthesized fake tags — the first-release path is explicit

Both flows require an increasing `MAJOR.MINOR.PATCH` of three unsigned 32-bit
integers without leading zeros. Do not pass a tag prefix in an explicit version.
The interactive command requires the nearest tag to match `tagPrefix` and the
version format. Git errors, shallow clones and malformed tags do not count as a
first release. Plans select reachable tags matching `<tagPrefix>[0-9]*`.

For pre-protocol history, fetch the full history and tags, audit the last legacy
commit and set `initialBase` to its exact commit ID. Without a matching reachable
tag, `plan` and `finalize` warn and use `initialBase..code_head`: the boundary
and its ancestors are **excluded** from review and the changelog. The ID must
resolve to that exact commit and be an ancestor of `code_head`. Commit the
configuration and all subsequent changes using the full protocol. A real
matching tag always takes precedence. The boundary is not a tag or a version:
`previousTag` stays empty and bumps still start at `0.0.0`, not the ZON version.
Use e.g. `plan --bump 2.4.0` if appropriate for an existing product.

Pin the CLI and build dependency and use the same trusted configuration in CI
and locally. **Older binaries ignore both keys.** Missing or alternate config
can also bypass this local policy; it is not repository access control.

## Git Diagnostics

When a git command fails, `zig-release` captures both stdout and stderr from the subprocess and surfaces the exit code. This makes it easier to diagnose issues like missing remotes, auth failures, or dirty working trees.

## Architecture

```
src/
├── main.zig        ← process entry point
├── root.zig        ← internal test root
├── cli/            ← argument parsing and usage
├── app/            ← plans, review gates and interactive release workflow
├── core/           ← pure configuration, protocol, versions and changelog rendering
└── adapters/       ← Git, file operations and external checks
```

## Notes

- Existing behavior stays the same if `zig-release.json` is missing.
- Changes are staged before installation. Replacement is atomic per file, not across the entire release. Only a missing changelog is created; unreadable files and inputs reaching the 1 MiB limit abort the release.
- The recommended consumer workflow is a dedicated `CHANGELOG.md`; keep release history out of README files.
- `versionFiles` are best used for projects that still need an extra version constant. New projects should prefer a single source of truth from `build.zig.zon`.

## Requirements

- Zig 0.17.1+
- Git
- Reviewed releases also require `zig-wiki` and a `zig-publish` supporting `--release-plan`.

## License

[MIT](LICENSE)
