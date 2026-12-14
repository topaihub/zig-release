中文 | [English](README.md)

# zig-release

Zig 项目的跨平台发布工具。生成 CHANGELOG、更新版本号并创建本地 tag。推送需显式指定 `--push`。

构建使用 Zig 0.17.1，运行需要 Git。下面的中文演练使用 PowerShell 7.3+。

## 集成指南

- **独立 CLI**：[01 安装与临时仓库](docs/01-快速开始.md) → [03 配置与版本](docs/03-配置与版本管理.md) → [04 提交协议](docs/04-提交协议规范.md)。
- **构建依赖**：[02 已有项目接入与离线示例](docs/02-已有项目接入指南.md)，适用于 `zig build release`。
- **审核发布**：[05 三工具联合验收与失败恢复](docs/05-三工具联合发布指南.md)，接续 01、03、04 的[最小项目](examples/minimal-release/)。先核对预览和凭证，再决定是否创建本地标签。

## 在你的项目中使用

### 1. 添加依赖

在业务项目的 `build.zig.zon` 的 `.dependencies` 内添加以下条目。替换为审核过的完整提交和对应的 Zig 包哈希；无需网络的可运行版本见[本地依赖示例](examples/build-step/build.zig.zon)。

```zig
.@"zig-release" = .{
    .url = "https://github.com/topaihub/zig-release/archive/{COMMIT_HASH}.tar.gz",
    .hash = "...",
},
```

### 2. 添加 release 命令

`build.zig`:

```zig
const release_dep = b.dependency("zig-release", .{});
const zig_release = @import("zig-release");
zig_release.addReleaseStep(b, release_dep, .{});
```

如果需要指定仓库 URL 或自定义配置路径：

```zig
zig_release.addReleaseStep(b, release_dep, .{
    .repo_url = "https://github.com/yourname/yourproject",
    .config_path = "zig-release.json",
});
```

### 3. 发布

```bash
zig build release -- patch    # v1.0.0 -> v1.0.1
zig build release -- minor    # v1.0.0 -> v1.1.0
zig build release -- major    # v1.0.0 -> v2.0.0
zig build release -- 2.5.0    # 直接指定版本号
```

### 计划与审核

在项目根目录运行以下命令，并确保三个 CLI 均在 `PATH` 上。

```sh
zig-release plan --bump patch
zig-wiki report --release-plan .zig-release/plan.json
# 审核并提交文档变更后，按同一计划构建并校验发布产物。
zig-publish build --release-plan .zig-release/plan.json
zig-publish verify --release-plan .zig-release/plan.json
zig-release finalize --plan .zig-release/plan.json --yes
```

计划固定代码提交范围，首次发布的 `base_ref` 默认为 `null`。`plan` 只创建新计划文件，请将 `.zig-release/` 排除在版本控制之外。计划生成后的提交只可改动 `docs/` 和 `wiki/`。

提交要求 `type(scope): subject`、`why:`、`what:`、`contract:` 正文和 `Change-Class`、`Docs-Impact`、`Release-Note`、`Affected`、`Verification` trailers。字段不完整时仍可预览，`finalize` 会拒绝。破坏性变更需同时写 `!` 和带迁移说明的 `BREAKING CHANGE`。

`Docs-Impact: update` 要求同一提交在 `wiki/active/` 下新增或修改 Markdown 页面。`Affected` 仍按整个发布范围的差异核对。两种发布流程都将 `Release-Note: no` 的提交排除在更新日志之外，但不跳过审核。标记为 `Release-Note: yes` 且未配置分组的合法类型归入 **Other changes**。

`finalize` 重新核对 Git 计划，要求工作树干净，并执行 `zig-wiki check` 和 `zig-publish verify --release-plan <path>`。单独的 `zig-publish verify` 只检查结构，不能代替与计划匹配的构建凭据。发布时不会自动重新构建。`--yes` 确认创建本地提交和 tag，另加 `--push` 才推送。原位置参数入口仍需交互确认。

三个 CLI 均在 `PATH` 后，运行 `python tests/release_flow.py` 可在临时 Git 仓库验证完整流程。

## 配置

如果项目根目录存在 `zig-release.json`，`zig-release` 会读取它，并与内置默认值合并。

示例：

