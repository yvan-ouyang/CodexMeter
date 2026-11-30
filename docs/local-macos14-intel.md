# 本机使用、开发与 Intel 测试包交接

本文用于当前这台 Intel Mac 的日常使用和后续开发工具接手。记录截止 **2026-11-30（Asia/Shanghai）**；版本、工具链、分支和文件是否存在，均应在下一次操作前重新核实，而不是永久假定本文的历史结果仍有效。

## 1. 当前机子与工作入口

| 项目 | 本次核实结果 |
| --- | --- |
| 仓库 | `~/Desktop/project/CodexMeter` |
| 工作分支 | `codex/macos14-intel-test` |
| fork 的 `origin` | `https://github.com/yvan-ouyang/CodexMeter.git` |
| 当前已验证功能提交 | `4a661cd775efa31a2d05e1da0f97fd2cdee747a7`（Antigravity 仪表盘） |
| 当前已安装包对应提交 | `f3fc869384f05f68dc9bee893788eb185272fbbf`（在前一提交上仅调整 Intel CI runner） |
| 本机系统 | Intel `x86_64`、macOS 14.6.1（23G93） |
| 本机工具链 | `/Library/Developer/CommandLineTools`，Swift 5.1.3；缺少完整 Xcode |
| 应用安装路径 | `/Applications/CodexMeter.app`，版本 `1.3.7 (39)`，最低系统 `14.0` |
| Bundle ID / App Group | `com.jinsihou.CodexMeter` / `group.com.jinsihou.CodexMeter` |

仓库使用 Swift 6、SwiftUI、AppKit、WidgetKit 和 Sparkle（见 [工程配置](../CodexMeter.xcodeproj/project.pbxproj)）。工程默认部署目标仍是 macOS 15.0，**Intel 测试工作流用命令行覆盖所有目标为 macOS 14.0**，没有修改正式发布的系统要求或身份。Universal 包含 Intel 架构，不代表能在 macOS 14 启动。

开始新任务先执行这些只读检查：

```bash
cd "$HOME/Desktop/project/CodexMeter"
git status --short --branch
git rev-parse HEAD
git remote get-url origin
uname -m
sw_vers
xcode-select -p
xcrun swiftc --version
```

当前机器的 `xcodebuild -version` / `xcodebuild ...` 会因为没有完整 Xcode 而报 `tool 'xcodebuild' requires Xcode`。已有 App 不依赖本机 Xcode 就能运行；本机可做数值核心测试，完整 Swift 6 工程测试和安装包使用 fork CI（第 4 节）。不要把本机旧 Swift 编译不了 SwiftUI 当成应用源码已坏，也不要未经允许改变 SDK、系统版本或安装大型工具链。

## 2. 日常使用已经安装的 App

启动应用：

```bash
open -a /Applications/CodexMeter.app
```

它是菜单栏 App，不一定会在 Dock 或屏幕中间显示主窗口。点击菜单栏图标展开；底部「刷新」「设置」「退出」均在下拉窗口。退出旧包时优先用此处「退出」，不要终止无关的 Codex、Antigravity 或其他用户进程。

