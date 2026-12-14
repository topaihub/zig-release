# Changelog

All notable changes to this project will be documented in this file.

## [v0.3.0](https://github.com/topaihub/zig-release/releases/tag/v0.3.0) (2026-12-14)

### 新功能

- 在 Git 项目根执行 `zig-release init` 生成配置。`zig-release plan` 默认预览下一补丁版本，不创建提交或标签。
- 支持 `initialBase` 指定首次审核范围。`reviewedOnly` 禁用传统交互发布，要求通过 Wiki 影响复核和候选包验证。
- 可通过构建依赖接入，详见[三工具联合发布指南](docs/05-三工具联合发布指南.md)。

### 修复

- 交互确认后重新检查工作区、HEAD 和版本基线。首次发布不允许低于 `build.zig.zon` 声明的版本。
- 读取历史日志失败时停止写入，避免覆盖原有内容。

[比较 v0.2.0 与 v0.3.0](https://github.com/topaihub/zig-release/compare/v0.2.0...v0.3.0)

## [v0.2.0](https://github.com/topaihub/zig-release/releases/tag/v0.2.0) (2026-04-29)

### ✨ 新功能

- feat: add configurable changelog release workflow ([61c5c75](https://github.com/topaihub/zig-release/commit/61c5c75eaf227886f329bd12787823ed71c8fc5c))

### 📝 文档

- docs: add CLAUDE.md + AGENTS.md + references/RULES.md ([b4aaef1](https://github.com/topaihub/zig-release/commit/b4aaef15780d5c317b63f4fcff920c02190c836d))

### 🔧 其他

- chore: drop OpenSpec tracking artifacts ([1159f82](https://github.com/topaihub/zig-release/commit/1159f820b8458a437b22d2c3f1d01590b070ae22))

