# 个人优化版改动说明

目标：降低 CPU/内存占用，杜绝后台无意义耗电，并内置自己的精简版 SideStore。

## 改动清单
1. `LiveContainer/Info.plist`、`LiveProcess/Info.plist`
   - `UIBackgroundModes` 只保留 `audio`、`location`（删除 fetch / processing / remote-notification / voip / bluetooth-central / external-accessory / nearby-interaction，这些会让系统主动唤醒进程）。
   - 删除宿主的 `BGTaskSchedulerPermittedIdentifiers`（guest 的 BGTask 重定向随之失效）。
   - 如某个 guest 确实需要被删掉的模式，把对应 `<string>` 加回两个 plist 即可。
2. `LiveContainerSwiftUI/MultitaskSupport/PiPManager.m`：音频会话不再在初始化时激活，改为真正开始画中画时才激活。
3. 后台熔断（`LiveContainer/Tweaks/Dead10ccFix.m` 末尾，`LCBootstrap.m` 调用）：
   进入后台后每 30 分钟检查一次，若进程仍在运行且本地时间处于 0:00–7:00，则自动退出；白天只重新计时，不影响后台听歌。
   参数在 `Dead10ccFix.m` 的 `kLCWatchdog*` 常量，`kLCWatchdogEnabled` 设为 0 可关闭。
4. 内置 SideStore：源码合并在 `SideStoreApp/`，由工作流从源码构建（不再下载官方 nightly 的 SideStore.ipa）。
   `.github/build_github.sh` 已改为使用本地构建的 `SideStoreApp/SideStore.ipa`，Widget 相关步骤改为"存在才处理"。
5. `.github/workflows/build.yml`：改为 tag 触发（`v1.2.3` 或 `1.2.3`），构建后发布 `LiveContainer+SideStore-<版本>.ipa` 到 Release。
   同时增加 litehook 子模块缺失时的自动克隆兜底。

## 发布
推送 tag（例如 `v1.0.0`）即可触发构建并发布 Release；也可在 Actions 里手动运行并填写 tag。
