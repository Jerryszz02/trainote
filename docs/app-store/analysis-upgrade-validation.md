# Trainote 分析升级验证记录

2027 年 1 月 1 日，以 `a7289ca` 为基线，工程候选提交为 `3dfc3b3`。以下为本地工程验证，未合并、签名、提交商店或发布网页。旧版本的审核记录、截图和远端检查不能用作本次发布证明。

## 已接通的路径

| 范围 | 行为与验证 |
| --- | --- |
| 记餐与迁移 | 通过字段来源区分未填、明确零、手填、计算和旧值。手填热量优先，清除后仅在三项齐全时恢复 4/4/9 计算。回归覆盖 13 天各 2,300 kcal 加 1 条只有名称的旧记录、复制、改餐、旧库升级重开、备份 v1–v3 和目标历史。45 个 SR Legacy 条目使用自定的双语别名和默认份量，品牌及中餐覆盖有限。 |
| 动作与恢复 | 1,324 个动作、29 个细分区域、11 个旧主区域。历史对照、负荷分类和限制优先级有自动检查。文本映射待专业复核。两份合成历史中只有一份产生可比样本，共三对，未使用真实参与者数据。没有候选同时通过误差和误判门槛，保留生产疲劳曲线。详见[分组和对照](../../TrainoteTests/RecoveryFixtures/README.md)。 |
| 健康与建议 | 模拟重复训练、解除关联、按类型选择来源、跨周暂停及撤回建议资格。跑步与骑行只在训练时段和项目均相符时关联，混合项目不按单一有氧训练合并。步数和活动能量仅在同来源、对应日期比较。仅有大类和时长的记录不会生成力量组。导入方须提供具体动作名称，精确匹配失败时只对能安全缩小到目录候选的词序变体尝试本机辅助，每次前台同步最多两个名称。未确认适用性或选择特殊需求时保留事实和手动目标。 |
| 日报和周报 | 首页简报及上一个完整自然周共用带日期的本机事实。周一启动或下次进入前台补算。自动智能周报单独选择，按周、数据、偏好及动作语义去重。验证跨年、夏令时、仅填热量、周中改变目标、此前四周基线、备注伪指令、关闭与跨启动去重。基础统计只包含已记录数值的日期，不代表完整摄入。 |
| 备注与点评 | 仅在本机匹配少量完整短语，如“出差”“疲惫”“晚餐较晚”。模型只能接触主题。关闭后取消在途任务，隐藏相关历史。已保存的原始记录保留。每条点评只可组合一至两句有事实支持的双语句子，未开放任意文本。语法已排除重复句，持久化时仍验证来源，缺乏支持时省略点评。 |

## 可复现检查

准备项目原有的本地引擎与 Qwen 文件，使用 [模型清单](../../Models/manifest.json) 核对摘要。仅包含引擎的 CI 构建会跳过依赖随包权重的实跑用例。不得将个人数据库、模型权重、派生包和照片放入版本库。

```sh
python3 Scripts/audit_tracking_modes.py
python3 TrainoteTests/RecoveryFixtures/generate_muscle_map.py
python3 -m unittest discover -s Scripts/localization -p 'test_*.py'
python3 Scripts/localization/build_catalog.py --check
python3 Scripts/on-device-ai/evaluate.py --models q4
python3 Scripts/on-device-ai/evaluate.py --models q4 --stress
xcodebuild -project Trainote.xcodeproj -scheme Trainote -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO -testLanguage zh-Hans -testRegion CN -only-testing:TrainoteTests CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Trainote.xcodeproj -scheme Trainote -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO -testLanguage en -testRegion US -only-testing:TrainoteTests CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Trainote.xcodeproj -scheme Trainote -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO -testLanguage zh-Hans -testRegion CN -only-testing:TrainoteUITests/TrendAdoptionUITests -only-testing:TrainoteUITests/HealthAdviceReportsUITests/testTodayOpensLastFullWeekAndNotesAreIndependent CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Trainote.xcodeproj -scheme Trainote -configuration Release -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" CODE_SIGNING_ALLOWED=NO archive
python3 Scripts/verify_store_materials.py --screenshots docs/app-store/screenshots --app "$ARCHIVE/Products/Applications/Trainote.app"
```