- **Codex**：使用当前用户已经登录的 Codex 状态；可通过设置调整菜单栏布局、活动、额度、本机成本、雷达与 Widget。应用不主动替用户登录。详细数据口径见 [本机统计说明](1.md)。
- **Antigravity**：在「设置 → Antigravity」打开总开关与「显示在下拉面板」，选择实际支持的数据源。启用后，下拉每次真实打开默认 Antigravity，Codex 保留独立 Tab。已启用且显示的 OpenCode Go 才会出现其 Tab。
- **CLI Statusline 额度**：选择「CLI Statusline」，通过设置页的回调安装/修复按钮配置已登录的官方 CLI。正常重开 `agy` 后，官方状态回调才可能写出新的额度；手动使用其公开 `/usage` 命令可请求刷新。安装按钮的“已安装”不代表额度已经更新。现有回调使用稳定的 `/Applications/CodexMeter.app`，不要随意把多个构建副本设成回调目标。
- **Powertools 用量**：在 Antigravity 设置内单独打开「启用 Powertools 本机统计」。新用户默认关闭；本机此前已显式启用。只读取已有 Agy Powertools 的桌面统计和价格缓存，不安装插件、不修改插件、不把其统计当成账户余额。可切换今日、近 7 天、本月、保留记录，查看去重请求记录、三桶 Token、缓存命中、模型/趋势及 API 等效 USD。金额不是实际扣费。
- **刷新**：「设置 → 通用 → 刷新频率」保留 Codex 自身配置。任意自动档下，CLI Statusline 和 Powertools 两个本地来源各自每 5 分钟检查；真实启动、打开下拉/设置、手动刷新等也触发已启用本地来源检查。手动档不安排后台周期读。上述 Antigravity 本地检查不主动查询 Google，切 Tab 或重绘也不增加供应商请求；Codex 仍保留原有打开面板和刷新行为。

### 数据源、时间和当前已知问题

| 展示 | 本地来源/状态 | 正确解释 |
| --- | --- | --- |
| CLI 额度 | `~/Library/Application Support/CodexMeter/Antigravity/cli-statusline-v1.json` | 由官方 Statusline 回调写入。`capturedAt` 是真正收到该帧的时间，不是每次打开界面的时间。 |
| Powertools 本机用量 | `~/.gemini/antigravity/plugin_data/agy-powertools/usage-history-cache.json` | 当前桌面缓存中已记录的消耗，不是完整账户生命周期、也不按 CLI 邮箱归属。 |
| Powertools 价格 | 同目录 `pricing.json` | 已缓存的公开 API 参考价，未知价格不猜价。 |
| 用户偏好 | `group.com.jinsihou.CodexMeter` 的 UserDefaults | 通过 App 设置操作；与账户登录资料、供应商原始统计分离。 |

**未解决项：真实桌面端实时额度。** 当前实现自动本地重读，但没有自动请求实际 CLI 刷新，也未建立完整可靠的桌面额度导出。旧 CLI 帧过期（满 300 秒）后仍显示最后比例，并给出橙色过期提示；旧帧可能长时间显示绿色 100%，**不代表现在的额度确实为 100%**。用户要求后续解决这个问题，现阶段不能宣称已完成实时额度同步。

2026-11-30 用户批准的一次普通官方 CLI 探针中，已安装 `agy 1.5.18` 正常启动时收到一份数值发生变化的新 Statusline 回调；客户端随后出现项目权限确认，未确认信任、未提交 `/usage` 或任何模型消息，并结束了本次探针。此证据仅证明当次启动期间收到新观测，尚不能证明桌面端同账号/同周期读数一致、后台每次查询都成功，或存在受支持的定时查询接口。`agy models` 的额外探针在用户要求停止时**尚未执行**。不要把这一步当成已验证方案，也不要沿用历史的查询授权继续运行。后续如需新查询、权限或安装，请重新确认。

源码入口便于接手：

- CLI 收帧、本地快照和安装器：[AntigravityStatusline.swift](../CodexMeter/AntigravityStatusline.swift)；适配、过期投影：[AntigravityStatuslineUsageClient.swift](../CodexMeter/AntigravityStatuslineUsageClient.swift)。
- 两个本地来源的生命周期：[UsageViewModel.swift](../CodexMeter/UsageViewModel.swift)、[AntigravityPowertoolsStore.swift](../CodexMeter/AntigravityPowertoolsStore.swift)；统计口径：[AntigravityPowertoolsUsage.swift](../CodexMeter/AntigravityPowertoolsUsage.swift)。
- 界面和真实弹窗打开边界：[MenuBarView.swift](../CodexMeter/MenuBarView.swift)、[QuotaWindowView.swift](../CodexMeter/QuotaWindowView.swift)、[AntigravityPowertoolsViews.swift](../CodexMeter/AntigravityPowertoolsViews.swift)、[PopoverProviderSelection.swift](../CodexMeter/PopoverProviderSelection.swift)、[SettingsView.swift](../CodexMeter/SettingsView.swift)、[CodexMeterApp.swift](../CodexMeter/CodexMeterApp.swift)。
- 已确认的设计、数据边界和回归：[CLI Statusline PRD](antigravity/cli-statusline/prd.md)、[Powertools 仪表盘 PRD](antigravity/powertools-dashboard/prd.md)、[验收矩阵](antigravity/powertools-dashboard/acceptance-matrix.md)。