```json
{
  "types": [
    { "type": "feat", "section": "✨ 新功能" },
    { "type": "fix", "section": "🐛 Bug 修复" },
    { "type": "docs", "section": "📝 文档" }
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

### 配置字段

- `types`：按 conventional commit 类型分组 changelog
- `header`：新建 changelog 文件时写入顶部的文本
- `tagPrefix`：tag 前缀，默认 `v`
- `initialBase`：可选的完整小写提交 SHA 字符串（40 或 64 位十六进制），只用于首次审核发布，见下文。
- `reviewedOnly`：布尔值，默认 `false`。为 `true` 时禁止传统交互入口（包括无参数和直接指定版本），`finalize` 写入前还要求 `zig-wiki report --release-plan <path>` 成功退出。仍须人工审核报告。
- `changelogFile`：专用 changelog 文件路径，默认 `CHANGELOG.md`
- `commitUrlFormat`：commit 链接模板
- `compareUrlFormat`：版本标题 compare 链接模板
- `issueUrlFormat`：issue 引用链接模板
- `userUrlFormat`：用户提及链接模板
- `releaseCommitMessageFormat`：release commit 消息模板
- `issuePrefixes`：识别 issue 的前缀，默认 `["#"]`
- `versionFiles`：额外需要同步版本号的文件，使用包含 `{{version}}` 的字面量 `pattern`
- `skip.changelog`：跳过 changelog 文件写入

## 它做了什么

1. 从 git tag 获取当前版本
2. 计算新版本号
3. 从 git log 生成 `CHANGELOG.md`（按 conventional commits 分类，支持自定义分组和链接）
4. 预览让你确认
5. 更新 `CHANGELOG.md`
6. 更新 `build.zig.zon` 中的版本号
7. 按配置更新额外的 `versionFiles`
8. 创建本地提交和 tag
9. 指定 `--push` 时推送到 `origin`

## Commit 分类

| 前缀 | 分类 |
|------|------|
| `feat` | ✨ 新功能 |
| `fix` | 🐛 Bug 修复 |
| `docs` | 📝 文档 |
| `refactor` | ♻️ 重构 |
| `perf` | ⚡ 性能优化 |
| `ci` | 👷 CI/CD |
| `chore` | 🔧 其他 |

## 首次发布

当仓库没有任何 git tag 时，`zig-release` 自动识别为首次发布：

- 版本从 `0.0.0` 开始，按指定策略递增（如 `patch` → `0.0.1`）
- 默认处理所有非 merge commit，再按发布说明和分组规则生成更新日志
- 不会合成假 tag — 首次发布路径是显式处理的

两种流程都只接受严格递增的 `MAJOR.MINOR.PATCH`，每段为无前导零的 32 位无符号整数。直接指定版本时不加 tag 前缀。交互模式要求最近的 tag 符合 `tagPrefix` 和版本格式，Git 错误、浅克隆或非法 tag 不会被视为首次发布。计划模式选择匹配 `<tagPrefix>[0-9]*` 的可达 tag。

[已有项目接入](docs/02-已有项目接入指南.md)时先取齐历史和标签，人工核对最后一个旧提交，再把完整提交 ID 写入 `initialBase`。没有匹配的可达标签时，`plan` 和 `finalize` 会警告并采用 `initialBase..code_head`，**排除基线及其祖先**。该 ID 必须精确指向 `code_head` 的祖先提交。配置提交及后续提交均须遵守协议。真实匹配标签优先；基线不生成标签、不提供版本，`previousTag` 仍为空，版本仍从 `0.0.0` 而非 ZON 递增。已有产品可按实际情况使用 `plan --bump 2.4.0`。

**旧二进制会忽略这两个键。** 固定 CLI 和构建依赖版本，CI 与本地使用相同的可信配置。配置缺失或改用其他配置也可能绕过本地策略，不能替代仓库权限控制。

## Git 诊断

当 git 命令失败时，`zig-release` 会捕获子进程的 stdout 和 stderr，并暴露退出码。这让诊断 remote 缺失、认证失败、工作区脏等问题更容易。

## 架构

```
src/
├── main.zig        ← 进程入口
├── root.zig        ← 内部测试入口
├── cli/            ← 参数解析、用法提示
├── app/            ← 计划、审核和交互发布流程编排
├── core/           ← 配置、提交协议、版本和更新日志的纯逻辑
└── adapters/       ← Git、文件操作和外部校验
```

## 说明

- 如果没有 `zig-release.json`，现有行为保持不变。
- 所有文件先准备好再逐个原子替换，整个发布不是单一事务。仅当更新日志不存在时才创建；文件不可读或达到 1 MiB 读取上限会中止发布。
- 推荐消费端使用独立的 `CHANGELOG.md`，不要把发布历史嵌进 README。
- `versionFiles` 适合仍然需要额外版本常量的项目；新项目更推荐把 `build.zig.zon` 作为唯一版本来源。

## 要求

- Zig 0.17.1+
- Git
- 审核发布另需 `zig-wiki` 和支持 `--release-plan` 的 `zig-publish`。

## License

MIT
