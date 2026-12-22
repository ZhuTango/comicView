# 漫卷

漫卷是面向 iPad 的漫画、电子书和影音阅读器，支持离线朗读和逐句高亮，读书和听书共用本机的段落进度。最低系统版本为 iPadOS 18。

## 从源码构建

仓库包含应用源码、Xcode 工程、测试、模型转换脚本和第三方许可。离线模型、播放器框架、字幕字体和安装包保存在本地。首次构建前，从已有的完整漫卷项目复制以下资源。在新检出的仓库根目录执行，`SOURCE` 指向已有项目的根目录。

```sh
SOURCE="/path/to/complete/comicView"
cp -R "$SOURCE"/Vendor/{FishMac,Kokoro,Qwen,SubtitleFonts,MobileVLCKit.xcframework,onnxruntime.xcframework,sherpa-onnx.xcframework} Vendor/
cp -R "$SOURCE"/ComicView/{Firefly,QwenDecoder}.mlpackage ComicView/
```

用 Xcode 打开 `ComicView.xcodeproj`，选择自己的开发团队和目标 iPad。工程已锁定 UnrarKit 版本。需要重新生成工程时，先在 `project.yml` 中设置开发团队，再执行 `xcodegen generate`。依赖来源与许可见 [Vendor/Notices](Vendor/Notices)，离线语音的转换步骤见下文。

## 在 iPad 上更新

连接 iPad，在 Mac 的项目目录执行：

```sh
./scripts/hot-update
```

命令先编译并安装一次，之后监听 `ComicView/` 下的 Swift 源码、头文件、图片等资源以及 `project.yml`。保存后会重新生成 Xcode 工程，编译、签名并覆盖安装到同一台 iPad，然后重开「漫卷」。漫画和已保存的阅读进度会保留。按 Ctrl+C 停止。

需要 Mac 已装好 Xcode 和 XcodeGen，iPad 已与 Mac 配对并开启开发者模式。连接中断时会重试安装，锁屏时会在解锁后重试启动。编译失败时，终端会显示日志路径，修好并保存后会重新编译。

```sh
./scripts/hot-update --once
./scripts/hot-update --device <iPad-UDID>
```

## 漫画横图分屏

竖屏时，宽大于高的漫画图片会从中间分成两页，默认先右后左。点画面中央，再点「全屏」左侧的顺序按钮即可切换，漫卷会记住选择。也可在「阅读设置 → 横图阅读顺序」中修改。此设置对左右翻页和上下滚动都生效，独立于「从右向左翻页」手势。横屏时整张显示，转回竖屏可继续读原来的半页。页码和跳页按原图计算，分屏不修改原文件。

在已安装 Debug 版的专用 iPad 模拟器上运行 `scripts/spread-fixture <UDID>`（需要 Python 3 和 Pillow），可生成 SplitFixture 样本，供 ReaderTests 的 testPortraitSpread、testReverseSpread 和 testContinuousSpread 使用。

## 第 17 版使用说明

- **隐藏本机内容** 长按单卷漫画、电子书、有声书或「影视 → 本地」中的视频，选择「隐藏」。在「首页 → 设置 → 本机资料库」长按「漫画」一秒进入「已隐藏」。点标题直接阅读或播放，点「完成」或切到后台会退出，隐藏播放也会停止。选「取消隐藏」并确认后才会恢复显示。此功能仅在漫卷中隐藏，不加密文件，也不影响独立的在线收藏和观看记录。

