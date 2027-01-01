# verify/ — 跨平台验证目录(位于 verify 分支,L0/L1/L2 已落地,L3 待真机)

方案依据:`winc-plugins-cross-platform-verification-plan.md`(同仓 verify 分支版)。
本目录只存在于各插件仓库的 `verify` 分支,**永不合并到 `develop` / `main`**:
`develop` 上的 `.github/workflows/verify-trigger.yml` 在每次 push 时以内置 `GITHUB_TOKEN`
触发 `verify` 分支的完整矩阵,并传入本次精确 SHA 与 `branch_ref=develop`。
`main` 是纯插件分支,**不带任何 workflow 文件**;需要复核 `main` 时执行:
`gh workflow run verify-trigger.yml --ref develop -f branch_ref=main`
(GitHub 页面 Run workflow 下拉框只显示 `main` 上的 workflow,故 main 复核走该命令)。
验证执行器在本机(Git Bash / pwsh)与 CI 上行为一致。

## 目录结构

```
verify/                  # 位于仓库 verify 分支
  verify.sh              # 统一入口(方案 §3.1 契约)
  lib/                   # 结果记录与 result.json 汇编
  l0/                    # L0 静态检查(X-L0-01…08)
  l1/                    # L1 桩契约用例(X-L1-01…09 + 插件专属)
  l2/                    # L2 真实工具链端到端用例与工程夹具(X-L2-01…08)
  stubs/                 # L1 可编程桩工具
  fixtures/              # 夹具说明
  results/               # 运行产物(git 忽略):result.json + logs/
```

## 用法

```sh
# 本机快反馈(默认插件目录 target/plugins/cmake-build-bar)
sh verify/verify.sh --level L0

# 指定被测插件目录
sh verify/verify.sh --level L0 --plugin-dir /path/to/winc-plugin-android-build-bar/plugins/android-build-bar

# 双清单一致性交叉校验(传入另一插件目录;发版门槛必须提供)
sh verify/verify.sh --level L0 --sibling /path/to/other-plugin

# 发版门槛模式(G0):加单提交检查
sh verify/verify.sh --level L0 --sibling <dir> --gate

# L1 契约用例(桩工具,确定性;sh 脚本用例,任何平台可跑)
sh verify/verify.sh --level L1

# L2 真实工具链端到端(需真 cmake/编译器 或 gradle/Android SDK)
sh verify/verify.sh --level L2 --profile linux-gnu
```

退出码:0 = 无 fail;1 = 存在 fail(CI 门禁);2 = 参数/环境错误。

## 用例覆盖(L0)

| ID | 检查 | 实现位置 |
|---|---|---|
| X-L0-01 | plugin.json 结构校验 | l0/check_manifest.py |
| X-L0-02 | 双清单结构一致性(--sibling) | l0/check_manifest.py |
| X-L0-03 | 引用一致性(setting/plugin:dir/button/problemPattern 闭环) | l0/check_manifest.py |
| X-L0-04 | 权限最小化(process 必带 args 限定) | l0/check_manifest.py |
| X-L0-05 | sh 语法三重检查(bash --posix 本机;dash/busybox 由 CI Linux job 覆盖) | l0/check_sh_syntax.sh |
| X-L0-06 | ps1 双版本解析(PS7 + PS5.1)+ BOM | l0/check_ps1.ps1 |
| X-L0-07 | 编码与换行(ps1=BOM、sh=LF、.gitattributes 生效) | l0/check_encoding.py |
| X-L0-08 | 版本一致性(plugin.json == CHANGELOG;--gate 加单提交检查) | l0/check_manifest.py |

## 产物契约

每次运行产出 `results/<run_id>/result.json`(schema 见方案 §5)与逐用例日志。
发版门槛(G0-G4)只认 `result.json`;`skip` 仅允许出现在明确标注
"本环境不适用、由其他 profile 覆盖"的用例(如本机无 dash/busybox 时的 X-L0-05 部分 runner)。

## 用例覆盖(L1,桩契约层)

L1 在沙箱 PATH 里装可编程桩,断言脚本行为;全部确定性,不依赖真实工具链,
可在 linux-gnu / linux-busybox / linux-clang / macos-15 / windows(Git Bash)逐字运行。
本层执行 sh 脚本;ps1 脚本的 L1 用例由后续 PowerShell harness 承担(路线图 P2 后续批次)。

