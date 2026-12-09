# Super Thread 封面包边预览

在仓库根目录构建并打开独立的 macOS 窗口。

```sh
python3 demos/super-thread-cover-rim/build.py --open
```

下次可直接打开 `.build/super-thread-cover-rim/SuperThreadCoverRim.app`。

两侧以 320 × 408 pt 展示同一张带封面的原生 Super Thread 卡片。浅色和深色均使用无染色 Regular 玻璃。封面在顶部和左右各内收 6 pt，按原比例缩放。露出的区域与底部正文共用一块连续的原生玻璃，四个外角沿用整卡的 22 pt 半径。两部分交界处直接换底色，44 pt emoji 徽章继续使用自己的 Clear 玻璃材质。

更新时间的字号和浅色、深色用色见[总览封面与文字规范](../../design/overview.md#cover-dimensions-and-ownership)。检查时可对照标题、时间笔画和时间旁边的玻璃底色。拉伸窗口会增加留白，保持卡片原尺寸。

卡片、封面和徽章由原生 Report 组件绘制，内容来自[轮播 Demo 的 fixture](../super-thread-carousel/ReportFixture.swift)。预览仅使用内存数据。
