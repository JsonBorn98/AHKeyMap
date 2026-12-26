# ARCHITECTURE

本文件面向维护者，描述 AHKeyMap 的核心架构与关键机制。

## 总览
- 语言：AutoHotkey v2
- 入口：`src/AHKeyMap.ahk`
- 结构：`src/` 下的主入口 + `core` / `shared` / `ui` 模块分层
- 配置：`configs/*.ini`，状态文件 `_state.ini`
- 自动化测试：`tests/*` + `scripts/test.ps1`

## 模块职责
- `src/AHKeyMap.ahk`：全局变量初始化、`APP_ROOT` 解析、模块 `#Include`、启动入口
- `src/core/Config.ahk`：纯 INI I/O（加载/保存、配置列表枚举、启用状态持久化）；`SaveConfig` 和 `SaveEnabledStates` 均采用原子写入：先写临时文件再替换，防止中途失败丢失数据
- `src/core/ConfigStore.ahk`：配置工作副本的唯一所有者；持有 `AllConfigs`、当前选中项、全部变更入口与 `OnChanged` 回调槽（惰性单例 `ConfigStore.Instance`）
- `src/core/Localization.ahk`：本地化语言包与 `L(key, args*)` 辅助函数
- `src/ui/GuiMain.ahk`：主窗口构建、托盘菜单初始化、模态窗口管理，以及渲染层：`RenderFromState` 统一入口 + 纯视图模型构造器（`BuildStatusSummary` / `BuildMappingRows` / `BuildStatusDetails` / `FormatProcessDisplay`）+ 薄控件写入（状态栏告警时显示独立“查看详情”入口，支持悬停提示与手型光标）
- `src/ui/GuiEvents.ahk`：GUI 事件处理（新建/复制/删除/编辑/作用域）；私有辅助函数 `RadioToProcessMode`、`ProcTextToStr`
- `src/ui/MappingEditor.ahk`：映射编辑弹窗与按键捕获入口
- `src/core/KeyCapture.ahk`：按键捕获机制（轮询 + 鼠标钩子）
- `src/core/HotkeyEngine.ahk`：热键注册/卸载、长按连续触发、修饰键逻辑；路径 A/B 直接注册，路径 C 委托给 `src/core/PathCEngine.ahk`；`ReloadAllHotkeys()` 以返回值 `{conflicts, regErrors}` 输出结果（不再写全局变量），冲突检测 `DetectHotkeyConflicts` 是纯函数
- `src/core/RButtonHook.ahk` 包含右键状态机、低级鼠标钩子、前台窗口事件监听和鼠标输入回放。
- `src/core/PathCEngine.ahk` 管理路径 C 的修饰键会话、事件路由、连发定时器和热键注册。生产入口为 `PathCEngine.Instance`，`Commit()` 返回注册失败的按键名数组。
- `src/shared/Schema.ahk`：记录 schema（纯静态命名空间 `Mapping` / `ConfigRecord`）；映射记录的构造/规范化（7 键白名单、整数化、默认值、最小 10ms 钳制）、路径分类规则（`Mapping.ClassifyPath`）、热键串推导（`Mapping.HotkeyStringFor`）与 INI 序列化字段表（`Mapping.ToIniPairs`）都唯一归属于此
- `src/shared/Utils.ahk`：按键显示转换、进程选择器、自启功能

## 全局变量管理
- 所有全局变量只在 `src/AHKeyMap.ahk` 中定义并初始化。
- 模块中仅用 `global VarName` 进行引用声明，不重复初始化（重复赋值会在 `#Include` 时覆盖主入口的值）。
- `src/AHKeyMap.ahk` 通过 `APP_ROOT` 区分源码模式与编译模式：源码模式下根目录为仓库根，编译模式下根目录为 `AHKeyMap.exe` 所在目录，因此两种模式都会在各自根目录下使用 `configs/`。