- **首页**可以搜索本机漫画、书籍、影音和已收藏影片。漫画仍沿用原有目录和进度。其他文件通过各分区右上角的加号从「文件」导入，拷贝至应用的 Application Support/Media。长按本机卡片可收藏、分享或删除副本。
- **读书**支持无加密 EPUB、TXT、Markdown 纯文字和 PDF。点正文收起或显示工具栏，长按段落添加笔记、复制或开始听书。排版面板可切换左右翻页和横屏双栏。PDF 默认显示原版，可切换文字模式，扫描件不含 OCR。EPUB 按书脊顺序解析 XHTML 和常用图片，使用统一排版，解压后所读资源合计上限 128 MB。
- **听书**支持导入的音频和电子书离线朗读。朗读电子书时，正文沿用阅读页的字体、字号、字距、行距、页边距、缩进和主题。正在播放的句子高亮显示，暂停时保留高亮。手动滚动可以翻看前后文，声音继续播放，点「回到朗读位置」恢复自动跟随。拖动进度条松手后跳到指定段落，也可从目录选章。点顶部的书本图标暂停并切换到阅读，点「收起」则继续播放。电子书按段落保存进度，单独音频按时间保存进度，没有原文时显示封面播放器。
- **视频全屏** 在本机和在线播放器右上角点双箭头，隐藏标题栏并保留画面比例。退出按钮会在 3 秒后隐藏，轻点画面即可再次显示，点它恢复选集和关闭按钮。
- **影视**直接访问 i4K，搜索与选集无需登录。账号页在右上角。原服务登录及取址会通过明文 HTTP 将凭据放在请求参数中，仅在知情同意后使用，退出登录会清除钥匙串记录。在线媒体需使用 HTTPS。MKV、TS 和直连模式中标记 60fps 的片源会启用 MobileVLCKit 兼容播放。系统播放器解码失败或超时也会自动切换。兼容播放器支持切集、续播、进度拖动、双击、倍速、音轨和内嵌字幕选择。选集页可筛选、反序、逐集或批量下载。选集页或播放器顶部的「直连」菜单可开启「本机缓存加速」，适用于 MP4 和 i4K 在线片源。默认关闭并记住选择。开启后按 1 MiB 分段，最多保留 32 MiB，退出或切集后释放。非蜂窝、非计费且未启用低数据模式的网络可预读后两段。加速失败时自动尝试直连。此功能不需要额外云盘授权，也不会转存到云盘。只下载有权保存的内容。下载完成后进入「本地」。播放画面两侧双击快进快退，中间双击暂停，系统播放器可长按临时二倍速。

- **阿里云盘授权（可选）** 登录 i4K 后进入「影视 → i4K 账号 → 阿里云盘授权」。本次同意后手动获取 OpenToken 二维码，使用手机扫码并核对授权对象，再手动提交。i4K 通过明文 HTTP 传输账号和二维码会话，可能被截取或替换。退出本页只清理本地会话，已授予权限请在阿里云盘中撤销。未集成普通 Token 的明文上传，若需设置第一步请在原 i4K 完成。

## 开发与验证

电子书在导入时生成段落索引。旧书第一次打开时会在后台转换，保留原有的 `lines.json`、段落编号、进度与笔记。阅读时按需解码正文，左右翻页使用已记录的段落长度排版。全文搜索在输入暂停后执行，更改关键词或退出目录会取消上次搜索。离线语音模型在开始朗读时加载。

竖向滚动时单独跟踪屏幕顶部的段落，停稳后再更新工具栏和保存进度，避免每跨过一段就重新计算整页。返回、收藏、开始朗读或应用切到后台时也会同步当前段落。

在资料库为空的专用模拟器运行 `LARGE_BOOK=1 scripts/media-fixtures <UDID>` 可额外生成 300 章、6 万段正文的「长篇样本」。首次启动加 `-sampleMedia` 并等导入完成。运行 `BookLinesTests` 和 `MediaTests/testLargeBook` 可验证旧书转换、长篇搜索、书签、续读及双向翻页。`MediaTests/testVerticalScrollResume` 在书中段连续快速上滑，记录滚动耗时及 CPU 开销，再反向下滑并核对重开后的可见段落。

兼容播放依赖 Vendor/MobileVLCKit.xcframework，使用 Xcode 的 Embed & Sign，来源和 LGPL 许可见 Vendor/Notices。运行 scripts/playback-fixture 后执行 PlaybackTests/testMatroskaPlayback 可验证带音轨的 MKV 播放和暂停恢复。

本机语音依赖和模型放在 Vendor，版本及来源见 Vendor/Notices。工程由 project.yml 生成。测试时启动一个专用 iPad 模拟器，安装一次 Debug App，再执行以下命令。样本脚本需要 ffmpeg、cupsfilter 和 Python 3，只向模拟器的 Documents/MediaFixtures 写入合成素材。仅在新增资料库为空且 Debug 启动参数包含 -sampleMedia 时才会读取这些样本。

```sh
xcodegen generate
scripts/media-fixtures
xcodebuild -project ComicView.xcodeproj -scheme ComicView -destination "platform=iOS Simulator,id=<UDID>" -parallel-testing-enabled NO test
```

