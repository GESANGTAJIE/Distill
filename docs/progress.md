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

## 2026-12-13 v0.1 初版构建（进行中）
- 目标：交付可在 M1 Mac 上安装运行的 v0.1 与完整 Harness（计划 `docs/plans/0001-v0.1-initial-build.md`）。
- 完成：
  - Opus：设计文档、模块契约、提示词、Harness 规范与分工代理定义。
  - S1：核心层 + LLM 层 + CLI 完成（154 个测试）。
  - S2：音频 + 语音识别完成（46 个测试，含真实 SenseVoice 集成测试）。
  - S3：macOS 层进行中。
  - S5：Harness 机制（check.sh、架构/harness 测试、台账、CI 等）进行中。
- 验证：云端 check.sh 待全部模块就绪后统一运行；Mac 真机项见 `docs/features.json` 中 `needs_mac_verify`。
- 下一步：S4 集成（doctor、setup、install.sh、README、Mac 验证清单）→ Opus 最终评审 → 推送。
- 风险/备注：macOS 层只能在用户 Mac 上验证；云端靠 `scripts/macos_smoke.py`（CI macOS 任务）核对 pyobjc 符号。
