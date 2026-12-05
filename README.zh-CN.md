<p align="center"><img src="docs/assets/readme-icon.png" width="128" alt="3ds2apple 图标"></p>

<h1 align="center">3ds2apple</h1>

<p align="center">
  <a href="README.md">EN</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a>
</p>

<p align="center">
  <a href="#下载"><b>下载</b></a> ·
  <a href="https://hfykratos.github.io/3ds2apple/">官网</a> ·
  <a href="https://hfykratos.github.io/3ds2apple/press/">媒体资料包</a> ·
  <a href="https://github.com/HFYKratos/3ds2apple/releases">版本发布</a> ·
  <a href="https://github.com/HFYKratos/3ds2apple/discussions">讨论</a> ·
  <a href="CONTRIBUTING.md">参与贡献</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="许可证：Apache-2.0"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/tag/v0.6.0"><img src="https://img.shields.io/badge/release-v0.6.0-brightgreen" alt="最新版本：v0.6.0"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/latest"><img src="https://img.shields.io/badge/platforms-iOS%2016%2B%20%C2%B7%20Windows%2010%2F11%20%C2%B7%20macOS%2013%2B%20%C2%B7%20Linux%20x86__64-blue" alt="Platforms: iOS 16+, Windows 10/11, macOS 13+, Linux x86_64"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases"><img src="https://img.shields.io/github/downloads/HFYKratos/3ds2apple/total?label=downloads" alt="GitHub 下载量"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/HFYKratos/3ds2apple/ci.yml?branch=main&label=CI" alt="CI 状态"></a>
</p>

**让你自有的 Nintendo 3DS 游戏以原生方式运行在 iPhone 与 iPad 上——AOT 编译的 ARM64、经 MoltenVK 走 Metal，没有 CPU JIT，也没有解释器兜底。**

## 下载

<p align="center">
  <a href="https://github.com/HFYKratos/3ds2apple/releases/download/v0.6.0/3ds2apple-0.6.0-windows-x64.zip"><img src="https://img.shields.io/badge/Download-Windows%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows 启动器"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/download/v0.6.0/3ds2apple-0.6.0-macos-universal.zip"><img src="https://img.shields.io/badge/Download-macOS%20universal-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 macOS 启动器"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases/download/v0.6.0/3ds2apple-0.6.0-linux-x86_64.tar.gz"><img src="https://img.shields.io/badge/Download-Linux%20x64-FCC624?style=for-the-badge&logo=linux&logoColor=black" alt="下载 Linux 启动器"></a>
  <a href="https://github.com/HFYKratos/3ds2apple/releases"><img src="https://img.shields.io/badge/All%20releases-GitHub-lightgrey?style=for-the-badge&logo=github&logoColor=white" alt="在 GitHub 查看全部版本"></a>
</p>

<p align="center"><sub><b>最新稳定版：v0.6.0</b> · Windows 10/11 启动器（已验证路径）· macOS 13+ 启动器（开发者预览，见 <a href="https://github.com/HFYKratos/3ds2apple/issues/1">#1</a>）· Linux x86_64 启动器（已验证路径；内置本地 AOT：3dsrecomp + LLVM/LLD 23.1.7） · iOS App 由启动器用你自己的 Apple ID 合成、签名并安装，因此没有单独的 iOS 下载。</sub></p>

<p align="center">
  <img src="docs/assets/hero.png" width="880" alt="3ds2apple hero image: the app on iPhone and the Windows, macOS and Linux launchers, on a dark grid background.">
</p>

> [!NOTE]
> 3ds2apple 是免费开源软件（Apache-2.0）。启动器与 iOS App 不附带任何游戏、密钥或 BIOS：请用你合法拥有并自行导出的已解密 ROM 构建自己的游戏库。

## 30 秒说明

3ds2apple 是面向自有 Nintendo 3DS 游戏的原生移植流水线，而不是模拟器 App。把你自行导出的已解密 ROM 导入 Windows、macOS 或 Linux 启动器：3dsrecomp 把 3DS 代码翻译成 C，本机的 LLVM、Apple clang 或 Linux 启动器内置的 3dsrecomp + LLVM/LLD 23.1.7 工具链为每款游戏编译出一个 ARM64 `GamePack`，启动器再合成不含 ROM 的基础壳 IPA、用你自己的 Apple ID 签名安装，最后只把游戏数据（`GameRom.cci` + `GameInfo.json`）推送到 App 的 Documents 目录。手机端由 Zakuro HLE 运行时直接执行这些原生代码，PICA200 GPU 调用经 MoltenVK 转成 Metal。一个 App 装下整个游戏库：设置菜单覆盖模拟主机的资料、图形、摄像头与手柄映射，暂停菜单里就能处理屏幕布局、虚拟按键、即时存档与诊断。同一份构建还可以导出为便携 .32a 包，或导出为可选择性携带你自己已解密 update/DLC 数据的未签名单游戏 IPA。不包含任何游戏、密钥或 BIOS——请自备游戏。

## 演示

<p align="center">
  <img src="docs/assets/demo.gif" width="720" alt="合成动画预览：iPhone 游戏画面与虚拟按键、三平台启动器、分组设置页，以及 Metal 渲染路径。">
</p>

<p align="center"><sub>合成预览与当前截图，不含游戏数据：iPhone 游戏画面与虚拟按键、Windows/macOS/Linux 启动器、分组设置与 Metal 渲染路径。</sub></p>


## 功能一览

<table>
  <tr>
    <td align="center" width="25%">⚡<br><b>原生 AOT，不是模拟</b><br><sub>每款游戏在运行前都被重新编译成 ARM64；正式路径上既没有 CPU JIT，也没有解释器兜底。</sub></td>
    <td align="center" width="25%">📚<br><b>一个 App，整个游戏库</b><br><sub>勾选的每款游戏都是同一個已签名 App 里的 GamePack；推送的游戏数据在更新后仍然保留，数 GB 的 ROM 通过分窗口缓存按需读取，不再整块映射。</sub></td>
    <td align="center" width="25%">🎮<br><b>完整 New 3DS 按键</b><br><sub>十字键、A/B/X/Y、L/R、ZL/ZR、Start/Select、真模拟量 Circle Pad 与 C 杆；默认布局取竖屏 ModernFS / 横屏 ModernHybrid 两套 Delta 参考皮肤，设置按钮始终显示在皮肤 HOME 槽；可导入用户自备的 .deltaskin / .manicskin 包来驱动虚拟按键并完整渲染皮肤美术与屏幕布局；可编辑的快进、快速保存、快速加载与交换上下屏按钮；支持 MFi、Xbox、DualSense 手柄。</sub></td>
    <td align="center" width="25%">🧭<br><b>横屏 6 种 + 竖屏 3 种布局，全部走 GPU</b><br><sub>横屏 6 种、竖屏 3 种预设，加上任意自定义矩形——全部由 GPU presenter 绘制、每帧零回读；含旋转与上下屏交换，外加六个实验性渲染器优化开关。</sub></td>
  </tr>
  <tr>
    <td align="center" width="25%">✏️<br><b>游戏内编辑按键布局</b><br><sub>暂停后在画面上拖动按键，点中央「完成」保存；支持逐键显隐、10%–200% 大小与透明度。</sub></td>
    <td align="center" width="25%">💾<br><b>存档与即时存档</b><br><sub>电池存档保存在 App 容器内，每款游戏三个即时存档槽，存档管理器可导出与导入存档，以及按代码逐条开关的自备 Citra/Azahar 金手指文件。</sub></td>
    <td align="center" width="25%">⏩<br><b>快进、性能覆盖与 HUD</b><br><sub>2x 快进切换按钮、可编辑的快速保存与快速加载、可选的性能参数覆盖（位于画面顶端，显示帧率、帧生成时间、速度、应用内存与可用内存，六种位置、可开关的行与可选背景）、系统 Metal HUD（默认关闭），以及一键导出诊断。</sub></td>
    <td align="center" width="25%">🖥️<br><b>Windows、macOS 与 Linux 启动器</b><br><sub>在同一个窗口里导入 → 构建 → 签名 → 安装 → 推送。Windows 与 Linux 启动器均为已验证路径：Windows 支持保留游戏数据的增量部署；Linux 启动器共用同一套界面，用内置 3dsrecomp + LLVM/LLD 23.1.7 在本地编译 GamePack，并用内置 plumesign-linux 签名安装（也可导入 .32a 包复用构建缓存）。每款已构建游戏的单个「导出」对话框可选择写入已完成构建包（.32a）或可自签安装包（未签名、自包含的单游戏 IPA）；「导入」还接受解密 CIA、解密游戏更新 CIA、解密 DLC CIA 与按游戏的 PNG 纹理包，并可导回 .32a 构建包；两种格式都可选择携带该游戏已解密的 update/DLC 数据——.32a 以 schema v2 载荷保存，单游戏 IPA 则嵌入已签名的 App 内；高级 AOT 构建选项位于设置页。</sub></td>
  </tr>
  <tr>
    <td align="center" width="25%">🛡️<br><b>安全的启动器更新</b><br><sub>三个启动器都可从 Stable 或 Prerelease 通道检查 GitHub Releases、比较版本并按需跳过某个版本；确认更新后会下载对应平台的包，先校验声明的大小与 SHA-256，再交给独立的助手在重启时应用——从不覆盖正在运行的二进制，并保留上一版本用于回滚。离线、被限流或校验失败都会给出明确提示，不会阻塞启动器。</sub></td>
    <td align="center" width="25%">🧩<br><b>游戏更新依然只走 AOT</b><br><sub>解密的游戏更新会按基础游戏重新构建 AOT 代码；AOT 构建缺失或失败时启动器拒绝启用该更新，构建失败会恢复上一份 GamePack，并在游戏卡片上显示 AOT 状态，手机端永远不会退回解释器。尚未构建的游戏卡片会提示：部署时会自动构建，提前构建后即可导出 GamePack 与 IPA。更新也可以随 .32a 或单游戏 IPA 一起携带，但只有当随包的 GamePack 由该更新构建时才允许。</sub></td>
    <td align="center" width="25%">🔍<br><b>纹理包覆盖率</b><br><sub>每个导入的纹理包都会生成覆盖率报告：不同图片数、重复文件、将被忽略的 DDS/KTX 等格式、映射与翻转问题、未命中原因与命中率警告，可从卡片右键菜单展开每款游戏的详情。运行时的 schema-1 覆盖率报告也能被解析并合并进同一份详情，且覆盖率报告从不会阻止导入。</sub></td>
    <td align="center" width="25%">📀<br><b>数据型 DLC</b><br><sub>为你自有的游戏导入解密的 DLC CIA，关联到基础游戏并随游戏数据推送，或装进 .32a 构建包 / 嵌入单游戏 IPA 随构建一起走；App 的游戏数据页会列出基础游戏、更新与 DLC 及运行时挂载状态，并把嵌入的数据显示为独立的「App 内数据」分组。DLC 只作为数据加载——从不执行，也从不经过解释器。</sub></td>
  </tr>
  <tr>
    <td align="center" width="25%">🎛️<br><b>主机资料与摄像头</b><br><sub>系统页设置游戏看到的区域（自动取产品代码，或 JPN/USA/EUR/AUS/CHN/KOR/TWN）、可搜索的国家/地区列表、12 种语言、主机报告的生日，以及设备时钟或模拟时钟。三路摄像头可各自显示自己的图片、本设备摄像头的实时画面或空白画面；系统页还提供 New 3DS 模式，日志也可设为每条消息都刷新。</sub></td>
    <td align="center" width="25%">🖼️<br><b>图形由你掌控</b><br><sub>内部分辨率从自动（屏幕大小）、原生 400×240 到 8x（5x–8x 非常耗性能），纹理采样可由游戏控制、最近邻或线性过滤，可禁用右眼渲染，自定义纹理开关页提供按游戏的启用/停用与空态提示，并显示磁盘着色器缓存。</sub></td>
    <td align="center" width="25%">🧭<br><b>布局与游戏内菜单</b><br><sub>横屏「大屏幕」布局可把小屏幕放到 8 个位置，纵向屏幕布局在游戏内菜单里一键直达，顺时针旋转改成开关；设置 → 布局 首行为屏幕方向，游戏内横向屏幕布局页与设置页是同款六选一 radio。画面比例设置已移除，整数缩放保留。</sub></td>
    <td align="center" width="25%">🎮<br><b>每个输入都可映射</b><br><sub>自动映射会应用标准手柄布局，也可以逐项绑定每个按键、方向摇杆、C 摇杆与十字方向键方向；可录制交换上下屏、关闭游戏、暂停/继续、快速保存/加载与 Turbo 热键，并选择组合键触发的按键。</sub></td>
  </tr>