漫画回归需要预置对应漫画样本。运行 `scripts/playback-fixture --hev1` 后执行 `PlaybackTests/testRangePlayback` 可验证带 AAC 音轨的 HEVC 在线选集。测试要求画面尺寸非零且播放时间推进。运行 `PlaybackTests/testCachedPlayback` 可验证缓存模式。给服务加 `--reject-cache` 可测试分段请求被拒后的直连回退。去掉 `--hev1` 可验证普通 MP4。默认影视联网测试会搜索「三体」，检查选集与登录界面，不会提交账号、请求播放链接或发起下载。

模拟器的 `PlaybackTests/testCloudOptIn` 需要未登录的测试环境。该测试使用预览账号请求真实二维码，取消同意后检查二维码已清除，不提交绑定。

### 本机离线朗读

在听书页点当前音色可切换模型，切换后从本段开头朗读。语速可调至 0.8–1.25 倍。朗读按句合成，跳过不含汉字或数字的独立句。超长句按从句或完整字符拆成多个短音频，每段音频都保留原文的整句范围。播放开始时才更新高亮。按顺序最多预生成 6 个音频片段，音频缓存上限 32 段或 20 MiB。

`MediaTests/testListeningHighlightsSentences` 验证同段换句、暂停浏览和回到朗读位置。`MediaTests/testListeningLargeBook` 使用「长篇样本」验证深色模式、横屏和跨段跳转。

- Kokoro 1.1 中文 INT8 使用 sherpa-onnx 2.0.4 和 ONNX Runtime 1.28.2，CPU 双线程，语速 1，停顿系数 0.2，音色 ID 为 3、20、60、58。长句按 120 个 UTF-16 单元的输入上限优先在标点处切分，避免超出模型的音素窗口。使用与 Mac 试听一致的 RMS、峰值和增益上限。下载地址及校验值见 Vendor/Notices/Kokoro.txt。
- Fish Speech 1.5 使用醒木的 Serena 和 Uncle_Fu 参考音及文本。FP16 权重、温度 0.7、top-p 0.7、重复惩罚 1.5、窗口 16，每段最多生成 1024 帧。按上游规则以 150 个 UTF-8 字节打包，段内延续语境，剩余窗口不足时重新从参考音开始。C++ 自回归推理、Core ML Firefly 解码后按 Hann 窗 sinc 从 44.1 kHz 重采样到 24 kHz，不额外做分句增益。与 Mac 的 PyTorch 实现存在数值、随机采样及长段历史上下文差异。仅限非商业用途，许可见 Vendor/Notices/FishSpeech.txt。

重新生成 Fish 权重和两组前缀时使用 Mac 醒木的 Fish 1.5 环境和参考音目录。保留已转换的 Firefly.mlpackage 和 fsq.bin。

```sh
export LISTENBOOK_ENGINE_DIR="$HOME/Library/Application Support/ListenBook/Engines/fishspeech"
export PYTHONPATH="$LISTENBOOK_ENGINE_DIR/upstream"
PY="$LISTENBOOK_ENGINE_DIR/venv/bin/python"
"$PY" scripts/convert-fish.py "$LISTENBOOK_ENGINE_DIR/model" Vendor/FishMac ar
"$PY" scripts/fish/mac-prompts.py ../listenBook/Engines
clang++ -std=c++17 -O3 -ffast-math -fblocks scripts/fish/prefix.cpp -o /tmp/fish-prefix
/tmp/fish-prefix
xcodegen generate
```

模拟器准备好样本后，可运行 MediaTests/testAudioVideo 和 PlaybackTests/testKokoroSpeech 验证全屏和换声。启动 scripts/playback-fixture 后可运行 PlaybackTests/testMatroskaPlayback 验证 MKV 全屏。

兼容播放器优先选择中文轨道，使用随应用分发的 Noto Sans CJK SC 渲染文本字幕，许可见 Vendor/Notices/NotoSansCJK-OFL.txt。图像字幕及已压入画面的字幕由片源决定。

SRT 等文本字幕使用随包注册的中文字体。ASS/SSA 的 libass 渲染器另有私有字体目录，缺字时匹配其 Apple 平台默认回退族名。ComicViewCJK.otf 仅用于这个目录，不注册到系统。重新生成时安装 fonttools 后运行 `python3 scripts/subtitle-font.py`。
