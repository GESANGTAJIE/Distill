# 进度日志

最新的在最上面。每个会话开始时读最新一条，结束前追加新的一条。格式：

```markdown
## YYYY-MM-DD 会话标题
- 目标：
- 完成：
- 验证：云端（check.sh 结果）/ Mac（待验证项）
- 下一步：
- 风险/备注：
```

## 2026-12-13 v0.1 初版构建
- 目标：交付可在 M1 Mac 上安装运行的 v0.1 与完整 Harness（计划 `docs/plans/0001-v0.1-initial-build.md`）。
- 完成：
  - Opus：竞品调研指导、设计文档、模块契约、提示词、Harness 规范与分工代理定义；最终评审 PASS（见计划 0001「评审」）。
  - Sonnet：S1 核心层 + LLM 层 + CLI；S2 录音 + SenseVoice/VAD；S3 交互状态机 + macOS 层；S5 Harness 机制；S4 集成（setup、doctor、install.sh、README 上手指南、Mac 验证清单）及评审问题 A1–A5。
  - Haiku：评审返工 R1–R5、R7–R9（提交 ad0c4e4）；台账、日志、提交与推送。
- 验证：云端 `scripts/check.sh --full` 全绿（347 个单元/架构/harness 测试 + 8 个真实模型集成测试 + pyobjc 符号核对）。Mac：`docs/features.json` 中 9 项 `needs_mac_verify`，按 `docs/mac-checklist.md` 逐项验证。
- 下一步：用户按 README「明早上手」安装并跑验证清单，把结果和 `distill doctor` 输出贴回会话；按结果修复，通过的项再标 `verified`。
- 风险/备注：会话启动钩子与命令放行白名单需要用户明确同意才能添加（harness.md §11）；许可证待定；真机首跑风险见计划 0001「评审」。
