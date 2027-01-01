part of 'about_info.dart';

/// 第三方数据与社区致谢（设置页关于区展示）。
///
/// 刻意只讲**词库**来源：用户在设置页关心的是"中文从哪来、能不能商用"。
/// 随包分发的开源组件（EasyTier / skinview3d / authlib-injector）另有
/// [kComponentCredits]，只在「关于与更新日志」弹窗里出现——
/// 把它们塞进这段正文会多出两行，而设置页正文的纵向高度被几处 UI 测试
/// 按滚动命中位置依赖，无谓改动会连带打挂一批无关测试。
const String kCommunityCredits =
    '内置 CFPA 社区简体中文标准译名词库（开箱即用），并可在词库页导入更新资源包。'
    '词条来自 CFPAOrg/Minecraft-Mod-Language-Package，采用 CC BY-NC-SA 4.0 协议，'
    '按相同方式共享；本软件为免费非商业工具。鸣谢 CFPA 全体译者与贡献者。'
    '另内置 MC1.7.10 老整合包简中补全词库，词条来自 M3MEMonster/MC1.7.10-Localization'
    '（CC BY-NC-SA 4.0），鸣谢 M3MEMonster 及该仓库全体译者。'
    '再内置 i18n-dict 社区标准词库，词条来自 VM-Chinese-translate-group/i18n-Dict-Extender'
    '（CC BY-NC-SA 4.0），数据源自 CFPA 及模组官方直译，鸣谢 VM汉化组与全体译者。';

/// 随包分发的开源组件与协议（「关于与更新日志」弹窗展示）。
const String kComponentCredits =
    '随包分发、未作修改：联机组件 EasyTier（LGPL-3.0）、'
    '3D 预览 skinview3d（MIT）、离线皮肤 authlib-injector'
    '（AGPL-3.0 附 authlib-injector 例外条款）。鸣谢各项目作者。';

/// 本软件的授权与使用条件（设置页关于区展示，与 LICENSE 一致）。
const String kLicenseNotice =
    '本软件免费使用，不收取任何费用，不允许商业用途。'
    '整体授权为 CC BY-NC-SA 4.0：转载或派生须保留署名、不得用于商业目的、'
    '派生作品须以相同协议共享。';

/// 第三方素材版权提示（设置页关于区展示）。
///
/// 2026-12-12 之前这里写着「100 张社区热门采集自 NameMC、未取得授权」。
/// 那批已按版权与可商用性考量**整体删除**，改由自研替换皮肤补位，
/// 所以现在只剩一处真正的第三方内容：4 款奥特曼（版权归圆谷制作）。
///
/// 保留这条提示而不是直接删掉整个常量，是因为奥特曼那 4 款的版权归属
/// 必须如实告知，不能因为"整体自研了"就笼统写成全部自研。
const String kThirdPartyAssetNotice =
    '内置 250 张皮肤均为本软件自研绘制（仅 4 款奥特曼为粉丝向示例）。'
    '4 款奥特曼皮肤的角色形象与名称版权归圆谷制作所有，未取得授权，'
    '仅限个人非商业使用，权利人提出异议即移除。'
    '手动绘制器的部件贴片同样取自上述自研皮肤。';

/// 非官方声明（设置页关于区展示）。
const String kDisclaimerNotice =
    '本软件为第三方免费非商业工具，与 Mojang Studios、Microsoft 无关，'
    '未获其批准或背书。Minecraft 是 Mojang AB 的商标。';

const String kAppName = 'MC 汉化启动器';
const String kAppTagline = '启动 · 下载 · 整合包 · 汉化 一站式';
const String kAppPositioning = '一个窗口，从装游戏到汉化好直接开玩';

/// 最近一次发布日期：直接取内置更新日志第一条，避免发版时漏改独立常量。
String get kLastUpdated => kChangelog.isEmpty ? '' : kChangelog.first.date;

/// 借鉴业界汉化工具（AiNiee / Crowdin / Aaalice / Glowstone）的七项增强：
/// 翻译记忆模糊匹配、翻译前预检、上下文提示词、校对反馈闭环、
/// i18n 内置词库扩充、多 API Key 轮询、双模型交叉验证。
const String kFeatureEnhanceNote =
    '翻译记忆 TM（跨会话复用 + 模糊匹配）、翻译前预检、'
    '上下文提示词（术语/同批词条注入）、校对结果回填词库与记忆、'
    'MC 官方译名词库扩充、多 API Key 轮询、双模型交叉验证。';
