# 夹具库(L1/L2 用,方案 §4)

夹具 = 插件脚本运行所需的最小工程骨架,按用例 ID 命名子目录。

规划(P2 填充,与 L1 用例集一起进 PR):

```
fixtures/
  X-L1-05-space-path/     # 含空格工程根路径
  A-L1-08-manifest/       # 桩 AndroidManifest(MAIN + LAUNCHER)
  A-L1-09-sdk-layout/     # ANDROID_HOME / SDK_ROOT / local.properties 四级查找
  C-L1-01-cache-score/    # 多候选 CMakeCache.txt 评分
  C-L1-10-stop-canary/    # 金丝雀:构建目录内进程 + 异目录同名进程
  ...
```

约定:
- 夹具只包含文本骨架,不包含二进制;构建产物由桩/真实工具链按用例生成。
- 金丝雀类夹具(C-L1-10/C-L1-11/C-L1-12)在用例内动态布置,断言"不误伤"。
