# GitHub Actions 构建记录

本次已构建版本：`1.0.16 (20)`。增加播放页跨影视源切换，并保留 KSPlayer 错误域/错误码和媒体主机名用于 iPad 热点失败诊断。GitHub Actions 运行 `52065186354` 已成功完成；iOS Release 编译、现有回归校验和 IPA 元数据检查通过。IPA 已下载到 `.artifacts/actions-52065186354/CongcongTV-unsigned-1.0.16.ipa`。未连接 iPad 实机，因此热点网络播放结果尚未实测。

Actions 运行本身保存在 GitHub；此文件将重要构建与源码提交关联，便于从仓库追踪 IPA 和构建日志。IPA 是可重新生成的未签名产物，不提交到 Git。

| 时间（UTC） | 分支 | 源码提交 | 结果 | Actions 运行 |
| --- | --- | --- | --- | --- |
| 2026-12-27 06:05 | `main` | `e0c7057` | 成功；版本 `1.0.16 (20)`，增加播放页跨影视源切换和 KSPlayer 底层错误诊断；回归校验、Release 编译、IPA 元数据核验与打包通过；iPad 热点实机播放未验证 | [52065186354](https://github.com/JackEric6/cc-tv-ios/actions/runs/52065186354) |
| 2026-12-25 09:14 | `main` | `2b18eab` | 成功；版本 `1.0.15 (19)`，补充 `@executable_path/Frameworks` 与 `@loader_path/Frameworks`，修复 MobileVLCKit 启动加载失败；IPA 元数据和动态库嵌入检查通过 | [51761212090](https://github.com/JackEric6/cc-tv-ios/actions/runs/51761212090) |
| 2026-12-25 08:45 | `main` | `9b5eb23` | 成功；版本 `1.0.14 (18)`，SwiftData 持久化容器失败时自动降级到内存容器，避免启动阶段闪退；IPA 元数据核验通过，产物为 `CongcongTV-unsigned-1.0.14.ipa` | [51757535187](https://github.com/JackEric6/cc-tv-ios/actions/runs/51757535187) |
| 2026-12-25 08:19 | `main` | `a43af2a` | 成功；版本 `1.0.13 (17)`，同步 Windows 新源、优化源排序与瓜子播放回退，并提高 KSPlayer/AVPlayer 点播缓冲策略；IPA 元数据核验通过，产物为 `CongcongTV-unsigned-1.0.13.ipa` | [51754225169](https://github.com/JackEric6/cc-tv-ios/actions/runs/51754225169) |
| 2026-11-25 05:25 | `main` | `d89b233` | 成功；版本 `1.0.12 (16)`，水印画面定位回归、iOS Release 编译、包元数据核验和 IPA 打包通过；本地保留 `CongcongTV-unsigned-1.0.12.ipa` | [45552544710](https://github.com/JackEric6/cc-tv-ios/actions/runs/45552544710) |
| 2026-11-20 12:03 | `main` | `468f2e1` | 成功并已发布；版本 `1.0.8 (12)`，Windows 西瓜 SPS 插片净化迁移、切集首帧恢复及回归检查通过；IPA 已附加到 Release | [44731169006](https://github.com/JackEric6/cc-tv-ios/actions/runs/44731169006) · [Release 1.0.8](https://github.com/JackEric6/cc-tv-ios/releases/tag/1.0.8) |
| 2026-11-04 23:44 | `main` | `e3b3c0e` | 成功并已发布；恢复 1.0.6 播放器按钮宽度与间距，版本 `1.0.7 (11)`；CI runner 调整提交 `7ef18a1`；Release 编译、布局及源码校验、元数据检查、IPA 打包和上传均通过 | [41934499545](https://github.com/JackEric6/cc-tv-ios/actions/runs/41934499545) · [Release 1.0.7](https://github.com/JackEric6/cc-tv-ios/releases/tag/1.0.7) |
| 2026-11-04 14:43 | `main` | `40e238b` | 成功；版本 `1.0.7 (10)`，全控件横屏布局回归、Release 编译、元数据校验及 IPA 打包通过；本地保留未签名 IPA | [41848448122](https://github.com/JackEric6/cc-tv-ios/actions/runs/41848448122) |
| 2026-11-04 13:09 | `main` | `589331f` | 成功；版本 `1.0.6 (9)`，片尾标记改为按本集剩余时间切集；已更新 GitHub Release，附件为 `CongcongTV-unsigned-1.0.6.ipa` | [41835603498](https://github.com/JackEric6/cc-tv-ios/actions/runs/41835603498) · [Release 1.0.6](https://github.com/JackEric6/cc-tv-ios/releases/tag/1.0.6) |
| 2026-11-04 12:10 | `main` | `1641a9a` | 成功；版本 `1.0.6 (8)`，回归校验、Release 编译、元数据核验及 IPA 打包完成；已发布 GitHub Release 并附 IPA | [41826947704](https://github.com/JackEric6/cc-tv-ios/actions/runs/41826947704) · [Release 1.0.6](https://github.com/JackEric6/cc-tv-ios/releases/tag/1.0.6) |
| 2026-10-24 18:12 | `codex/ios-1.0.5-m3u8` | `69da535` | Release 编译和 IPA 打包成功；Actions Artifact 上传受仓库存储配额限制，后续已将本地构建 IPA 附加到 GitHub Release | [40119665580](https://github.com/JackEric6/cc-tv-ios/actions/runs/40119665580) · [Release 1.0.5](https://github.com/JackEric6/cc-tv-ios/releases/tag/1.0.5) |
| 2026-10-13 10:28 | `codex/ios-1.0.3-fixes` | `0624845` | 成功；发布构建版本 `1.0.3 (4)`，回归校验、Release 编译、元数据核验及 IPA 打包完成 | [38383049363](https://github.com/JackEric6/cc-tv-ios/actions/runs/38383049363) |
| 2026-10-13 09:22 | `codex/danmu-speed-search-stability` | `8435fb4` | 成功；发布构建版本 `1.0.2 (3)`，39 项校验、Release 编译、元数据核验及 IPA 打包完成 | [38375356331](https://github.com/JackEric6/cc-tv-ios/actions/runs/38375356331) |
| 2026-10-13 08:32 | `codex/danmaku-speed` | `6b191a6` | 成功；发布构建版本 `1.0.1 (2)`，校验、Release 编译、元数据核验及 IPA 上传完成 | [38369452960](https://github.com/JackEric6/cc-tv-ios/actions/runs/38369452960) |
| 2026-10-13 08:23 | `codex/danmaku-speed` | `3c56659` | 成功；版本 `1.0.1 (2)`，安卓优先弹幕查询验证、Release 编译及未签名 IPA 打包完成 | [38368414882](https://github.com/JackEric6/cc-tv-ios/actions/runs/38368414882) |
| 2026-10-12 07:28 | `main` | `6bfbadc` | 成功；验证、Release 编译及未签名 IPA 上传完成 | [38217941276](https://github.com/JackEric6/CongcongTV-iOS-Swift/actions/runs/38217941276) |
| 2026-10-12 06:37 | `variant-xgzy-20260923` | `44ded26` | 成功；上传未签名 IPA 与 `build.log` | [38213469936](https://github.com/JackEric6/CongcongTV-iOS-Swift/actions/runs/38213469936) |

## 版本标记

- `MARKETING_VERSION`: `1.0.16`
- `CURRENT_PROJECT_VERSION`: `20`
- 版本字段定义在 `project.yml`；日常迭代由 Git commit 和 Actions run 追踪。发布到需要唯一构建号的平台前，应先提升构建号。

## 构建产物

工作流 `Build CongcongTV iOS IPA (XGZY)` 上传的 IPA 文件名包含版本号，例如 `CongcongTV-unsigned-1.0.8.ipa`，并附带 `build.log`。在对应 Actions 运行页面下载；artifact 按 GitHub 的保留期限保存，过期后可重新运行 workflow 构建。
