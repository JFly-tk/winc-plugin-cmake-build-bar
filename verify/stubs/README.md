# 桩工具(L1 契约层,方案 §3.3)

`stub.sh` 是唯一的桩实现:记录参数、按 `STUB_EXIT` 退出、按需输出 `STUB_STDOUT`。

L1 用例通过把桩装到沙箱 PATH 最前面来隔离真实工具链:

```sh
SANDBOX="$OUT/bin"
mkdir -p "$SANDBOX"
for t in cmake gcc g++ clang clang++ ninja make gradlew adb xcodebuild; do
  cp stub.sh "$SANDBOX/$t"
done
PATH="$SANDBOX:$PATH" STUB_LOG="$OUT/stubs/cmake.args.txt" <运行插件脚本>
```

随后对 `STUB_LOG` 逐行断言收到的参数(生成器/编译器/Qt 参数拼接、任务名、
adb 子命令等),实现完全确定性的契约测试。P2 落地 L1 用例集时填充。