后续修额度要先取得受支持且可核对的完整当前配额来源，再修改读取/展示；不要使用不完整的 quota 历史样本、Token 或 API 等效金额推算真实剩余比例。也不要为了所谓实时额度提取账户凭据、绕过认证、调试注入或代理拦截第三方数据。旧 Codex、Go、共享快照、Widget、通知仍需保护。真实账户、请求内容和个人统计不进入测试夹具或提交。

## 3. 开发和测试

遵守仓库 [AGENTS.md](../AGENTS.md) / [CLAUDE.md](../CLAUDE.md)：修改前先读代码并做 GitNexus 上游影响检查，HIGH/CRITICAL 先说明；新增和明显改动使用中文文件、类与方法注释；提交前 `detect_changes`；Conventional Commits、无 AI 共同署名；**未获用户明确授权不要提交、推送、发布或安装**。修改应用后需用实际构建产物安装验证，不能只停留在改代码。

### 3.1 当前 CLT 环境可直接运行的合成测试

先确认 `test_product_identity.sh` 所需的 `rg`（ripgrep）：`command -v rg && rg --version`。当前机子默认终端没有 `rg` 时，可按正常方式提供 ripgrep；也可以确认以下已安装工具附带的二进制目录仍然存在，再加入 PATH：

```bash
export PATH="/Applications/DeepSeek Harness.app/Contents/Resources/app.asar.unpacked/dsh/node_modules/@vscode/ripgrep-darwin-x64/bin:$PATH"
command -v rg && rg --version
```

这只是可选的本机现有工具路径；其他终端/机器不必安装 DeepSeek Harness，标准 ripgrep 即可。必须先确认 `rg` 能执行，因为现有身份校验脚本部分使用条件命令，缺少 `rg` 时可能错误跳过扫描，不得把 `command not found` 当成通过。

```bash
cd "$HOME/Desktop/project/CodexMeter"
set -euo pipefail
command -v rg
rg --version
bash script/test_antigravity_statusline.sh
bash script/test_antigravity_powertools.sh
bash script/test_release_version.sh
bash script/test_product_identity.sh
plutil -lint CodexMeter.xcodeproj/project.pbxproj
git diff --check
```

前两个脚本用本机 `xcrun swiftc` 编译 Foundation 计量/收帧核心，以合成数据和临时目录测试；不会读取个人用量、自动启动 CLI 或发送模型请求。合成核心测试不能替代完整 SwiftUI / XCTest / Widget 编译。

### 3.2 有完整 Xcode 时的兼容编译与测试

实际 CI 命令以 [Intel 工作流](../.github/workflows/build-intel-test.yml) 为准。只在已具备兼容工具链的机器执行以下本地等价步骤；创建新的输出目录避免覆盖以前的 xcresult 和 DMG：

```bash
cd "$HOME/Desktop/project/CodexMeter"
set -euo pipefail
mkdir -p "$PWD/build"
OUT="$(mktemp -d "$PWD/build/intel-local.XXXXXXXX")"
xcodebuild -version
xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeter \
  -destination 'platform=macOS' -derivedDataPath "$OUT/DerivedData" \
  -resultBundlePath "$OUT/Tests.xcresult" \
  MACOSX_DEPLOYMENT_TARGET=14.0 CODE_SIGNING_ALLOWED=NO test \
  | tee "$OUT/test.log"
xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeter \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$OUT/DerivedData" SYMROOT="$OUT/Products" \
  MACOSX_DEPLOYMENT_TARGET=14.0 ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM='' \
  PROVISIONING_PROFILE='' PROVISIONING_PROFILE_SPECIFIER='' build \
  | tee "$OUT/release.log"
APP="$OUT/Products/Release/CodexMeter.app"
codesign --verify --deep --strict --verbose=2 "$APP"
```