## 配置存储（ConfigStore）
- 选中配置只存在一份：`AllConfigs` 中的记录本身；不再有 `Current*` 全局变量镜像。
- `src/core/ConfigStore.ahk`（惰性单例 `ConfigStore.Instance`）持有 `AllConfigs`、当前选中名（`SelectedName`）与全部变更入口：
  - 读取：`Selected()` 返回选中记录（无选中时为 `""`），`SelectedMappings()` 返回其映射数组。
  - 变更（每个方法内部运行同一条 chokepoint）：`Select(name)`、`SetEnabled(flag)`、`SetScope(mode, procStr)`、`AddMapping(mapping)`、`ReplaceMapping(index, mapping)`、`DeleteMapping(index)`、`CreateConfig(name, mode, procStr)`、`CopyConfig(newName)`、`DeleteConfig()`（内含文件删除）。
- 统一 chokepoint：持久化（原子写配置文件 + `SaveEnabledStates`）→ `ReloadAllHotkeys()` → `OnChanged(reloadResult)`。包括启用开关在内的所有变更都走完全相同的序列，无特殊分支。
- `Select` 是纯渲染操作（不重载热键）：只持久化 `LastConfig` 并以 `""` 触发 `OnChanged`；`CreateConfig` / `CopyConfig` / `DeleteConfig` 以文件级序列收尾（`LoadAllConfigs` → 重载热键并通知 → `Select`）。
- GUI 事件处理器只做输入校验 + 一次 store 调用；映射编辑弹窗 OK 时重建全新记录交给 store，Cancel 不触碰任何状态。
- 测试通过 `ResetConfigStoreForTests()` 重置单例（TestBase 的 `ResetAppState` 会调用）。

## 渲染 Seam（OnChanged → RenderFromState）
- 依赖方向只允许 ui→core：`src/core/` 中没有任何对 GUI 控件或 ui 函数的引用；唯一的核心→界面数据流是 `ConfigStore.OnChanged` 回调槽（核心持有、界面注册）。
- `BuildMainGui()` 在启动时执行 `ConfigStore.Instance.SetOnChanged(RenderFromState)`；语言切换重建主窗口时会重新注册。无头测试不注册任何回调，store 完全可测。
- `RenderFromState(reloadResult)`（`src/ui/GuiMain.ahk`）是唯一渲染入口：
  - 仅在主窗口存在时运行（无头环境直接返回，不再依赖空字符串守卫）。
  - 收到 `ReloadAllHotkeys()` 的返回值 `{conflicts, regErrors}` 时存入 ui 侧全局 `LastReloadResult`；收到 `""`（纯渲染事件，如切换选中或切换语言）时沿用上次结果。
  - 依次刷新配置下拉（`RefreshConfigList`，只读 store 选中态来点亮下拉项；渲染永不回写 store，否则会形成 Select→Notify→Render 的无限递归）、作用域控件（`RefreshScopeControls`）、映射列表（`RefreshMappingLV`）与状态栏（`UpdateStatusText`）。删除配置后改选首个剩余配置、启动时 `LastConfig` 不在磁盘则回退首个配置，这两个决策都在 store 侧完成（`DeleteConfig` / `StartApp`）。
- 视图模型构造器是纯函数，单元测试直接覆盖（`tests/unit/view_models.test.ahk`）：
  - `BuildStatusSummary(allConfigs, reloadResult)` → `{text, hasWarning}`；`StatusHasWarning` 由状态栏渲染写入，仅供 ui 悬停处理读取。
  - `BuildMappingRows(mappings)` → ListView 行数据；`BuildStatusDetails(reloadResult)` → 详情弹窗文本（`OnStatusTextClick` 读取 `LastReloadResult`）。
  - `FormatProcessDisplay(processMode, processList, excludeProcessList)` → 作用域摘要文本。
- 引擎输出一律走返回值：`ReloadAllHotkeys()` 返回 `{conflicts, regErrors}`，`DetectHotkeyConflicts()` 返回冲突数组，`PathCEngine.Commit()` 返回注册失败按键名数组（由 `ReloadAllHotkeys` 拼接）；`HotkeyConflicts` / `HotkeyRegErrors` 全局变量已删除。

