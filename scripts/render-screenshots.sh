#!/usr/bin/env bash
# README 截图与 social card 的生成入口。
# 编译方式与性能基准相同（FlareCore release + App 源文件同模块编译），运行 Benchmarks/Screenshots/main.swift：
# 真实的 AppModel 与 SwiftUI 视图 + 合成数据，离屏渲染，不需要 Cloudflare 账号，也不访问网络。
# 用法：./scripts/render-screenshots.sh [输出目录，默认 docs/images]
set -euo pipefail
cd "$(dirname "$0")/.."

OUT_DIR="${1:-docs/images}"
BIN="$(./scripts/build-offscreen-runner.sh Benchmarks/Screenshots/main.swift flareshots)"

# 界面语言固定为英文：截图不随本机语言变化。
"$BIN" Tests/FlareCoreTests/Fixtures "$OUT_DIR" -AppleLanguages "(en)" -AppleLocale en_US

swift scripts/render-social-card.swift \
  "Sources/FlareBar/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png" "$OUT_DIR/social-card.png"
