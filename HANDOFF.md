# LumaShot 交接说明（2026-11-04，北京时间）

## 当前版本
- 最新正式版：**v0.2.3（build 5）**，已公证，Latest Release：https://github.com/BenjaminXu24/LumaShot/releases/tag/v0.2.3
  - tag `v0.2.3` → `50956bf`；公证 submission `2b36c6e2-6b69-45e0-bd2d-435cc270cab1`（Accepted）
  - 附件：`LumaShot-v0.2.3-macOS-universal-notarized.zip`、`SHA256SUMS-notarized.txt`
- `main` = `498f7ef`，比 v0.2.3 多 1 个提交（PR #10，仅文档），不需要发版。
- 项目状态：**暂停**，没有进行中的开发。

## 分支与 PR
- 开放 PR：无。开放 issue：无。
- PR #9「截图完成后保持客户端主窗口隐藏」：已 squash 合入 main（`05f8c25`），包含在 v0.2.3。
- PR #10（交接文档）：已合入 main（`498f7ef`）。
- 远端分支（都已合入 main，仅作历史保留）：
  - `codex/keep-main-window-hidden-after-capture`（PR #9 来源）
  - `codex/handoff-20261027`（PR #10 来源）
  - `cursor/mac-ocr-m1-580c`（OCR，M1）
  - `fix/scroll-capture`、`fix/scroll-capture-timing`（长截图修复，PR #7/#8）
  - `handoff/20261104`（本文件所在分支，未合 main）

## 进行中的工作 / 下一步
- 进行中：无。
- 待办（低优先级，Ethan 定为下次开发再处理）：Mac 本地 main 落后 origin/main 1 个提交；工作区里未跟踪的 `docs/MAC_DEVELOPMENT_READINESS_20261024.zh-CN.md` 与 main 上同名文件内容完全相同，可直接删掉再 `git pull`。
- 下次开发前先确认需求，合 PR、发版、公证、付费都需要 Ethan 明确同意。

## 构建 / 签名 / 公证
- 开发机：Ethan 的 MacBook Pro（Apple Silicon M1 Pro，Xcode 27.1），仓库在 `~/Documents/lumashot`。
- 构建：`./scripts/build.sh --universal`（打包脚本 `scripts/package-release.sh`）。
- 签名身份：`Developer ID Application: Xin XU (8L2KR7V5LP)`，证书在 Mac 登录钥匙串；`scripts/notarize.sh` 读取环境变量 `DEVELOPER_ID_APPLICATION`（见 `scripts/signing-identity.sh`）。
- 公证：`NOTARY_PROFILE=LumaShot-notary ./scripts/notarize.sh`；凭据存在 Mac 钥匙串的 notarytool profile `LumaShot-notary` 里（本文件不含任何密钥）。
  - 中断后续跑同一次提交：`./scripts/notarize.sh --resume build/notarization/<会话目录>`，不要重新提交。
  - Mac 容易休眠，长任务前先 `caffeinate -dims &`，结束后只关自己开的进程。
- 发版流程：升版本号并跑测试 → push → build → notarize → stapler + `spctl` 校验 → 打附注 tag → `gh release` 设为 Latest，上传 zip 和 SHA256SUMS。
- 本机安装：`/Applications/LumaShot.app` 是 0.2.3 build 5；旧版备份在 `~/Documents/lumashot/build/app-backup-0.2.2-build4.1-20261027/`。
