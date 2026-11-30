# Cesium Effects Lab

一个可扩展的 Cesium 特效实验项目。使用 **Cesium 1.146.0**（初始化时从 npm 查询的最新稳定版本）、Vite 8 和 TypeScript。第一个特效是三维 LBM 龙卷风。

当前默认进入“全球天空”，包含独立的 [Hillaire LUT 大气](docs/atmosphere.md) 、[Nubis 主线分层云](docs/global-clouds.md) 与 [自然水云对照](docs/water-clouds.md)。大气接入 Cesium Clock，带可调太阳视大小、光晕与月相；云层支持地面、穿云和太空观察。左侧“观察场景”可返回 LBM 龙卷风，或通过 `/?effect=tornado` 直接打开。Cesium 默认天空大气、地面大气和雾已关闭。

## 启动

需要 Node.js **22.12+** 或 **24+**。

```bash
npm install
npm run dev
```

打开终端提示的地址，默认是 http://127.0.0.1:5173/ 。首次启动会自动复制 Cesium Workers、Assets、Widgets 和 ThirdParty 到 `public/cesium/`。这些生成文件不需要提交。

项目已留下 `.env`：

```dotenv
VITE_CESIUM_ION_TOKEN=
```

在等号后填写 [Cesium ion Access Token](https://ion.cesium.com/tokens)，然后**重启开发服务器**。生产部署需要重新构建。`.env` 已被 Git 忽略；新克隆项目可以复制 `.env.example`。

不填 Token 也能使用本地 Natural Earth 底图、实验网格和全部龙卷风功能。填写有效 Token 后，右上角可切换「卫星影像 · ion」。影像需要联网及对应 ion 资源权限。当前基础场景使用 WGS84 椭球地表，没有默认加载真实高程。

`VITE_` 变量会进入浏览器构建产物：这里应使用允许公开给前端、限制来源和资源权限的 ion Token，不要填写服务端密钥。

## 天空与云层

默认显示「Nubis 主线 · 体素分层云」：主云使用 Worker 烘焙的 128³ 三维密度与内部深度，结合日月内部散射和近景侵蚀；主云层可选天气混合、层云、层积云、积云，另有独立的高层卷云。可调各层高度、云量和风速，用「两层之间／卷云上方」观察分布。在「云层实现 · A/B 对比」中切换到水云方法对照；「白昼对比／月夜对比」加载固定场景。两种方案共用日月散射，比较主云形态时可将卷云云量设为 0。详见 [全球云说明](docs/global-clouds.md)。

- 编辑 UTC 时间或播放 Cesium Clock，太阳、月亮、地表和云光照同步变化。
- 「散射与日月参数」中可调整大气介质、曝光、日月视大小和月面亮度；1× 为真实视直径，默认太阳 2.8×、月亮 2.2× 为可调视觉增强。
- 全球云支持云量、密度、云底/厚度、风速、边缘细节和可复现的天气种子；提供三档画质与云下/云中/云上/全球机位。全球分布使用球面天气场，近景细节经过坐标扭曲以减少平铺；云的线性辐亮度与大气 LUT 联合合成。
- 风按真实秒推进，驱动平流、云顶剪切与内部形态演化，支持单独暂停；在全球天空中按空格暂停/继续风场。水云使用独立的 64³ 多尺度胞状噪声及 mip，贯穿云层的区域空隙避免默认云下视角被连续云底封住。
- 天空和云均可独立开关；切回龙卷风时默认关闭全球云。

### 神经云光照演示

在同一个开发服务打开 `/neural-cloud.html`。页面提供七个固定机位、太阳仰角滑杆、原解析和神经 B 切换，以及同机位的实画截帧和 WebGL2 GPU 计时。首次切到 B 会编译着色器，编译失败时页面会尝试恢复原解析光照。计时在同一预热程序内切换光照，每个方案分别收集整帧和云通道 GPU 查询。

B 用于可解析水云，远景统计云和高层冰云沿用现有光照。消光、角度、相函数诊断分别用 RGB 表示中心消光、视线和太阳夹角的余弦、归一化双瓣 HG。太阳路径诊断的红色表示进入 8 km 外，绿色表示路径长度，蓝色表示 8–32 km 光学深度。

「对照 B 精细 / 粗采样」在同一机位测量两种特征采集。粗采样保留 0–2 km 的精细太阳查询，关闭 2–32 km、垂直和近距特征查询中的高频侵蚀。2–32 km 的查询足迹至少为步长的四分之一。「近远景混合」诊断的红色表示远景统计权重，绿色表示含有混合段。

## 龙卷风使用

- 六个滑块：旋转强度、上升气流、湍流扰动、烟雾浓度、漏斗宽度、风暴高度。
- 三个预设：经典漏斗、强风暴、轻烟涡流；应用预设会重建流场。
- 三档画质：调整三维网格、体积采样步数和渲染分辨率，切换时重建 Worker 与纹理。
- 底部播放键 / 空格：暂停与继续。暂停同时冻结 LBM 步进和烟雾细节动画。
- 重置键：保留当前参数，重新初始化流场；「恢复默认」重置参数。
- 右侧：定位、环绕观察、放大/缩小、距离参考圈、地球总览。
- 默认进入「3:42 · 云冠近景」；标题下的同名按钮可返回这个机位，右侧定位键切换到整体侧视。
- 顶部特效开关：关闭绘制及后续模拟调度，重新开启保留当前状态。
- 页面隐藏时停止调度模拟；特效销毁时释放 Worker、纹理、后处理阶段及事件监听。

视点固定在美国俄克拉荷马附近（35.46° N, 97.52° W）；位置定义在特效的 `config.ts`。高度为渲染空间尺度，流体参数为无量纲参数，并非实测气象数据。

## 项目结构

```text
src/
  scene/
    createScene.ts           # Cesium Viewer、底图、地面网格、场景配置
    DynamicTexture.ts        # 动态 GPU 纹理适配，隔离 Cesium 内部 API
  effects/
    types.ts                 # 特效生命周期契约
    registry.ts              # 特效目录与工厂注册表
    lbm-tornado/
      config.ts              # 参数、质量档位、Worker 消息协议
      TornadoEffect.ts       # 特效入口，调度与资源生命周期
      LbmSolver.ts           # 独立于 Cesium 的 D3Q19 流体求解器
      simulation.worker.ts   # Worker 中计算并传输密度场
      VolumeRenderer.ts      # 坐标转换、纹理上传、体积阶段
      NoiseVolume.ts         # 可重复采样的四通道三维云噪声
      shaders/volume.frag.glsl
  ui/icons.ts
  main.ts                    # 实验室界面与交互
  style.css
tests/lbm.test.ts
```

新增特效时，在 `src/effects/<effect-id>/` 创建目录，实现 `SceneEffect` 的 `mount / setEnabled / setPaused / reset / focus / destroy`，然后在 `registry.ts` 注册工厂和描述。特效自身负责创建与释放资源，不要销毁共用 Viewer。大气与两种云分别位于 `hillaire-atmosphere/`、`global-clouds/`、`water-clouds/`；界面接入独立的 `EnvironmentPanel` 和 `CloudPanel`。`scene/CloudNoise.ts` 共享确定性噪声数据，GPU 纹理由各 effect 独立持有。可以直接在其他 Cesium 应用中实例化这些 effect 并挂载，不依赖此界面。

```ts
const tornado = new TornadoEffect();
tornado.mount({ viewer, onStatus: console.info });
tornado.focus();
tornado.updateParameters({ swirl: 1.5 });
// 使用结束时
tornado.destroy();
```

## LBM 与渲染实现

参考：[凹凸鑫巴「加了 LBM 终于成完美陀螺龙卷了」](https://www.bilibili.com/video/BV13WMB6SEEf/?t=222)。本轮以用户选定的 **3:42** 大尺度云冠近景为方向，将体积域扩大至 7.2 km，增加环形云冠、中心空腔、起伏云沿与近景机位。代码独立实现，没有使用或转载视频素材。视频相似度尚未有可复现的量化结果，不能据此宣称误差小于 5%。

1. **真实三维 LBM 流场**：D3Q19 的 19 个分布函数，pull streaming，BGK 碰撞与 Guo 外力。`tau = 0.64`，底部采用反弹边界，侧面和顶部为密度 1 的平衡态储库。
2. **受控涡旋**：径向汇聚、切向旋转、中心上升流与时变扰动作为外力驱动。漏斗、云冠和尘雾是持续凝结/注入源，初始场预填充以便立即观察。
3. **烟雾输运**：用 LBM 求出的速度场做三线性半拉格朗日标量平流，并结合耗散与凝结源。为适合实时视觉展示，标量使用 3 倍输运系数。
4. **GPU 体积渲染**：RGBA8 二维 atlas 的 R 通道保存密度，G 通道保存 Worker 单次方向扫描生成的光学深度。使用半 texel 寻址、ENU 包围盒求交、前向透明度累积和提前终止，并用 Cesium 场景深度裁剪。缓存自遮蔽避免每个视线采样点再次追踪阴影射线。
5. **云体细节**：一次性生成 48³ RGBA 周期性 Worley / value-noise 纹理（约 432 KiB），WebGL 2 三线性采样。大尺度侵蚀、细节扰动、局部光照梯度和有界差分剪切形成翻卷云层；剪切幅度有界，避免运行越久越被拉成细密同心圆。缓存噪声复用于画质切换。
6. **主线程与 Worker 分离**：每次最多一个在途计算请求，transferable 传输密度和光照 atlas；主线程仅在收到新帧时上传纹理。程序化细节在渲染端平滑动画。

这是一套**受艺术参数控制的实时视觉流体特效**：包含实际 LBM 求解，但不是气象级数值预测，也不等同于视频的 UE 原工程或全 GPU 高分辨率求解。渲染高度独立缩放；噪声细节与云形凝结源用于改善浏览器端低分辨率网格的外观。半透明物体之间不保证精确排序，体积阴影目前只做自遮蔽，不向地表投射真实阴影。

`DynamicTexture.ts` 使用了 Cesium 导出但未写入公开 TypeScript 声明的 `Texture`、`Texture3D` 与 Scene context。兼容边界集中于此文件，升级 Cesium 时需实际检查纹理上传、GLSL 编译和深度遮挡。版本使用精确锁定和 `package-lock.json`，避免自动升级破坏渲染。

## 验证与构建

```bash
npm test        # D3Q19 守恒矩、静止态、涡旋/上升流、极端参数、atlas 与重置
npm run build  # TypeScript 检查 + 生产构建
npm run preview
```

将 `dist/` 部署到静态 HTTP 服务即可，支持相对路径。不要通过 `file://` 双击打开，Worker 和 Cesium 资源需要 HTTP。Cesium 的引擎 bundle 较大，建议服务器开启 gzip/Brotli。

性能取决于 GPU、浏览器分辨率和选择的画质；面板显示真实渲染 FPS 和最近一次 Worker 批次耗时。低性能设备优先选择「流畅」。

使用 `/?benchmark` 打开可见的 10 秒性能采样工具（先预热 2 秒），分别记录帧间隔、CPU 提交时间和 GPU timer query 时间，以及所有特效状态和相机。没有 GPU 计时扩展时显示不可用；页面进入后台时取消测量。默认进入全球天空；龙卷风使用 `/?effect=tornado&benchmark`。[龙卷风验证记录](docs/tornado-validation.md) 和 [云方案/验证记录](docs/global-clouds.md) 包含本机测量与边界。

## 许可与提交

代码采用 [MIT License](LICENSE)。Cesium 及其他依赖保留各自许可证。仓库地址为 https://github.com/SilverStr1ng/cesium-effects.git，提交采用 Angular 风格：`type(scope): description`。`.env` 保留在本地，仓库仅提供空值模板 `.env.example`。
