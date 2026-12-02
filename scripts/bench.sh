#!/usr/bin/env bash
# FlareBar UI/UX 性能基准入口（原 autoresearch.sh）。用法：./scripts/bench.sh
# 1) SwiftPM release 构建 FlareCore/FlareWidgetShared；
# 2) 把 Sources/FlareBar/*.swift（除 main.swift）与 Benchmarks/FlareBench/main.swift 同模块编译成离屏基准；
# 3) 运行：真实 AppModel + SwiftUI 视图 + CloudflareClient（URLProtocol 桩，每请求固定 20ms 模拟延迟）。
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="$(./scripts/build-offscreen-runner.sh Benchmarks/FlareBench/main.swift flarebench)"
"$OUT" Tests/FlareCoreTests/Fixtures .build/bench-site
