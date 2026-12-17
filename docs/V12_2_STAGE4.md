# V12.2 stage 4 implementation contract

Follow V12_2_0_MASTER_PLAN and the N-38, N-30 and N-31 task cards in V12_2_0_FULL_IMPLEMENTATION_PLAN. Use the existing gallery sheets, tokens, renderers and local stores. Keep default appearance and existing exports. No cloud services, additional permissions or language switch.

1. N-38. Reuse an existing export surface for a year or all-time book. Select only public locally available originals and associated public stories, recheck eligibility during export. Encode 2400 x 1800 PNG spreads at 300 DPI serially with deterministic disposal, cancellation and honest partial counts. Verify dimensions, privacy, empty and sparse sets, order, errors and stopping before the next spread.
2. N-30. Respect system high contrast and persist an optional local override. Verify secondary contrast >= 4.5 across six themes and default behavior. Expose actionable Chinese semantics for flip, audio, map, triage and ordering and exclude private content.
3. N-31. Exercise compact and scaled surfaces per task card including book. Fix observed failures locally and preserve default layouts. Verify reachable actions, scrolling and resizing without overflow.
4. Verify static analysis, focused and full tests. Track physical TalkBack, 12-page memory delta <= 45 MiB, device frame pacing, temperature and actual print quality separately.

## 2026-12-17 联调验收记录

代码 09802c3，基线 520fb32。开发分支 feat/v12.0。测试报告和日志索引留在项目内。

| 检查 | 结果 |
| --- | --- |
| N-38 纪念书 | 百事志和里程碑原导出面板均可打开、返回并继续旧版长卡操作。今年按打卡日期收录，允许用往年照片。手动勾选后才印打卡备注。缺失原图跳过，撤权停止后续写入。 |
| N-38 成图 | 测试夹具逐张解码 10 张 2400 × 1800 PNG，检查 300 DPI、页序、封面、故事、声纹、释放和取消。另用 4000 × 3000 合成图跑 12 页，存活的 Flutter 图像句柄按 RGBA 估算峰值 27,000,000 字节。未计编码器、原生缓存、GPU 和进程总开销。 |
| N-30 读屏与加清 | 通过语义动作验证正反翻面、私语隔离、留声播放与进度、地图、双人挑图、相册重排及首页控件。六套色板在四种基础表面的辅助文字达到 4.5 比 1。修复十处页面和组件的输入提示二次降透明度，实际档案提示测试通过。 |
| N-31 小窗 | 复用 24 页面场景，覆盖 320 × 420 的 1.75 倍、360 × 360 的 1.5 倍与 390 × 844 的 2 倍字号。验证共管和胶囊页签、纪念书保存与关闭等操作。未遍历每个弹层的所有操作。 |
| 自动回归 | 隔离副本 Flutter 静态分析无问题，flutter test --no-pub -j 3 共 1,322 项通过，零失败和跳过。万图分析中位数 15.48 毫秒。Android 单元测试 66 项通过。六套原生回归合计 760 条断言通过。 |

本地日志位于 build/stage4-isolated.log、build/stage4-isolated-analysis.log、build/stage4-gradle.log、build/stage4-qa5223.log、build/stage4-verify5223.log 和 build/n38-peak.log。截图使用项目图标和测试字体，不能判断实际照片的印刷效果。

### 在手机上检查

1. 覆盖升级，核对旧相册、配对和留声。不要卸载原应用。若签名不一致，停止安装。
2. 在恋爱百事志或我们的里程碑中打开原导出面板，选择周年实体纪念书。分别试今年、全部时光和打卡备注。准备含合照、语音、去年的旧照和今年无图打卡的样本。
3. 导出 12 张，取消一次再重试。检查相册里的页码、方向、装订中缝、声纹位置、文字边缘和取消后的文件数量。隐藏照片及未揭晓内容不应出现。使用 Android 内存分析工具确认图像峰值增量不超过 45 MB。
4. 开启 TalkBack，依次打开相册和照片、翻面、听留声、快进、返回正面，确认不会朗读隐藏私语。再测试地图、挑图和重排。分别切换系统高对比度与应用内字迹加清。
5. 最大字号下开启分屏并连续拖动分隔条。检查保存、返回、筛选和切换控件可触达，测量帧耗时、温升和耗电。

ADB 无设备，以上设备项目及上一阶段双机体验尚未验收。跨模型完整终审、低配独立复跑、全站逐元素对比度与 G-7 设备指标仍待确认。第二阶段记录的 N-12 大文件同步耗时未在本阶段解决。按 C1 范围，全站三语切换留后。

### 第四阶段候选包

版本 12.2.0，构建号 5223，arm64-v8a，35,365,419 字节。QA v2 沿用原测试签名。三个合并清单各 17 项权限。92 个受检文件、60 个必需类、后台数据库构造方法、离线识字资源及旧传输组件排除检查通过。复制到桌面 12.0 后再次核对 SHA-256 一致。

`f2bd74bc56dd9383b2b1ea289393ec9fa9a7911caa6f5f2d63ed60c0695e4c75`
