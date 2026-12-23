/// 皮肤生成器的引导教程：AI 设计 + 皮肤编辑 + 手动绘制三条路，含常见坑提示。
/// 以弹窗形式挂在制作页右上角「?」按钮，随时可打开。
library;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

class SkinCraftTutorial {
  static Future<void> show(BuildContext context) => showDialog<void>(
        context: context,
        builder: (_) => const _SkinCraftTutorialDialog(),
      );
}

class _SkinCraftTutorialDialog extends StatelessWidget {
  const _SkinCraftTutorialDialog();

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return AlertDialog(
      key: const Key('skin_craft_tutorial'),
      title: Row(
        children: [
          Icon(Icons.menu_book_outlined, size: 18, color: c.grass),
          const SizedBox(width: 8),
          const Text('皮肤生成器 · 使用教程'),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _step(
                c,
                'AI',
                'AI 设计',
                '输入角色名或短描述即可，例如「孙悟空」「红发女骑士」或 '
                'blue armored knight；AI 负责设计配色和零件，本机按 UV 逐格'
                '绘制成 64×64 贴图，全程不调用生图模型，没有「等出图」这一步。'
                '也可以附一张参考图交给视觉模型看懂后再画。选好性别点「生成皮肤」'
                '即可，能反复「换一批」和微调配色。首次使用需在「设置 → 翻译接口」'
                '填 API 地址与 Key（皮肤生成跟随翻译配置），会消耗该账户额度。',
              ),
              const SizedBox(height: 6),
              _step(
                c,
                '改',
                '皮肤编辑（换色）',
                '从皮肤库或文件夹载入一张现成皮肤，在画布上点一下要改的颜色'
                '（源色），选好目标颜色，点「应用换色」——全图同色系的像素会'
                '一起换，阴影和高光层次保留。还可调色相/饱和容差、开「只换当前'
                '部位」避免肤色和暖色衣服互伤。改完点右上「用这张」回到生成器。',
              ),
              const SizedBox(height: 6),
              _step(
                c,
                '画',
                '手动绘制',
                '直接在 64×64 UV 画布上逐格画。有笔刷、橡皮、吸管、填充、直线、'
                '矩形、明暗笔和左右镜像，Ctrl+Z 撤销。想改 AI 设计稿里某一笔，'
                '这条路最快。',
              ),
              const SizedBox(height: 6),
              _step(
                c,
                '3',
                '看预览、保存',
                '三条路的贴图都会汇到同一处预览（正面 / 背面 / 64×64 展开图），'
                '有 3D 按钮可看帽子厚度和外层壳的悬空感。确认后填名字，点'
                '「保存并启用皮肤」，下次启动游戏就能看到。皮肤只在本地处理，'
                '不会上传。',
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.info_outline, size: 15, color: c.gold),
                        const SizedBox(width: 6),
                        Text(
                          '要知道的两件事',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _tip(c, '皮肤贴图是 64×64 的特殊展开图，不是普通照片。'
                        '把任意图片当参考图直接「看」着画，身体上的图案会比较抽象——'
                        '想要清楚的效果，用「皮肤编辑」加载现成皮肤换色，或「手动绘制」逐格修。'),
                    _tip(c, '本地皮肤单机可见；普通联机别人也能看到，工坊一键 LAN 联机则强制默认皮肤。'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    );
  }

  Widget _step(McColors c, String number, String title, String body) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.grassSoft,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.grass),
              ),
              child: Text(
                number,
                style: TextStyle(fontSize: 11, color: c.grass, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(body, style: TextStyle(fontSize: 12, color: c.text2, height: 1.5)),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _tip(McColors c, String text) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.check, size: 13, color: c.grass),
            const SizedBox(width: 6),
            Expanded(
              child: Text(text, style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.5)),
            ),
          ],
        ),
      );
}