</table>

## 屏幕布局：横屏 6 种、竖屏 3 种

**设置 → 布局** 依序为：**屏幕方向**（自动 / 纵向 / 横向）、**横向屏幕布局**、**顺时针旋转屏幕**（与游戏内同一开关）、**纵向屏幕布局**、**小屏幕位置**、**横向自定义布局**与**纵向自定义布局**；皮肤管理是独立的顶层设置分类，不再是布局页的一行。游戏内菜单的**横向屏幕布局**页是同样的六选一 radio（无分辨率行），**纵向屏幕布局**为独立页；**交换上下屏**已从布局页移出，但仍保留在游戏内菜单、热键与按游戏覆盖中。

- **横向屏幕布局（6 种）**：大屏幕 · 单个屏幕 · 并排屏幕 · 混合式屏幕 · 原始 · 自定义布局。
- **纵向屏幕布局（3 种）**：默认 · 原始 · 自定义布局。

**混合式屏幕**是一个大的上屏加右侧上下两个小屏；竖屏**默认**把上屏满宽放在下屏上方。

横屏的画面整体贴顶：**大屏幕**、**并排屏幕**与**混合式屏幕**三种布局紧贴屏幕顶部（上方黑边消失），水平居中、画面比例与整数缩放不变。

**大屏幕**布局还支持**小屏幕位置**：右上、右中、右下（出厂默认）、左上、左中、左下、上方或下方。大屏幕尺寸不变，小屏幕移到该位置，因此默认效果与旧排列一致，其余七个位置把角落让给画面。该位置只用于横屏「大屏幕」布局。

所有预设排列都由 GPU presenter 绘制——走 Metal 路径，每帧零屏幕回读。**自定义布局**把两块屏幕放在任意矩形：可以在数值页按百分比编辑 X/Y/宽/高（下方实时预览），也可以拖动屏幕；自定义布局同样由 GPU presenter 绘制（任意矩形、旋转与上下屏交换），不再退回较慢的回读路径。自定义布局仍从下一次加载游戏起生效。

**屏幕方向** 设置自动、纵向或横向，**顺时针旋转屏幕** 在画面内旋转画面；两者立即生效并与游戏内菜单同源。**内部分辨率** 位于设置 → 图形，为自动（屏幕大小）、原生（400×240）或 2x–8x；在游戏内菜单修改后暂停时生效，无需重启游戏。**整数缩放** 仍是设置 → 图形里的选项（用于预设布局）；旧的 **画面比例**（适应 / 4:3 / 拉伸）设置已移除，渲染器仍自动选择。

## 渲染器优化（实验性）

**设置 → 图形 → 渲染器优化** 里有六个实验性开关，用来改变硬件（Vulkan/MoltenVK）渲染器的绘制方式。六个开关默认全部**关闭**，并且只在渲染器为一次游戏加载创建设备时读取一次，因此改动需要强制退出并重新启动 App 后才生效。

- **等价绘制跳过**——跳过不可能改变任一屏幕缓冲区的等价绘制。
- **重复截取跳过**——跳过没有新绘制内容的重复屏幕截取。
- **渲染通道合并**——把没有深度缓冲的绘制并入已有深度缓冲的渲染通道。
- **快速图像清除**——用图像清除命令清除整屏图像。
- **不透明绘制排序**——在同一批次内按从前到后的顺序绘制不透明内容。
- **收窄渲染屏障**——切换渲染目标后把屏障收窄到附件阶段。

这些开关只影响 GPU 路径：走软件 PICA200 渲染器时它们不会被读取，也不会有任何变化。如果某款游戏出现画面差异，逐项关闭开关即可定位；**重置**会把六个开关全部恢复为关闭。诊断报告会记录本次会话实际开启的开关。

与这六个开关分开，**GPU 顶点着色**（设置 → 图形）默认开启：顶点阶段由 GPU 执行，是重场景的最快路径，画面保持一致。该选项在游戏加载时读取一次，改动后需重启 App；若某款游戏出现画面差异可以关闭。

## 虚拟按键与暂停菜单

虚拟按键是完整的 New 3DS 键位：十字键、A/B/X/Y、L/R、ZL/ZR、Start/Select、真模拟量的 Circle Pad 和 New 3DS C 杆。Circle Pad 输出真正的模拟量（每轴 -1…1，带小死区，手指静止时精确为 0），不是第二套十字键；C 杆同理。默认位置与尺寸取两套 Delta 参考皮肤（只读几何数字，不含美术资源）：竖屏用 **ModernFS**，横屏用 **ModernHybrid**。皮肤的 HOME 槽位是一个 **设置** 按钮，打开游戏内菜单（完整设置页在菜单的「全局设置」一行）；皮肤的音量键不实现。竖屏的主机按键落在画面下方的黑区（先肩键一行，再主按键组；D-pad 画成单个十字键——四个方向按压区，按住可滑动换向——不再是四个独立按键），快速保存 / 快速加载在刘海正下方的左右上角（左 LOAD、右 SAVE）；横屏控制键几何与之前相同，快速保存 / 快速加载在左侧刘海旁——SAVE 在上半、LOAD 在下半，关于画面中心对称，避开横屏的 Dynamic Island 区域。两套皮肤都没画的五个控件——ZL、ZR、C 杆、快进与交换上下屏——两个方向都默认隐藏；在 **隐藏的按键** 里启用后，它们出现在游戏画面顶部的一行起始位置（从左到右 ZL、快进、C 杆、交换上下屏、ZR），在编辑布局模式里可以拖到任意位置。游戏运行时隐藏系统状态栏（时间、电量、信号）。游戏内菜单沿用与设置页相同的 iOS 分组语言：竖屏单次上滑、横屏居中卡片、原生 push/pop 子页，标题显示当前游戏名；菜单的**横向屏幕布局**页是同样的六选一 radio（无分辨率行），**纵向屏幕布局**打开纵向页，**顺时针旋转屏幕**是与设置页同源的开关。**虚拟按键选项**页在内容较长时可滚动。**Amiibo** 行打开 amiibo 页。

物理手柄的左摇杆默认映射 Circle Pad、右摇杆默认映射 C 杆；**游戏手柄**页可开启 **自动映射**，或逐项绑定每个按键、方向摇杆与 C 摇杆方向、十字方向键方向以及 L/R/ZL/ZR——**绑定**面板显示「按下或移动以进行输入。」，**清除**解除绑定。热键可绑定热键启用键、交换上下屏、关闭游戏、暂停/继续、快速保存、快速加载、Turbo（切换）、Turbo（按住）与组合键，组合键触发的按键可另行选择。多根手指仍可同时按按键、拖摇杆。

游戏内菜单的 **虚拟按键选项** 页负责自定义：

- **显示虚拟按键**、**覆盖层透明度**（0.15–1.0）、**触感反馈**、**死区**与**控件外观**（Standard 或 High contrast）。关闭虚拟按键后，除 **设置** 按钮外的所有虚拟控件都会隐藏；设置按钮留在 HOME 槽原位，仍可打开游戏内菜单。
- **屏幕按键**——始终显示的设置按钮（打开游戏内菜单）、快进切换按钮（2x 开/关），以及快速保存、快速加载与交换上下屏按钮；其余按钮和主机按键一样可以移动、调整大小、显示或隐藏，设置按钮只能移动和调整大小、不能隐藏。
- **编辑布局**——在暂停画面上直接拖动按键；中央 **完成** 保存当前方向并继续游戏。
- **隐藏的按键**——按当前方向分别设置显隐：ZL、ZR、C 杆、快进与交换上下屏两个方向都默认隐藏；默认皮肤画出的其余控件（包括竖屏十字键）默认可见。设置按钮不在列表里——它永远不能隐藏（仍可在「调整大小」里改尺寸），旧存档里把它隐藏的设置会被自动清除。未改动过的 0.2.0、0.2.1-beta1 或 0.2.1-beta2 默认显隐集会被一次性迁移到新默认，用户自定义的显隐保留。
- **调整大小**——每个按钮或组 10%–200%，默认 100%（全局）。
- **调整透明度** 与 **重置**。

显隐按横竖方向分别设置（「隐藏的按键」编辑当前方向）；大小与透明度是全局设置，横竖屏位置各自独立。C 杆需要游戏本身读取 New 3DS 摇杆，且壳必须用当前运行库构建（用 `scripts/build-zakuro-ios.sh` 从源码构建的壳已包含）。

## 皮肤管理

**设置 → 皮肤管理**（顶层分类，与摄像头、手柄并列）用于导入你自备的皮肤：点 **导入皮肤…**，从「文件」App 选择 `.deltaskin` 或 `.manicskin` 包。也可以在「文件」、AirDrop 或其他 App 里选择「用 3ds2apple 打开」把包交给 App：它会进入导入队列，打开皮肤管理页时自动开始导入。

页面分两个区。**屏幕方向** 含 **竖屏** 与 **横屏** 两行；**管理** 区集中 **导入皮肤…** 与 **删除已安装皮肤**。竖屏/横屏选择页是纯视觉画廊：**内置**（App 自身双屏布局的绘制预览）与每个已安装包各一张大预览卡，不显示名称、标识、来源/设备/方向徽标或说明文字；点卡片即应用到该方向，当前选择有强调色边框与勾选；没有对应方向布局的包会变暗且不可选。**删除已安装皮肤** 列出所有包并在确认后删除，同时清除指向它的竖屏/横屏选择。