## 自动化测试架构

### 测试入口
- 顶层入口：`scripts/test.ps1`
- Runner 会按目录约定发现测试文件，并把每个 `*.test.ahk` 作为独立 AutoHotkey 进程执行，等待退出码后再汇总结果。
- 测试文件按约定分层放在：
  - `tests/unit/*.test.ahk`
  - `tests/integration/*.test.ahk`
  - `tests/gui/*.test.ahk`
  - `tests/manual/`（暂不纳入阻塞式 CI）

### 测试隔离机制
- `src/AHKeyMap.ahk` 支持两个测试专用覆盖变量：
  - `__AHKM_TEST_MODE`：为 `true` 时跳过自动 `StartApp()`
  - `__AHKM_CONFIG_DIR`：测试时把配置目录重定向到临时目录，避免污染真实 `configs/`
- `DispatchSendHook` 可在测试中拦截 `Send()` 路径，用来验证“准备发送什么按键”，而不真的把输入发到桌面系统。

### 测试基建
- `tests/support/TestBase.ahk` 提供断言、临时目录清理、GUI/热键状态重置、发送捕获等公共能力。
- Runner 通过环境变量 `AHKM_TEST_LOG_FILE` 把每个测试文件对应的日志路径传给 `TestBase.ahk`，由测试进程直接写入 `test-results/logs/`。
- 日志格式以“人可读排障”为主：包含 `SUITE`、`STARTED`、每条用例的 `START` / `PASS` / `FAIL`、失败明细，以及 `SUMMARY`；若测试进程输出了 `stdout` / `stderr`，Runner 会在日志末尾追加对应片段。
- `test-results/summary.json` 是机器可读汇总，GUI 失败时可同时在 `test-results/screenshots/` 找到桌面截图。
- `gui` 层目前属于“进程内 GUI 冒烟测试”，验证主界面流程与磁盘状态，不做真实物理键鼠回放。
- 真实桌面输入、浏览器手势、时序敏感场景仍保留为手工 E2E 检查。

## 配置文件约定
### 配置 INI（每个配置一个文件）
- `[Meta]`：`Name`、`ProcessMode`、`Process`、`ExcludeProcess`
- `[MappingN]`：从 1 开始递增
- `ProcessMode`：`global` / `include` / `exclude`
- 进程列表用 `|` 分隔

### 状态文件 `_state.ini`
- `[State]`：`LastConfig`、`UILanguage`
- `[EnabledConfigs]`：每个配置的启用标记（1/0）

## 热键引擎（三条路径）

`RegisterMapping` 根据 `ModifierKey` 与 `PassthroughMod` 分发到三个路径函数。

### 路径选择逻辑
- 规则唯一归属于 `Mapping.ClassifyPath`（`src/shared/Schema.ahk`）；注册分发、冲突检测与 Path C 引擎的入口守卫都从它推导：
- `ModifierKey` 为空 → `RegisterPathA`（普通热键）
- `ModifierKey` 非空且 `PassthroughMod=0` → `RegisterPathB`（拦截式组合）
- `ModifierKey` 非空且 `PassthroughMod=1` → `PathCEngine.Instance.AddMapping()`（路径 C 映射表）

### 路径 A — `RegisterPathA`（无修饰键）
- `Hotkey(sourceKey, callback)` 直接注册
- 支持长按连续触发（定时器）

### 路径 B — `RegisterPathB`（拦截式组合）
- 使用 `modKey & sourceKey` 组合热键
- 修饰键原始功能会被拦截
- 额外注册修饰键恢复热键（同 HotIf 条件下仅注册一次）
- 适合不需要保留修饰键原始行为的组合键场景

### 路径 C — 会话与路由

`PathCEngine.Instance.AddMapping()` 按 `modKey "|" sourceKey` 分组，按注册顺序保存候选映射和预先格式化的目标按键。`ReloadAllHotkeys()` 在注册末尾调用 `Commit()`，`Reset()` 负责卸载钩子、停止连发、禁用热键并清空会话。