默认的 XCTest 中需要真实授权的网络集成用例可以跳过；不要为了构建通过，擅自开启真实接口测试开关或读取用户凭据。上述 `OUT` 位于已经被 Git 忽略的 `build/`，不将构建产物纳入提交。此命令只描述有完整 Xcode 时的操作；当前 Intel CLT 机器没有运行完整本地构建的条件。

完成第 5.1 节所有组件的兼容性校验后，可从这个本地 Release 包生成独立测试 DMG，不调用发布脚本：

```bash
mkdir "$OUT/dmg-root" "$OUT/dist"
ditto "$APP" "$OUT/dmg-root/CodexMeter.app"
ln -s /Applications "$OUT/dmg-root/Applications"
DMG="$OUT/dist/CodexMeter-macos14-intel-$(git rev-parse --short HEAD).dmg"
test ! -e "$DMG"
hdiutil create -volname CodexMeter -srcfolder "$OUT/dmg-root" -format UDZO "$DMG"
hdiutil verify "$DMG"
shasum -a 256 "$DMG" > "$OUT/dist/SHA256SUMS"
```

本地未提交改动构建的 DMG 不能凭文件名声称与某个 Git commit 完全一致；要获得可追溯的精确提交包，使用下一节的 fork CI。

## 4. 推荐打包路径：自己的 fork 上生成 macOS 14 Intel 测试包

当前机器**不使用正式发布脚本来打测试包**。已有专用工作流 [build-intel-test.yml](../.github/workflows/build-intel-test.yml)，工作流显示名称「构建 macOS 14 Intel 测试包」，只上传 Actions Artifact，不创建 Release、不更新 appcast、不推进版本号。

实际触发条件：`codex/macos14-intel-test` 分支 push 或 `workflow_dispatch`；job 还有 `github.repository == 'yvan-ouyang/CodexMeter'` 的保护。当前 runner 为 `macos-26-intel`，直接执行 Intel 测试，并把 Release 架构限制为 x86_64。不要误在上游仓库或其他分支发布。更换 fork 时应显式检查 workflow 的 repository guard，而不是删除保护。

### 4.1 提交、推送与运行

1. 在当前目录检查分支、`origin`、完整 `HEAD`、diff 和测试结果。任何新工作要先由用户授权提交/推送；一次授权不延续到之后的任务。
2. 仅在明确授权且提交已准备好时，推送当前提交到测试分支：`git push origin HEAD:codex/macos14-intel-test`（不 force push）。不要覆盖其他正在修改的工作树、不要为触发空跑随意刷 commit。
3. 如果 HTTPS 在无交互终端没有可用认证，这台机器此前使用用户已配置的 GitHub SSH 授权成功推送；只需正常使用现有授权，不读取或转存 token/密钥。可以用一次性 URL 映射，保持仓库原 `origin` 不变：

   ```bash
   # 仅在本次用户已授权 push、SSH 账号和目标 fork 均已核实后执行。
   GIT_SSH_COMMAND='ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=12' \
     git -c 'url.ssh://git@github.com/yvan-ouyang/CodexMeter.git.insteadOf=https://github.com/yvan-ouyang/CodexMeter.git' \
     push origin HEAD:codex/macos14-intel-test
   ```