桌面启动器也可以把包推送到 **Documents/Skin Imports/**：App 启动时创建该目录，导入其中所有 `.manicskin`/`.deltaskin`（启动时与每次打开皮肤管理页时），成功后删除源文件；失败的文件留在目录中并记录错误日志。打开 `3ds2apple://settings/skin`（例如启动器推送后）会直接跳到本页。

- **按键布局**——选中皮肤后，该方向的虚拟按键位置与尺寸改用皮肤几何，输入由皮肤自带的命中区负责。皮肤只声明、不提供美术的控件不再回退 App 矢量按钮（由皮肤背景美术决定外观）；App 矢量按钮只作为皮肤完全未声明控件的可选回退（默认关闭）。若你从未改动过显隐设置，首次启用皮肤时会隐藏被皮肤覆盖的 App 控件。
- **皮肤美术**——选中的皮肤始终渲染完整外观：皮肤背景绘制在画面周围（普通皮肤按 outputFrame 为两块屏幕挖洞，半透明覆盖皮肤保留自身透明度），游戏画面精确拉伸到该 outputFrame（宽高比不符只报告警告、不修正）；皮肤内的 PDF/PNG 控件美术按普通/按下状态绘制，摇杆 knob 按可见内容移动；ManicEMU 的切换字段（spring、selfRetracting、sound）、十字键方向名与皮肤按键音效都会自动生效。皮肤外观接管游戏画面：选中皮肤会关闭 App 的 **显示虚拟按键** 开关，皮肤未声明的控件没有 App 按钮；皮肤接管外观期间屏幕旋转、上下屏交换与自定义屏幕布局不可用（你的布局设置会保留，未选皮肤时再生效），画面比例与整数缩放被忽略。若要移动或调整默认控件，请先重新打开 **显示虚拟按键**：App 会以居中的默认按键簇显示，再次关闭即恢复自动隐藏。触摸命中使用下屏的 outputFrame。
- **自备文件、只留在本机**——App 不内置、不下载也不分发任何皮肤。导入的包保存在 App 自己的数据容器内（不参与 iCloud 备份），导入时会完整校验（ZIP 安全性、`info.json` schema、单包 64 MiB / 解压后 128 MiB / 256 个条目的上限，最多安装 50 个皮肤）。列表会标明皮肤覆盖 iPhone / iPad 中的哪些设备；没有对应方向布局的皮肤无法在该方向启用；覆盖在下屏上的皮肤条目不会抢走触屏；不支持或未知的皮肤输入会被忽略并写进导入说明。请确保你拥有所导入皮肤的使用权。

- **皮肤动画、调试框与窗口化**——ManicSkin 的切换控件会播放 spring 动画（selfRetracting 控件只在按住时保持开启），皮肤根目录的 `sound.caf` 在按下时播放；`info.json` 的 `debug=true` 仍可叠加显示命中框；虚拟按键选项页不再有皮肤行或调试开关。iPad 分屏、Slide Over 与 Stage Manager 会优先使用皮肤里的 splitView 表示；皮肤渲染与 App 屏幕预设共用按窗口计算的统一舞台，全屏和分屏窗口内都贴边；皮肤声明的屏幕滤镜在 readback 路径生效（GPU presenter 会记录为不支持）。
## 纹理包

右键点击游戏卡片（macOS 上是同一个上下文菜单）即可管理纹理包、游戏更新与 DLC；卡片本身只保留 **构建**、**导出** 与 **移除**。**导入纹理…** 是唯一入口：先选择文件夹或 `.zip`，再交给系统选择器。写入任何内容之前，启动器都会校验来源——文件类型与导入限制、至少一张带有效签名的颜色 PNG、安全的 ZIP 路径以及可解析的 `pack.json`——因此不合规的包会给出明确错误并保留原纹理包。校验通过的包按游戏保存并随游戏数据推送；同一个菜单还提供 **移除纹理包**、**重推纹理** 与 **覆盖率详情**。App 默认加载纹理包，只支持颜色 PNG（DDS/KTX 与 normal map 会被忽略）；HD 放大图会下采样到原纹理尺寸以控制内存，且只有哈希真正匹配的纹理会被替换。纹理包是自己的本地数据：不内置、不下载、不会进入签名 IPA，请只使用你有权使用的纹理包。

游戏卡片会把已加载的纹理包显示为一条正面状态行——名称、PNG 数量与大小——**覆盖率** 报告位于卡片右键菜单：包内有多少张不同图片、重复文件、会被忽略的 DDS/KTX 等格式、超长文件名与 `pack.json` 映射/翻转问题，以及每款游戏的命中率行（`覆盖率：需要关注 · 2 张图片…` 或 `… 85.5% 命中`）。**覆盖率详情** 可展开健康状态、图片/重复/翻转计数、运行时的匹配与查找数、未命中原因、包问题与问题代码。运行时的 schema-1 覆盖率报告也能被解析并合并进这些数字。覆盖率仅供诊断：不会拒绝导入，也不会改变哪些纹理会替换；现有回退策略、HD A4/字体策略与 GameInfo 纹理包字段都保持不变。

## 游戏内编辑布局

暂停任意游戏后打开 **虚拟按键选项 → 编辑布局**：每个控件都有自己的命中区，你拖动的就是抓住的那一个；中央 **完成** 保存当前方向并继续游戏。同一张卡里还有逐键显隐、10%–200% 大小与透明度，以及 **重置**。竖屏与横屏的位置分开保存。

屏幕布局在 **设置 → 布局 → 屏幕布局** 里单独编辑：按百分比填 X/Y/宽/高并提供实时预览，或使用全屏拖拽编辑器（拖动移动、双指缩放；预览跟手、松手才提交，布局不再抖动）。编辑横向自定义布局时会强制横屏。预设立即生效；自定义屏幕布局从下一次加载游戏起生效。

## 设置、手柄与更新

App 的 **Settings** 页采用 iOS 26/27 inset-grouped 分组语言——General、System、Camera、Gamepad、皮肤管理、Graphics、Layout、Sound、Debug、Other——每项带两行说明；游戏内菜单沿用同一语言，并支持原生 push/pop 子页。打开游戏内菜单不再在画面上绘制黑色 dim 遮罩块，只保留透明的点击外部层。System 与多数 Graphics/Layout 项在游戏加载时读取，页面会标明「**重新加载游戏后生效**」；摄像头图片从下次加载起生效，实时摄像头则即时更新。

- **运行速度**——Default 与 Turbo 速度各为 1×–4×；关闭 Run speed limit 或 Turbo limit 即可去掉上限、实现真正无限制速度（过热、电量与静音警告仍会保留）。快进是独立的 1× / 2× / 4× 控件。
- **更新通道**——按 Stable 或 Beta 通道检查 GitHub 更新，可手动或后台检查（每 24 小时最多一次），有新版本时发送本地通知。每次检查都会把通道、当前与最新版本以及结果记入 App 日志。
- **系统**——模拟主机自身的资料：**区域**（按游戏 SMDH 产品代码自动，或 JPN / USA / EUR / AUS / CHN / KOR / TWN）、**国家/地区**（可搜索的 3DS 国家列表；该行显示当前选择，未选时为**自动**）、12 种**语言**、主机报告的**生日**（月与日），以及**系统时钟类型**——设备时钟，或带固定日期时间的模拟时钟——和 **New 3DS 模式** 开关；这些在重新加载游戏后生效。**字体** 分组只有 **导入字体文件** 与（已安装后的）**卸载字体文件**：App 不随包提供字体文件；未导入 3DS `shared_font.bin` 时使用运行时自带的字符集，导入后覆盖它，卸载后回退。不提供字体选择项，项目不分发、不打包任何控制台字体文件。
- **摄像头**——三路摄像头（内置、外置左、外置右）默认均为**空白**；每路还可选择从相册选择的**图片**或本设备的**摄像头**实时画面，并各自设置**图像翻转**（无、水平、垂直、双向）。选择实时画面时每路还可选**前置 / 后置**（内置默认前置，两路外置默认后置）。相机权限只在选择实时画面时请求，页面打开时没有常驻提示或权限状态行；被拒绝时该路保持空白并提供跳转设置的入口。实时摄像头在游戏运行时以约 12fps 推送画面，游戏关闭或 App 进入后台即停止；本设备同一时间只能采集一个实体摄像头，因此当内置与某个外置摄像头都使用实时摄像头时以后置摄像头为准。图片从下次加载游戏起生效。
- **图形**——**内部分辨率**（自动 / 原生 400×240 / 2x–8x；暂停时生效，改完无需重启游戏）、**纹理采样**（由游戏控制，或强制最近邻/线性过滤）、**禁用右眼渲染**（3D 保持关闭）、**自定义纹理**（子菜单列出已安装替换纹理包的游戏，各带启用开关与空态提示）、**磁盘着色器缓存**及其清除操作、**整数缩放**，以及六个实验性渲染器开关；不再提供 9x/10x，已保存的 9x/10x 会自动迁移到 8x（稳定性考虑）。
- **游戏手柄**——**自动映射手柄**应用标准布局；也可通过**绑定**面板逐项录制每个按键、方向摇杆与 C 摇杆方向、十字方向键方向与 L/R/ZL/ZR（按下或移动以进行输入，清除解除绑定），热键覆盖交换上下屏、关闭游戏、暂停/继续、快速保存、快速加载、Turbo（切换/按住）与**组合键**，组合键触发的按键在「配置组合键」中选择。
- **布局**——**屏幕方向**（自动 / 纵向 / 横向）、**横向屏幕布局**、**顺时针旋转屏幕**（与游戏内菜单同一开关）、**纵向屏幕布局**、**小屏幕位置**、**横向自定义布局**与**纵向自定义布局**；皮肤管理是独立的顶层设置分类，不再是布局页的一行；**交换上下屏**已从该页移出，但仍保留在游戏内菜单、热键与按游戏覆盖中。
- **调试**——AOT 状态、代码覆盖率与解释执行/回退计数，新增**每条消息都刷新日志输出**（每条会话日志即时落盘）；诊断导出包含同样的 AOT 数据，只能解释运行的游戏会以红色错误拒绝启动。
- **按游戏设置（Per-Application Settings）**——按 title ID 覆盖屏幕旋转、上下屏交换、整数缩放、死区、控件外观与按键映射。
- **存档管理器与存储**——Save Manager 覆盖游戏库中的每款游戏：把所选游戏的电池存档导出为 ZIP、导入 ZIP 或单个存档文件、删除单个文件（游戏运行期间禁用导入与删除）。Storage 页显示存档数据、旧版游戏文件、日志与管线缓存占用，并可在没有游戏运行时清空图形管线缓存。

## 摄像头图片与实体摄像头

**设置 → 摄像头** 为三路模拟摄像头各提供一组——**内置摄像头**、**外置左摄像头**、**外置右摄像头**。三路出厂均为**空白**；每路都可选自己的**摄像头图像来源**（相册**图片**或本设备**摄像头**实时画面）与**图像翻转**（无、水平翻转、垂直翻转、双向翻转）。选择实时画面时每路还可选**前置 / 后置**（内置默认前置，两路外置默认后置）。相机权限只在选择实时画面时请求，页面打开时没有常驻提示或权限状态行；被拒绝时该路保持空白并提供系统设置入口。图片在设备上解码、翻转，并在游戏加载时交给运行时，因此图片改动从下次加载起生效。实时摄像头随游戏启动，以约 12fps 显示画面，游戏关闭或 App 进入后台即停止。本设备同一时间只能采集一个实体摄像头，因此当内置与某个外置摄像头都使用实时摄像头时以后置摄像头为准、另一路显示空白画面——两路都需要时请给其中一路使用图片。相机画面会跟随界面方向旋转。所有内容都不会上传：图片和实时画面只留在你的设备上。

## Amiibo

游戏内菜单的 **Amiibo** 页提供你自有的**已解密** 540 字节 `.bin` 标签转储——即 `amiitool -d` 的明文输出，或 wumiibo 的 identity-only 形式。页面的 **载入** 按钮会打开「文件」选择器，只把选中的 `.bin` 复制到 `Documents/Amiibo`，不会自动载入；点选列表条目才载入该标签，**移除 amiibo** 停止提供。页面没有说明/空态文字，只有复制或载入失败时才显示错误。App **不解密**、**不读取也不查找 `keys.bin`**，并会拒绝零售加密转储或任何其他文件，提示需要已解密的 bin。运行时在游戏运行期间通过 3DS nfc:u 协议提供已加载的标签，游戏写入只留在会话内存，转储文件不会被修改。App 与发布包不附带、不内置、不下载任何 amiibo 密钥、转储或标签数据——请自备已解密转储。

## 金手指

金手指是你自备的 Citra/Azahar 文本文件，不是 App 或启动器内置的内容。App 从 `Documents/Cheats/<TITLEID>.txt` 读取（使用与游戏目录相同的 16 位 title ID），格式与桌面工具一致：一行 `[name]`、可选的 `*citra_enabled` 行，然后是 `XXXXXXXX YYYYYYYY` 代码行。

- **游戏内菜单 → 金手指** 显示当前运行游戏的代码并可在游玩中开关。游戏还没有金手指文件时，页面只显示 **导入金手指文件**：从「文件」App 选择一个 UTF-8 `.txt`，复制到 `Documents/Cheats/<TITLEID>.txt`，代码随即出现并可开关。
- **启动器导入。** 游戏卡右键菜单也可导入校验后的金手指文件（导入金手指… / 移除金手指）：文件名必须是 `<TITLEID>.txt`，通过与 App 相同的 Citra/Azahar 校验后，部署时推送到 `Documents/Cheats/<TITLEID>.txt`；导入不会自动启用任何代码。

- **不内置数据库。** App 不附带也不下载任何代码，只使用你提供的代码。运行时最多接受 128 条金手指、每文件 256 KiB、每条金手指 1024 行。
- **只支持数据修改。** 改写游戏自身代码的金手指可能拖慢 AOT 构建或需要关闭；修改游戏数据的代码才是支持场景。使用前请备份存档。

## 便携构建包、单游戏 IPA 与构建选项

桌面启动器可以打包已构建的游戏，并调整 AOT 代码的编译方式。

游戏库每款已构建的游戏只有一个 **导出** 操作（没有真实 AOT GamePack 时禁用，卡片会提示先构建），标题栏只有一个 **导入** 操作：文件选择器接受已解密 ROM 与 CIA（`.3ds` / `.cci` / `.ncch` / `.cxi` / `.cia`，可多选）、`.32a` 构建包、按游戏的 PNG 纹理包文件夹/`.zip`，以及已有游戏的解密更新 CIA，并按扩展名自动分发——ROM/CIA 只读文件头后加入游戏库，`.32a` 走构建包导入并保留冲突时显式**替换**的流程；缺失或不支持的文件会被提示且不会导入。

- **导出对话框**——点 **导出** 会打开窗口内对话框：选择格式（**已完成构建包**（.32a）或 **可自签安装包**（未签名单游戏 IPA））与目标位置（.32a 选文件夹，IPA 选保存文件路径；默认分别为 `workspace/export/32a` 与 `workspace/export/ipa`），并显示警告（含用户自有游戏数据、仅本地保存；IPA 未签名，需要 Sideloadly 或 AltStore）。两种格式的文件名都是 `<TITLEID>-<SMDH 英文名><扩展名>`——不含版本号或 `unsigned` 后缀——导出成功的提示就是 `已导出：<路径>`。启动器不签名、不安装也不上传任何东西。当游戏有 update/DLC 数据时，对话框还会提供「在 .32a / IPA 中携带 update/DLC 数据」勾选项（默认勾选）并显示体积预估；未携带数据时 .32a 保持旧版 v1 布局，带载荷的包会明显大于仅含 ROM 的包。
- **已完成构建包（.32a）**——导出对话框的 **已完成构建包** 格式会把 `<TITLEID>-<SMDH 英文名>.32a` 写入 `<便携数据目录>/workspace/export/32a`（或所选文件夹），这个 ZIP 包含导出清单、GamePack、`GameInfo.json`、SMDH 图标，并默认包含用户自有的游戏数据（ROM）。也可以携带 update/DLC 数据：此时包使用 **schema v2 布局**，可选的 `update.cia` 与 `dlc/<DLC_TITLEID>.cia` 位于包根目录，`manifest.json` 记录其身份（title、版本、大小与 SHA-256，以及 update 与 GamePack 的绑定）；导入会把数据恢复到启动器工作区，下次部署即推送。v2 包需要 0.6 启动器或 pack CLI——旧启动器会给出明确的升级提示且不安装任何内容；不含 update/DLC 的包仍保持 v1 布局，旧启动器照常导入。.32a 容器是 ZIP32，超过 4 GiB 的包会被导出拒绝。在标题栏 **导入** 中选择 `.32a` 时会先完整校验整包（清单 schema、title ID、pack SHA-256 与 Mach-O、所有可选载荷的哈希）再安装到启动器工作区，因此构建结果可以换到另一台电脑上部署或再次导出。已有同名游戏只有在明确确认**替换**后才会覆盖。导入 `.32a` 后，游戏库条目的 ROM 路径就是导入的 `.32a` 文件本身；后续构建、部署与 IPA 导出会从它内部取出 ROM，因此原始 ROM 文件不必继续留在旁边。在 Windows 上，若包内 `manifest.json` 与当前构建方法（工具链、AOT 选项 O 级别/LTO/fast-math、GamePack ABI）匹配，导入时还会恢复构建记录：导入状态显示**已记录构建缓存**，之后部署会直接复用包内的 GamePack，不再重新编译。构建方法或工具链不同、未内嵌游戏数据、或旧版 CLI 没有 manifest 的包会安全地不记录缓存，导入状态会说明原因，下次部署会重新编译。**.32a 可能包含你自己的游戏数据：请只在本地保存，绝不上传或提交到仓库。**
- **可自签安装包（未签名单游戏 IPA）**——导出对话框的 **可自签安装包** 格式会把 `<TITLEID>-<SMDH 英文名>.ipa` 写入 `<便携数据目录>/workspace/export/ipa`（或所选保存路径），即未签名、自包含的单游戏 IPA。它把壳模板与该游戏唯一的 GamePack 组合起来，写入单游戏的 `GameCatalog.json`，用游戏的 SMDH 图标替换 App 图标，并标记为游戏库就绪后直接进入该游戏；同时把用户自有的游戏数据（ROM）内嵌进 IPA，因此文件体积约等于 ROM + 代码（再加上嵌入的 update/DLC 数据）。当游戏有 update/DLC 数据时，IPA 可以把它嵌入已签名 App 的 `GameData/<TITLEID>/` 目录；App 原地读取——不会复制进 Documents——并在游戏数据页显示为 **App 内数据** 分组。只有随包 GamePack 由其构建的那份 update 才能嵌入，不匹配会在启动时以明确错误拒绝；嵌入需要启动器内置的 0.6 壳模板。超过 2 GiB 的 IPA 会显示警告，超过 4 GiB 时只有在确认 **确认导出大体积 IPA** 后才会写出；相应体积的签名与安装时间也会更长。自行用 Sideloadly 或 AltStore 签名安装后，设备桌面上显示的是游戏自己的名字（启动器按 SMDH 的本地化名称改写 App 显示名，缺该语言时用英文名，不再显示 3ds2apple），打开 App 会直接进入该游戏——单游戏构建没有游戏库或主页。若内嵌数据校验失败，App 会显示带 **重试** 与 **导出日志** 的错误界面，而不会回落到游戏库。游戏内菜单与多游戏构建相同，只是没有 **关闭游戏** 与 **按游戏设置** 两项。不需要启动器再推送。IPA 内含你自己的游戏数据，请只在本地保存：**绝不上传或提交到仓库**。启动器不签名也不上传它。
- **高级构建设置**——位于启动器 **设置** 页（部署页不再有）：AOT 优化级别（**O1 · 快速构建**、**O2 · 推荐（默认）**、**O3 · 性能优先**、**Oz · 体积优先**；默认 **O2**；说明为 O1/O2/O3 数字越大越偏向速度（构建更慢、包通常更大），Oz 偏向最小体积（通常比 O2/O3 慢））、链接时优化（默认**关**；构建/链接更慢）与 fast-math（默认**关**；会改变 guest 浮点结果，仅供测量/实验）。每项都有影响说明与**恢复默认值**；默认值即当前出厂构建；改动会用于下一次构建，并使受影响的 GamePack 缓存失效，因此这些游戏会重新构建，而不是复用旧包。
- **重复构建（Windows）**——启动器内置 `3ds2apple-cc` 帮助程序，为本地 AOT 构建复用生成 C 的对象：源文件、工具链与编译选项不变时只重新编译变化部分；缓存缺失或损坏时自动回退真实编译，GamePack 输出保持一致。
- **重复构建（Linux）**——本地 AOT 缓存在启动器的 `workspace/cc-cache`，默认上限 2048 MB，构建成功后按 LRU 清理（`THREEDS2APPLE_CC_CACHE_MAX_MB` 可调，0 表示不限制，回收的对象与字节数会写入日志）；异常条目回退真实编译，目录可随时删除。
- **重复构建（macOS）**——macOS 启动器把本地 AOT 对象缓存到 `build/aot-cache/<game>`：热构建从约 5 分钟降到约 45 秒（编译时间约减少 90%），冷构建只增加约 3–4%；设置 `THREEDS2APPLE_CC_CACHE=0` 可关闭，缓存异常时自动回退真实编译。
- **卡片操作**——每张卡片有 **立即构建**、**导出** 与红色 destructive 样式的 **移除**（保留确认弹窗）；窗口缩到最小宽度时按钮行会换行而不溢出。
- **续签**——两个启动器的 Deploy 页都提供 **续签** 按钮：对最近一次部署合成或单游戏导出的 IPA 原地重签并覆盖安装，续上免费 Apple ID 的 7 天签名。Windows 使用内置 Impactor/plumesign；macOS 复用本机 Apple Development 证书与已保存的 entitlements/描述文件，并通过 `devicectl` 覆盖安装，因此是更新同一个 App 而不是替换。它不会重新编译、重新合成、新增游戏或更新 GamePack（这些请用部署），已安装 App 的游戏数据与存档都会保留。没有可用 IPA 时按钮禁用（请先部署或导出一次）；macOS 还需要上次签名用的 shell App，缺失时会提示先部署一次。
- **启动器更新**——三个启动器的 **设置 → 启动器更新** 都会从 GitHub Releases 的 **Stable** 或 **Prerelease** 通道检查更新，显示发布状态，提供 **跳过此版本**（以及取消跳过），既支持手动 **立即检查**，也有不阻塞启动的后台检查。发现更新后会下载当前平台的包，先校验声明的大小与 SHA-256，再暂存并重新计算哈希；**重启并安装** 会启动一个独立助手，等启动器退出后把暂存目录换入并重新启动，因此运行中的二进制不会被替换。上一版本保留在 `launcher-updates/backup/<版本>` 下，**回滚** 会通过同一助手还原。离线、触发 GitHub 匿名 API 限流（每小时 60 次）或校验失败都会显示明确状态而不会影响启动器，应用失败会自动回滚；检查匿名使用 GitHub 公开 API，不需要账号或 token。

## 解密 CIA、游戏更新与 DLC

除了 ROM 与 `.32a` 构建包，启动器还支持导入**解密的 CIA 基础游戏**（`.cia`），并可为已有游戏关联**解密的游戏更新 CIA** 与**解密的 DLC CIA**；启动器本身不做任何解密。卡片右键菜单承载更新与 DLC 操作——**导入更新…**、**替换更新…**、**构建更新 AOT**、**移除更新**、**导入 DLC**、**替换 DLC** 与 **移除 DLC**——并且更新与 DLC 导入共用同一条可用性规则：启动器忙碌时两个命令会一起禁用。同样的解密数据也可以随构建一起走：.32a 导出可将其作为 schema v2 载荷携带，单游戏 IPA 可把它嵌入已签名的 App 内。区别只在交付方式——推送的数据落在 `Documents/Games/`，之后的部署可以替换；随包数据属于已签名 App，安装新构建时随之替换。

- **游戏更新会被重新构建，绝不解释执行**——启动器会检查更新，在 Windows、macOS 与 Linux 上按基础游戏构建本地 AOT GamePack，并把更新作为 `Documents/Games/<BASE_TITLEID>/update.cia` 推送到基础游戏旁；App 下次启动会自动发现并加载。更新属于可执行代码，因此只有 AOT 构建成功时才会启用：构建缺失或失败时启动器拒绝该更新（没有解释器兜底），重新构建前会备份上一份 GamePack 并在失败时恢复；游戏卡片会显示基础版本（`vX.Y.Z`），导入更新后切换为更新版本，并显示更新的 AOT 状态。更新不会成为独立游戏，也不会改变基础游戏数据。游戏更新也可以随 .32a 或单游戏 IPA 携带；由于更新的代码早已编译进 AOT GamePack，包内会记录该更新的 title、版本与 SHA-256，不匹配的更新不会被携带或加载。
- **DLC 只作为数据**——为你自有的游戏导入的解密 DLC CIA 需要关联到基础游戏（DLC title ID 必须与基础游戏匹配），随后推送到 `Documents/Games/<BASE_TITLEID>/dlc/<DLC_TITLEID>.cia`；`GameInfo.json` 新增可选的 DLC 字段，让 App 知道预期内容。App 会在启动游戏前发现这些文件并交给运行时；新增的**游戏数据**页（游戏卡片的按住菜单项，有 DLC 时也会出现在游戏内菜单）会列出基础游戏、更新与 DLC 的 title ID、版本、大小、content 数量，以及运行时的挂载状态或拒绝原因；被拒绝的 DLC 不会阻塞基础游戏；只有安装 DLC 后卡片才会增加一条正面的 DLC 数量状态行（不显示「无」占位）。DLC 只作为数据加载、永不执行，因此不会引入解释器路径，也不会在手机上运行代码。DLC 同样可以随 .32a 携带或嵌入单游戏 IPA——仍只作为数据、与 AOT 构建无关——游戏数据页会分别列出推送与随包的 DLC。
- **只接受解密内容**——加密 CIA、加密更新与加密 DLC 都会被明确拒绝；只接受你自行解密的内容，不内置也不下载任何内容，DLC 变更会随下一次部署的游戏数据一起推送。

## 截图

**桌面启动器**——当前 0.3.1 启动器截图：Windows 为官方包在浅色主题下的截图（合成演示条目），macOS 为启动器无头快照渲染的空游戏库；不含任何游戏画面。

| Windows launcher | Windows launcher (简体中文) | macOS launcher |
|:---:|:---:|:---:|
| <img src="docs/assets/screenshots/windows-launcher-library-empty-en.png" width="330" alt="Windows launcher 0.3.1 with an empty synthetic library"> | <img src="docs/assets/screenshots/windows-launcher-library-empty-zh.png" width="330" alt="Windows launcher 0.3.1 with an empty synthetic library (Simplified Chinese UI)"> | <img src="docs/assets/screenshots/macos-launcher-library-empty-dark-en.png" width="330" alt="macOS launcher 0.3.1 with an empty library, dark theme"> |
| 空游戏库（English） | 空游戏库（中文） | 空游戏库（深色） |

| Windows launcher · synthetic demo library | macOS launcher · light theme | macOS launcher · Settings (headless mock capture) |
|:---:|:---:|:---:|
| <img src="docs/assets/screenshots/windows-launcher-library-en.png" width="330" alt="Windows launcher 0.3.1 Library with the built-in synthetic demo entries"> | <img src="docs/assets/screenshots/macos-launcher-library-empty-light-en.png" width="330" alt="macOS launcher 0.3.1 with an empty library, light theme"> | <img src="docs/assets/screenshots/macos-launcher-settings-dark-en.png" width="330" alt="macOS launcher 0.3.1 Settings in the headless mock mode"> |
| 合成演示条目 | 空游戏库（浅色） | 设置（mock 截图） |

**Linux 启动器**——0.3.1 Linux 包的无头截图，游戏库为内置合成演示条目；不含游戏数据。

| English | 简体中文 |
|:---:|:---:|
| <img src="docs/assets/screenshots/launcher-linux-library-en.png" width="430" alt="Linux launcher 0.3.1 Library with the built-in synthetic demo entries"> | <img src="docs/assets/screenshots/launcher-linux-library-zh.png" width="430" alt="Linux 启动器 0.3.1 游戏库（中文界面，内置合成演示条目）"> |
| 游戏库（English） | 游戏库（中文） |

**iOS App**——虚拟按键与性能覆盖层的 0.2.1 合成预览，以及 0.3.1 设置页真机截图；不含游戏数据。

| Portrait | Landscape |
|:---:|:---:|
| <img src="docs/assets/portrait.png" width="280" alt="0.2.1 合成横向预览：贴顶的屏幕虚拟按键"> | <img src="docs/assets/landscape.png" width="520" alt="0.2.1 合成横向预览：贴顶的屏幕虚拟按键"> |
| 竖屏按键 | 横屏按键 |

**设置页（0.3.1 真机截图）**——App 设置页的真实 iPhone 截图（简体中文系统界面）；不含游戏数据。

| Settings | System | Layout |
|:---:|:---:|:---:|
| <img src="docs/assets/screenshots/ios-settings-root.png" width="220" alt="3ds2apple 0.3.1 Settings root on iPhone (Simplified Chinese system UI)"> | <img src="docs/assets/screenshots/ios-settings-system.png" width="220" alt="3ds2apple 0.3.1 System settings page on iPhone"> | <img src="docs/assets/screenshots/ios-settings-layout.png" width="220" alt="3ds2apple 0.3.1 Layout settings page on iPhone"> |
| 全局设置 | 系统 | 布局 |

## 快速开始

**前提**：你自有的已解密 3DS ROM、开启开发者模式的 iOS 16+ iPhone/iPad、USB 数据线，以及用于签名的你自己的 Apple ID。不包含任何游戏数据。

1. **下载启动器。** Windows 10/11：解压 zip 到可写目录（不要放 `Program Files`），运行 `3ds2apple-launcher.exe`；安装 *Apple 设备*，保证手机可通过 USB 访问。macOS 13+：解压得到 `3ds2apple-launcher.app`（开发者预览，还需要 Xcode 15+、`xcodegen`、仓库 checkout 以及构建好的工具）。Linux x86_64：解压 `3ds2apple-<version>-linux-x86_64.tar.gz` 到可写目录；载荷自包含。
2. **导入并部署。** 用标题栏 **导入** 导入你自有的已解密 `.3ds`/`.cci`（同一个选择器也接受 `.32a` 构建包），勾选游戏，按唯一的一键部署按钮：启动器为每款游戏编译 GamePack、合成不含 ROM 的 IPA、用你自己的 Apple ID 签名安装，然后只推送游戏数据。
3. **开玩。** 在手机上打开 App。增删游戏重新部署即可；已推送的游戏数据在重装与更新后保留，彻底卸载会清空。

完整流程（含 macOS 配置与签名限制）见[安装与上手](#安装与上手)。

## 常见问题

### 3ds2apple 是模拟器吗？

不是。它是一条原生移植与重编译流水线：每款游戏先被翻译成 C，提前编译为 ARM64，再通过 Zakuro HLE 运行时直接执行。正式路径上没有 CPU JIT，也没有解释器兜底。

### 所有游戏都能玩吗？

兼容性因游戏而异。部分游戏可能无法启动或渲染异常。本项目不提供兼容性或性能保证；欢迎带上 16 位 title ID 反馈。

### 从哪里获取 ROM、密钥或 BIOS？

本项目不提供。3ds2apple 不附带任何游戏数据，也不提供 ROM、BIOS、密钥下载或盗版支持；只支持你合法拥有并自行导出的已解密 ROM。

### 需要 Mac 吗？

不需要。Windows 与 Linux 启动器都在本地构建 GamePack（Windows 内置 LLVM/LLD，Linux 内置 3dsrecomp + LLVM/LLD 23.1.7），并分别用内置 Impactor/plumesign 签名安装，因此这两个已验证路径都不需要 Mac。macOS 启动器是**开发者预览**：需要 macOS 13+、已登录 Apple ID 的 Xcode 15+、`xcodegen`、仓库 checkout 以及构建好的工具，而且真机安装尚未由维护者验证（issue [#1](https://github.com/HFYKratos/3ds2apple/issues/1)）。

### 有 Linux 启动器吗？

有。Linux x86_64 图形启动器复用 Windows 启动器的 Avalonia 界面与引擎：可导入 ROM 与 `.32a` 构建包、复用匹配包的构建缓存、用内置官方 `plumesign-linux` 签名并覆盖安装（Apple ID 与 2FA 只留在终端和 plumesign 自己的存储中），通过内置的 Linux `devpush` 与 `usbmuxd` 推送游戏数据，并用 **续签** 续 7 天签名。Linux 也能本地构建：载荷内置 3dsrecomp 与 clang/LLD 23.1.7，可直接完成编译 → 合成 → 签名 → 安装；也可导入**已完成构建包**（`.32a`）并复用其 GamePack 与构建缓存。详见 [launcher/linux/README.md](launcher/linux/README.md)。

### App 上架 App Store 了吗？

没有。启动器用你自己的 Apple ID 合成并签名 App（Windows 用内置官方 Impactor，macOS 用 Xcode 自动签名，Linux 用内置 plumesign-linux），再通过 USB 安装。3ds2apple 与 Nintendo、Apple 均无关联，也不代表其立场。

### 为什么 App 过一周左右就打不开了？

免费 Apple ID 每台设备限 3 个 App、签名约 7 天。Windows 上用 Deploy 页的 **续签** 按钮对最近一次 IPA 重签并覆盖安装（无需重新构建，App 的 Documents 数据与存档都会保留）；macOS 上用同一个 **续签** 按钮，以本机 Apple Development 证书重签最近的 IPA，同样保留数据与存档。通过 SideStore 安装的 App 由 SideStore 自己刷新；付费开发者账号没有这些限制。游戏代码必须位于已签名的 IPA 内（iOS 不会从 Documents 加载未签名的 dylib），所以新增或更新游戏仍需覆盖安装一次——游戏数据与存档会保留。

### 重新部署会删掉存档或游戏数据吗？

游戏数据位于 `Documents/Games/<TITLEID>/`，存档与即时存档位于 App 容器内。已推送的数据与存档在重装和更新后保留；彻底卸载 App 会删除它们，所以卸载前请先备份需要保留的内容。新增或更新游戏（包括更新 GamePack）就是一次部署：覆盖安装新的 IPA，App 本身不会被删除，App 的 Documents 游戏数据、存档与已推送数据都会保留；**续签** 只续同一个 IPA 的签名。你电脑上的 ROM 不受影响。

### 性能如何？

维护者在真机 iPhone 上经 Windows 启动器链路运行**某款商业游戏**实测约 57–60 fps，AOT 100%，Metal GPU 渲染；这只是维护者对那一款游戏的实测，不是保证——兼容性与性能因游戏而异。

### 自定义屏幕布局比预设慢吗？

不再慢了。从 0.1.6 起，自定义布局也由 GPU presenter 绘制——任意矩形、旋转与上下屏交换——与预设一样走零回读的 Metal 路径。自定义布局仍从下一次加载游戏起生效。

### 可以把已构建的游戏换到另一台电脑吗？

可以。在游戏库卡片上点 **导出**，选择 **已完成构建包** 格式与目标文件夹，再在另一台机器的启动器标题栏点 **导入**（选择器同时接受 ROM 与 `.32a` 构建包，选择 `.32a` 文件即可）；导入后既能部署也能再次导出。包里带有 GamePack、`GameInfo.json`、图标，并默认包含你自有的游戏数据，所以请只在本地保存：**绝不上传或提交到仓库**。覆盖同名游戏需要明确确认**替换**，且不会删除无关文件。当游戏有 update/DLC 数据时，.32a 也可以一并携带（schema v2），因此构建在另一台电脑上仍然完整；该包需要目标机器使用 0.6 启动器，而旧 v1 .32a 照常导入。单游戏 IPA 导出同样自包含（内嵌该游戏的游戏数据），但它是用于自签安装的产物、不是启动器构建包：签好名后装到设备上即可，请只在本地保存，绝不上传或提交到仓库。

### 导出的单游戏 IPA 已经签名了吗？

没有。在同一个 **导出** 对话框中选择 **可自签安装包** 格式，会写出未签名、自包含的单游戏 IPA：App 图标来自游戏的 SMDH 图标，用户自有的游戏数据（ROM）内嵌在 IPA 里，安装后的 App 使用游戏自己的本地化名称且没有游戏库页面，因此用 Sideloadly 或 AltStore 签名安装后，打开 App 会直接进入该游戏——不需要启动器再推送；也可以嵌入该游戏已解密的 update/DLC 数据：App 会从已签名包内直接读取、无需推送，并在游戏数据页显示 **App 内数据** 分组；嵌入需要启动器内置的 0.6 壳，且嵌入的 update 必须是该 AOT GamePack 的构建来源，否则 App 会以明确错误拒绝启动，而不是运行不匹配的构建。若数据校验失败，则显示带 **重试** 的错误界面而不是游戏库。文件体积约等于 ROM + 代码（再加上嵌入的 update/DLC 数据），且包含你自己的游戏数据，请只在本地保存：**绝不上传或提交到仓库**。启动器不签名也不上传它。

### 可以使用自己的纹理包吗？

可以，前提是你有权使用它。右键点击游戏卡片并选择 **导入纹理…**：唯一入口接受文件夹或 `.zip`，在写入任何内容前校验来源（文件类型与限制、带有效签名的颜色 PNG、安全的 ZIP 路径、可解析的 `pack.json`），失败时保留原纹理包。App 默认加载；DDS/KTX 与 normal map 会被忽略，HD 图会下采样到原纹理尺寸，只有哈希真正匹配的纹理会替换。卡片会显示已加载包名称、PNG 数量与大小，同一菜单的 **覆盖率详情** 会报告不同图片、重复文件、异种格式、映射/翻转问题与命中率，且绝不会阻止导入。不内置也不下载任何纹理包。

### 可以安装游戏更新吗？

可以，仅限解密更新。右键点击游戏卡片并选择 **导入更新…**（或 **替换更新…**），然后部署：启动器会把更新构建成本地 AOT GamePack、推送到基础游戏旁，App 自动加载。只有 AOT 构建成功时更新才会启用——未构建或构建失败会被拒绝，绝不退回解释器；重新构建失败会恢复上一份 GamePack。卡片会显示基础版本，导入更新后切换为更新版本。也可以把更新随 .32a 携带或嵌入单游戏 IPA——仅当随包 GamePack 由该更新构建时。加密更新会被拒绝，启动器不做解密。

### 可以安装自己的 DLC 吗？

可以，仅限你自己导出的解密 DLC。右键点击游戏卡片并选择 **导入 DLC**（或 **替换 DLC**）：启动器会把解密 DLC CIA 关联到基础游戏并随游戏数据推送；App 在启动时发现它，并在游戏内**游戏数据**页显示运行时实际挂载的内容，卡片同时增加 DLC 数量状态行。也可以把 DLC 随 .32a 携带或嵌入单游戏 IPA；游戏数据页会把随包数据与推送数据分开显示。DLC 只作为数据——永不执行、永不经过解释器——加密 DLC 会被拒绝。不内置也不下载任何 DLC。

### 多大的游戏能跑？

大型游戏不再受“整块映射 ROM”的限制：数 GB 的 ROM 与解密 CIA 通过分窗口缓存按需读取。兼容性仍然按游戏而定——流式加载去掉了整文件的内存限制，但游戏仍必须 AOT 兼容。

### 如何添加金手指？

把你自备的 Citra/Azahar `.txt` 放到 `Documents/Cheats/<TITLEID>.txt`——可以直接在「文件」App 里放置，然后在游戏内菜单的 **金手指** 页开关代码；游戏还没有文件时，该页只显示 **导入金手指文件** 从「文件」App 复制一个 UTF-8 `.txt` 进来。设置页没有金手指入口。不内置也不下载任何代码库，只承诺数据类代码；改写游戏代码的代码在 AOT 下可能变慢。使用前请先备份存档。

### 实验性渲染器优化有用吗？

可能有用。**设置 → 图形 → 渲染器优化** 里的六个开关默认关闭，需要重新启动 App 才生效，且只影响 GPU（Vulkan/MoltenVK）路径。个别游戏在开启某个开关后可能出现画面差异；如果游戏出现异常，就逐项关闭（或点**重置**）来定位。

### 可以修改主机的区域、语言或时钟吗？

可以——**设置 → 系统** 设置模拟 3DS 对外报告的主机资料：区域（按游戏自身产品代码自动，或固定 JPN / USA / EUR / AUS / CHN / KOR / TWN）、可搜索的国家/地区列表、12 种主机语言、生日，以及设备时钟或可编辑日期的模拟时钟。这些是模拟主机自身的值，重新加载游戏后生效。

### 摄像头可以使用自己的图片吗？

可以。**设置 → 摄像头** 为内置、外置左、外置右三路摄像头分别选择**摄像头图像来源**：相册图片、本设备摄像头的实时画面或空白画面，并支持逐路翻转与实时摄像头的实体镜头选择。图片在下次加载游戏时生效；实时摄像头会请求相机权限、随游戏启动、以约 12fps 推帧，并在游戏关闭时停止。本设备同一时间只能采集一个实体摄像头，因此当内置与某个外置摄像头都使用实时摄像头时以后置摄像头为准。所有内容都不会上传。

### 可以使用自己的 amiibo 吗？

可以，前提是你自己转储并解密了标签。游戏内菜单的 **Amiibo** 页会列出 `Documents/Amiibo` 中的已解密 540 字节 `.bin` 文件（`amiitool -d` 明文，或 wumiibo identity-only）：**载入** 只把选中的 .bin 复制到该目录（不会自动载入），点选列表条目才载入该标签；**移除 amiibo** 停止提供。App 不解密、不读取也不查找 `keys.bin`，并会拒绝加密零售转储。运行时在游戏运行期间通过 3DS nfc:u 提供该标签，写入只留在内存，转储文件不会被修改。App 与发布包不附带、不下载任何 amiibo 密钥、转储或标签数据。

### New 3DS 模式是什么？

**设置 → 系统 → 模拟** 分组里有一个 **New 3DS 模式** 开关：开启后，模拟主机会向游戏报告自己是 New 3DS。开关在重新加载游戏后生效，诊断导出也会记录该状态。

## 法律与限制

- **自备游戏。** 不提供也不链接任何 ROM、密钥、BIOS、系统文件或游戏资源；不提供盗版支持。请只使用你合法拥有并自行导出的已解密 ROM。
- **无关联、无背书。** 3ds2apple 与 Nintendo、Apple 均无关联、未获赞助或背书，也不通过 App Store 分发；请用你自己的 Apple ID 签名并安装。
- **不做保证。** 兼容性与性能因游戏而异：部分游戏可能无法启动或渲染异常。不提供兼容性或性能保证。
- **摄像头是你自己的输入。** 三路模拟摄像头可显示你自备的图片、本设备摄像头的实时画面或空白画面；实时摄像头需要相机权限，画面只留在你的设备上，且同一时间只能采集一个实体摄像头。
- **Amiibo 是你自己的数据。** App 与发布包不附带、也不下载任何 amiibo 密钥、转储或标签数据；请加载你自己的已解密 540 字节转储（`amiitool -d` 明文或 wumiibo identity-only）。App 不解密、不处理 keys，并拒绝加密零售转储；游戏写入只留在会话内存，转储文件不会被修改。
- **macOS 是开发者预览。** 分发包尚不自包含，真机安装也还未由维护者验证（issue [#1](https://github.com/HFYKratos/3ds2apple/issues/1)）；Windows 与 Linux 是已验证路径。
- **渲染器优化是实验性的。** 设置 → 图形 里的六个开关默认关闭、需要重新启动 App，且只影响 GPU 路径；如果某款游戏出现画面差异，请逐项关闭。
- **金手指需自备。** App 不内置也不下载任何金手指代码库；代码是你自备的文本文件，只应修改游戏数据——改写游戏代码的代码在 AOT 下可能变慢——使用前请先备份存档。
- **自定义屏幕布局自 0.1.6 起走 GPU 路径。** 任意矩形、旋转与上下屏交换都由 GPU presenter 绘制（0.1.5 及更早使用较慢的回读路径）；自定义布局仍从下一次加载游戏起生效。
- **设计上没有 CPU JIT。** 正式路径是 AOT 代码 + Zakuro HLE 运行时，没有解释器兜底。

## 项目链接

| | |
|---|---|
| **官网** | <https://hfykratos.github.io/3ds2apple/> |
| **媒体资料包** | <https://hfykratos.github.io/3ds2apple/press/> |
| **下载** | [GitHub Releases](https://github.com/HFYKratos/3ds2apple/releases) |
| **问题反馈** | <https://github.com/HFYKratos/3ds2apple/issues> |
| **讨论** | <https://github.com/HFYKratos/3ds2apple/discussions> |
| **参与贡献** | [CONTRIBUTING.md](CONTRIBUTING.md) |
| **许可证** | [Apache-2.0](LICENSE) |

## 平台支持

| 平台 | 支持情况 |
|---|---|
| **iPhone / iPad** | iOS 16 及以上。一个 App 承载游戏库、重做的游戏内菜单（含原生 push/pop 子页）、完整 New 3DS 虚拟按键与游戏内布局编辑和完整手柄映射、横屏 6 种/竖屏 3 种屏幕布局（含 8 档小屏幕位置）、扩充后的设置页（主机区域 / 国家 / 语言 / 时钟 / 生日、New 3DS 模式、摄像头图片与实体摄像头、自备解密转储的 amiibo、最高 8 倍内部分辨率、纹理采样与自定义纹理开关页）、即时存档、性能参数覆盖、按游戏设置、自备金手指文件与六项实验性渲染器优化。单游戏构建还可以把游戏与可选的 update/DLC 数据一起嵌入独立的 App。 |
| **Windows** | Windows 10/11 x64。单文件自包含启动器；无需 Mac 即可编译、签名、安装、推送，支持导出便携 `.32a` 构建包与未签名、自包含的单游戏 IPA（两者均可携带 update/DLC 数据），并在设置页提供高级 AOT 构建设置。**已验证路径。** |
| **macOS** | macOS 13+（Intel + Apple 芯片）。SwiftUI 启动器，使用 Xcode 签名；分发包尚不自包含，真机安装尚未由维护者验证。**开发者预览。** |
| **Linux** | Linux x86_64 桌面（X11 或 Wayland）。与 Windows 共用 Avalonia 界面与引擎的图形启动器：可导入 ROM 与 `.32a` 构建包、复用匹配包的构建缓存、用内置官方 plumesign-linux 签名并覆盖安装，通过内置 devpush 与 usbmuxd 推送游戏数据。**内置本地 AOT 工具链**（3dsrecomp + LLVM/LLD 23.1.7），可直接编译 GamePack，也可导入 `.32a` 包并复用其构建缓存。已在维护者的 CachyOS x86_64 机器上完成端到端验证。**已验证路径。** |
| **构建主机** | Windows（内置 LLVM/LLD）、macOS（Apple clang + Xcode）或 Linux（内置 3dsrecomp + LLVM/LLD 23.1.7）。 |

## 安装与上手

**前提**：你自有的已解密 3DS ROM、开启开发者模式的 iOS 16+ iPhone/iPad、USB 数据线，以及用于签名的你自己的 Apple ID。不包含任何游戏数据。

### Windows 启动器

1. 下载 `3ds2apple-<version>-windows-x64.zip`，解压到可写目录（不要放 `Program Files`）。安装 *Apple 设备*，保证手机可通过 USB 访问。
2. 运行 `3ds2apple-launcher.exe`（未做代码签名；校验 digest 后在 SmartScreen 选 *更多信息 → 仍要运行*）。先跑一次 设置 → 自检，应为绿色。
3. **游戏库 → 导入** 你自有的已解密 `.3ds`/`.cci`（或 `.32a` 构建包）；ROM 只读取 ROM 头与 SMDH 图标/元数据。
4. **部署**：勾选游戏后按唯一的一键部署按钮。启动器为每个游戏编译 GamePack（导入的 `.32a` 若构建方法匹配，会复用包内 GamePack 而不重新编译）、合成不含 ROM 的 IPA、用内置 Impactor（登录你自己的 Apple ID）签名安装，然后只推送游戏数据。启动器会先检查手机：若已安装的 App 与所选游戏都是最新，就完全跳过部署；覆盖更新保留游戏数据、存档与 ROM；若手机上有本机库缺失的游戏，会列出并在更新前询问（绝不会删除这些数据）。免费 Apple ID 签名约 7 天后过期；到期用 Deploy 页的 **续签** 按钮即可重签并覆盖安装，无需重新构建（App 的数据与存档都会保留）。新增游戏或更新 GamePack 仍需部署一次：覆盖安装新的 IPA，App 本身不会被删除，App 的 Documents 游戏数据、存档与已推送数据都会保留；**续签** 只续同一个 IPA 的签名。
5. 在手机上打开 App 开玩。普通多游戏构建会先打开游戏库；单游戏 IPA 在桌面上显示游戏自己的名字，打开后直接进入该游戏。增删游戏重新部署即可；已推送数据在重装后保留，彻底卸载 App 会清空。

### macOS 启动器

1. 下载 `3ds2apple-<version>-macos-universal.zip` 得到 `3ds2apple-launcher.app`（未公证；首次右键 → *打开*）。
2. 分发包**尚不自包含**：需要 macOS 13+、已登录 Apple ID 的 Xcode 15+、`xcodegen`、仓库 checkout，以及构建好的工具（`scripts/build-zakuro-ios.sh`、`builder` 的 pack CLI、`tools/devpush`）。启动器会在自身 bundle、checkout 与 `PATH` 中查找。
3. 导入 → 部署：Apple clang 编译 GamePack，Xcode 自动签名 + `devicectl` 安装合成后的 IPA，随后推送游戏数据。选择规则与 Windows 相同。免费 Apple ID 签名约 7 天后过期；Deploy 页的同一个 **续签** 按钮会用本机 Apple Development 证书重签最近的 IPA 并覆盖安装（App 的数据与存档保留）。新增游戏或更新 GamePack 仍需部署一次覆盖安装新 IPA，App 不会被删除，游戏数据与存档保留。

### Linux 启动器

1. 从 [GitHub Releases](https://github.com/HFYKratos/3ds2apple/releases/latest) 下载 `3ds2apple-<version>-linux-x86_64.tar.gz`，解压到可写目录。包是自包含的（启动器、固定且不含 ROM 的壳模板、内置 plumesign-linux/devpush、本地 AOT 工具链（3dsrecomp + clang/LLD 23.1.7）与三份许可证文本），需要带 X11 或 Wayland 的 x86_64 Linux 桌面。
2. 安装并启动 `usbmuxd`，用 USB 连接 iPhone/iPad，解锁并点「信任」。启动器通过内置的 `devpush` 访问设备（只读的 `usbmuxd` socket 可用 `THREEDS2APPLE_USBMUXD_SOCKET` 覆盖）。
3. **导入**你自有的已解密 ROM 并在本地构建 GamePack——载荷内置的 3dsrecomp + LLVM/LLD 23.1.7 工具链可在 Linux 上直接编译。也可导入在 Windows/macOS 上构建的**已完成构建包**（`.32a`）：匹配包的 GamePack 与构建缓存会被直接复用，不会重新编译。
4. 打开 **设置 → Sign in with plumesign**，在它打开的终端里登录你的 Apple ID（密码与 2FA 只留在该终端和 plumesign 自己的存储中，启动器不会看到也不会记录）。选中游戏并点 **部署**：启动器编译 GamePack、合成不含 ROM 的 IPA，用内置 plumesign 签名并覆盖安装，再通过 `devpush` 推送游戏数据。
5. 免费 Apple ID 签名约 7 天后过期；同一个 **续签** 按钮会重签并覆盖安装最近的 IPA，无需重新构建（数据与存档保留）。启动器的 `--self-test` 会检查载荷、工具与许可证；无头机器上可用 `xvfb-run -a` 运行。

### 手机数据、存档与限制

- 游戏数据位于 `Documents/Games/<TITLEID>/`（可在「文件」App 查看）；存档与即时存档保存在 App 容器内。
- 纹理包位于 `Documents/data/<TITLEID>/mods/<TITLEID>/textures`；多游戏安装时，游戏更新位于游戏数据旁的 `Documents/Games/<BASE_TITLEID>/update.cia`，解密 DLC 位于 `Documents/Games/<BASE_TITLEID>/dlc/*.cia`。单游戏 IPA 则可以把 update/DLC 数据嵌入已签名 App 内部，原地读取，并在安装新构建时替换——不会复制进 Documents。这些都是你自己的本地数据：项目本身不内置任何内容，干净卸载会移除 Documents 中的副本。
- 虚拟按键在暂停菜单的 **虚拟按键选项 → 编辑布局** 里编辑（在暂停画面上拖动，再点 **完成**）；屏幕布局在 **设置 → 布局 → 屏幕布局** 里编辑。预设立即生效，自定义屏幕布局从下一次加载游戏起生效。
- 免费 Apple ID 每台设备限 3 个 App、签名约 7 天；到期用 Deploy 页的 **续签** 续签（无需重新构建），macOS 也用同一个按钮（以本机证书重签最近的 IPA）。付费开发者账号没有这些限制。
- 卸载 App 会删除其数据；你电脑上的 ROM 不受影响。

## 下载包与发布策略

公开发布只走 [GitHub Releases](https://github.com/HFYKratos/3ds2apple/releases)。每次发布提供三个平台包：

- `3ds2apple-<version>-windows-x64.zip` —— Windows 10/11 启动器：自包含的 `3ds2apple-launcher.exe`，外加 `LICENSE`、`NOTICE` 和 `THIRD_PARTY.md`。
- `3ds2apple-<version>-macos-universal.zip` —— macOS 13+ 启动器：`3ds2apple-launcher.app`（Intel + Apple 芯片），外加 `LICENSE`、`NOTICE` 和 `THIRD_PARTY.md`。
- `3ds2apple-<version>-linux-x86_64.tar.gz` —— Linux x86_64 启动器：自包含启动器、固定且不含 ROM 的壳模板、内置 plumesign-linux、devpush 与本地 AOT 工具链（3dsrecomp + clang/LLD 23.1.7），以及放在启动器目录内的三份许可证文本。

从 0.1.1 起，Windows/macOS 的 zip 在根级带有这三份许可文本，Linux tar 则放在启动器目录内，均与仓库根文件逐字节一致，下载的包因此自包含；它们不作为单独的 Release 资产发布。[THIRD_PARTY.md](THIRD_PARTY.md) 里列出的 GPL 项目仍然只是只读参考——不打包任何 GPL 代码或文本。0.1.0 的包早于此项，依赖仓库内的副本。不含 ROM 的壳模板已内嵌在所有启动器中，无需单独下载。GitHub 会显示每个发布资产的 SHA-256 digest；发布中不含任何游戏数据。

## 从源码构建

| 组件 | 构建 / 测试 |
|---|---|
| Windows 启动器 | `cd launcher/windows && dotnet build Launcher.slnx -c Release` / `dotnet test Launcher.slnx -c Debug` —— 见 [launcher/windows/README.md](launcher/windows/README.md) |
| macOS 启动器 | 在 macOS 上用 XcodeGen + `xcodebuild` —— 见 [launcher/macos/README.md](launcher/macos/README.md) |
| Linux 启动器 | `./launcher/linux/build-linux.sh`（开发者构建）；发布载荷加 `--payload --tar --local-aot`（打包 3dsrecomp + LLVM/LLD 23.1.7）—— 见 [launcher/linux/README.md](launcher/linux/README.md) |
| iOS App / 壳 | `scripts/build-zakuro-ios.sh` → `scripts/build-ios-app.sh` → `scripts/package-ipa.sh` —— 见 [scripts/README.md](scripts/README.md) |
| Pack CLI（`3ds2apple-pack`） | `cd builder && cargo build --workspace` / `cargo test --workspace` —— 见 [builder/README.md](builder/README.md) |
| 设备桥（`devpush`） | `cargo build --release --manifest-path tools/devpush/Cargo.toml` —— 见 [tools/devpush/README.md](tools/devpush/README.md) |

宿主机自检（无需 ROM、手机或 Xcode）：

```bash
cd builder && cargo test --workspace
cd launcher/windows && dotnet test Launcher.slnx -c Debug
bash scripts/tests/perf-selfcheck.sh
bash scripts/tests/aot-selfcheck.sh
bash scripts/tests/game-catalog-selfcheck.sh
bash scripts/tests/desktop-aot-selfcheck.sh
```

## 深入一点

### 原生移植，不是模拟器

每款游戏都会被提前重编译：3DS 代码先由 3dsrecomp 翻成 C，再用本机的 LLVM 或 Apple clang 工具链编译成 ARM64 `GamePack`。手机通过 Zakuro HLE 运行时直接执行这些原生代码——没有 CPU JIT，也没有解释器兜底。PICA200 GPU 路径由 MoltenVK 转成 Metal，所有屏幕布局（预设与自定义矩形）都由 GPU presenter 直接画到 `CAMetalLayer`，每帧零屏幕回读。

### 一个 App，装下整个游戏库

你勾选的每款游戏都会编译成独立的 `GamePack<TITLEID>.dylib`，和一个 `GameCatalog.json` 一起被合成进同一个已签名 App。装一个 App 就带走整个游戏库；增删游戏只需重新部署一次，已推送的游戏数据在重装与更新后仍然保留。每游戏代码必须位于已签名的 IPA 内——iOS 不允许从 `Documents` 加载未签名代码。

游戏库卡片上的信息全部来自启动器导入时已读到的 SMDH 元数据：游戏自己的图标、当前语言的标题、发行商和推送的游戏大小。启动器把这些元数据放进 `GameInfo.json` 与游戏数据一起推送，手机端始终不解包 ROM；旧版启动器推送的库照常可用——卡片会回退到 catalog 名称、隐藏发行商一行并显示占位图标，重新部署后即可补全。

### 图形化启动器，几乎零配置

Windows、macOS 与 Linux 都有启动器。在 Windows 与 macOS 上，导入你自有的已解密 `.3ds`/`.cci`，勾选游戏，按唯一的一键部署按钮：启动器编译 GamePack、合成不含 ROM 的基础壳 IPA、用你自己的 Apple ID 签名安装（Windows 用内置官方 Impactor/plumesign，macOS 用 Xcode 自动签名），然后只把 `GameRom.cci` + `GameInfo.json` 推送到 App 的 Documents 目录。Linux 启动器共用同一套 Avalonia 界面、引擎、便携状态与构建包格式：它用内置 plumesign-linux 签名并覆盖安装（Apple ID/2FA 在终端中），通过内置的 Linux devpush 与 usbmuxd 推送，并且内置 3dsrecomp + LLVM/LLD 23.1.7 工具链，可在本地编译 GamePack；导入匹配的 `.32a` 包时也会复用其 GamePack 与构建缓存。

启动器会把数据放在 exe/.app（或解压出的 Linux 目录）旁的便携目录，读取 ROM 的 SMDH 元数据（图标、本地化名称、发行商），检测编译硬件并自动并行 3dsrecomp，还会显示启动就绪灯与自检——缺工具时不会在部署中途静默失败。Windows 的部署是设备感知的：先读取手机已安装的 App 与游戏，已是最新则跳过；覆盖更新会保留游戏数据与存档；手机上有本机库缺失的游戏时会列出并在更新前询问——这些数据绝不会被删除。每款已构建的游戏还可以在游戏库中通过一个 **导出** 对话框导出为便携 `.32a` 构建包（可包含用户自有的游戏数据），或导出为未签名、自包含的单游戏 IPA（游戏数据内嵌在 IPA 中，已解密的 update/DLC 数据也可以携带或嵌入）以便自签安装；`.32a` 可通过标题栏的 **导入** 导回，设置页的**高级构建设置**可为下一次构建调整 AOT 优化级别、链接时优化与 fast-math。

### 游戏画面上的显示

画面铺满整屏：没有标题栏、卡片边框或游戏名。游戏运行时隐藏系统状态栏（时间、电量、信号）；App 自己在画面上的元素只有可选的 **性能参数覆盖**（默认关闭，需手动开启；开启后贴画面最顶端、默认左上，默认只显示帧率一行，帧生成时间、速度、应用内存与可用内存需逐项开启）和虚拟按键（皮肤 HOME 槽位是 **设置** 按钮，打开游戏内菜单且不可隐藏，是游戏内唯一的菜单入口）。覆盖层在 **设置 → 布局 → 性能监控 → 性能参数覆盖** 里配置：总开关、覆盖背景、六个位置之一，以及显示哪些行；旧默认组合会在升级时一次性迁移到新默认，自定义设置保留；暂停菜单的 **虚拟按键选项** 卡也能开关它。其余信息都不画在画面上：AOT 状态、渲染路径、Metal HUD 状态和各阶段帧耗时只写入设备日志与诊断报告（设置里的「关于」页仍保留运行状态摘要供排查，但不会盖在游戏上）。

设置页也已去掉旧的「Metal backend」信息行和「首次载入图形预热」开关：游戏加载完立即显示，运行库的管线缓存仍会让同一游戏的后续加载变快。Apple 自己的系统 Metal HUD 开关（GPU/FPS 浮层）自 0.1.6 起默认关闭，位于 设置 → 布局 → 性能监控。

### 实测数据

在真机 iPhone 上，**某款商业游戏**经 Windows 启动器链路运行实测约 **57–60 fps**，**AOT 100%**，**Metal GPU** 渲染；`zk_perf` 显示 GPU 每帧 4–6 ms、present 10–11 ms、屏幕回读 0。以上是维护者针对那一款游戏的实测数据；兼容性与性能因游戏而异，不作保证。

## 仓库结构

```text
docs/assets/       本 README 使用的 App 图标、hero 与预览图
.github/           问题报告与 PR 模板
ios/app/           iOS App：游戏库、游戏内菜单、触摸控制、即时存档
ios/zakuro-ios/    Zakuro iOS C ABI：GamePack 加载器、Metal presenter、性能计数
launcher/windows/  Windows 启动器（C#/Avalonia）与单文件打包
launcher/macos/    macOS 启动器（SwiftUI）、Xcode 签名安装
builder/           3ds2apple-pack：ROM 导入、SMDH 元数据、包与 GameCatalog
tools/devpush/     设备桥：usbmuxd/house_arrest/AFC 推送、安装校验
tools/winbuild/    不依赖 Apple SDK 的 LLVM/LLD GamePack 交叉构建工具
scripts/           构建、打包、发布与自检脚本
licenses/          第三方许可文本（Impactor MIT、apple-codesign MPL-2.0）
```

## 实话实说的边界

- **兼容性因游戏而异。** 部分游戏可能无法启动或渲染异常；欢迎带上 title ID 反馈——见[问题反馈与性能数据](#问题反馈与性能数据)。
- **自定义屏幕布局自 0.1.6 起走 GPU 路径。** 任意矩形、旋转与上下屏交换都由 GPU presenter 绘制；0.1.5 及更早走屏幕回读路径。自定义布局仍从下一次加载游戏起生效。
- **C 杆依赖游戏支持。** 它通过 New 3DS 摇杆 API 上报；不读取该摇杆的游戏会忽略它，用旧运行库构建的壳也不提供它。
- **国行 iPhone 首次弹出键盘时可能询问「无线数据」。** 这是 iOS 的已知系统问题：系统文本输入首次出现时（例如游戏内键盘覆盖层），UIKit 内部的听写/网络路径自检会被系统归因到 App，于是弹出「允许使用无线数据」。本应用唯一的网络请求是匿名检查 GitHub Releases 是否有新版本（**设置 → 通用 → 检查更新**，默认开启；不发送账号、令牌、统计或使用数据，也不会上传你或你的游戏的任何信息）。选*不允许*或*仅限无线局域网*即可，游戏与其它功能都不受影响——更新检查遵循该权限——重装后可能再次出现。详见 [ios/app/README.md](ios/app/README.md)。
- **旧安装与旧推送仍然兼容。** `GameInfo.json` 只新增了可选字段（schema 版本仍为 1），0.1.0 启动器推送的数据仍能校验并运行；在重新部署之前，卡片没有发行商、没有真实 SMDH 图标、也没有大小。从 0.1.0 升级上来的 App 会保留游戏库与存档。旧版启动器推送的游戏更新仍会加载：启动器在 `GameInfo.json` 中记录了更新时，App 会先校验大小与 SHA-256，不匹配会以可操作的错误拒绝；没有记录时照旧接受该文件并写入警告日志。
- **随包的 update/DLC 数据与构建绑定。** 带更新的 .32a 或单游戏 IPA 只会加载与该 GamePack 构建匹配的更新。使用 schema v2 布局的 .32a 需要导入方使用 0.6 启动器，而 v1 包与仅含 ROM 的单游戏 IPA 在旧版本上照常工作。
- **本地多人仍处于研究阶段。** 0.6.0 不提供可玩的本地无线或在线多人：早期的主机侧与模拟器可行性工作属于内部研究，不会增加面向用户的功能，也不承诺多人功能的发布时间。
- **实时摄像头同一时间只能一路。** 图片可以逐路不同，但本设备同一时间只能采集一个实体摄像头：当内置与某个外置摄像头都使用实时摄像头时，以后置摄像头为准，另一路显示空白画面。
- **Amiibo 需要自备。** App 不附带、也不下载任何 amiibo 密钥、转储或标签数据；请把自己的已解密 540 字节转储放进 `Documents/Amiibo`（`amiitool -d` 明文或 wumiibo identity-only）。App 不解密、不处理 keys，并拒绝加密零售转储；游戏写入只留在内存，转储文件不会被修改。
- **macOS 包是开发者预览。** 尚不自包含，真机安装也还未由维护者验证——真机验收征集见 [#1](https://github.com/HFYKratos/3ds2apple/issues/1)；Windows 与 Linux 包是已验证路径。
- **纹理包由用户自备，且只支持颜色 PNG。** HD 细节会下采样到原纹理尺寸，只有哈希匹配的纹理会替换——DDS/KTX 与 normal map 会被忽略。
- **只支持解密内容。** 加密 CIA 与加密游戏更新会被拒绝；启动器不做解密。
- **大型游戏的兼容性按游戏而定。** 流式加载去掉了整 ROM 的内存限制，但游戏仍必须 AOT 兼容并经过验证。
- **不提供 ROM、密钥或 BIOS。** 只支持你合法拥有并自行导出的已解密 ROM。
- **设计上没有 CPU JIT。** 正式路径是 AOT 代码 + Zakuro HLE 运行时，没有解释器兜底。

## 问题反馈与性能数据

欢迎提交 bug 与兼容性报告：从[兼容性报告模板](.github/ISSUE_TEMPLATE/compatibility-report.yml)开始（GitHub 会在 **New issue** 里提供）。请附上游戏名、16 位 title ID、区域与版本（base/update/DLC）、设备型号与 iOS 版本、使用的 3ds2apple 版本或 commit、AOT 状态、现象与复现步骤。**禁止**上传 ROM、解密密钥、BIOS/固件、生成的 C、含游戏画面的截图或录像、签名 IPA/pack、Apple 凭据或设备 UDID。

每个版本都能从 **设置 → 调试 → 诊断** 导出诊断报告：**导出日志** 会写出报告与会话日志并打开系统分享面板；**复制诊断路径** 会把报告在 `Documents/Diagnostics/…` 的路径复制到剪贴板（没有报告时先导出一份）；**复制诊断摘要** 会复制一段简短的 `key=value` 文本，可直接粘贴到 issue。游戏内菜单的 **导出日志** 仍然可用，需要帧率/卡顿计数时用它（打开菜单会暂停帧循环）；设置页导出同样包含完整会话日志。每次导出都会写入 App 容器的 `Documents/Diagnostics/<时间戳>.txt`（保留最近 5 份）；该目录可在「文件」App 的「我的 iPhone → 3ds2apple → Diagnostics」看到，也可以用设备桥通过 USB 拉取：

```bash
devpush ls  --bundle-id com.kratos.3ds2apple --remote Documents/Diagnostics
devpush get --bundle-id com.kratos.3ds2apple --remote Documents/Diagnostics/<时间戳>.txt --local diagnostics.txt
```

报告里包含 App 版本与 bundle、设备型号代码（例如 `iPhone10,3`）与 iOS build、GPU 名称、AOT 证明（`aot_percent`、`aot_fallbacks`）、渲染路径、帧率上限/快进/渲染分辨率设置、各阶段帧耗时、已安装皮肤、设置以及两次会话的 App 日志——不含 Apple ID、UDID、序列号、vendor identifier 或个性化设备名。0.1.1 起还会记录卡顿（`>33.3 ms` 帧）与严重卡顿（`>100 ms`）计数、每分钟次数、最差帧、按阶段归因和最近 20 条尖峰事件。如果是卡顿反馈（例如「大部分时间 57–60 fps 但偶发卡顿」），再说明发生的时机与场景（游戏 + 场景/菜单）、第二次运行是否更顺，以及使用的启动器链路与设置。**请附上诊断文件**——计数与尖峰就是测量数据，没有文件的卡顿反馈通常只会被要求补上文件。

有 Mac + iPhone/iPad 的验证者尤其欢迎：[macOS 真机验收模板](.github/ISSUE_TEMPLATE/macos-acceptance.yml)会按 [launcher/macos/README.md](launcher/macos/README.md#real-device-acceptance) 的清单逐项收集结果（Xcode 签名、`devicectl` 安装、`devpush` 推送）。

## 贡献与发布

- [CONTRIBUTING.md](CONTRIBUTING.md) —— 贡献规则、问题反馈与发布规范。
- [问题模板](.github/ISSUE_TEMPLATE) —— 兼容性报告与 macOS 真机验收清单。
- [LICENSE](LICENSE) —— Apache-2.0。
- [THIRD_PARTY.md](THIRD_PARTY.md) 与 [NOTICE](NOTICE) —— 第三方组件与法律声明。

## 致谢

3ds2apple 建立在开源工作之上：**Zakuro**（MIT，HLE 运行时与 PICA200 渲染器）、**3dsrecomp**（MIT，静态重编译器）、**MoltenVK**（Apache-2.0，Vulkan on Metal）、**Impactor**（MIT）与 **apple-codesign**（MPL-2.0，Windows 签名）、**pocket-native**（MIT，iOS 原生移植参考），以及 LLVM 项目的编译工具链。也感谢所有在真机上测试构建的人。

## 许可证与法律

3ds2apple 使用 **Apache-2.0** 许可（见 [LICENSE](LICENSE)）。它不含任何 Nintendo ROM、解密密钥、BIOS、系统文件、游戏资源或游戏画面截图，也不提供 ROM 下载或盗版支持。请只使用你合法拥有并自行导出的游戏。3ds2apple 与 Nintendo、Apple 均无关联、未获赞助或背书。

第三方组件及许可见 [THIRD_PARTY.md](THIRD_PARTY.md) 与 [NOTICE](NOTICE)。Windows 启动器原样内置官方 Impactor v2.7.3 + plumesign 发布文件（MIT；其中内嵌的 apple-codesign 0.29.0 为 MPL-2.0），许可文本保存在 [licenses/impactor](licenses/impactor)；macOS 启动器改用 Xcode 签名，不内置 Impactor。iOS 壳模板与 macOS 启动器内嵌未修改的 MoltenVK 1.4.2 框架（Apache-2.0）。GPL 项目仅作为架构参考阅读，不复制其代码或文本，也不会随包分发。