- 普通修饰键使用 `~modKey` 和 `~modKey Up` 透传。非滚轮源键使用 `*sourceKey` 及其 `Up` 事件。`OnSourceDown()` 在活跃会话中匹配作用域，未命中时回送源键。
- AHK 滚轮热键通过 `ShouldRouteWheel()` 判断是否存在匹配的活跃会话。每个滚轮源键复用同一个谓词，未命中时保留原生滚动和 Ctrl+滚轮缩放。
- 当 `RButton` 是修饰键时，`Commit()` 在注册其他热键后启用 `RButtonWin32Hook`。仅供右键使用的滚轮、左键、中键和两个侧键由该钩子处理。键盘源键仍走 AHK 路由，命中后调用 `NotifyExternalCombo()`。

每个修饰键对应一个 `PathCSession`。按下时从 `Idle` 进入 `HeldNoCombo`，触发映射后进入 `GestureActive` 并设置 `isGesture`。这里的“手势”指组合键命中，浏览器自行识别的拖动由下方状态机处理。`activeSources` 按源键记录参与连发的映射 ID，`repeatMappings` 记录本次会话的连发集合。`StopSourceRepeats()` 处理源键松开，`EndSession()` 在修饰键松开时停止该会话的全部连发。滚轮没有独立的松开事件。

#### 右键点击、拖动与组合键（2.10.1）

`RButtonStateMachine` 决定每个物理事件是否放行。`RButtonWin32Hook.MouseProc()` 负责解析 `WH_MOUSE_LL` 事件并投递 `WM_APP_WAKE`，由 `DrainActions()` 在钩子返回后发送目标键或回放鼠标输入。

| 状态 | 进入条件与处理 |
| --- | --- |
| `Idle` | 普通移动和滚动直接放行。右键按下时要求有匹配配置、前台窗口与指针下的根窗口一致、其他修饰键和鼠标键均松开。录制期间和本程序窗口内放行。 |
| `Waiting` | 暂扣右键按下并记录起点。阈值内松开时复核目标窗口，以一批 `SendInput` 补发右键按下和松开。 |
| `Switching` | 匹配的滚动、鼠标键或键盘组合先发生。消耗右键松开，直接执行映射，无需发送 Esc。高精度滚轮按 120 单位一格累积，反向或切换轴时清空余量。 |
| `Restoring` | 指针先越过按窗口 DPI 计算的系统拖动阈值，或先遇到未映射的滚动或其他鼠标键。按原顺序补发右键按下和后续事件。成功后交还原生拖动，回放期间到达的松开也要配对。 |
| `Canceled` | 暂扣期间失焦或回放失败时丢弃待执行动作，消耗对应的物理松开。已交还应用的拖动由系统接收松开。 |

`WinEventProc()` 在前台切换时使缓存失效并结束右键会话。`EvaluateRButtonScope()` 在刷新时对每个共享的进程判断函数求值一次，为每个鼠标源键保留首条命中映射。发送前复核前台窗口。`pressId` 区分连续按压，已经松开的滚轮动作仍可完成应发次数，连发只归属于当前按压。`epoch` 在重置时递增，使旧批次失效。

回放使用 `EXTRA_INFO_MARK` 标记自身输入。`ReplayDrag()` 检查实际插入数，部分成功时仅释放已经发出且仍处于按下状态的按键。测试用 `sendMouseHook` 观察回放批次或模拟失败。

## 进程作用域（HotIf）
- `include`：前台进程匹配列表时生效
- `exclude`：前台进程不在排除列表时生效
- `global`：不设置 HotIf
- 优先级：`include > exclude > global`

AutoHotkey 会保留传给 `HotIf` 的回调。路径 A/B 通过 `ScopedHotkeyCondition.Acquire()` 按热键和注册顺序复用条件对象。卸载时清空对象中的进程判断函数，重载时绑定当前配置。`UnregisterAllHotkeys()` 在映射 ID 被复用前停止延迟启动和周期连发两类定时器。