4. 打开 [fork 的 Intel Actions](https://github.com/yvan-ouyang/CodexMeter/actions/workflows/build-intel-test.yml)，找与**完整提交 SHA 一致**的运行。已有该 commit 时也可在 GitHub 正常选择该分支手动 Run workflow（需要相应仓库权限）。等待确切 run 为 `success`。依次确认工具链、完整测试、Intel Release、签名/架构/最低系统校验、DMG 及 artifact 上传均成功。
5. 历史上 ARM64 托管 runner 曾因容量不足，在第一步之前排队取消。当前使用标准 Intel runner 是针对这一点；以后排队失败先看 job/annotations，不能把未执行编译当成源码编译失败。若失败，下载对应日志定位，不为猜测的问题重复推送。遵守 GitHub 常规认证、限额和重试时间。

### 4.2 下载并核验精确测试产物

工作流成功后在运行页面的 Artifacts 下载：

- `CodexMeter-macos14-intel-<完整提交 SHA>`：内含 `CodexMeter-macos14-intel-<短 SHA>.dmg` 与 `SHA256SUMS`（保留 14 天）。
- `CodexMeter-build-logs-<run ID>`：`test.log`、`release.log`、`Tests.xcresult`（保留 7 天，失败时有可用日志也上传）。

使用 GitHub 正常下载入口；如果已安装并正常登录 `gh`，也可用 `gh run download <run ID> --repo yvan-ouyang/CodexMeter --name '<实际 artifact 名>' --dir '<新目录>'`。下载时先核对 run 的 commit、成功结论和 artifact 名称；若 GitHub 提供 ZIP 的 SHA256 digest，另核对完整 ZIP 摘要及大小，再检查 ZIP 内的 DMG 摘要。提取到新目录，不把任意归档路径覆盖到当前仓库或 `/Applications`。解包后 `SHA256SUMS` 的记录可能带 `dist/` 前缀，按确切 DMG basename 比对，不盲目在错误目录执行校验。

指定本轮已验证的测试包来核验：

```bash
cd "$HOME/Desktop/project/CodexMeter"
DMG="$PWD/dist/CodexMeter-macos14-intel-f3fc869.dmg"
shasum -a 256 "$DMG"
hdiutil verify "$DMG"
```

换成新提交的文件时，必须换成新运行的对应校验值。`dist/` 和 `build/` 已被 Git 忽略，属于本机文件，不会随 clone 自动获得；GitHub artifact 到期后应使用已经保存且可核验的本机包，或经授权重新构建。

## 5. 安装前验证、替换和回滚

### 5.1 验证包内所有执行组件

确认 DMG 摘要一致且 `hdiutil verify` 成功后以只读方式挂载：`hdiutil attach -readonly -nobrowse "$DMG"`。从实际输出获取挂载路径（不要假设一定是 `/Volumes/CodexMeter`，同名卷可能有后缀）。将 `APP` 指向该卷内确切的 `CodexMeter.app` 后检查：

```bash
# APP 为已经核实的挂载卷内的 CodexMeter.app 绝对路径。
codesign --verify --deep --strict --verbose=2 "$APP"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist"
lipo -archs "$APP/Contents/MacOS/CodexMeter"
otool -arch x86_64 -l "$APP/Contents/MacOS/CodexMeter"
shasum -a 256 "$APP/Contents/MacOS/CodexMeter"
```

必须同时检查内嵌 Widget、共享 Framework、Sparkle/Updater/XPC 等所有 Mach-O 是否包含 x86_64 且其 Intel slice 的最低系统不高于 14.0。以下命令与 [CI 的校验步骤](../.github/workflows/build-intel-test.yml#L54-L81) 使用同一口径，但直接接受本轮已核对的 `APP`，不使用 CI 硬编码的 build 路径（避免验到旧包）：

```bash
python3 - "$APP" <<'PY'
# 逐个检查候选 App 的全部可执行组件，不启动程序、不修改包。
import pathlib, plistlib, re, subprocess, sys
raw = pathlib.Path(sys.argv[1])
assert raw.is_absolute() and raw.is_dir() and not raw.is_symlink()
app = raw.resolve(strict=True)
assert app.name == 'CodexMeter.app'
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == 'com.jinsihou.CodexMeter'
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
binaries = []
for path in app.rglob('*'):
    if not path.is_file() or path.is_symlink():
        continue
    if path.name == 'Info.plist':
        minimum = plistlib.loads(path.read_bytes()).get('LSMinimumSystemVersion')
        assert minimum is None or tuple(map(int, minimum.split('.')[:2])) <= (14, 0), (path, minimum)
    if 'Mach-O' not in subprocess.check_output(['file', '-b', str(path)], text=True):
        continue
    archs = subprocess.check_output(['lipo', '-archs', str(path)], text=True).split()
    assert 'x86_64' in archs, (path, archs)
    load = subprocess.check_output(['otool', '-arch', 'x86_64', '-l', str(path)], text=True)
    versions = re.findall(r'^\s*minos ([\d.]+)\s*$', load, re.M)
    versions += re.findall(r'cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version ([\d.]+)', load)
    assert versions and all(tuple(map(int, v.split('.')[:2])) <= (14, 0) for v in versions), (path, versions)
    binaries.append(path.relative_to(app))
assert len(binaries) >= 3
print('Verified Intel / macOS 14:', *binaries, sep='\n')
PY
```

只有上述全组件检查成功才继续安装，不能只检查主程序 `lipo` 就断言整个 app 可运行。ad-hoc 签名验证证明包内签名一致，不代表 Apple 公证；不要为装测试包而全局关闭 Gatekeeper 或 SIP。

### 5.2 保留旧包，确认后替换单一安装路径

1. 先在菜单栏退出当前 CodexMeter，确认旧主进程已退出。备份前核对 `/Applications/CodexMeter.app` 是需要替换的实际普通 app，而不是链接、意外路径或其他版本；备份目录只选当前仓库忽略的 `dist/rollback/`。
2. 对核实后的旧 app 生成独立回滚 archive，例如：

   ```bash
   (
     set -euo pipefail
     cd "$HOME/Desktop/project/CodexMeter"
     mkdir -p dist/rollback
     OLD_APP='/Applications/CodexMeter.app'
     test -d "$OLD_APP"
     test ! -L "$OLD_APP"
     test "$(cd "$OLD_APP" && pwd -P)" = "$OLD_APP"
     codesign --verify --deep --strict "$OLD_APP"
     BACKUP="$PWD/dist/rollback/CodexMeter-before-upgrade-$(date -u +%Y%m%dT%H%M%SZ).zip"
     test ! -e "$BACKUP"
     ditto -c -k --sequesterRsrc --keepParent "$OLD_APP" "$BACKUP"
     unzip -tq "$BACKUP"
     shasum -a 256 "$BACKUP" | tee "$BACKUP.sha256"
   )
   ```

   以上步骤任何一项失败都停止替换；保留 ZIP 及对应 SHA256 sidecar。

3. 用 Finder 从已验证的只读 DMG 拖动 `CodexMeter.app` 到「应用程序」并确认替换。自动化安装时应先在 `/Applications` 同卷的私有暂存目录 `ditto` 复制并再次验签、校验主程序 hash，再对两个已核对的绝对路径做受控替换，保留可恢复的旧包；失败立即回滚。不使用发布脚本替代此过程，不对计算出的未知路径执行删除或移动，不同时保留多个仍可被系统注册的应用副本。
4. 替换后再次验签并将 `/Applications/CodexMeter.app/Contents/MacOS/CodexMeter` 的 SHA256 与安装前的候选二进制比对。必要时将 Widget 注册到稳定安装路径后启动：

   ```bash
   APP='/Applications/CodexMeter.app'
   codesign --verify --deep --strict "$APP"
   shasum -a 256 "$APP/Contents/MacOS/CodexMeter"
   pluginkit -a "$APP/Contents/PlugIns/CodexMeterWidgetExtension.appex"
   open -a "$APP"
   ```

5. 核对实际运行路径、菜单栏只有一个实例；验证 Antigravity 默认 Tab、统计/额度状态、Codex/Go 切换、设置、刷新、关闭重开、手动模式及 Widget。系统未授予辅助功能读取时，由用户确认真实 GUI 或提供截图，不申请/绕过权限，也不要把自动化 XCTest 当成真实视觉确认。最后卸载本次自己挂载的已核实卷（`hdiutil detach '<实际挂载点>'`）。

### 5.3 回滚

从 `dist/rollback/` 选择已知旧包，核对保存的 SHA256、`unzip -tq` 与版本，把 ZIP 用 `ditto -x -k "$BACKUP" "$RESTORE_DIR"` 解压到新建私有目录（`RESTORE_DIR` 必须确认是新目录）。对解包得到的 app 做与安装相同的签名、架构和系统验证；退出当前版，Finder 确认替换，重新打开并核对实际主程序。若降级到没有 CLI Statusline 能力的版本，先在现版本设置页显式移除本 App 自己的回调并正常重开 CLI，避免遗留路径；不删除用户其他回调/设置、账户、用量缓存。旧包与新包共用原 Bundle ID 和偏好域，不需要为了回滚清空所有偏好。

## 6. 本机当前可复用的构建与验证记录

当前安装包来自 [GitHub Actions run 45985767157](https://github.com/yvan-ouyang/CodexMeter/actions/runs/45985767157)，commit 为 `f3fc869384f05f68dc9bee893788eb185272fbbf`，2026-11-27 构建成功。其应用版本仍为 `1.3.7 (39)`，因此仅靠版本号无法区分上次与这次测试包，必须核对提交、二进制和 DMG 摘要。

| 文件/证据 | 预期 SHA256 或结果 |
| --- | --- |
| `dist/CodexMeter-macos14-intel-f3fc869.dmg` | `6434eaa5fbfb69091b5490cfaab28ee779ab9594421b79789724c79d9d6384cf` |
| `/Applications/CodexMeter.app/Contents/MacOS/CodexMeter` | `0b88b6f4b1d7c4fef052108dc9caff3dd847e0c98621f214457c9a01091ddd4d` |
| `dist/rollback/CodexMeter-before-powertools-a4f7199-20261127T111847Z.zip` | `63965a9b0ad0b62a7f4f458a299370fd38e08f36f1382d8eef07bacd07c06cb1` |
| 旧包主程序（a4f7199） | `caca9a4e3549cd5b2367fdea50c4ac1a8d9f775bdbef8655bc7311e4b7208e2f` |
| 完整 CI XCTest | 252 项，其中 3 项按原设定跳过，0 失败；`TEST SUCCEEDED` / `BUILD SUCCEEDED` |
| 本机合成测试 | Statusline 6 组、Powertools 6 组、发布版本和产品身份检查均通过 |
| 真实设备 | 9 个 Mach-O 含 Intel slice、最低系统满足 14.0；验签、实际 app 替换与启动、显式统计 opt-in、同一代真实缓存独立数值对比已验证 |

完整图形交互并未逐个真机截图验收；用户反馈确认有旧额度仍显示 100% 的问题，实时桌面额度仍未解决。当前已安装程序与 DMG、回滚 ZIP 的 SHA256 在 2026-11-30 重新核实一致。后续改代码或 CI 执行不同 SHA，必须重验新包；这些历史结果不自动成为新版本的验收证据。

## 7. 区分本机测试和正式发布

[package_release.sh](../script/package_release.sh) 是**正式 Universal 打包发布脚本**，不是当前 Intel macOS 14 测试包的入口。它默认 `CODEX_PUBLISH_RELEASE=1`、`CODEX_INSTALL_LOCAL=1`，对外发布目标为上游的 `jinsihou19/CodexMeter`；安装分支会结束相关进程、移除旧包并替换应用，发布分支可以创建 Release。即使传入 `CODEX_PUBLISH_RELEASE=0 CODEX_INSTALL_LOCAL=0`，仍然走 Universal/xcodebuild、Sparkle appcast 生成及成功后推进工程版本的逻辑，不能视为纯粹的兼容测试构建。

本机开发与交接默认走第 4 节自己的 fork CI。只有用户明确要求正式发布、相关账户/仓库权限及版本策略都确认后才走 [正式发布工作流](../.github/workflows/publish-appcast.yml)。不要因为要一个能装到本机的 DMG 就创建上游 Release、修改 Pages 更新源、推进构建号，或自动安装新版本。保留相同产品身份、正式兼容要求和现有用户配置。
