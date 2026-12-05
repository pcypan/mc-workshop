/// 皮肤生成器的引导教程：图片制作 + AI 生成两条路，含常见坑提示。
/// 以弹窗形式挂在制作页右上角「?」按钮，随时可打开。
library;

import 'package:flutter/material.dart';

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
                '1',
                '选一张图片',
                '支持 PNG / JPG / WEBP。建议主体居中、接近正方形的图片，'
                '转换后效果更可控。图片只在本机处理，不会上传。',
              ),
              _step(
                c,
                '2',
                '挑处理方式',
                '「裁剪填充」保持比例居中裁切，最通用；'
                '「拉伸铺满」把整张图塞进贴图，颜色会随机分布在身上；'
                '「只做头像」把图片放到头部 8×8、身体用默认配色，'
                '进游戏后最容易看清，新手推荐这个；'
                '「角色效果」把正面角色图按头/身/手/腿贴到皮肤对应部位，'
                '正反面都有图案，适合全身立绘。',
              ),
              _step(
                c,
                '3',
                '看预览、保存',
                '左边是原图，中间是 64×64 皮肤贴图，右边是拼出来的正面小人。'
                '确认后填名字，点「保存并启用皮肤」，下次启动游戏就能看到。',
              ),
              const SizedBox(height: 6),
              _step(
                c,
                'AI',
                'AI 生成（可选）',
                '切到「AI 生成」页，直接输入角色名或短描述即可，例如「孙悟空」'
                '「红发女骑士」或 blue armored knight；勾选「自动扩写」时，'
                'AI 会先把短描述补成完整英文角色形象（复用了你填的 API Key，'
                '扩写结果会展示出来，可点「填入提示词框微调」再改），'
                '选好性别点「生成皮肤」。生成有进度条，出图后按皮肤制作方式'
                '贴成完整皮肤（正面/背面都有设计），在提示词下方同时预览正面、'
                '背面和 64×64 展开图，确认后到页面底部保存。'
                '首次使用需在「API 设置」里填图像 API Key（硅基流动 / 智谱 / '
                '通义万相 / OpenAI 四选一），Key 存系统凭据库，出图和扩写都消耗账户额度。'
                '不配也能用——「图片制作」页完全离线，不需要任何 Key。',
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
                        '任意图片直接转换后，身体上的图案会比较抽象——'
                        '想要清楚的效果，用「只做头像」模式。'),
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