## 按键捕获机制
- 轮询 `GetKeyState` 捕获键盘按键
- `OnMessage` 捕获鼠标按键/滚轮
- “松开时确认”机制：全部松开后确认组合键
- 捕获开始时延迟 200ms，避免误捕点击事件
- 捕获窗口失焦时自动取消，防止后台误捕

## 配置名限制
- 不允许包含 `\ / : * ? " < > | = [ ]`（用于文件名和 INI 键名，特殊字符会导致文件创建失败或数据损坏）。

## 已知限制（维护者需知）
- 右键拖动从越过阈值时的指针位置开始。依赖原始按下位置、按下时长或拒绝合成输入的应用可能丢失短手势。可通过进程作用域排除这些应用。
- 组合热键冲突时按注册顺序匹配（优先级同上）。
- 排除模式是配置级别，无法细化到单条映射。

## 编译
- `build.bat` 是给本地 Windows 用户的交互式入口：无参数运行时会先显示 `Safe build` / `Full build` / `Quick build` 三种模式，再调用底层脚本。
- `Safe build` = `unit,integration -> build`；`Full build` = `all -> build`；`Quick build` = 直接 build。
- 根目录 `build.bat` 不承担高级参数透传，保持“人用入口”语义；需要高级构建参数时，直接调用 `scripts/build.ps1`。
- 默认通过 `scripts/ensure-toolchain.ps1` 读取 `scripts/toolchain.json`，下载并校验工具链压缩包后缓存到 `.ahk-toolchain/`。显式指定编译器和解释器时使用传入的路径。
- `scripts/build.ps1` 会重新创建输出目录。默认输出为 `dist/AHKeyMap.exe`、含中英文 README 和许可证的 Windows x64 ZIP，以及 `SHA256SUMS.txt`。
- 编译命令等效于：
  `Ahk2Exe.exe /in "src\AHKeyMap.ahk" /out "dist\AHKeyMap.exe" /icon "assets\icon.ico" /base "...\AutoHotkey64.exe"`

## 多语言支持 / Localization

- UI 语言通过 `L(key, args*)` 辅助函数集中管理，实现在 `src/core/Localization.ahk`：
  - 使用 `CurrentLangCode` 选择语言包，目前支持 `en-US` 和 `zh-CN`。
  - 文本键为扁平命名空间，例如：`GuiMain.ConfigLabel`、`GuiEvents.Error.ConfigExists`。
  - `L("Key", arg1, arg2)` 会调用 `Format` 进行占位符替换（`{1}`、`{2}`）。
- 语言包在内存中用 `Map()` 静态定义，如 `BuildEnPack()` / `BuildZhPack()`，后续如需外置 INI/JSON 只需改 `GetLangPack` 实现。
- UI 语言首选项存储在 `_state.ini`：
  - `[State]` 节下新增 `UILanguage` 键，值为 `en-US` 或 `zh-CN`。
  - 启动时优先读取 `_state.ini` 中的 `UILanguage`；若缺失，则默认使用英文 (`en-US`) 作为 UI 语言，不再根据操作系统语言自动切换。
- 托盘菜单提供语言切换入口：
  - `Language` 子菜单下有 `English` / `简体中文`，点击后更新 `CurrentLangCode` 并调用 `SaveEnabledStates()` 持久化。
  - 切换语言时不会重启整个脚本，而是会“软重启”主窗口：关闭当前主窗口和相关子窗口，再用新的 `CurrentLangCode` 重建主窗口和托盘菜单（重建即重新注册 `RenderFromState`），随后清空并重新 `Select` 之前的配置——通过 OnChanged 通知渲染层，用新语言从状态重建整个窗口，保持配置与热键状态不变。
- 代码与文档语言约定：
  - 源代码中的标识符与注释统一使用英文，便于英语使用者维护；
  - 用户界面文案通过本地化层维护中英双语；
  - 开发者与 AI 之间的讨论可以使用中文，但最终落地到仓库的注释与技术文档应以英文为主。