| ID | 场景 | 断言要点 |
|---|---|---|
| X-L1-01 | HOST_OS 显式传入 | 按传入平台分支执行(android: 平台标注;cmake: auto 编译器选择) |
| X-L1-02 | HOST_OS 缺失 | 回退自动检测,结果与本机一致 |
| X-L1-03 | HOST_OS 未知值 | android 降级 unknown 且不猜 SDK 目录;cmake 回落本机检测,均不崩溃 |
| X-L1-04 | 未展开 `${setting:...}` 字面量 | 按空值兜底(module/buildDir 回落默认) |
| X-L1-05 | 含空格工程根路径 | 全程正确引用,无断词 |
| X-L1-06 | 重定向输出 / NO_COLOR=1 | 0 个 ANSI 转义 |
| X-L1-07 | 错误通道 | 校验失败 → stderr + exit 1;DryRun → stdout |
| X-L1-08 | 退出码透传 | 桩退出 42 → 脚本 exit 42 |
| X-L1-09 | DryRun 幂等 | 两次输出逐字节一致(cmake 剔除耗时行) |
| A-L1-02/03 | buildType 大小写/非法值 | 归一化 assembleDebug;非法值 exit 1(A1 回归) |
| A-L1-04/05 | 多/单 flavor | 多 flavor fail-fast + 清单(A2 回归);单 flavor 自动拼接 |
| C-L1-01 | 构建目录评分 | CMakeCache 候选命中 build-a |
| C-L1-03 | 生成器×编译器兼容 | msvc/VS on Linux 拒绝;合法组合通过 |
| C-L1-04 | 编译器优先序 | linux gcc→clang;macos clang→gcc |
| C-L1-14 | extraArgs 分词 | 空格分词正确,无 glob 展开 |

每用例留痕 `results/<run>/l1-logs/<case-id>.out/.err`,并挂接到 `logs/<case-id>.log` 作为 evidence。

## 用例覆盖(L2,真实工具链端到端层)

L2 用真 `cmake` / `gcc` / `clang` / `MSVC` 与真 `gradle wrapper` / Android SDK 跑完整流程,
不依赖真机/模拟器(设备流用桩 adb 断言命令行)。CMake 插件跑 X-L2-01…05、X-L2-08;
Android 插件跑 X-L2-06、X-L2-07;无对应工具链的 profile 标记 skip 并注明覆盖来源。

| ID | 场景 | 断言要点 |
|---|---|---|
| X-L2-01 | 真 configure+build | 生成真实可执行文件 |
| X-L2-02 | 真运行 + stop + 金丝雀 | 构建目录内目标进程结束;异目录同名进程存活 |
| X-L2-03 | build-run | 链接前结束旧进程,重新编译并启动 |
| X-L2-04 | 外置 runExe(PR#253) | `bin/App` 构建目录外程序可被 run/stop 正确管理 |
| X-L2-05 | clean 后重建 | 白名单清理后再次 configure+build 成功 |
| X-L2-06 | 真 Gradle wrapper 编译 APK | 多 flavor + version catalog alias 工程产出 APK |
| X-L2-07 | 设备流命令行(桩 adb) | `:app:install<Variant>` / `am start` / `am force-stop` 正确 |
| X-L2-08 | 失效编译器缓存 | 自动重配并构建成功 |

## 与 CI 的衔接

- `develop` 分支的 `.github/workflows/verify-trigger.yml`(`main` 不放任何 workflow):
  `develop` push 时用内置 `GITHUB_TOKEN` 调 `gh workflow run verify.yml --ref verify`,传入
  `plugin_sha`、`trigger_plugin` 与 `branch_ref=develop`;不依赖 PAT,不需要跨仓 secret。
- `verify.yml` 配置 `concurrency` 按插件与分支自动取消过期运行;直接 push `verify` 分支时
  运行自身矩阵(`plugin_sha` 为空,测两仓 `branch_ref` 分支 HEAD,默认 `main`)。
- `verify` 分支的 `.github/workflows/verify.yml`:7 档位 × 2 插件 = 14 job,覆盖
  ubuntu:24.04(digest 锁定,GNU/Clang)/ ubuntu:22.04(digest 锁定)/ alpine:3.19(手动 clone)/
  windows-latest / macos-15 / l2-android(JDK 17 + Gradle 8.7 + Android SDK)。
  每个 job 检出 `verify` 分支执行器 + 被测插件精确 SHA + sibling 同分支,
  跑 L0(+sibling 交叉校验)、L1 与 L2,归档 `toolchain.lock` 与 result.json 证据(artifact,保留 30 天)。
