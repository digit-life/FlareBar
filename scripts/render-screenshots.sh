#!/usr/bin/env bash
# README 截图的生成入口（menu-light/dark.png 与 detail-light/dark.png）。
# 编译方式与性能基准相同（FlareCore release + App 源文件同模块编译），运行 Benchmarks/Screenshots/main.swift：
# 真实的 AppModel 与 SwiftUI 视图 + 合成数据，离屏渲染（含 24pt Tahoe 渐变背景框与 18pt 玻璃外壳），
# 不需要 Cloudflare 账号，也不访问网络。
# social-card.png 由 Sketch 设计母版导出；如需用回退脚本重绘，传入 --with-social-card。
# 用法：./scripts/render-screenshots.sh [--with-social-card] [输出目录，默认 docs/images]
set -euo pipefail
cd "$(dirname "$0")/.."

WITH_SOCIAL_CARD=0
OUT_DIR="docs/images"
for arg in "$@"; do
  case "$arg" in
    --with-social-card) WITH_SOCIAL_CARD=1 ;;
    *) OUT_DIR="$arg" ;;
  esac
done

BIN="$(./scripts/build-offscreen-runner.sh Benchmarks/Screenshots/main.swift flareshots)"

# 界面语言固定为英文：截图不随本机语言变化。
"$BIN" Tests/FlareCoreTests/Fixtures "$OUT_DIR" -AppleLanguages "(en)" -AppleLocale en_US

if [[ "$WITH_SOCIAL_CARD" == "1" ]]; then
  swift scripts/render-social-card.swift \
    "Sources/FlareBar/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png" "$OUT_DIR/social-card.png"
fi