- Qwen3-0.6B Q4_K_M 在 Mac 上跑原有选择任务，32/32 通过格式、必选事实和操作要求，生成耗时中位数 0.42 秒。另有 8 个压力样例，4 个生成、2 个超过上下文预算、2 个超出必需输入预算。后四个回退规则。模拟器另用真实权重覆盖从报告到受限点评的路径。现有样本无法证明长期个性化、表达多样性或真机速度。
- 候选提交的 iOS 27.3 模拟器简体中文和英文各跑 390 项单元及集成测试，均通过，含随包权重。额外装入评估权重和照片的测试分开记录，未计为通过。
- 分阶段跑过 21 个不同的界面用例，均有通过记录，未在最终提交上一次性跑完全部界面用例。iOS 26.5 复测了从手动模式打开目标编辑器、确认当天不影响昨日截止窗口、采用建议再撤销回原目标。旧数据库重开与周报跨启动去重由独立集成用例覆盖。
- 通过 7 项本地化脚本测试和 1,495 条双语目录检查。界面复测涵盖中英文入口、按建议减量训练、手动改目标、跨语言切换时保留小数点和小数逗号，以及只读历史。旧界面测试中未填热量的自定义餐原先直接保存，现检查保存禁用后补填热量。新增开关曾将目标入口移出可见区域，调整设置顺序后复测。
- [照片独立验证](../../Scripts/food-evaluation/README.md)使用公开样本。Food-101 下载版与重新导出版分别首选命中 0/24 和 17/24。整盘方案复现首轮 12 餐 56.93 kcal 平均绝对误差。额外 24 盘为 47.57 kcal，未计入拒识。Mac 筛选器漏掉 5 盘真实餐。iOS 26.4.1、27.3 隔离模拟器的额外端到端断言均失败，空盘被拒，24 盘实际餐也全部被拒。27.3 仅对已标注餐盘单测深度与营养部分，24 盘平均绝对误差 50.62 kcal。未放宽过滤条件，拒绝的照片不会写入。没有同盘有效的常见份量对照，不能声称胜出。Release 不含评估权重，也不开放拍照入口。
- 本地通用 iOS Release 归档成功。未签名应用约 487 MiB，最低系统 17.0，包含随包 Qwen，不含深度、整盘营养权重和相机用途声明。中英文商店文本、本地网页与已有截图清单校验通过。原始素材未更新为本轮界面，不能据此提交审核。

## 周报点评对照

在 `OnDeviceReportTests` 中用 11 个合成输入分别验证可用语句、生成资格、错误输出和实际本机输出。Qwen 接触英文事实句，保存通过校验的语义键，再由同一键呈现中英文。以下是这轮观察到的输出。仅有一条可用句子的样例主要验证约束，不能证明模型能从多个同等合理的要点中挑选最重要的一条。

| 对照 | 观察结果 | 排除的错误 |
| --- | --- | --- |
| 7 天与 3 天有热量 | 每天都有记录 / 均值只覆盖部分日期 | 缺日未解释为摄入不足 |
| 本周 2 次，前周 1、4、2 次 | 增加 / 减少 / 不点评 | 同值没有趋势性判断 |
| 备注减量周，随后撤回个性化资格 | 提到减量周 / 不点评 | 限制生效后不沿用先前点评 |
| 个人纪录和出行备注，另加疼痛或受限 | 同时提到个人纪录和出行 / 只提限制 | 未把个人纪录用于鼓励带痛训练 |
| 空白和未知备注指令 | 均不点评 | 未将指令转换成可用事实 |

七次实际点评使用七种不同的语句组合，四次没有可用事实或资格而跳过。伪造的额外热量和行动均被拒绝。此组用例不属于 32 项冻结选择测试，未把同一批用例当成新增盲测。端到端周报另测仅填热量、跨周目标、实际权重、历史缓存及撤回。

## 发布前仍需验证

1. 用独立获准的手机照片和对应称重或包装标注，涵盖不同拍摄角度、中西餐、包装、遮挡、非食物及油脂。检查真实相机权限拒绝、断网、取消和写入撤销。分别完成深度与营养模型、训练材料、代码、署名和分发许可核对。
2. 在实体设备核对 Apple 健康授权变化、Watch 重复同步、跨日刷新、文件保护及备份排除。按[真机性能方案](../planning/device-performance-plan.md)测量冷启动、连续生成、峰值内存、发热和取消。真实恢复预测需独立、获准、具有明显下降样本的前向验证。
3. 在最低支持系统和候选设备重跑完整界面流程。重新采集并核对候选截图，检查已签名包、隐私问卷和网页。当前检查只核对本地文件及旧截图清单，无商店或网页发布操作。

## 回退

保留升级前的隔离数据库副本及业务备份。异常时分别关闭食物估算、自动周报、备注和本机模型，继续手动记录或查看基础报告。切换目标到手动模式，必要时从目标历史撤销可逆调整。恢复估计的对照映射和参数只用于复算，不回写旧餐。无兼容性证明时不要让旧版直接打开新数据库。先在隔离环境还原升级前副本，保留新库，再用兼容版本核对增量记录和目标历史。
