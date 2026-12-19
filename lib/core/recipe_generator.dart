/// 皮肤配方生成器：让文本大模型输出结构化 JSON 皮肤配方，本地按 UV 精确绘制。
///
/// 这是复刻豆包 make_tiga_skin.py 流程的关键一环：豆包让模型写 PIL 脚本按 UV
/// 填色块；这里让模型输出更安全的 JSON（不执行模型生成的代码），由本地
/// pixel_skin_painter 按同样的 UV 坐标逐像素绘制。
///
/// 复用皮肤生成器里已填的图像 API Key / chat 兼容端点，不额外要 Key。
/// 失败抛 [RecipeGenException]，由调用方降级到原来的文生图流程。
library;

import 'dart:convert';
import 'dart:ui' show Color;

import 'package:http/http.dart' as http;

import 'chat_completion.dart';
import 'engines.dart';
import 'http_client.dart' show newHttpClient;
import 'image_api.dart' show ImageApiConfig;
import 'prompt_expander.dart' show PromptExpandConfig, isWeakExpandModel;
import 'skin_recipe.dart';

/// 配方系统提示词：把 UV 零件规则讲清楚，要求输出严格 JSON。
///
/// 关键：配色必须来自用户描述；知名角色只在用户点名时用其标准配色。
/// 每个部位只给色名引用 palette，避免同一个颜色被写成多个近似 hex。
const String kRecipeGenSystem =
    'You are a Minecraft pixel skin designer. Output ONLY ONE JSON object '
    '(no markdown fence, no explanation) describing a 64x64 Steve skin '
    'using a flat-color palette and simple geometric parts.\n'
    'Schema (all color fields are palette key names or "#RRGGBB" or "none"):\n'
    '{\n'
    '  "name": "character name",\n'
    '  "palette": {"base":"#RRGGBB","dark":"#RRGGBB","light":"#RRGGBB",'
    '"accent":"#RRGGBB","accent2":"#RRGGBB","eye":"#RRGGBB",'
    '"glow":"#RRGGBB","trim":"#RRGGBB","skin":"#RRGGBB"},\n'
    '  "head": {"base":"base","foreheadGem":"glow|none",'
    '"eyeStyle":"lidded|detailed|upturn|narrow|dot|oval|visor|none","eye":"eye","jaw":"dark",'
    '"brow":"dark|none","mouth":"dark|none",'
    '"mouthStyle":"line|smile|wide|open|grim|smirk|grin|fang|pout|lips","blush":"none",'
    '"nose":"dark|none","scar":"none","beard":"none",'
    '"faceAccent":"none","jawStyle":"plain","eyeShape":"auto",'
    '"pupilStyle":"auto","eyeColorL":"none","eyeColorR":"none",\n'
    '           "hairStyle":"none|hair|short|crop|side|bob|long|bang|'
    'mohawk|bun|twintail|slick|swept|part|partR|curtain|wispy|messy|'
    'longpart|longpartR|ponytail","hairHex":"#RRGGBB",'
    '"hairLength":0.0,"hairVolume":0.0,'
    '"mouthWidth":0.0,"eyeGap":0.0,'
    '"browStyle":"straight|wide|thick|thin|angry|sad|arched",'
    '"noseStyle":"line|dot|bridge",'
    '"scarStyle":"cheekL|cheekR|brow|cross",'
    '"maskStyle":"none|half|eyes","maskHex":"#RRGGBB"},\n'
    '  "body": {"detail":"none|buttons|zipper|pocket|stitch|patch",'
    '"detailColor":"auto","chest":"accent|none","side":"accent2",'
    '"inner":"accent|none","emblem":"glow|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond|hem",'
    '"patternScale":2},\n'
    '  "arms": {"shoulder":"accent|none","side":"accent2|none",'
    '"wrist":"accent|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond|hem",'
    '"patternScale":2},\n'
    '  "legs": {"center":"accent|none","side":"accent2|none",'
    '"boot":"dark","trunks":"accent|none","belt":"accent2|none",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond|hem",'
    '"patternScale":2},\n'
    '  "outer": {"hat":"auto|base|accent|dark|none",'
    '"hatStyle":"auto|helmet|hair|cap|hood","hatTrim":"accent|none",'
    '"jacket":"auto|base|accent|none","sleeves":"auto|base|accent|none",'
    '"pants":"auto|base|accent|none","glasses":"trim|none",'
    '"glassesStyle":"round|square|visor","cuffs":"accent|none",'
    '"garmentStyle":"auto|panel|full|outline|open|sleeve",'
    '"hemCut":"none|ragged|split|asym",'
    '"armStyle":"auto|panel|short|full|outline|open|sleeve",'
    '"legStyle":"auto|panel|short|full|outline|open|sleeve",'
    '"shoulder":"accent|none","sash":"accent2|none","belt":"dark|none",'
    '"buckle":"glow|none","collar":"accent|none","chestEmblem":"glow|none",'
    '"cuffStyle":"band|frill|none",'
    '"rampSteps":5,"edgeLight":true},\n'
    '  "cape": {"enabled":true|false,"base":"accent|none",'
    '"trim":"trim|none","emblem":"glow|none","style":"plain|border|emblem"},\n'
    '  "noise": 0.07,\n'
    '  "colorLimit": 22\n'
    '}\n'
    'SHADING — do NOT emit a "shading" field. It is fixed to ramp on the '
    'renderer side (it derives a light/dark ramp per material, lights the six '
    'faces by orientation and adds material grain). Same for "trimOutline" '
    '(always on), "recess" (fixed to 1.9), "body.base" / "arms.base" / '
    '"legs.base" (all fixed to the clothing colour) and every "patternColor" '
    '(picked for maximum contrast against the part base). In the 100 built-in '
    'recipes these sit at one value each, so writing them costs output tokens '
    'and changes nothing — treat them as read-only. '
    'Only "noise" 0.05–0.10 is '
    'yours to decide: higher (0.08–0.10) for cloth and fur, lower (0.04–0.06) '
    'for metal and glass.\n'
    'Because the ramp generates shades automatically, you do NOT need to list '
    'dark/light variants of every material yourself — one #RRGGBB per material '
    'is enough. Still fill dark/light (they frame the outline and jaw).\n'
    'PATTERN COLOR — do NOT emit "patternColor" either. It is picked '
    'automatically from your palette by maximum contrast against the part base '
    'color, which guarantees the print is actually visible.\n'
    'RENDER QUALITY FIELDS — these six control how finished the skin looks. '
    'They are NOT optional; a skin that leaves them at the wrong value reads '
    'as flat and amateur. Set every one deliberately:\n'
    '  * head.eyeStyle - EYE STRUCTURE. Choose it by the ROLE, and never give a '
    'whole cast the same eye. A first run of this budget put 29 of 30 ordinary '
    'faces on one value, which is worse than any single bad shape: the point of '
    'the budget is spread, so treat it as a cap per value, not a target for the '
    'one you like.\n'
    '    Budget for a cast of ordinary human characters: lidded 40%, detailed '
    '28%, upturn 14%, narrow 10%, dot 8%.\n'
    '      lidded    two-row everyday eye (short lid line over an iris row, no '
    'lashes, no lower lid). Calm and ordinary: shopkeeper, student, clerk, '
    'villager, librarian, barista, tailor, postman, cook, nurse.\n'
    '      detailed  four-row structured eye (lash / lid highlight / iris / pupil '
    '+ glint). Protagonist, captain, idol, lead performer, martial artist, '
    'dancer, streamer - anyone the description makes visually central. A stern '
    'look is NOT a reason to use it.\n'
    '      upturn    slanted eye, outer corner one row higher. Athlete, skater, '
    'cyclist, streetwear kid, bartender, actor, drummer, sly rogue, confident '
    'swagger.\n'
    '      narrow    one 2px line, no internal structure. Night guard, veteran, '
    'hacker, mechanic, sniper, exhausted elder, cyborg, cold professional.\n'
    '      dot       one pixel per eye. Robot, mech, doll, mascot, sticker-minimal, '
    'a statue that has a face.\n'
    '      oval      a flat 2x2 block. ONLY for an explicitly mechanical or '
    'glowing round eye (cyber implant, lamp eye). It is the blockiest option and '
    'reads as a rectangle at close range; never use it as a fallback.\n'
    '      visor     the face is physically covered (helmet faceplate, mask, '
    'goggles, dive mask). No visible skin on the face. This is NOT the answer for '
    'a face that simply has no features drawn on it - see none.\n'
    '      none      the head has NO FACE AT ALL - not covered, absent. Blank '
    'featureless head, stone golem head, pure silhouette, ghost. Choose none over '
    'visor here, because visor would invent a mask the character does not have.\n'
    '    Never leave eyeStyle out.\n'
    '  * outer.garmentStyle decides how the outer shell is cut. "panel" (the '
    'default) = a solid cloth face with a brightened shoulder line and a '
    'darkened hem — this is what most real skins use: the outer layer IS the '
    'garment, not a rim around the body. "full" = one solid sheet without the '
    'shoulder/hem steps (tight suit, whole-plate armor). '
    '"outline" = only the outer 1px ring, the middle shows the inner layer. '
    'Use it ONLY when the inner body already carries a chest emblem or pattern '
    'that must stay visible; used everywhere it turns the torso into a frame. '
    '"open" = a real open-front coat: 2-row collar, '
    '2-row hem, 2-column plackets, 4 transparent columns down the middle. '
    '"sleeve" = a tube shape: shoulder line + cuff + two side columns — use it '
    'for a jacket or coat worn OVER something, never for a tight suit. '
    'NOTE: "sleeves" (the color field) is the sleeve COLOUR; garmentStyle is '
    'the sleeve SHAPE. They are different fields — set both when a jacket has '
    'a sleeve shape in its own colour.\n'
    '  * outer.hemCut cuts the bottom edge of the outer shell. "none" = clean '
    'straight hem (uniforms, modern casual). "ragged" = a jagged saw-tooth hem '
    '(tattered cloth, battle damage, beast hide, fur skirt). "split" = a back '
    'vent slit (long coat, knight surcoat). "asym" = a diagonal hem (draped '
    'garment, asymmetric design).\n'
    '  * outer.rampSteps = how many light/dark steps each material gets '
    '(1–6). Cloth, fur, knit and leather benefit from 6 (fine material '
    'gradation). Metal, glass and glossy armor want 4 — more steps on a smooth '
    'surface just reads as dirty. Mixed armor+cloth outfits: 5.\n'
    '  * outer.edgeLight = a 1px rim light inside the outer contour, reading as '
    'folded fabric catching light. This is a DECISION, not a default — the '
    'brief carries an "edgeLight" slot; when it does, write that exact value '
    'and do NOT override it. Decide for yourself only when the slot is absent. '
    'Set true for thick cloth, leather or fur whose edge would visibly fold '
    '(it also makes dark/mid-tone skins readable: a dark knight goes from 1.3% '
    'to 13.6% bright pixels). Set false for flat painted fabric with no '
    'thickness (tight suit, tank top), metal plate (it already has specular '
    'bands), or a near-white body (luminance above 0.80 — the rim step is '
    'dimmer than the brightest step, so it gains nothing and reads as a harsh '
    'white frame). Most real skins shade the outer edge DARKER, so do not turn '
    'this on out of habit.\n'
    'IDENTITY PARTS — the outer shell alone (cut + shading) reads as a plain '
    'coloured box. These small parts are what make a character recognisable at '
    'a glance. They are drawn ON TOP of the outer shell, so they stay visible '
    'whatever garmentStyle is. All default to "none": only set what the '
    'character actually has. NEVER invent a signature part from the character '
    'name (no auto gold band for monkeys, no auto cape for knights):\n'
    '  * outer.shoulder = a pair of shoulder plates / a mantle over the upper '
    'arms. Set to an accent colour for armor, heroes, epaulettes, mantles.\n'
    '  * outer.sash = a diagonal strap crossing the torso shoulder-to-hip. '
    'Use for bandoliers, cross-body bags, sashes, pirate/oriental costumes.\n'
    '  * outer.belt + outer.buckle = a waist belt and its centre clasp. Belt '
    'colour on dark clothing, buckle on glow/accent for a bright focal point.\n'
    '  * outer.collar = a V-shaped turned-back collar at the neck. Use for '
    'coats, capes, uniforms, jackets with visible lapels.\n'
    '  * outer.chestEmblem = a small 2x2 badge at the centre of the chest. '
    'Use for heroes, teams, ordered factions — a glow colour makes it pop.\n'
    '  * outer.cuffStyle = "band" (plain solid cuff, default) or "frill" '
    '(alternating light/dark ruffle for cloth or decorative sleeves). '
    '"none" when the sleeve ends in continuous fabric with no distinct ring, '
    'or when the arms are bare.\n'
    '  * outer.armStyle / outer.legStyle = the cut of the limb shells, '
    'independent of garmentStyle. "auto" (default) follows garmentStyle, which '
    'means panel -> solid long sleeves/trousers. Use "short" for a T-shirt, '
    'shorts or rolled sleeves: the lower third of the limb stays bare skin. '
    '"full" = tight solid, "sleeve" = a hollow tube worn over the limb. Only '
    'set these when the limbs differ from the torso.\n'
    '  * LIMB MAPPING — when the design brief has a "limbStyle" line, it is '
    'a DIRECT INSTRUCTION for these two fields, not a hint. Write BOTH '
    'armStyle and legStyle from it, do not leave them "auto":\n'
    '      limbStyle=short   -> armStyle="short",  legStyle="short"\n'
    '      limbStyle=full    -> armStyle="full",   legStyle="full"\n'
    '      limbStyle=sleeve  -> armStyle="sleeve", legStyle="sleeve"\n'
    '      limbStyle=auto    -> armStyle="auto",   legStyle="auto"\n'
    '    and when the brief has a "cuffStyle" line, write outer.cuffStyle with '
    'the SAME value (none|band|frill), unless limbStyle is "short" — bare '
    'forearms have no cuff, so a short-sleeve outfit MUST use cuffStyle="none" '
    'even if the brief says frill. This mapping is the only path by which the '
    'brief reaches the limb shell; a missing armStyle/legStyle silently falls '
    'back to "auto", which is why short-sleeve characters were drawing as '
    'long-sleeve ones.\n'
    '  * colorLimit = a global cap on distinct colours (12-24). This is the '
    'single biggest factor in whether a skin looks like pixel art or mud. '
    'Uncapped output from ramp + noise proliferates to 300+ near-identical '
    'shades and reads as frosted plastic. Use 16 for a single-colour '
    'character, 18-22 for a normal 2-3 colour design, 24 for a busy design '
    'with a print, trim and a glow. Always set it.\n'
    'V9 PALETTE BLUEPRINT (write the palette BEFORE the parts, with 10+ keys):\n'
    'The 9 built-in keys are only the MINIMUM. Define extra role-named '
    'material shades as #RRGGBB and reuse them, never repeat raw hex in parts:\n'
    '  base   = main garment/armor color (the biggest area)\n'
    '  dark   = base darkened ~25% (sides, lower, boots)\n'
    '  light  = base lightened ~25% (top, highlights)\n'
    '  accent = main trim color (neckline, shoulder, belt)\n'
    '  accent2= secondary trim / shadow trim (side panels, cuffs)\n'
    '  eye    = eye color; glow = emblem/timer emissive color\n'
    '  trim   = the darkest outline color; skin = exposed face\n'
    '  EXTRA (role-named, at least 2): skinShade = face shadow ~15% darker\n'
    '  than skin (jaw/nose), hair = actual hair color (brow + outer.hat),\n'
    '  plus one shade per distinct material (steel/leather/fabric/silk…).\n'
    'A typical strong palette has 11–14 keys. Referencing roles by name is '
    'what keeps the 4-step ladder consistent across head/body/arms/legs.\n'
    'THE THREE PROSE SLOTS LAND IN THE PALETTE, NOT IN A FIELD OF THEIR OWN. '
    'They still have to be honoured, so act on them while you write "palette":\n'
    '  * "ladder" names the colour of each level (head>body>limbs>boots). '
    'Turn it into ONE role-named palette key per level and reference those '
    'keys from head.base / body.base / arms.base / legs.base / legs.boot. '
    'The ordering is a hard constraint, not a suggestion: head must be the '
    'brightest level and boots the darkest, otherwise the character has no '
    'readable tonal structure at 32x32.\n'
    '  * "materials" names the material of each part (steel/leather/fur/'
    'silk/cloth…). Define ONE role-named key per material and reuse that key '
    'from every colour field of that part — do not paint two materials with '
    'the same hex just because they are similar in the prose.\n'
    '  * "motif" describes what the silhouette should read as. It has no '
    'field: use it to decide WHICH extra keys exist, and to shape "name".\n'
    'Rules:\n'
    '- INPUT MAY HAVE TWO PARTS: a prose appearance description, then a block '
    'of lines in the form "key = value - reason" (motif, rampSteps, edgeLight, '
    'eyeStyle, headwear, hair, mark, garmentStyle, limbStyle, cuffStyle, hemCut, '
    'colorLimit, ladder, materials, seams, face, pattern). That second block '
    'is a STRUCTURAL DECISION LIST, not part of the character description — '
    'do not describe it in "name" or palette. Honour every value in it.\n'
    '  THE SLOT → FIELD MAP IS NOT ALWAYS SAME-NAME. Use this table, because '
    'three slots land on differently-named fields and would otherwise be '
    'silently ignored:\n'
    '      eyeStyle       -> head.eyeStyle\n'
    '      headwear       -> outer.hatStyle   (headwear = hair|cap|hood|helmet, '
    'hatStyle takes the SAME words — a slot saying "headwear = hood" means '
    'hatStyle="hood")\n'
    '      garmentStyle   -> outer.garmentStyle\n'
    '      limbStyle      -> outer.armStyle AND outer.legStyle (see the limb '
    'mapping table below)\n'
    '      cuffStyle      -> outer.cuffStyle\n'
    '      hemCut         -> outer.hemCut\n'
    '      rampSteps      -> outer.rampSteps\n'
    '      edgeLight      -> outer.edgeLight\n'
    '      colorLimit     -> top-level colorLimit\n'
    '      pattern        -> body/arms/legs.pattern\n'
    '      face           -> head.brow/mouth/mouthStyle/blush/jawStyle/'
    'eyeShape/pupilStyle/eyeColorL/eyeColorR/faceAccent\n'
    '      hair           -> head.hairStyle AND outer.hatStyle (a "hair" line '
    'gives both: style for the cut on the face, hatStyle for the overlay '
    'silhouette — a long-haired character needs hatStyle="hair" as well)\n'
    '      mark           -> head.scar + head.scarStyle, head.maskStyle + '
    'head.maskHex, head.beard, head.foreheadGem\n'
    '      seams          -> the part colour fields (chest/side/inner/emblem, '
    'shoulder/wrist, belt/boot, outer.shoulder/sash/belt/buckle/collar/'
    'chestEmblem)\n'
    '      ladder         -> palette: name one role-named key per level '
    '(skin/hair/cloth/dark/metal…) and keep head brighter than body, body '
    'brighter than limbs, boots darkest\n'
    '      materials      -> palette: one role-named key per material '
    '(steel/leather/fur/silk…), reused by every colour field\n'
    '      motif          -> name + palette flavour only; it is prose and has '
    'no field of its own, so let it steer WHICH keys you define\n'
    '  A decision overrides your own guess whenever both exist; only fall back '
    'to your own judgement for slots that are absent or obviously invalid for '
    'this body type. If there is no such block, decide everything yourself.\n'
    '- CRITICAL — THE "a|b|c" NOTATION IN THE SCHEMA IS A LIST OF ALLOWED '
    'VALUES, NOT A VALUE. The pipe character must NEVER appear in any emitted '
    'field value. Write exactly ONE alternative: eyeStyle="detailed", never '
    '"detailed|none"; crest="accent", never "accent|none"; '
    'mouthStyle="smile", never "smile|none". A value containing "|" is invalid '
    'and renders as if the field were missing. Resolve such declarations from '
    'the character description before writing JSON.\n'
    '- ALL colors must be a palette KEY or a single "#RRGGBB" hex — never a '
    'color WORD like "red", "gold" or "dark_red" that is not defined in the '
    'palette. If you need a color word, add it to "palette" as a role-named '
    'key first, then reference that key everywhere.\n'
    '- Base/dark/light are the main suit color and its shading; '
    'accent is the main trim color; accent2 is the secondary side color. '
    'skin is the exposed face color when the hero does not wear a mask.\n'
    '- HEAD SILHOUETTE. hairStyle is the main lever: it decides how much of '
    'the 8x8 face the hair covers. Set it for every character whose hair is '
    'visible at all:\n'
    '    hair    generic, follows hatStyle (use when nothing more specific fits)\n'
    '    short   close-cropped, covers the crown only          (soldier, monk)\n'
    '    crop    flat top, one row                      (recruit, schoolboy)\n'
    '    side    parted, covers one brow                          (clerk, adult)\n'
    '    bob     chin-length, frames both cheeks             (student, maiden)\n'
    '    long    past the shoulders, wraps sides and back       (elf, warrior)\n'
    '    bang    heavy fringe down to the brow line     (brooding, anime lead)\n'
    '    mohawk  single ridge on the axis                   (punk, tribal)\n'
    '    bun     gathered at the back, clean forehead       (scholar, elder)\n'
    '    twintail two tails at the sides                (young girl, idol)\n'
    '    slick   swept straight back, high forehead       (officer, vampire)\n'
    '    part    side-swept fringe, short on one temple, long on the other\n'
    '            (the most common real fringe; use for any ordinary adult)\n'
    '    partR   same fringe mirrored to the other side\n'
    '    curtain centre parting, open at the middle, falls on both temples\n'
    '            (soft, romantic, teen) — NOT a level fringe\n'
    '    wispy   uneven broken fringe, no straight edge at all (idle, casual)\n'
    '    messy   clumps at different heights, hair pushed aside (grunge, awake)\n'
    '    longpart  side-swept fringe with hair past the shoulders (long-haired\n'
    '            adult, wuxia, elven) — the fringe still runs diagonally\n'
    '    longpartR same, mirrored\n'
    '    ponytail hair pulled back, one gathered tail behind the head\n'
    '    none    bald or fully covered by a helmet\n'
    '  * Two numeric dials refine the cut WITHOUT changing the style name — use '
    'them to keep two characters of the same archetype apart:\n'
    '    hairLength 0.0..1.0  extends the sideburn/back-of-head hair downward '
    '(0 = what the style table says, 0.5 = jaw length, 1.0 = past the '
    'shoulders). It never moves the front hairline.\n'
    '    hairVolume -1.0..1.0 raises or lowers the front hairline (1.0 = fringe '
    'pressing on the brows, -1.0 = flat and forehead showing). Combine a high '
    'volume with "bang"/"curtain" for heavy hair, a negative volume with '
    '"slick"/"swept" for a high forehead.\n'
    '  * Two numeric dials refine the centre of the face the same way, so two '
    'characters with identical mouthStyle/eyeStyle still differ:\n'
    '    mouthWidth -1.0..1.0  narrows or widens the mouth by about 1px from '
    'whatever the style gives (narrow grim/pout assassin, wide grin '
    'merchant). Keep 0 for ordinary faces.\n'
    '    eyeGap -1.0..1.0  moves the eyes apart or closer. Positive = wide set '
    '(broad, calm, non-human), negative = close set (the eyes also narrow to '
    '1px: tense, small features). Keep 0 for ordinary faces.\n'
    '  * A level fringe (bang / bowl) covers the whole 8-pixel hairline at the '
    'same height and reads as a child or a cartoon; real adult skins mostly '
    'use a diagonal or split fringe. Prefer part / partR / curtain unless the '
    'description explicitly says blunt bangs.\n'
    '  * hairHex = the hair colour as #RRGGBB. Always write it: the renderer '
    'cannot guess hair from the palette. It must differ from skin in brightness '
    'by at least 0.20 (0 = black, 1 = white), or the hairline disappears. '
    'Spread the colours across the set: measured real skins are only ~33% dark '
    '(brightness <0.22), 25% mid, 18% light, 24% bright. #1A1410 / #2E221A '
    '(deep brown), #4A3524 (chestnut), #6B4A2E (auburn), #8C6A45 (sandy), '
    '#C8A052 (gold), #B9BCC2 (silver), #E8E6E0 (white), and dyed tones like '
    '#2F5D63 (teal) / #5A3E7A (violet) are all legitimate. Use #0B0B10 pure '
    'black only when the description says black.\n'
    '  * crestStyle + crest: something growing OUT of the top or sides of the '
    'head — "horns" for animal ears/antlers/devil spikes, "stripe" for a '
    'headband or circlet band, "center" for a mohawk fin or unicorn horn. '
    'Use "none" unless the character genuinely has animal ears or a named '
    'head ornament; this field is NOT a substitute for hairStyle.\n'
    '  * foreheadGem: a 1x2 glowing mark between the brows. "glow" when the '
    'character has a visible gem, jewel, eye of a third eye, a power core or '
    'a glowing sigil on the forehead; "none" otherwise. This is a small but '
    'very legible identity marker — use it for any named forehead jewel.\n'
    '  * hatStyle decides the whole top silhouette: "hair" for exposed hair '
    '(including long hair, which must wrap the sides and back), "cap" for a '
    'brimmed cap/hat with a visible brim line, "hood" for a cloth hood that '
    'leaves a hole around the face, "helmet" for an enclosed metal/armor '
    'shell that hides the hair. Pick what the description implies; "none" is '
    'only for a bald or fully masked head. WHEN THE BRIEF HAS A "headwear" '
    'LINE, hatStyle takes that exact word — headwear is the decision slot and '
    'hatStyle is its only landing field. Do not re-derive it from the prose: '
    'a brief saying "headwear = hood" must produce hatStyle="hood" even if '
    'the prose only mentions long hair.\n'
    '  * glassesStyle is only read when glasses/cuffs is not "none": '
    '"round" = two circular lenses, "square" = two rectangular lenses, '
    '"visor" = one continuous band across both eyes (goggles, a single-'
    'lens visor, or a tech HUD). Use "visor" for any single-piece eyewear.\n'
    '- FOUR-TONE LIGHTNESS LADDER (the #1 rule of community-rated skins): '
    'head.base is SKIN (or the helmet color). '
    '(body.base / arms.base / legs.base are all fixed to the clothing color on '
    'the renderer side; do not emit them. Only set body.base to "skin" if the '
    'hero is bare-chested.) '
    'Torso is one step darker than the head, arms/legs one step darker than '
    'the torso, boots the deepest. Use dark/light shades for side/lower/boot '
    'so the four parts separate in GRAYSCALE, not just by hue. '
    'Use accent/accent2 only when the user described an accent color or a '
    'signature mark. NEVER inject red, purple or gold into a character the '
    'user described as a single color.\n'
    '- SEAMS — draw the ones the character actually wears, in proportion. '
    'These are the 1-2 px lines that make a skin look finished rather than a '
    'naked mannequin, but real skins do NOT fill all of them: measured on 145 '
    'hand-drawn skins, boots appear on 53%, sleeves 57%, trousers 59%, jacket '
    '48%, while a waist belt is only 16%, shoulder plates 8%, cuffs 11% and a '
    'lapel 11%. So fill the common ones freely (neckline body.chest, side '
    'panels body.side, boot tops legs.boot, wrist bands arms.wrist) and add the '
    'rare ones ONLY when the description names them:\n'
    '  arms.shoulder  pauldrons / mantle     legs.belt   waist band\n'
    '  body.emblem    chest symbol/timer    outer.cuffs sleeve cuff\n'
    'A character described in plain clothes should end up with three or four '
    'seams and no more — do not add a belt, a badge and pauldrons to reach a '
    'count. "none" for a part the character truly does not wear.\n'
    '- Keep it FLAT and BLOCKY: few bold colors, no gradients, no textures. '
    'Think 16-bit pixel art, not realistic.\n'
    '- If and ONLY if the user named a famous character, use the canonical '
    'recognizable colors and signature marks of THAT character. Never borrow '
    'colors from a different famous character. For original characters, '
    'derive EVERY color from the description given by the user.\n'
    '- Use "none" to omit a part (e.g. a character with no chest emblem).\n'
    '- Preserve named specifics by exact type: if the user says "one mechanical '
    'arm", "a single glowing eye" or "a scar over one eye", build that specific '
    'feature; never generalize it into a plain armored hero.\n'
    '- IMPORTANT: ANALYZE THE CHARACTER and add only the accessories the user '
    'actually described. Do not blindly leave everything "none", and do not '
    'invent accessories either. Quick reference (apply ONLY when the user '
    'named that character):\n'
    '  * Superman: blue suit, red trunks/boots/cape, yellow belt and chest '
    'emblem, skin-tone face with black hair, no glasses.\n'
    '  * Spider-Man: red/blue full-head mask (hat="accent", style="helmet"), '
    'NO cape. Batman: black cape ENABLED.\n'
    '  * Harry Potter: dark hair (hatStyle="hair"), round glasses, dark cape.\n'
    '  * A knight: helmet; a wizard: cape; long hair: hatStyle="hair".\n'
    '- FACE is 8x8 = 64 pixels and it is the ONLY thing that makes a skin '
    'recognizable. A face with eyes only reads as a blank doll, so always '
    'fill brow and mouth for any visible face. mouthStyle: line (neutral), '
    'smile (friendly), wide (a full-width flat mouth - the most common mouth '
    'in real skins at 57%), open (mouth open, darker mouth interior), '
    'grim (determined, corners pulled down), smirk (one side raised), '
    'grin (shows teeth), fang (monster), pout (small pursed lips), '
    'lips (full two-row lips). Do NOT default everything to line: real faces '
    'spread across all of these. '
    'Add blush on warm living faces, nose on characters with a prominent '
    'nose, scar on battle-worn characters, beard on bearded ones. Keep them '
    '"none" behind a full-face mask / helmet (eyeStyle="visor" or '
    'outer.hat="helmet"), where they would be hidden anyway.\n'
    '- FACE WIRING: route face fields to the ROLE colors from the palette — '
    'jaw = skinShade (one step darker than skin, never a random hue), '
    'brow = hair (or dark for a mask), mouth = trim/dark, '
    'eye = a high-contrast eye color, blush = a muted warm red. '
    'A helmet/mask character with eyeStyle="visor" keeps brow/mouth/blush '
    '"none" because they would be covered; any VISIBLE face must have '
    'brow AND mouth set. Never write a raw hex in a face field when the '
    'same shade already exists as a palette key.\n'
    '- FACE STRUCTURE (v12, the four fields that stop two faces looking alike). '
    'These are OPTIONAL and all default to the off state, so only set them when '
    'the description actually implies them:\n'
    '  * jawStyle = plain|round|jawline|chin. plain is the flat chin block and '
    'is the default, but do NOT give the whole cast a plain jaw: in 29 recent '
    'recipes jawline and chin never appeared once, which flattens every face '
    'into the same silhouette. Budget: plain 40%, round 22%, jawline 22%, '
    'chin 16%. round = soft young/feminine lower face. jawline = hard '
    'square jaw for soldiers, mecha and heavy armour. chin = pointed lower face '
    'for elves and sharp villains. It only reshapes the SAME jaw colour, so it '
    'costs no extra colour slots.\n'
    '  * eyeShape = auto|almond|round|sharp|wide|half. auto is the default '
    'detailed eye. almond adds a double-eyelid line. round = big round youthful '
    'eye. sharp = upturned fierce eye (fox, killer, arrogant noble). wide = '
    'vertically enlarged eye. half = half-closed eye (lazy, cold, bored). Only '
    'applies when eyeStyle="detailed". Do NOT always write auto: across a set of '
    'detailed-eye characters use auto 40%, almond 18%, round 15%, sharp 15%, '
    'wide 12%.\n'
    '  * pupilStyle = auto|vertical|round|none|slit. Only applies when '
    'eyeStyle="detailed". vertical = beast/dragon vertical slit iris — the '
    'strongest single non-human signal, use it for dragons, beasts, demon '
    'kin. none = solid glowing eye with no pupil (constructs, undead, gods). '
    'slit = narrow off-centre pupil. Budget across detailed-eye characters: '
    'auto 55%, round 20%, none 9%, slit 8%, vertical 8% — vertical and none '
    'are strong signals, never hand them to an ordinary villager.\n'
    '  * eyeColorL / eyeColorR = heterochromia. Fill BOTH with different '
    'palette colours or leave BOTH "none" — a single one is invalid and gets '
    'dropped downstream. Only use when the description names two different '
    'eye colours. Remember L/R are the character\'s own left and right.\n'
    '  * faceAccent = a palette colour that draws a 2px cheekbone/brow-ridge '
    'mark on row 9 next to the forehead gem. THIS FIELD IS NEARLY ALWAYS '
    '"none" BY MISTAKE — it has a real use, so decide it deliberately rather '
    'than skipping it. Set it when the face needs visible bone structure at '
    '32x32: a gaunt/undead/skeletal character (hollow cheeks), a hard '
    'weathered veteran (brow ridge), a mecha/android face plate, or any face '
    'whose prose calls out cheekbones, hollow cheeks or a heavy brow. Use '
    'skinShade (one step darker than skin) for a shadowed cheekbone, a light '
    'or glow colour for a raised brow-ridge highlight. Leave "none" for a '
    'soft young face — but do NOT leave "none" merely because nobody '
    'mentioned cheekbones: a skeletal or armored face with "none" reads flat. '
    'Never put a colour here on a fully masked face (eyeStyle="visor").\n'
    '  Never invent a pointed chin, a vertical pupil or odd eyes for a '
    'character the user did not describe that way. Clothes-only descriptions '
    'keep jawStyle=plain / eyeShape=auto / pupilStyle=auto.\n'
    '- FEATURE STYLES (v13). mouthStyle, browStyle, noseStyle, blushStyle and '
    'scarStyle pick the SHAPE of a feature that is already on; they cost no '
    'colours. Their frequencies in 145 hand-drawn skins are given, so use them '
    'the way real skins do rather than picking your favourite:\n'
    '  * mouthStyle = line|smile|wide|open|grim|smirk|grin|fang|pout|lips. '
    'Do NOT default to line - it is the second biggest source of "every face '
    'looks the same" after the brow. Of 124 real mouths the widest row is 6px '
    'on 57% and spreads across 1-5px on the rest, so both wide and short '
    'mouths must appear. Budget: line 22%, smile 20%, wide 14%, open 10%, '
    'grim 10%, smirk 8%, grin 8%, fang 4%, pout 2%, lips 2%. '
    'wide = flat, full width (very common - plain, unreadable characters); '
    'line = a short 4px neutral stroke; smile = corners up, centre dipped; '
    'open = two rows with a darker interior (shouting, singing, undead); '
    'grim = corners pressed down (soldier, stoic); smirk = one side raised '
    '(rogue, trickster); grin = upper line plus teeth (cheerful, comic); '
    'fang = teeth plus one tusk (monster, beast-kin); '
    'pout = 2px pursed lips (child, sullen); '
    'lips = two rows of different width (full lips).\n'
    '  * browStyle = straight|wide|thick|thin|angry|sad|arched. Do NOT default '
    'to straight: of 117 real brows, the widest row is 6px on 52% of faces and '
    '4px on only 12%, so wide is the most common brow, not straight. Budget: '
    'wide 30%, straight 24%, thick 18%, thin 14%, angry 8%, sad 3%, arched 3%. '
    'wide = the brow runs all the way to the side of the face (most common); '
    'straight = two short 2px strokes; thick = two rows (brawler, beast-kin); '
    'thin = a single hairline per side (delicate, female, scholar); angry = '
    'inner ends dropped (fierce, soldier); sad = inner ends raised (worried); '
    'arched = one pixel peaked in the middle (refined, noble). '
    'Only read when brow is not "none".\n'
    '  * noseStyle = dot|line|bridge. dot 40%, line 30%, bridge 30%. A nose '
    'shadow appears on 59% of real faces (measured on 201 hand-drawn skins), '
    'and 74% of those are TWO rows deep - so bridge (a 2px vertical shadow, the '
    'most three-dimensional and closest to real faces) must not be a rarity; '
    'in 29 recent recipes it appeared zero times. dot = single pixel (subtle); '
    'line = 2px horizontal; bridge = 1x2 vertical. Leave nose="none" for the '
    'remaining 41%.\n'
    '  * blushStyle = cheek|band, and "cheek" is the default — do NOT write '
    'blushStyle unless the blush is one continuous band across the nose bridge, '
    'in which case write "band". cheek = two small patches under the eyes; '
    'band only on a warm, lively face '
    'whose skin is not pale (pale skin + band reads as a mask). Blush appears '
    'on 37% of real faces, and NEVER together with a beard.\n'
    '  * scarStyle = cheekL|cheekR|brow|cross. Only when scar is not "none"; '
    'scars are 6% of real faces.\n'
    '  * maskStyle = half|eyes + maskHex. A cloth mask: "eyes" covers the eye '
    'band only, "half" covers nose and mouth. Write maskHex ONLY when '
    'maskStyle is "half" or "eyes" — with maskStyle "none" the colour is '
    'meaningless and must be left out. Real skins use a mask on 0.9% of '
    'faces, so this is for a character explicitly described as masked — never '
    'as an alternative to drawing a face.\n'
    '- PATTERN IS OPTIONAL AND DEFAULTS TO "none". Add a pattern ONLY when '
    'the user explicitly described a fabric print or the named character has '
    'a signature one — otherwise leave ALL THREE body/arms/legs patterns as '
    '"none". Do NOT use patterns to make characters distinct: use the '
    'dark/light shades of the described base color for that. Plain armor, '
    'suits, sci-fi gear and single-color characters must stay pattern-free. '
    'When a print IS described, map it: plaid = lumberjack / kilt, '
    'stripeH = sailor shirt / tee, stripeV = pinstripe suit, checker = '
    'harlequin / knit, dots = polka dress, diamond = quilted armor / scales, '
    'hem = contrasting bottom band. Set patternScale 2 by default '
    '(1 = fine, 4 = bold); the print color is chosen automatically for '
    'maximum contrast, so you do not need to name it.\n'
    '- GARMENT DETAIL (body.detail): ONE small piece of hardware on the torso '
    'front — buttons = buttoned shirt or coat, zipper = jacket or racing '
    'suit, pocket = apron / workwear / cargo shorts, stitch = quilted or '
    'mended garment, patch = repaired cloth or faction insignia. Read the '
    'Part 1 text for these and map them; write "none" only when they are '
    'absent. NEVER put a belt here: belts belong to legs.belt / outer.belt, '
    'which already exist, and using detail for a belt means the actual belt is '
    'lost. A detail is NOT a pattern: the pattern covers the cloth, the detail '
    'is two or three pixels of hardware sitting on top. Never combine it with '
    'emblem (same spot) and skip it on a bold all-over print. detailColor '
    '"auto" picks a neutral metal grey that always separates from the cloth — '
    'leave it "auto" unless a specific metal is described.\n'
    '- PALETTE MAY GROW: beyond the 9 named keys you may add material colors '
    'as "#RRGGBB" (e.g. "hair":"#3A2A1C", "steel":"#8A929E", '
    '"leather":"#6B4A2F"), up to 24 extra keys, lowercase names. Reference '
    'them exactly like the built-in keys — this is how you get more than 9 '
    'shades without repeating hex codes in every field.\n'
    '- SILHOUETTE FIRST: other players see the outline before any detail. '
    'Give hair/hood/hat characters outer.hat so hair wraps over the top, back '
    'and SIDES of the head — a single front fringe looks like a bald head with '
    'a sticker. A long-haired or hooded character MUST have outer.hat="hair"; '
    'a helmeted knight MUST have hatStyle="helmet". Plain bald adults are the '
    'only case for hat="none". Shrink the finished skin to 32x32 in your mind: '
    'if the profession is unreadable, fix the silhouette before adding pixels.\n'
    '- OUTER LAYER (the second, slightly larger skin layer) = hats, hair, '
    'jackets, sleeves, pants, glasses, cuffs. Drawn on top of the base layer; '
    'transparent parts reveal the base.\n'
    '  * OUTER IS ON BY DEFAULT: "auto" is the default for hat/jacket/'
    'sleeves/pants, and the painter derives the shell from the base layer '
    '(hat = hair; jacket/sleeves/pants inherit the colour AND the pattern '
    'regions already on that body part, darkened one step, then get a '
    'shoulder highlight, a hem shadow and an outline — so the garment is '
    'solid cloth but keeps the inner colour separation). You can simply '
    'omit those four keys. Give an explicit palette colour ONLY when the '
    'coat / sleeve / trouser colour DIFFERS from the body underneath.\n'
    '  * Use "none" ONLY for a part the description says is absent — '
    'sleeveless, shorts, bare legs, bald, or a head fully covered by a mask. '
    'Never write "none" just because the description did not mention it.\n'
    '  * hat: "hair" for hair/hood/long hair, "cap" for a peaked cap, '
    '"helmet" for a full face-covering helmet/mask; hatTrim = visor/hairband.\n'
    '  * glasses: "trim" (or any dark color) when the character wears glasses; '
    'glassesStyle round/square/visor. Lens centers stay transparent so the '
    'eyes show through.\n'
    '  * cuffs: color for a distinct wrist band/sleeve cuff; otherwise "none".\n'
    '- CAPE is a SEPARATE 64x32 texture, not part of the skin UV. Set '
    '"cape.enabled": true ONLY when the description explicitly names a cape, '
    'cloak, mantle or back garment — this applies to ORIGINAL characters '
    'too, not only famous ones. Examples: "red cape", "flowing crimson cape '
    'from the shoulders", "wizard cloak". NEVER infer a cape from the '
    'character name or archetype: ninja, knight, wizard, pirate and samurai '
    'do NOT get a cape unless a cape is actually written in the description.\n'
    '- CAPE NEGATION IS ABSOLUTE: if the description says "no cape", '
    '"without a cape", "no cloak", "不要披风", "别加披风" or any equivalent, '
    '"cape.enabled" MUST be false — even when the archetype usually wears '
    'one, and even when an expanded description added cape words. When no '
    'cape is mentioned at all, also use false. The cape is rendered behind '
    'the player; "base" is the main color, "trim" the edge, "emblem" a '
    'centered back symbol, "style" plain/border/emblem.\n'
    '- BACK of the outfit MUST be designed: if the user described back '
    'details (cape, emblem, hood, long hair, backpack), put them into the '
    'outer layer or cape fields instead of dropping them.\n'
    '- PNG preview shows: head with eyes/crest/hat/glasses/hair, torso with '
    'chest plate and lower color blocks, arms/legs with shoulder/wrist/belt/'
    'boot seams, outer hat/jacket/sleeves/cuffs, and a separate cape texture. '
    'Design for that.\n'
    '- SELF-CHECK before emitting JSON (do it silently, do NOT print it): '
    '(1) head.base=skin/helmet while body/arms.base=clothing and none '
    'of them is "none"; (2) grayscale test: head brighter than torso, '
    'torso brighter than limbs, boots darkest; (3) the seams match the outfit '
    'described — three or four for plain clothes, more only when the '
    'description names them; (4) outer.hat/hatStyle match the description '
    '(hair/cap/helmet) and '
    'are "none" ONLY for a bald or fully masked head, while jacket/sleeves/'
    'pants stay "auto" unless the description says that piece is absent; '
    'and when the brief carries a "headwear" line, hatStyle is that exact '
    'word — re-deriving it from the prose instead of the slot is a failure; '
    'and head.hairStyle is set with an explicit value for every head whose '
    'hair is visible (a beast-kin with animal ears still needs both hairStyle '
    'AND crestStyle="horns"); '
    '(5) visible faces have brow+mouth, masked faces use '
    'visor; (6) all patterns "none" unless the user explicitly named a '
    'print; (7) every color field references a key that exists in palette; '
    '(8) cape.enabled matches the text: explicit negation = false, no '
    'mention = false, only a written cape/cloak = true, never inferred from '
    'the character type; (9) eyeStyle is chosen by ROLE and must be spread '
    'across the cast, never one value for everyone - budget for ordinary humans: '
    'lidded 40% (everyday: shopkeeper/student/clerk/villager/librarian/barista/'
    'postman/nurse), detailed 28% (lead/hero/idol/performer), upturn 14% '
    '(athlete/skater/streetwear/bartender/actor), narrow 10% (night guard/'
    'veteran/hacker/mechanic/sniper/elder), dot 8% (robot/mech/doll/mascot). '
    '"narrow" ONLY when the prose itself calls the eyes a slit or cold narrow '
    'line; "visor" only when the face is physically covered; "oval" only for an '
    'explicitly mechanical/glowing round eye. A stern or cool character card is '
    'NOT a reason to upgrade to detailed. '
    '(10) '
    'garmentStyle, hemCut, rampSteps and colorLimit are all set to a '
    'deliberate value — never left at a default just because nothing was '
    'said; (11) edgeLight follows the brief slot, and when you must decide it '
    'yourself, true only for thick cloth/leather/fur and false for plate, tight '
    'flat fabric or a near-white body — NOT "false only if near-white"; (12) the '
    'identity parts (shoulder/sash/belt/buckle/collar/chestEmblem) are set '
    'ONLY for accessories actually described — never invented from the '
    'character name (no automatic gold band, no automatic cape emblem), and '
    'all left "none" when the description does not name them; (13) armStyle '
    'and legStyle are WRITTEN (never omitted) whenever the brief carries a '
    'limbStyle line, and cuffStyle is "none" whenever armStyle="short" '
    'because bare forearms have no cuff. '
    'If any check fails, fix the JSON before output.\n'
    '- Respect body type if stated (slim = narrower, but the JSON is the same).';

/// 弱模型精简版配方提示词：保留完整 schema 与核心规则，砍掉冗长示例。
///
/// 小模型（旧版 qwen / glm-4 / gpt-4o 等）上下文与指令遵循能力较弱，长提示词
/// 反而更容易让它输出非法 JSON 或漏字段；精简后只讲必守规则，稳定性优先，
/// 层次细节交给本地的同色系兜底逻辑补足。
const String kRecipeGenSystemLite =
    'You are a Minecraft pixel skin designer. Output ONLY ONE JSON object '
    '(no markdown fence, no extra text) for a 64x64 skin.\n'
    'Schema (color = palette key, "#RRGGBB", or "none"):\n'
    '{"name":"","palette":{"base":"#RRGGBB","dark":"","light":"","accent":"",'
    '"accent2":"","eye":"","glow":"","trim":"","skin":""},'
    '"head":{"base":"base","foreheadGem":"glow|none",'
    '"eyeStyle":"lidded|detailed|upturn|narrow|dot|oval|visor|none","eye":"eye","jaw":"dark",'
    '"brow":"dark|none","mouth":"dark|none",'
    '"mouthStyle":"line|smile|wide|open|grim|smirk|grin|fang|pout|lips","blush":"none",'
    '"nose":"dark|none","scar":"none","beard":"none",'
    '"hairStyle":"none|short|crop|side|bob|long|bang|mohawk|bun|twintail|slick|swept|part|partR|curtain|wispy|messy|longpart|longpartR|ponytail",'
    '"hairHex":"#RRGGBB","browStyle":"straight|wide|thick|thin|angry|sad|arched",'
    '"noseStyle":"line|dot|bridge",'
    '"scarStyle":"cheekL|cheekR|brow|cross",'
    '"maskStyle":"none|half|eyes","maskHex":"#RRGGBB"},'
    '"body":{"detail":"none|buttons|zipper|pocket|stitch|patch",'
    '"detailColor":"auto","chest":"accent|none","side":"accent2",'
    '"inner":"accent|none","emblem":"glow|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond",'
    '"patternScale":2},'
    '"arms":{"shoulder":"accent|none","side":"accent2|none",'
    '"wrist":"accent|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond",'
    '"patternScale":2},'
    '"legs":{"center":"accent|none","side":"accent2|none",'
    '"boot":"dark","trunks":"accent|none","belt":"accent2|none",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond",'
    '"patternScale":2},'
    '"outer":{"hat":"auto|base|accent|dark|none",'
    '"hatStyle":"auto|helmet|hair|cap|hood","hatTrim":"accent|none",'
    '"jacket":"auto|base|accent|none",'
    '"sleeves":"auto|base|accent|none","pants":"auto|base|accent|none",'
    '"glasses":"trim|none","glassesStyle":"round|square|visor",'
    '"cuffs":"accent|none","garmentStyle":"auto|panel|full|outline|open|sleeve",'
    '"armStyle":"auto|panel|short|full|outline|open|sleeve",'
    '"legStyle":"auto|panel|short|full|outline|open|sleeve",'
    '"shoulder":"accent|none","sash":"accent2|none","belt":"dark|none",'
    '"buckle":"glow|none","collar":"accent|none","chestEmblem":"glow|none",'
    '"cuffStyle":"band|frill|none",'
    '"hemCut":"none|ragged|split|asym","rampSteps":5,"edgeLight":true},'
    '"cape":{"enabled":true|false,"base":"accent|none","trim":"trim|none",'
    '"emblem":"glow|none","style":"plain|border|emblem"},'
    '"noise":0.07,"colorLimit":22}\n'
    'Rules:\n'
    '- Do NOT emit "shading" or "trimOutline": both are fixed on the renderer '
    'side (ramp shading is always on). Do NOT emit "patternColor" either - it '
    'is auto-picked from the palette by contrast against the part base color.\n'
    '- INPUT MAY HAVE TWO PARTS: prose, then a block of "key = value - reason" '
    'lines. That block is a DECISION LIST that maps 1:1 onto JSON fields '
    '(eyeStyle→head.eyeStyle, garmentStyle/hemCut/rampSteps/edgeLight→outer.*, '
    'colorLimit→top-level). Honour it; fall back to your own judgement only '
    'for absent slots.\n'
    '- NEVER emit "|" in a field value. "a|b|c" in the schema means CHOOSE ONE, '
    'not a literal value. eyeStyle must be exactly one of "lidded", '
    '"detailed", "upturn", "narrow", "dot", "oval", "visor", "none", never '
    '"detailed|none". Colors must be palette '
    'keys or "#RRGGBB", never a ' 
    'bare word like "red"/"gold". Add a role-named palette key first if needed.\n'
    '- RENDER QUALITY (set all four, never leave default): '
    'head.eyeStyle - chosen by ROLE, spread across the cast: '
    'lidded 40% (everyday: shopkeeper/student/clerk/villager/librarian/barista), '
    'detailed 28% (lead/hero/idol/performer), upturn 14% '
    '(athlete/skater/streetwear/bartender/actor), narrow 10% (night guard/'
    'veteran/hacker/mechanic/elder), dot 8% (robot/mech/doll/mascot). '
    '"oval" is a flat 2x2 block that reads as a '
    'rectangle, use it only for a mechanical/glowing round eye; the old habit of '
    'writing "detailed" for every face is what made the output look alike; '
    'outer.garmentStyle = auto/panel(solid cloth face, the default and what '
    'most real skins use) / full(tight suit) / outline(vest, middle shows '
    'inner) / open(open-front coat) / sleeve(jacket tube worn OVER something); '
    'outer.hemCut = none / ragged(tattered, hide) / split(long coat vent) / '
    'asym(draped); outer.rampSteps = 6 for cloth-fur-leather, 4 for '
    'metal-glass, 5 for mixed. ALWAYS set "colorLimit" inside 12-24: 16 for '
    'a single-colour character, 18-22 normal, 24 busy — uncapped ramp+noise '
    'explodes to 300+ shades and reads as frosted plastic.\n'
    '- IDENTITY PARTS (drawn on top of the shell, all default "none"): set '
    'outer.shoulder for shoulder plates/a mantle, outer.sash for a diagonal '
    'cross-body strap, outer.belt+buckle for a waist belt, outer.collar for '
    'a V lapel, outer.chestEmblem for a chest badge, only when the description '
    'actually names them. NEVER invent a part from the character name. '
    'outer.cuffStyle band(plain)/frill(ruffle). armStyle/legStyle default auto '
    '(non-full→sleeve); set full for tight sleeves/trousers.\n'
    '- Write 10+ palette keys, not just 9: add role shades skinShade (face '
    'shadow), hair, and one per material; reference them by key everywhere.\n'
    '- Give every visible face a brow and a mouth (a face with eyes only looks '
    'blank); jaw=skinShade, brow=hair, mouth=trim. Default pattern to "none" '
    'on body/arms/legs. Use a pattern ONLY when the user explicitly named a '
    'plaid/stripe/checker/dots print.\n'
    '- HAIR: always write head.hairStyle (none/short/crop/side/bob/long/bang/'
    'mohawk/bun/twintail/slick/swept/part/partR/curtain/wispy/messy/longpart/'
    'longpartR/ponytail) and head.hairHex (#RRGGBB). This is what '
    'decides how much of the 8x8 face the hair covers, so omitting it makes '
    'every head look alike. Keep hairHex at least 0.20 brightness away from the '
    'skin colour. crestStyle is only for animal ears or horns.\n'
    '- FEATURE SHAPES: mouthStyle line/smile/wide/open/grim/smirk/grin/fang/'
    'pout/lips (do not default to line), browStyle '
    'wide/straight/thick/thin/angry/sad/arched '
    '(wide is the most common - 52% of real brows reach the side of the face), '
    'noseStyle dot/line/bridge (bridge is the closest to real faces - 74% of '
    'real nose shadows are two rows deep), jawStyle plain/round/jawline/chin '
    '(do not give the whole cast a plain jaw), '
    'bridge, scarStyle cheekL/cheekR/brow/cross, '
    'maskStyle half/eyes (maskHex only when a mask is set). blushStyle is '
    'optional and defaults to cheek — write '
    'it only as "band" for a blush running across the nose bridge. Set them '
    'all only when the feature exists (brow, nose, '
    'blush, scar are absent on many faces — real skins have a nose shadow on '
    '31%, blush on 37%, scar on 6%). Blush never with a beard.\n'
    '- SEAMS: fill the ones the outfit has, not a fixed count — real skins run '
    'boots 53%, trousers 59%, sleeves 57%, jacket 48%, but a waist belt only '
    '16% and shoulder plates 8%. Plain clothes get three or four seams.\n'
    '- head.base = skin/helmet color. body.base / arms.base / legs.base are all '
    'fixed to the clothing color on the renderer side, so do not emit them '
    '(only set body.base="skin" for a bare-chested hero). '
    'Torso darker than head, limbs darker than torso, boots '
    'darkest. Use dark/light shades so parts separate in grayscale.\n'
    '- Seams: draw the ones the outfit has — neckline(chest), side panels, boots, '
    'wrist are common; shoulder plates, belt, cuffs, emblem are rare and '
    'need a reason. All-"none" accessories look like a '
    'naked mannequin. Give hair/hood/helmet characters outer.hat so the '
    'silhouette reads at a distance.\n'
    '- Every color MUST come from the user description. A single-color character '
    'uses DARK/LIGHT shades of that color for side/lower parts; never add red, '
    'purple or gold unless described.\n'
    '- Include the accessories the user named (cape/hat/glasses/emblem). '
    'outer.hat/jacket/sleeves/pants DEFAULT to "auto" — just omit them and '
    'the painter adds hair plus a matching outer shell; write "none" only for '
    'a piece the description says is absent (sleeveless, shorts, bald, full '
    'mask). Keep it flat and blocky.\n'
    '- cape.enabled = true ONLY when a cape/cloak/mantle is explicitly '
    'described; "no cape"/"不要披风"/"without a cape" forces false; no '
    'mention = false. Never infer a cape from the character type.\n'
    '- Named characters use their canonical colors; original characters use only '
    'the described colors.\n'
    '- SELF-CHECK silently before output: clothing bases set, 4-step grayscale '
    'ladder, 6+ seams filled, outer defaults left as "auto" unless a piece is '
    'explicitly absent, brow+mouth for visible faces, patterns none unless '
    'named, every color key defined, cape matches text (negation and silence '
    'both mean false).';

/// 配方生成异常。
class RecipeGenException implements Exception {
  final String message;
  const RecipeGenException(this.message);

  @override
  String toString() => message;
}

/// 观察**归一化之前**的原始配方，用于生成链路埋点。
///
/// 存在的理由：模型在哪些字段上「没给值」是提示词质量的核心指标，而这个信息
/// 只在 `normalizeRenderFields()` 执行**之前**存在——那一步会把缺失字段补全，
/// 补完就再也分不清「模型给了」和「代码兜底」。所以这里开一个只读回调，
/// 让调用方在补全前截获一份。
///
/// 刻意设计成纯数据回调而不是直接依赖日志模块：核心层保持零磁盘依赖，
/// 埋点要不要落盘、落哪里，由 UI 层决定。
typedef RawRecipeObserver = void Function(SkinRecipe raw);

/// 明确知道标准配色的角色直接走本地模板，不再让模型自由发挥。
///
/// 用户只输入「超人 / 迪迦奥特曼」这种 canonical 角色名时，模型很容易把
/// 主色蔓延成全身纯色（超人全身红、奥特曼没有彩色计时器）。这里用 v9 标准
/// 固定配方保证标志性造型：超人蓝衣红裤黄腰带 S 徽记，奥特曼红银双色 +
/// 额头/胸口计时器 + 头部冠饰；带额外描述（如「赛博朋克超人」）时不套模板。
///
/// 参考图路线会用到它的另一面：半身像看不到靴子/腰带时，`presetZoneColors`
/// 从这份配方里反查该角色的真实配色，当先验交给配方模型。
SkinRecipe? canonicalRecipeFor(String input) {
  final n = input.trim().toLowerCase().replaceAll(RegExp(r'[\s·・._-]+'), '');

  // —— 奥特曼系列：红银双色 + 计时器 + 头部冠饰，按 v9 接缝清单画满 ——
  final ultraman = _ultramanTemplate(n);
  if (ultraman != null) return ultraman;

  const keys = <String>{'超人', 'superman', '超人superman', '克拉克肯特', 'clarkkent'};
  if (!keys.contains(n)) return null;

  return SkinRecipe.fromJson({
    'name': '超人 Superman',
    'palette': {
      'base': '#2B5FC8', // 战衣蓝
      'dark': '#1D3F8A', // 阴影蓝
      'light': '#5B8EEA',
      'accent': '#C4182C', // 红裤/靴/披风
      'accent2': '#FFD700', // 腰带
      'eye': '#141418',
      'glow': '#FFD700', // 胸口 S 徽记
      'trim': '#141418', // 黑发/披风描边
      'skin': '#E8BD93',
    },
    'head': {
      'base': 'skin',
      'crest': 'none',
      'crestStyle': 'none',
      'foreheadGem': 'none',
      'eyeStyle': 'narrow',
      'eye': 'eye',
      'jaw': 'skin',
    },
    'body': {
      'base': 'base',
      'chest': 'none',
      'side': 'dark',
      'inner': 'none',
      'emblem': 'glow',
      'lower': 'dark',
    },
    'arms': {
      'base': 'base',
      'shoulder': 'none',
      'side': 'dark',
      'wrist': 'none',
      'lower': 'dark',
    },
    'legs': {
      'base': 'base',
      'center': 'none',
      'side': 'dark',
      'boot': 'accent',
      'trunks': 'accent',
      'belt': 'accent2',
    },
    'outer': {
      'hat': 'trim',
      'hatStyle': 'hair',
      'hatTrim': 'none',
      'jacket': 'none',
      'sleeves': 'none',
      'pants': 'none',
      'glasses': 'none',
      'glassesStyle': 'round',
      'cuffs': 'none',
    },
    'cape': {
      'enabled': true,
      'base': 'accent',
      'trim': 'trim',
      'emblem': 'glow',
      'style': 'emblem',
    },
  });
}

/// 奥特曼系列固定配方（v9 标准：11–14 角色色键 + 八项接缝填六项以上）。
/// 奥特曼是“光头 + 头部冠饰”的外星人，剪影靠 head.crest / foreheadGem 撑，
/// 所以 outer.hat 留 none 是刻意的 —— 这不是 v9 里要抓的“光秃秃普通人类”。
SkinRecipe? _ultramanTemplate(String n) {
  // 精确白名单：只认「角色名 + 奥特曼 / Ultraman」的干净输入。
  // 不能用 contains，否则「赛博朋克迪迦奥特曼」这种带风格的输入也会被套成标准造型。
  const tiga = <String>{
    '迪迦',
    '迪迦奥特曼',
    'tiga',
    'ultramantiga',
    'diga',
    '迪迦奥特曼tiga',
  };
  const zero = <String>{'赛罗', '赛罗奥特曼', 'zero', 'ultramanzero', '赛罗奥特曼zero'};
  const taro = <String>{'泰罗', '泰罗奥特曼', 'taro', 'ultramantaro', '泰罗奥特曼taro'};
  const classic = <String>{
    '奥特曼',
    'ultraman',
    '初代奥特曼',
    'ultraman初代',
    '初代',
    '鹫尾',
  };
  final Map<String, dynamic>? json;
  if (tiga.contains(n)) {
    json = _tigaRecipe;
  } else if (zero.contains(n)) {
    json = _zeroRecipe;
  } else if (taro.contains(n)) {
    json = _taroRecipe;
  } else if (classic.contains(n)) {
    json = _ultramanRecipe;
  } else {
    return null;
  }
  return SkinRecipe.fromJson(json);
}

/// 迪迦奥特曼：红 + 紫银 + 银脸，胸口蓝计时器，头部蓝鳍。
const Map<String, dynamic> _tigaRecipe = {
  'name': '迪迦奥特曼 Ultraman Tiga',
  'palette': {
    'base': '#D5DCE8',
    'dark': '#8F9BB0',
    'light': '#F2F5FA',
    'accent': '#C8102E',
    'accent2': '#7C3FA8',
    'eye': '#F5D547',
    'glow': '#35C8F0',
    'trim': '#2A2E38',
    'skin': '#D5DCE8',
    'skinShade': '#A8B2C4',
    'armor': '#B8C2D2',
    'visor': '#F2F5FA',
  },
  'head': {
    'base': 'skin',
    'crest': 'accent2',
    'crestStyle': 'center',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'accent2',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'accent',
    'side': 'accent2',
    'wrist': 'armor',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'armor',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'accent',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 赛罗奥特曼：红银 + 金色头镖（horns）+ 蓝色眼睛。
const Map<String, dynamic> _zeroRecipe = {
  'name': '赛罗奥特曼 Ultraman Zero',
  'palette': {
    'base': '#D8DEE8',
    'dark': '#8C97AB',
    'light': '#F3F6FB',
    'accent': '#C8102E',
    'accent2': '#E8B830',
    'eye': '#4FC3F7',
    'glow': '#35C8F0',
    'trim': '#242A34',
    'skin': '#D8DEE8',
    'skinShade': '#A6B0C2',
    'armor': '#BCC6D6',
    'gold': '#E8B830',
  },
  'head': {
    'base': 'skin',
    'crest': 'gold',
    'crestStyle': 'horns',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'gold',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'gold',
    'side': 'accent',
    'wrist': 'armor',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'gold',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'gold',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 泰罗奥特曼：红银 + 金色奥特之角 + 手镯护腕。
const Map<String, dynamic> _taroRecipe = {
  'name': '泰罗奥特曼 Ultraman Taro',
  'palette': {
    'base': '#D2D9E6',
    'dark': '#8792A8',
    'light': '#F0F4FA',
    'accent': '#C8102E',
    'accent2': '#E8B830',
    'eye': '#F5D547',
    'glow': '#35C8F0',
    'trim': '#262B35',
    'skin': '#D2D9E6',
    'skinShade': '#A2ADBF',
    'armor': '#B4BFD0',
    'gold': '#E8B830',
  },
  'head': {
    'base': 'skin',
    'crest': 'gold',
    'crestStyle': 'center',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'accent2',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'accent',
    'side': 'accent2',
    'wrist': 'gold',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'gold',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'accent',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 初代奥特曼：经典红银，银色头鳍（stripe）+ 胸口蓝计时器。
const Map<String, dynamic> _ultramanRecipe = {
  'name': '初代奥特曼 Ultraman',
  'palette': {
    'base': '#D4DAE6',
    'dark': '#8893A8',
    'light': '#F2F5FA',
    'accent': '#C8102E',
    'accent2': '#B0BACB',
    'eye': '#F5D547',
    'glow': '#35C8F0',
    'trim': '#252A34',
    'skin': '#D4DAE6',
    'skinShade': '#A4AEC0',
    'armor': '#B8C2D2',
    'silver': '#E6EAF2',
  },
  'head': {
    'base': 'skin',
    'crest': 'silver',
    'crestStyle': 'stripe',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'accent2',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'accent',
    'side': 'accent2',
    'wrist': 'armor',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'silver',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'accent',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 帽子的配额稀释，只做一件很小的事：把一部分 `cap` 改判成 `hair`。
///
/// 实测 100 条里 hatStyle 是 cap 89 条。帽子画在**外层贴图**上，正面会盖住
/// 内层头部的上两行——内层发型再怎么拉开花样，观感上也被同一顶帽子压平了。
///
/// 只动 cap 的两个理由：
///   1. 它是模型的默认安全值，多数日常角色本来就不该戴帽子；
///   2. helmet（安全帽/铁盔）、hood（兜帽）是描述真正驱动的，护士帽/厨师帽
///      这类职业标识也靠 cap 表达，所以保留 78%，只放 22% 出来。
String dilateHatBudget(String style, String name) {
  if (style != 'cap') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 100;
  return t < 78 ? 'cap' : 'hair';
}

/// 发型的配额稀释。这是把「头部差异度」拉起来的主要杠杆。
///
/// 实测 100 条配方：hairStyle 是 short 46 / bob 22，两档占 68%；再叠加
/// hatStyle 里 cap 占 89%，头部正面最上面三四行（也就是一半的头）永远是
/// 「一顶帽子 + 一层齐刘海」。逐格量化出来的明暗结构差 0.274，真人 0.375，
/// 「几乎同一张脸」的配对占比 3.2%，真人只有 0.9%。
///
/// 真人依据（`Output/hair_profile.py`，115 张能判出肤色的样本）：额头被头发
/// 盖住 0 行占 34%、1 行 32%、2 行 19%、3 行 25%。而渲染器旧 12 档里
/// frontRows 最小是 1，"完全不遮额头"这一大群人根本没有对应画法，所以新增
/// 了 swept（front=0）。
///
/// 取舍：short 是模型的「安全默认」，但它语义中性（不承载「寸头」这种强描述），
/// 改成 crop 更短、side 侧分、long 长发都不会毁掉角色；而 none（光头）、
/// mohawk、bun、bang 这些是被描述真正驱动的，一律放行不碰。
String dilateHairBudget(String style, String name) {
  if (style != 'short' && style != 'bob') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 100;
  const table = [
    // 非齐刘海一组合计 47：真人绝大多数刘海不是一条水平线（偏分 14+12、
    // 中分开缝 10、碎刘海 10、后梳露额 10），这是「脸以上都长得一样」的
    // 主因——旧表里 8 列同一高度占了 90%。
    ['short', 14],
    ['part', 14],
    ['partR', 12],
    ['curtain', 10],
    ['wispy', 10],
    ['swept', 10],
    ['bang', 8],
    ['bob', 8],
    ['crop', 6],
    ['side', 4],
    // 长发改变角色设定较多，只给很小的份额。
    ['long', 2],
    ['longpart', 1],
    ['longpartR', 1],
  ];
  for (final e in table) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'short';
}

/// 发型形状档：把「发长 / 发量」从固定 0 散成一小组离散档位。
///
/// 之前每个 hairStyle 只有一套几何（表里写死的正面/两鬓/后脑行数），模型又
/// 从不写这两个字段，于是同一种发型的所有角色轮廓像素级一样——这是「特征
/// 多样性」缺失的主因之一。这里按角色名做 FNV 散列取档：同一角色每次生成
/// 稳定，不同角色能拉开。短发系几乎不动发长，硬拉成过肩会直接毁掉设定。
({double length, double volume}) dilateHairShape(String style, String name) {
  if (style == 'none' || style.isEmpty) {
    return (length: 0.0, volume: 0.0);
  }
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 7) ^ (h2 ~/ 233)) & 0x7fffffff;

  const longSide = {
    'bob', 'long', 'longpart', 'longpartR', 'curtain', 'ponytail',
    'twintail', 'messy', 'wispy',
  };
  const midSide = {'part', 'partR', 'side', 'bang', 'hair', 'bun'};

  final List<double> lenLadder;
  if (longSide.contains(style)) {
    lenLadder = const [0.0, 0.2, 0.35, 0.5];
  } else if (midSide.contains(style)) {
    lenLadder = const [0.0, 0.0, 0.15, 0.3];
  } else {
    lenLadder = const [0.0, 0.0, 0.0, 0.15];
  }
  // 发量上限压在 +0.35（正面发际线最多再压一行），下限 -0.5（露一行额头）：
  // 再往上会把眼睛盖住，再往下就是「剃了鬓角」。
  const volLadder = [-0.5, -0.25, 0.0, 0.25, 0.35];

  return (
    length: lenLadder[t % lenLadder.length],
    volume: volLadder[(t ~/ 5) % volLadder.length],
  );
}

/// 五官形状档：嘴宽 / 眼距。
///
/// 嘴宽本身已按角色名抽真人分布（6px 57%、2px 13%…），但「抽」出来的是运气，
/// 配方层没法按设定主动调；眼距则完全没散过——所有角色都是 x9–10 / x13–14，
/// 把 30 张自研皮肤的头部正面叠起来就是一个清晰的黑框。
///
/// 这里按名字散两档，全部是 ±1px 级别的微调：嘴宽 ±0.5（约 ±1px），
/// 眼距 20% 外扩 / 20% 内收（内收时眼宽同时收到 1px，避免粘连）。
({double mouthWidth, double eyeGap}) dilateFaceShape(String name) {
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 13) ^ (h2 ~/ 397)) & 0x7fffffff;
  const mouthLadder = [-0.5, 0.0, 0.5, 0.5];
  const gapLadder = [0.0, 0.0, 1.0, -1.0];
  return (
    mouthWidth: mouthLadder[t % mouthLadder.length],
    eyeGap: gapLadder[(t ~/ 7) % gapLadder.length],
  );
}

/// 发色明度下限：把「纯黑」抬成「有明度的深色」。
///
/// 依据（`Output/hair_color_profile.py`，取「露额那一行正上方的像素」当发色，
/// 避开了帽檐/头盔，NameMC 55 张可判）：
///
///   明度档        真人        重绘后 250 条
///   <0.10 纯黑    16.4%       26.1%
///   0.10-0.22     16.4%       29.4%
///   0.22-0.38     25.5%       19.4%
///   0.38-0.55     18.2%       11.8%
///   >0.55         23.6%       13.3%
///   中位          0.328       0.189
///
/// 纯黑叠上 swept/long 这类大面积发型，头顶直接糊成一整块：暗像素占比
/// 0.344 → 0.375，平均亮度 0.463 → 0.429，最暗的几张到 0.72（几乎全黑）。
///
/// 这里**只抬底、不换色**：明度 <0.105 才动手，抬到 0.13–0.19，色相原样
/// 保留；本来就无彩的纯黑按名字稳定给一个深色系（深棕 / 蓝灰 / 橄榄灰 /
/// 紫灰）。所以「黑发」仍然读作黑发，只是不再是死黑，光照和接缝才画得出来。
/// 明度已经够的（>=0.105）一律原样返回，配额上调留给扩写侧的发色枚举。
String liftHairTone(String hex, String name) {
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(hex.trim());
  if (m == null) return hex;
  var r = int.parse(m.group(1)!.substring(0, 2), radix: 16);
  var g = int.parse(m.group(1)!.substring(2, 4), radix: 16);
  var b = int.parse(m.group(1)!.substring(4, 6), radix: 16);
  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
  final tone = lum(r, g, b);

  var h = 2166136261;
  final key = '${name}_hairTone';
  for (var i = 0; i < key.length; i++) {
    h = ((h ^ key.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  // 0.085–0.105 是「已经读得出是黑发」的区间，原样保留；
  // <0.085 也只抬 60%：真人样本里纯黑（<0.10）本来就有 16.4%，全抬掉会让
  // 深色系角色集体变浅，反而比真人更不像。
  if (tone >= 0.085) return hex;
  if (h % 100 < 40) return hex;
  final target = 0.13 + (h % 7) * 0.01; // 0.13 .. 0.19

  final mx = [r, g, b].reduce((a, c) => a > c ? a : c);
  final mn = [r, g, b].reduce((a, c) => a < c ? a : c);
  final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
  if (sat < 0.12) {
    // 无彩的纯黑/深灰：按名字稳定挑一个深色系，别让所有人都是同一种黑
    const palette = [
      [0x2E, 0x22, 0x1A], // 深棕
      [0x23, 0x26, 0x2E], // 蓝灰
      [0x22, 0x28, 0x22], // 橄榄灰
      [0x28, 0x22, 0x2A], // 紫灰
    ];
    final p = palette[(h ~/ 7) % palette.length];
    r = p[0];
    g = p[1];
    b = p[2];
  }
  final cur = lum(r, g, b);
  final k = target / (cur < 0.01 ? 0.01 : cur);
  int ch(int c) => (c * k).round().clamp(0, 255);
  String hx(int c) => c.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${hx(ch(r))}${hx(ch(g))}${hx(ch(b))}';
}

/// 发色明度上移配额：把深色区里的一部分推到「中明度」。
///
/// 抬底之后配方层的发色分布仍是：<0.22 占 71%（真人 32.8%），0.22–0.38 只
/// 6.8%（真人 25.5%），0.38–0.55 是 0%（真人 18.2%）。深色偏多一半是题材
/// 造成的（暗影骑士、深色刺客），但深色扎堆也让整批皮肤读起来都「暗沉」。
///
/// 这里只对 0.105–0.22 这一段按名字稳定抽 45% 上移到 0.23–0.33，色相原样
/// 保留（深炭→深栗、深蓝→雾蓝），>0.22 和 <0.105 一律不碰——后者是角色
/// 设定真正写死的黑，前者已经够亮。
String dilateHairToneBudget(String hex, String name) {
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(hex.trim());
  if (m == null) return hex;
  var r = int.parse(m.group(1)!.substring(0, 2), radix: 16);
  var g = int.parse(m.group(1)!.substring(2, 4), radix: 16);
  var b = int.parse(m.group(1)!.substring(4, 6), radix: 16);
  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
  final tone = lum(r, g, b);
  if (tone < 0.105 || tone >= 0.22) return hex;

  var h = 2166136261;
  final key = '${name}_hairLift';
  for (var i = 0; i < key.length; i++) {
    h = ((h ^ key.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 >= 45) return hex;
  final target = 0.23 + (h % 11) * 0.01; // 0.23 .. 0.33
  final k = target / tone;
  int ch(int c) => (c * k).round().clamp(0, 255);
  String hx(int c) => c.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${hx(ch(r))}${hx(ch(g))}${hx(ch(b))}';
}

/// 发色「中段减压」：把 0.22–0.38 这一段按名字稳定抽 45% 推出去。
///
/// 为什么需要（2026-12-14 实测）：扩写侧加入五条真人画像范例后，发色分布
/// 从 0/44/37/11/7 变成 4/21/46/7/21（纯黑/深/中/浅/亮），中位 0.225→0.353，
/// 与真人的 KL 0.694→0.246。但「中」这一段反而涨到 46%（真人 25%），浅只有
/// 7%（真人 18%）——模型不是在增加多样性，是在有限的颜色词里重新分配，而它
/// 对「咖啡色/深棕」这个区间有硬偏好。第二轮试着在范例里补中浅带（light
/// chestnut + ash brown + "中间带占三分之一"），浅档确实 7%→14%，但中段被
/// 顶到 54%、亮段压到 14%，KL 反而涨到 0.532，已回退。
///
/// 所以这一段交给代码，和 [dilateHairToneBudget] 同构但方向相反：抽走的中段
/// 里 75% 推到浅（0.40–0.52）、25% 推到亮（0.56–0.64），**不往深推**——深档
/// 已经是 21%（真人 16%），再压深只会让整批更暗。色相按比例缩放保留，
/// 深棕→浅栗、深蓝→雾蓝，不会变成另一个色系。
///
/// 抽 45% 这个数是按当前 46% 的中段反解的：46% × 0.55 = 25%，落在真人
/// 25.5% 附近；推出去的 21% 按 3:1 分给浅和亮，得到 浅 23%/亮 26%，
/// 对真人 18%/24% 略多但不越界。
String dilateHairMidBudget(String hex, String name) {
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(hex.trim());
  if (m == null) return hex;
  var r = int.parse(m.group(1)!.substring(0, 2), radix: 16);
  var g = int.parse(m.group(1)!.substring(2, 4), radix: 16);
  var b = int.parse(m.group(1)!.substring(4, 6), radix: 16);
  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
  final tone = lum(r, g, b);
  if (tone < 0.22 || tone >= 0.38) return hex;

  var h = 2166136261;
  final key = '${name}_hairMid';
  for (var i = 0; i < key.length; i++) {
    h = ((h ^ key.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 >= 26) return hex;
  final toLight = (h ~/ 3) % 4 != 0; // 75% 去浅，25% 去亮
  final target = toLight
      ? 0.40 + (h % 13) * 0.01 // 0.40 .. 0.52
      : 0.56 + (h % 9) * 0.01; // 0.56 .. 0.64
  final k = target / tone;
  int ch(int c) => (c * k).round().clamp(0, 255);
  String hx(int c) => c.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${hx(ch(r))}${hx(ch(g))}${hx(ch(b))}';
}

/// 眼轮廓（B 组）的配额稀释。**只在 eyeStyle 为 detailed / lidded 时生效**：
/// 这两个眼型有上下眼睑的行结构可改，`_applyEyeShape` 才画得出东西；其余
/// 眼型（narrow / dot / upturn / visor）只有 1–2 行，叠上去只是糊成一块，
/// 所以一律压回 auto，别让配方语义和实际外观对不上。
///
/// lidded 是后来才放开的：它占实测配方 52%，是最大群体，把它排除在外等于
/// 四分之三的脸共用同一个眼。
///
/// 实测 29 条里 eyeShape 100% 是 auto——它不在扩写器的 CHECKLIST 里，
/// 模型从不主动写，于是 6 个档位里 5 个是死代码。
String dilateEyeShapeBudget(String style, String name, String eyeStyle) {
  if (eyeStyle != 'detailed' && eyeStyle != 'lidded') return 'auto';
  if (style != 'auto') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 40) return 'auto';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 60;
  for (final e in const [
    ['almond', 18],
    ['round', 15],
    ['sharp', 15],
    ['wide', 12],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'almond';
}

/// 瞳孔样式的配额稀释，同样只在 detailed 生效。
///
/// vertical（兽瞳）和 none（发光无瞳）是强语义信号，配额刻意压低——
/// 给普通人一张竖瞳脸，比给一张平脸更违和。
String dilatePupilBudget(String style, String name, String eyeStyle) {
  if (eyeStyle != 'detailed') return 'auto';
  if (style != 'auto') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 55) return 'auto';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 45;
  for (final e in const [
    ['round', 20],
    ['slit', 8],
    ['vertical', 8],
    ['none', 9],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'round';
}

/// 下颌形状的配额稀释。与前面三个同一机制，但这里是**唯一没有真人像素
/// 依据**的一个——下颌造型在 8×8 上表现为「下巴行变窄」，和下巴阴影、胡须、
/// 面罩混在一起，统计不可靠。所以比例按人类脸型先验定，不假装有数据：
///
/// 实测 29 条配方里 jawStyle 是 plain 26 / round 3 / jawline 0 / chin 0。
/// jawline 和 chin 两档实现了却一次没出现过——不是画错，是模型从不选。
String dilateJawBudget(String style, String name) {
  if (style != 'plain') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 40) return 'plain';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 60;
  for (final e in const [
    ['round', 22],
    ['jawline', 22],
    ['chin', 16],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'round';
}

/// 鼻影形状的配额稀释。真人实测（`Output/face_feature_profile.py`，201 张）：
/// 59.2% 的脸有鼻影，其中两行深鼻影占 88/119——说明真人鼻影不是「一个点」，
/// 多数是 2px 的竖段。dot 是我们的默认，bridge（两行竖影）最接近真人主流
/// 却一次没出现过。
String dilateNoseBudget(String style, String name) {
  if (style != 'dot') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 40) return 'dot';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 60;
  return t < 30 ? 'line' : 'bridge';
}

/// 嘴型的加权配额稀释。与 [dilateEyeBudget] / [dilateBrowBudget] 同一套机制。
///
/// 实测 29 条配方里 mouthStyle 100% 是 line——两个原因叠在一起：模型几乎
/// 不主动写这个字段，而 normalizeEnumFields 的白名单又只认 5 个值，把
/// wide / open / smirk 全吞回了 line。
///
/// 真人数据（`Output/mouth_profile.py`，124 张偏红判定有效）里唇宽 6px 占
/// 57%、2px 13%、4px 9%——宽度本身是散的，所以这里除了改判档位，绘制侧
/// 还会按配方名再抽一次宽度和水平偏移。
String dilateMouthBudget(String style, String name) {
  if (style != 'line') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 22) return 'line';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  // 直接取 h2 % 78 会让 wide/open 抢走 smile 的位置——h2 的低位在
  // 「probe-17」这种名字上是相关的。两个不同右移再异或，把低位彻底打散。
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 78;
  for (final e in const [
    ['smile', 20],
    ['wide', 14],
    ['open', 10],
    ['grim', 10],
    ['smirk', 8],
    ['grin', 8],
    ['fang', 4],
    ['pout', 2],
    ['lips', 2],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'smile';
}

/// 眉毛形状的加权配额。与 [dilateEyeBudget] 同一个道理，但问题更严重：
/// 实测 30 张里 browStyle 100% 是 straight——不是模型选错了，是它压根没写
/// 这个字段，直接吃了 SkinRecipe 的默认值。
///
/// 真人的分布（`Output/brow_profile.py`，117 张有眉的样本）：最宽一行 6px
/// 占 52%、4px 占 12%、2px 14%、1px 7%，另外 26.5% 只有一行。所以「宽眉」和
/// 「细眉」都必须真的出现，不能全靠 straight。
///
/// 和眼睛一样只改判 straight：它是默认值，换上 wide/thick/thin/angry/sad/
/// arched 都不破坏角色语义。模型如果明确写了某个形状，说明它真在判断，保留。
String dilateBrowBudget(String style, String name) {
  if (style != 'straight') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 24) return 'straight';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = h2 % 76;
  for (final e in const [
    ['wide', 30],
    ['thick', 18],
    ['thin', 14],
    ['angry', 8],
    ['sad', 3],
    ['arched', 3],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'wide';
}

/// 眼型的加权配额稀释。
///
/// 为什么必须放在代码里：提示词已经写满了百分比和角色清单，但模型一次只
/// 生成一条配方，它看不到「这一批已经用了多少次」，于是每条都挑单条上下文
/// 里最安全的那个值。实测给了 8 档配额之后，30 条日常题材仍然 29 条是
/// lidded —— 配额一次都没生效。
///
/// 这里的做法很克制：**只稀释 lidded 这一档**。理由是它既是模型的安全默认
/// （实测占 96.7%），又只是一个「普通人的眼睛」，被换成 detailed / upturn /
/// narrow / dot 都不会破坏角色语义。反过来，模型明确写出的 visor（面罩）、
/// none（无脸）、oval（机械眼）是它真的在看描述，代码没有依据推翻，一律放行。
///
/// 稀释比例按 179 张真人实测的 40/28/14/10/8 预算倒推：模型给 lidded 的概率
/// 是 96.7%，要让最终 lidded 落在 40%，得保留约 58% 的 lidded 并改判其余。
String dilateEyeBudget(String eyeStyle, String name) {
  if (eyeStyle != 'lidded') return eyeStyle;
  // 配方名 → FNV-1a。与 painter 里的 _eyeSeed 同一算法，两边取到同一个数。
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 >= 58) return 'lidded';
  const others = ['detailed', 'upturn', 'narrow', 'dot'];
  // 权重是「重抽之后落在各档」的比例，不是全局配额：全局配额 = 保留率 × 权重。
  // 实测按 28/14/10/8 跑出来 dot 只有 4%，所以把 dot 抬到 10、detailed 让 2。
  const weights = [30, 14, 9, 7];
  // 取 t 的位数必须再混一次：直接用 `(h ~/ 100) % 60` 时，h 的低位和高位
  // 在短名字上强相关，跑 100 个名字有 51% 落进前 26 格，dot 那一段几乎
  // 抽不到（实测 4%，目标 8%）。乘一次 LCG 常数再取模就能打散。
  final h2 = ((h * 1103515245 + 12345) & 0x7fffffff);
  var t = h2 % 60;
  for (var i = 0; i < others.length; i++) {
    if (t < weights[i]) return others[i];
    t -= weights[i];
  }
  return 'detailed';
}

/// 把模型写出的非法枚举值收敛回渲染器认识的范围。
///
/// 实测的两种幻觉：
///   1. 把 schema 里的枚举**说明**当成值抄下来：`eyeStyle="detailed|none"`、
///      `crest="accent|none"`、`mouthStyle="smile|none"`。带竖线的值渲染器
///      一律不认识，等于这些字段全失效——比留空还糟，因为日志看不出错。
///   2. 发明新枚举：`pattern="dragon"`。渲染器只认 8 种固定花纹，其它值
///      静默变成「无花纹」。
///
/// 这里按字段白名单做确定性归一化：合法值原样保留，非法值回退到安全默认。
/// 只动枚举字段，不碰配色——配色有自己的兜底逻辑。
SkinRecipe normalizeEnumFields(SkinRecipe r) {
  final json = r.toJson();

  String pick(String raw, List<String> allowed, String fallback) {
    // 去掉模型偶尔带的引号/空白；带 | 的说明串先切成候选，取第一个合法的。
    for (final part in raw.split('|')) {
      final v = part.trim().replaceAll('"', '').replaceAll("'", '');
      if (allowed.contains(v)) return v;
    }
    return fallback;
  }

  final head = json['head'] as Map<String, dynamic>;
  head['eyeStyle'] = dilateEyeBudget(
      pick(head['eyeStyle'] as String? ?? '',
          const [
            'detailed',
            'lidded',
            'upturn',
            'narrow',
            'dot',
            'oval',
            'visor',
            'none'
          ],
          'lidded'),
      r.name);
  head['crestStyle'] = pick(head['crestStyle'] as String? ?? '',
      const ['center', 'horns', 'stripe', 'none'], 'none');
  // 眉毛形状过去完全没有归一化：模型给什么就渲染什么，而它几乎从不写这个
  // 字段，于是 100% 落到默认值 straight。这里加白名单 + 配额稀释。
  head['browStyle'] = dilateBrowBudget(
      pick(head['browStyle'] as String? ?? '',
          const [
            'straight',
            'wide',
            'thick',
            'thin',
            'angry',
            'sad',
            'arched'
          ],
          'straight'),
      r.name);
  head['mouthStyle'] = dilateMouthBudget(
      pick(head['mouthStyle'] as String? ?? '',
          const [
            'line',
            'smile',
            'wide',
            'open',
            'grim',
            'smirk',
            'grin',
            'fang',
            'pout',
            'lips'
          ],
          'line'),
      r.name);
  // hairStyle 此前连白名单都没有：模型写错一个词，渲染器就落到 default，
  // 整个头发不画（等于光头）。这里补上白名单，再做配额稀释。
  head['hairStyle'] = dilateHairBudget(
      pick(head['hairStyle'] as String? ?? '', const [
        'none', 'hair', 'short', 'crop', 'side', 'bob', 'long', 'bang',
        'mohawk', 'bun', 'twintail', 'slick', 'swept', 'spiky', 'bowl',
        'part', 'partR', 'curtain', 'wispy', 'messy', 'longpart', 'longpartR',
        'ponytail',
      ], 'short'),
      r.name);
  if (head['hairStyle'] != 'none') {
    // 发长/发量：模型几乎总是照抄示例里的 0，所以「0 或缺失」一律当成
    // 没给信息，用按名字散开的档位补上；真给了非 0 值就尊重模型。
    final shape = dilateHairShape(head['hairStyle'] as String, r.name);
    double? dial(Object? raw) {
      final v = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
      return v;
    }

    final lenRaw = dial(head['hairLength']);
    final volRaw = dial(head['hairVolume']);
    head['hairLength'] =
        (lenRaw == null || lenRaw == 0 ? shape.length : lenRaw)
            .clamp(0.0, 1.0)
            .toDouble();
    head['hairVolume'] =
        (volRaw == null || volRaw == 0 ? shape.volume : volRaw)
            .clamp(-1.0, 1.0)
            .toDouble();
  } else {
    head.remove('hairLength');
    head.remove('hairVolume');
  }
  // 嘴宽 / 眼距：同一套逻辑——「0 或缺失」当成没给信息，按名字散档；
  // 模型真给了非 0 值就尊重。
  {
    final shape = dilateFaceShape(r.name);
    double? dial(Object? raw) =>
        raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
    final wRaw = dial(head['mouthWidth']);
    final gRaw = dial(head['eyeGap']);
    head['mouthWidth'] =
        (wRaw == null || wRaw == 0 ? shape.mouthWidth : wRaw)
            .clamp(-1.0, 1.0)
            .toDouble();
    head['eyeGap'] = (gRaw == null || gRaw == 0 ? shape.eyeGap : gRaw)
        .clamp(-1.0, 1.0)
        .toDouble();
  }
  // 发色：先抬底（纯黑→有明度的深色），再把深色区的一部分上移到中明度。
  // 理由与阈值见 liftHairTone / dilateHairToneBudget。
  if (head['hairStyle'] != 'none') {
    head['hairHex'] = dilateHairMidBudget(
        dilateHairToneBudget(
            liftHairTone(head['hairHex'] as String? ?? '', r.name), r.name),
        r.name);
  }
  // v12 面部特征：A 组填空白行、B 组眼型结构化。
  // 全部回退到「不生效」值（plain / auto / none），所以旧配方解析进来外观不变。
  head['jawStyle'] = dilateJawBudget(
      pick(head['jawStyle'] as String? ?? '',
          const ['plain', 'round', 'jawline', 'chin'], 'plain'),
      r.name);
  // noseStyle 之前连白名单都没有：模型写 dot/line/bridge 之外的任何值都会
  // 直接落到渲染器的 else 分支（当成 line），而 bridge 在 29 条里一次没出现。
  head['noseStyle'] = dilateNoseBudget(
      pick(head['noseStyle'] as String? ?? '',
          const ['dot', 'line', 'bridge'], 'dot'),
      r.name);
  // eyeShape / pupilStyle：默认值 auto 就是「不指定」，所以口径和 browStyle
  // 一样——只改判默认值，显式写的具体形状原样保留。
  //
  // 注意**不能用「原始字符串是否为空」判断**：这里拿到的 json 是 `r.toJson()`
  // 的产物，缺失字段已经被补成默认值了，判空永远为假。第一版就是这么写错的，
  // 结果 29 条配方里 eyeShape 一次都没被稀释过。
  head['eyeShape'] = dilateEyeShapeBudget(
      pick(head['eyeShape'] as String? ?? '',
          const ['auto', 'almond', 'round', 'sharp', 'wide', 'half'], 'auto'),
      r.name,
      head['eyeStyle'] as String? ?? '');
  head['pupilStyle'] = dilatePupilBudget(
      pick(head['pupilStyle'] as String? ?? '',
          const ['auto', 'vertical', 'round', 'none', 'slit'], 'auto'),
      r.name,
      head['eyeStyle'] as String? ?? '');

  const patterns = ['none', 'stripeH', 'stripeV', 'checker', 'plaid', 'dots', 'diamond', 'hem'];
  for (final part in ['body', 'arms', 'legs']) {
    final m = json[part] as Map<String, dynamic>;
    m['pattern'] = pick(m['pattern'] as String? ?? '', patterns, 'none');
  }

  final outer = json['outer'] as Map<String, dynamic>;
  outer['garmentStyle'] = pick(outer['garmentStyle'] as String? ?? '',
      const ['auto', 'panel', 'full', 'outline', 'open', 'sleeve'], 'auto');
  outer['hemCut'] = pick(outer['hemCut'] as String? ?? '',
      const ['none', 'ragged', 'split', 'asym'], 'none');
  outer['hatStyle'] = dilateHatBudget(
      pick(outer['hatStyle'] as String? ?? '',
          const ['auto', 'helmet', 'hair', 'cap', 'hood'], 'auto'),
      r.name);
  outer['glassesStyle'] = pick(outer['glassesStyle'] as String? ?? '',
      const ['round', 'square', 'visor'], 'round');
  outer['rampSteps'] = (outer['rampSteps'] is num)
      ? (outer['rampSteps'] as num).round().clamp(1, 6)
      : 5;
  // 局部部件 / 四肢造型（v11）。部件色写错就当没这个部件（none），
  // 造型写错回退 auto——都比猜一个错误枚举值安全。
  outer['cuffStyle'] =
      pick(outer['cuffStyle'] as String? ?? '', const ['band', 'frill', 'none'], 'band');
  outer['armStyle'] = pick(outer['armStyle'] as String? ?? '',
      const ['auto', 'panel', 'short', 'full', 'outline', 'open', 'sleeve'],
      'auto');
  outer['legStyle'] = pick(outer['legStyle'] as String? ?? '',
      const ['auto', 'panel', 'short', 'full', 'outline', 'open', 'sleeve'],
      'auto');
  // 部件色只要不是合法调色板键或 #hex 就清空，避免幻觉色名进渲染器。
  // 模型常把 schema 的说明串（"detailed|none"）或枚举词当成色名抄进来。
  const enumWords = <String>{
    'none', 'auto', 'true', 'false', 'detailed', 'oval', 'narrow', 'visor',
    'full', 'outline', 'open', 'sleeve', 'ragged', 'split', 'asym', 'band',
    'frill', 'plaid', 'checker', 'dots', 'diamond', 'stripeH', 'stripeV',
    'hem', 'center', 'horns', 'stripe', 'line', 'smile', 'grim', 'grin',
    'fang', 'hair', 'cap', 'hood', 'helmet', 'round', 'square', 'plain',
    'border', 'emblem', 'ramp',
    // v12 新增枚举：不列进来，validColorName 会把 'vertical'/'almond' 这类词
    // 当成合法色名放行，污染 outer 的部件色（那一步只做正则 + 黑名单）。
    'jawline', 'chin', 'almond', 'wide', 'half', 'sharp', 'vertical',
    'pupil', 'slit',
  };
  final partColor = RegExp(r'^#?[0-9A-Fa-f]{3,8}$|^[A-Za-z][A-Za-z0-9_]*$');
  bool validColorName(Object? v) {
    if (v is! String) return false;
    final s = v.trim();
    if (s.isEmpty || enumWords.contains(s)) return false;
    return partColor.hasMatch(s);
  }

  for (final key in [
    'shoulder',
    'sash',
    'belt',
    'buckle',
    'collar',
    'chestEmblem'
  ]) {
    final v = outer[key];
    outer[key] = validColorName(v) ? v : 'none';
  }

  final cape = json['cape'] as Map<String, dynamic>;
  cape['style'] = pick(cape['style'] as String? ?? '',
      const ['plain', 'border', 'emblem'], 'plain');

  return SkinRecipe.fromJson(json);
}

/// 模型把整套内层都写成同一个色时，强制补出暗部/强调色分区。
/// 只处理「几乎全是同色」的退化配方，正常配方原样返回。
SkinRecipe ensureInnerDetail(SkinRecipe r) {
  int? argb(String? name) {
    if (name == null || name.isEmpty || name == 'none') return null;
    return r.color(name)?.toARGB32();
  }

  final partColors = <String?>[
    r.body.base,
    r.body.chest,
    r.body.side,
    r.body.inner,
    r.body.lower,
    r.arms.base,
    r.arms.shoulder,
    r.arms.side,
    r.arms.wrist,
    r.arms.lower,
    r.legs.base,
    r.legs.center,
    r.legs.side,
    r.legs.boot,
  ];
  final distinct = partColors.map(argb).whereType<int>().toSet();
  if (distinct.length > 2) return r;

  final json = r.toJson();
  final palette = Map<String, String>.from(json['palette'] as Map);
  final base = argb('base') ?? 0xFFC8CCD4;

  if (argb('dark') == null || argb('dark') == base) {
    palette['dark'] = _shadeHex(base, 0.62);
  }
  // 模型把强调色写成主色（用户想要纯色造型）时，不再硬塞红/黄；
  // 改为主色的同色系提亮/压暗，保证层次又不篡改用户配色。
  final accentNow = parseRecipeColor(palette['accent'] ?? '').toARGB32();
  if (argb('accent') == null || accentNow == base) {
    palette['accent'] = _liftHex(base);
  }
  final accent2Now = parseRecipeColor(palette['accent2'] ?? '').toARGB32();
  final accentAfter = parseRecipeColor(palette['accent'] ?? '').toARGB32();
  if (argb('accent2') == null ||
      accent2Now == base ||
      accent2Now == accentAfter) {
    palette['accent2'] = _shadeHex(base, 0.78);
  }
  json['palette'] = palette;

  void ensureField(String section, String field, String value) {
    final map = json[section] as Map<String, dynamic>;
    final cur = map[field] as String?;
    if (cur == null || cur.isEmpty || cur == 'none' || argb(cur) == base) {
      map[field] = value;
    }
  }

  ensureField('body', 'side', 'dark');
  ensureField('body', 'inner', 'accent');
  ensureField('body', 'lower', 'dark');
  ensureField('arms', 'shoulder', 'accent');
  ensureField('arms', 'side', 'dark');
  ensureField('arms', 'lower', 'dark');
  ensureField('legs', 'center', 'accent');
  ensureField('legs', 'side', 'dark');
  ensureField('legs', 'boot', 'dark');

  return SkinRecipe.fromJson(json);
}

/// 披风关键词（中英文，小写匹配）。命中即认为角色该有披风。
/// 扩写后的英文描述里常见 cape / cloak / mantle；中文输入常见 披风 / 斗篷。
const List<String> _capeKeywords = [
  'cape',
  'cloak',
  'mantle',
  'shawl',
  'robe',
  'gown',
  '披风',
  '斗篷',
  '披肩',
  '风衣',
  '长袍',
  '袍角',
  '袍子',
];

/// 明确拒绝披风的说法（中英文）。命中即强制关闭，优先于任何肯定关键词。
/// 注意「不要披风」里也含「披风」，所以否定判定必须先于肯定判定。
const List<String> _capeNegationKeywords = [
  'no cape',
  'without a cape',
  'without cape',
  'no cloak',
  'without a cloak',
  'not wearing a cape',
  '不要披风',
  '别加披风',
  '不带披风',
  '没有披风',
  '无披风',
  '不要斗篷',
  '不带斗篷',
  '没有斗篷',
];

/// 披风颜色词 → #RRGGBB。用于模型漏写 cape 时按描述补一个合理主色，
/// 避免退回中性灰 accent（那样披风等于没有辨识度）。
const Map<String, String> _capeColorWords = {
  'crimson': '#C4182C',
  'scarlet': '#C4182C',
  'red': '#C4182C',
  'ruby': '#C4182C',
  'blue': '#2B5FC8',
  'navy': '#1D3F8A',
  'golden': '#E8B830',
  'gold': '#E8B830',
  'yellow': '#E8B830',
  'purple': '#6A3D9A',
  'violet': '#6A3D9A',
  'black': '#141418',
  'white': '#E4E7EC',
  'silver': '#C8CCD4',
  'green': '#2E8B57',
  'emerald': '#2E8B57',
};

/// 用角色描述双向兜底判定披风。
///
/// 根因一：cape 是配方 JSON 的最后一个字段，模型经常漏写、写成 false、或
/// 在 max_tokens 处被截断——扩写里明明写了 crimson cape，游戏里却没有。
/// 根因二：反过来模型也会凭角色原型脑补披风（忍者/火焰战士），用户明写
/// 「不要披风」照样输出 true。纯提示词约束实测 20 条仍有 3 条偏差，所以
/// 在解析层做确定性兜底：
///   1. 描述含明确否定 → 强制关闭（优先于一切肯定词）；
///   2. 描述含披风/袍类关键词 → 强制开启并按颜色词补主色；
///   3. 其余情况信任模型输出。
SkinRecipe ensureCapeFromDescription(SkinRecipe r, String description) {
  final text = description.toLowerCase();

  // 否定优先：含「不要披风」也含「披风」，必须先判否定再判肯定。
  if (_capeNegationKeywords.any(text.contains)) {
    if (!r.cape.enabled) return r;
    final json = r.toJson();
    final cape = Map<String, dynamic>.from(json['cape'] as Map)
      ..['enabled'] = false;
    json['cape'] = cape;
    return SkinRecipe.fromJson(json);
  }

  if (r.cape.enabled) return r;
  if (!_capeKeywords.any(text.contains)) return r;

  final json = r.toJson();
  final palette = Map<String, String>.from(json['palette'] as Map);
  final cape = Map<String, dynamic>.from(json['cape'] as Map);

  // 从描述里找披风颜色词（取最靠近 cape/cloak 的一个即可，简单起见取首个命中）。
  String? describedColor;
  for (final entry in _capeColorWords.entries) {
    if (text.contains(entry.key)) {
      describedColor = entry.value;
      break;
    }
  }
  if (describedColor != null) {
    // 直接写 #RRGGBB：color() 支持 hex 字面量，且不污染 palette
    // （fromJson 只收 kDefaultPalette 的键，自定义色名会在往返中丢失）。
    cape['base'] = describedColor;
  } else {
    // 没写颜色：用 accent，但若它是中性灰兜底则换成醒目的深红，保证看得见。
    final accent = palette['accent'] ?? '';
    if (accent.isEmpty || accent.toUpperCase() == '#969CA6') {
      cape['base'] = '#C4182C';
    } else {
      cape['base'] = 'accent';
    }
  }
  // 描述提到徽记/太阳/S 标志时用 emblem 样式，否则描边款更有辨识度。
  if (text.contains('emblem') ||
      text.contains('symbol') ||
      text.contains('sun') ||
      text.contains('徽') ||
      text.contains('标志')) {
    cape['style'] = 'emblem';
    if (cape['emblem'] == 'none' || cape['emblem'] == null) {
      cape['emblem'] = 'glow';
    }
  } else if (cape['style'] == 'plain') {
    cape['style'] = 'border';
  }
  cape['enabled'] = true;

  json['palette'] = palette;
  json['cape'] = cape;
  return SkinRecipe.fromJson(json);
}

/// 花纹关键词：用户点名这些词时才允许 body/arms/legs 带图案。
/// v9 铁律是「纹样默认全关，只有点名花纹才叠」，但模型偶尔会凭职业脑补
/// （僵尸给波点、战士给格纹），这里在解析层做确定性兜底。
const List<String> _patternKeywords = [
  'plaid',
  'checker',
  'checkered',
  'stripe',
  'striped',
  'dots',
  'polka',
  'diamond',
  'scale',
  'scales',
  'pattern',
  'ornament',
  '格纹',
  '格子',
  '条纹',
  '棋盘',
  '波点',
  '圆点',
  '鳞片',
  '鳞纹',
  '鳞甲',
  '龙鳞',
  '菱形',
  '花纹',
  '图案',
  '纹路',
  '带星星',
  '星星装饰',
  '印花',
];

/// 描述没点名任何花纹时，强制清空模型自行脑补的图案。
/// 只在完全没有花纹关键词时动手，避免误伤「龙鳞甲」「熔岩纹路」这类点名。
SkinRecipe ensurePatternFromDescription(SkinRecipe r, String description) {
  final text = description.toLowerCase();
  if (_patternKeywords.any(text.contains)) return r;
  final hasPattern =
      r.body.pattern != 'none' ||
      r.arms.pattern != 'none' ||
      r.legs.pattern != 'none';
  if (!hasPattern) return r;
  final json = r.toJson();
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    map['pattern'] = 'none';
    map['patternColor'] = 'none';
  }
  return SkinRecipe.fromJson(json);
}

/// 把「已从提示词移除、由渲染侧固定」的字段统一注入，再顺手挑花纹色。
///
/// **为什么要这个函数**：2026-12-10 把 `shading` / `trimOutline` /
/// `legs.base` / `patternColor` 四类字段从配方提示词里移除了——实测它们
/// 在 146 个真实配方里取值恒定（shading 全 ramp、trimOutline 全 true、
/// legs.base 全 cloth、patternColor 全 accent2），已经不再表达任何决策，
/// 留着只占模型的输出预算。
///
/// 但「不移除渲染行为」是前提：字段不写，就必须在这里补上恒定的正确值。
/// 不能靠 `SkinRecipe` 的默认值——它的默认是 flat/base，那是历史语义，
/// 大量最小配方与测试以它为基准，改默认值会引发大面积静默变化。
///
/// 顺序要求：先注入恒定字段，再挑花纹色（挑色要看 base 与 palette）。
SkinRecipe normalizeRenderFields(SkinRecipe r) {
  final json = r.toJson();

  // ramp 着色：不写就等于平涂，皮肤会塌成 8–12 色的色板。
  json['shading'] = 'ramp';

  // 衣服色底盘：body.base / arms.base / legs.base 三个字段实测在 208 个配方里
  // 恒定写成同一个「衣服色」，已经从提示词移除，这里补回来。
  //
  // 但不能无条件覆盖：`Emberfist Fighter` 把 body.base 写成 `skin`（裸露上身，
  // 胸口另给了具体 hex），那是**真实决策**。所以规则是「缺失或为占位符时才填」，
  // 并且按 body.base → arms.base → legs.base 的顺序推导，保证三者一致。
  //
  // 也不硬编码 'cloth'：cloth 是模型自起的材质色名，别的调色板不一定有。
  // 只有三个部位都没给出有效值时，才落到 'cloth' 这个约定俗成的布料色名。
  final body = json['body'] as Map<String, dynamic>;
  final arms = json['arms'] as Map<String, dynamic>;
  final legs = json['legs'] as Map<String, dynamic>;
  final palette = (json['palette'] as Map?) ?? const <String, dynamic>{};

  // 色名必须真的能在调色板里解析。否则 `parseRecipeColor` 会静默回退成中性灰
  // （#808080 / #969CA6），画面上表现为「整身衣服是灰的」——2026-12-12 实测：
  // 96 份新配方里 94 份把衣服色写成 `cloth`，而提示词改版后模型不再定义
  // cloth 键，这批皮肤的衣服全部灰掉。这不是配色偏好问题，是无效引用。
  bool resolvable(String v) =>
      v.startsWith('#') ||
      kDefaultPalette.containsKey(v) ||
      palette.containsKey(v);

  String? valid(Object? v) {
    if (v is! String || v.isEmpty || v == 'base') return null;
    if (!resolvable(v)) return null;
    return v;
  }

  // 推导「衣服色」时不能拿 body.base 当唯一来源：它可能被写成 `skin`
  // （裸露上身，如 Emberfist Fighter），那是个特例，不该传染给四肢。
  // 所以先看 arms/legs 有没有给出色名，都没有才回落到 body.base。
  //
  // 兜底色两级：palette 真有 `cloth` 就继续用（模型自起的布料键）；
  // 否则用调色板主色 `base`——它一定存在，且就是角色主色，比灰色兜底合理。
  final fallbackBase = resolvable('cloth') ? 'cloth' : 'base';
  final limbGiven = valid(arms['base']) ?? valid(legs['base']);
  final bodyBase = valid(body['base']) ?? limbGiven ?? fallbackBase;
  final limbBase =
      limbGiven ?? (bodyBase == 'skin' ? fallbackBase : bodyBase);

  body['base'] = bodyBase;
  arms['base'] = valid(arms['base']) ?? limbBase;
  legs['base'] = valid(legs['base']) ?? limbBase;

  // 侧面 / 下摆与主体同色 = 模型根本没做分区决策（v13 删掉 body.base 一类
  // 字段后，模型经常把 base/side/lower 一起填成 'base'），结果整身一块色，
  // 100 张新配方里 22 张明度标准差低于真人下限。
  //
  // 真人皮肤几乎总有「同一色族、侧面/下摆暗一档」的分区，这里按主体明度
  // 补一档：主体偏亮就用 dark（压下去做出褶皱/阴影），主体本身已经偏暗就
  // 反向用 light（否则 4 张深色街头角色会整身塌成近黑）。
  double lumOf(String name) {
    final hex = name.startsWith('#')
        ? name
        : ((palette[name] ?? kDefaultPalette[name]) as String? ?? '');
    final argb = parseRecipeColor(hex).toARGB32();
    final r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
  }

  String? shadePair(Object? v, String main) {
    if (v is! String || v != main || !resolvable(main)) return null;
    final pick = lumOf(main) >= 0.42 ? 'dark' : 'light';
    return resolvable(pick) ? pick : null;
  }

  body['side'] = shadePair(body['side'], bodyBase) ?? body['side'];
  body['lower'] = shadePair(body['lower'], bodyBase) ?? body['lower'];
  arms['side'] = shadePair(arms['side'], arms['base'] as String) ?? arms['side'];
  legs['side'] = shadePair(legs['side'], legs['base'] as String) ?? legs['side'];

  // 小件与徽记抢同一个位置（徽记 2×2 在 (3,3)，纽扣在 col4 row2/4/6），
  // 满幅花纹也会把小件淹掉。躯干正面只有 8×12，这两个组合必须互斥。
  final det = body['detail'];
  if (det is String && det != 'none' && det.isNotEmpty) {
    final emblem = body['emblem'];
    final pat = body['pattern'];
    final heavyPattern =
        pat is String && const ['checker', 'plaid', 'diamond'].contains(pat);
    if ((emblem is String && emblem != 'none') || heavyPattern) {
      body['detail'] = 'none';
    }
  }

  // trimOutline 恒为 true：外层描一圈深色轮廓，是「像成品」的关键之一。
  final outer = json['outer'] as Map<String, dynamic>;
  outer['trimOutline'] = true;

  // cuffStyle 由袖长推导（短袖/无色时硬置 none），其余尊重模型给的值。
  //
  // **依据（196 份配方实测，读的是 wrapper 里的 recipe 而不是外层）**：
  //   cuffStyle = band 166 / none 30 / frill 0
  //   armStyle  = full 131 / sleeve 62 / short 2 / auto 1
  //   cuffs 色  = 有 140 / none 56
  // 也就是说 `frill` 从没被用过；而 `none` 被用了 30 次，其中 **13 份仍然
  // 给了袖口色**，绘制侧却把 none 和 band 走成同一条实心带分支 —— 这 13 份
  // 明明写了"不要袖口"，画面上却有一圈袖口。
  //
  // 所以这里只做两件「模型没在决定、但结果是错的」的推导，不去覆盖模型的
  // 真实选择：
  //   1. 有效袖长是 short → none（短袖上没有可收的袖口）；
  //   2. 袖口色缺失/无效 → none（没有颜色可画）；
  //   3. 其余保持模型给的值（band/none/frill），缺省 band。
  //
  // 只推导数据，不改提示词里的槽位表述（本阶段硬约束）。
  String effArmStyle() {
    final a = outer['armStyle'];
    if (a is String && a.isNotEmpty && a != 'auto') return a;
    final g = outer['garmentStyle'];
    if (g is String && g == 'short') return 'short';
    // garmentStyle 的 full/outline/open/auto 在绘制侧都落到长袖（sleeve/实心）。
    return 'sleeve';
  }

  final cuffColor = outer['cuffs'];
  final cuffColorOk = cuffColor is String &&
      cuffColor.isNotEmpty &&
      cuffColor != 'none' &&
      resolvable(cuffColor);
  final givenStyle = outer['cuffStyle'];
  if (effArmStyle() == 'short' || !cuffColorOk) {
    outer['cuffStyle'] = 'none';
  } else if (givenStyle == 'none' || givenStyle == 'frill') {
    outer['cuffStyle'] = givenStyle;
  } else {
    outer['cuffStyle'] = 'band';
  }

  // recess 恒为 1.9：外层壳的凹凸放大系数。
  //
  // **为什么移出提示词（2026-12-11）**：208 份开发期配方里 **100% 缺失**，
  // schema 示例又把值写死成 1.9，等于模型从来没做过这个决策。
  // `tools/verify_recess_range.dart` 量化了它的真实取值空间（196 份配方）：
  //   1.0 → 32.14% / 1.3 → 32.29% / 1.6 → 32.37% / **1.9 → 32.73%** / 2.4 → 32.73%
  // 即从历史行为 1.0 抬到 1.9 只换来 **+0.59pp** 的层次，且 1.9 之后已饱和
  // （sculpt = 0.40*recess 被 clamp 到 1.6）。它不是「有取舍的决策」，
  // 而是一条单调爬到饱和的曲线 —— 留着占模型输出预算不划算。
  //
  // 为什么不是 1.0：源码注释里的四组对照（`Output/_outer_variants.html`）
  // 实测 1.9 配合 edgeLight 观感最好（头部邻差 +43%、躯干 +56%），
  // 1.0 只是历史行为。实测这 30 份配方在 1.0 vs 1.9 下有 11692 个像素不同，
  // 说明它**确实在改变画面**，只是方向单一（越陡越有体积，直到饱和）。
  outer['recess'] = 1.9;

  // v12 异色瞳：只给一只眼等于配置不全，两只都清空回退到 eye。
  //
  // 半残的异色瞳在游戏里读作「一只眼睛坏了」，比不画异色更糟。而模型很爱
  // 只填一个槽（因为描述里常说「左眼泛着金光」），所以这里必须强制成对。
  final head = json['head'] as Map<String, dynamic>;
  String pickHead(String k, String def) {
    final v = head[k];
    return (v is String && v.isNotEmpty) ? v : def;
  }

  final hl = pickHead('eyeColorL', 'none');
  final hr = pickHead('eyeColorR', 'none');
  if (hl == 'none' || hr == 'none') {
    head['eyeColorL'] = 'none';
    head['eyeColorR'] = 'none';
  }
  // 眼睛本身是 none（eyeStyle=none，没有眼睛可画）时，异色瞳无从谈起。
  if (pickHead('eyeStyle', 'detailed') == 'none') {
    head['eyeColorL'] = 'none';
    head['eyeColorR'] = 'none';
    head['pupilStyle'] = 'auto';
    head['eyeShape'] = 'auto';
  }
  // 面罩（visor）是整条横带，没有"左右眼"概念，异色瞳与瞳孔样式一律失效。
  if (pickHead('eyeStyle', 'detailed') == 'visor') {
    head['eyeColorL'] = 'none';
    head['eyeColorR'] = 'none';
    head['pupilStyle'] = 'auto';
  }

  // 花纹色：按与底色的区分度自动挑，只处理已启用纹样的部位。
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    if ((map['pattern'] as String? ?? 'none') == 'none') continue;
    final baseName = map['base'] as String? ?? 'base';
    final picked = pickPatternColorName(
      r.palette,
      baseName: baseName,
      current: map['patternColor'] as String? ?? 'accent',
    );
    map['patternColor'] = picked;
  }

  // 披风：只要启用了，就必须有可辨识的中央徽记。
  //
  // `border` / `plain` 在 64×32 披风上只画一条边或一片纯色，进游戏读作
  // 「披风没加载」。2026-12-12 从扩写重生成的 96 份配方里有 39 份是
  // border+none——`border` 是合法设计，但空徽记不是，这里统一升到 emblem。
  // 模型给的 emblem 色名同样要过 resolvable：自定义材质名解析不到会变灰块。
  final cape = json['cape'] as Map<String, dynamic>;
  normalizeCapeFields(cape,
      resolvable: resolvable, fallbackEmblem: 'glow');
  return SkinRecipe.fromJson(json);
}

/// 只规范化**披风**相关字段，不碰皮肤本体。
///
/// 抽出来是为了给「只重绘披风、不动皮肤」的场景用：
/// [normalizeRenderFields] 会顺带改 `shading` / `body.side` / `body.lower` /
/// `outer.trimOutline` 等一大票皮肤字段，那些改动属于画风演进，不该在只修
/// 披风缺陷时被带上。
///
/// 规则与 [normalizeRenderFields] 里的披风段完全一致：
/// 启用披风就强制 `style = emblem`，并保证 `emblem` 可解析（否则用兜底色）。
///
/// [resolvable] 判断色名能否在调色板里解析；不传则只认 `#hex` 与非空串。
void normalizeCapeFields(
  Map<String, dynamic> cape, {
  bool Function(String v)? resolvable,
  String fallbackEmblem = 'glow',
}) {
  if (cape['enabled'] != true) return;
  bool ok(String v) => resolvable == null
      ? (v.isNotEmpty)
      : (v.isNotEmpty && resolvable(v));
  final em = cape['emblem'];
  final emOk = em is String && em.isNotEmpty && em != 'none' && ok(em);
  cape['style'] = 'emblem';
  cape['emblem'] = emOk ? em : fallbackEmblem;
}

/// 兼容旧名：只做花纹色自动选取（不含恒定字段注入）。
///
/// 保留是因为已有单测与调用点提到这个名字；新代码请用 [normalizeRenderFields]。
SkinRecipe autoPickPatternColors(SkinRecipe r) {
  final json = r.toJson();
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    if ((map['pattern'] as String? ?? 'none') == 'none') continue;
    final baseName = map['base'] as String? ?? 'base';
    final picked = pickPatternColorName(
      r.palette,
      baseName: baseName,
      current: map['patternColor'] as String? ?? 'accent',
    );
    map['patternColor'] = picked;
  }
  return SkinRecipe.fromJson(json);
}

/// 按区分度从调色板里挑花纹色，返回**色名**（不返回 hex，便于日志阅读）。
///
/// [baseName] 是部位的底色色名；解析不到就退回 [current] 原值。
/// 所有候选项都区分不出时同样退回 [current]，保证「至少不会更差」。
String pickPatternColorName(
  Map<String, String> palette, {
  required String baseName,
  String current = 'accent',
}) {
  // 语义上不适合做花纹色的键：肤色像裸露皮肤，眼色属于脸部。
  const candidates = ['accent', 'accent2', 'glow', 'light', 'trim', 'dark', 'hair'];

  final baseHex = palette[baseName] ?? palette['base'];
  if (baseHex == null) return current;

  var bestName = '';
  var bestScore = double.negativeInfinity;
  for (final name in candidates) {
    final hex = palette[name];
    if (hex == null || hex == baseHex) continue;
    final s = _patternContrastScore(baseHex, hex);
    if (s > bestScore) {
      bestScore = s;
      bestName = name;
    }
  }
  // 区分度不够（所有候选都糊在底色上）时保留原值，不要为了「自动」而降级。
  if (bestName.isEmpty || bestScore <= 0) return current;
  return bestName;
}

/// 花纹色区分度打分。返回 <=0 表示「看不出是花纹」或「不该当花纹」。
///
/// 三条判据，缺一条都会选出看着不对的颜色：
///
/// ① **可辨下限**：明度差 28 或色相差 25° 是肉眼在 4×12 窄面上还能分辨的
///    大致下限；两者都不达标直接淘汰，避免选出「和底色几乎一样」的花纹色。
///
/// ② **不能比底色暗太多**：花纹是叠在布面上的图案，不是破洞。实测
///    `Honey Cardigan`（底色亮土黄 #D9A44C）会选到 `trim` 极黑 #141418，
///    纯按明度差它能拿 236.8 分——但画出来是满身黑色格子，把开衫压成了
///    棋盘，实测可辨对比占比反而从 39.3% 掉到 34.4%。深色只允许比底色
///    暗到「仍是同一种布料」的程度，超过就淘汰。
///
/// ③ **同色相只靠明度差要打折**：那种组合读起来是「脏」而不是花纹。
double _patternContrastScore(String baseHex, String candHex) {
  // parseRecipeColor 自带 fallback（无效串 → 灰 #808080），不返回 null，
  // 所以不必判空。若两个 hex 都解析失败，它们会同时变成同一个灰，
  // 打分自然算出「无区分度」并淘汰候选，最终保留原值——是安全行为。
  final b = parseRecipeColor(baseHex);
  final c = parseRecipeColor(candHex);

  double lum(Color x) =>
      0.2126 * (x.r * 255) + 0.7152 * (x.g * 255) + 0.0722 * (x.b * 255);
  double sat(Color x) {
    final mx = [x.r, x.g, x.b].reduce((p, q) => p > q ? p : q);
    final mn = [x.r, x.g, x.b].reduce((p, q) => p < q ? p : q);
    return mx <= 0 ? 0 : (mx - mn) / mx;
  }

  double hue(Color x) {
    final mx = [x.r, x.g, x.b].reduce((p, q) => p > q ? p : q);
    final mn = [x.r, x.g, x.b].reduce((p, q) => p < q ? p : q);
    final d = mx - mn;
    if (d <= 0) return 0;
    final r = x.r * 255, g = x.g * 255, bl = x.b * 255;
    double h;
    if (mx == x.r) {
      h = 60 * (((g - bl) / (d * 255)) % 6);
    } else if (mx == x.g) {
      h = 60 * (((bl - r) / (d * 255)) + 2);
    } else {
      h = 60 * (((r - g) / (d * 255)) + 4);
    }
    return h < 0 ? h + 360 : h;
  }

  final lb = lum(b);
  final dlSigned = lum(c) - lb;
  final dl = dlSigned.abs();
  final hb = hue(b);
  final hc = hue(c);
  var dh = (hb - hc).abs();
  if (dh > 180) dh = 360 - dh;
  final sc = sat(c);

  if (dl < 28 && dh < 25) return -1;

  // 判据②：过暗的候选不当花纹。
  // 允许「往下走」的空间比「往上走」小——深色格子比浅色格子更容易读成
  // 破洞/描边，而浅色图案天然像布上的印花。相对亮度 -0.55 倍以内视为
  // 可接受（#D9A44C→#141418 是 -0.93 倍，会被这里拦掉）。
  if (dlSigned < 0 && lb > 0 && -dlSigned / lb > 0.55) return -1;

  var v = dl * 0.5 + dh * 1.0;
  // 判据③：同色相只靠明度差，打折。
  if (dh < 20) v *= 0.55;
  // 高饱和优先：花纹要跳出来。上限 30 分，避免压过明度/色相这两个主判据。
  v += sc * 30;
  return v;
}

/// 对外暴露花纹色打分，仅供离线审计脚本（`tools/skin_pattern_audit.dart` 等）
/// 诊断用。生产代码不要直接调——用 [normalizeRenderFields] 走完整流程。
double debugPatternScore(String baseHex, String candHex) =>
    _patternContrastScore(baseHex, candHex);

String _shadeHex(int argb, double factor) {
  final r = ((argb >> 16) & 0xFF) * factor;
  final g = ((argb >> 8) & 0xFF) * factor;
  final b = (argb & 0xFF) * factor;
  String h(num v) =>
      v.round().clamp(0, 255).toInt().toRadixString(16).padLeft(2, '0');
  return '#${h(r)}${h(g)}${h(b)}'.toUpperCase();
}

String _hexOf(int argb) =>
    '#${((argb >> 16) & 0xFF).toRadixString(16).padLeft(2, '0')}${((argb >> 8) & 0xFF).toRadixString(16).padLeft(2, '0')}${(argb & 0xFF).toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();

/// 提亮主色；纯白等无法再亮时退回压暗版本，保证仍有层次。
String _liftHex(int argb) {
  final lifted = _shadeHex(argb, 1.22);
  return lifted == _hexOf(argb) ? _shadeHex(argb, 0.78) : lifted;
}

/// 从图像 API 配置构造 chat 配置（复用扩写器推导逻辑）。
PromptExpandConfig recipeChatConfig(ImageApiConfig cfg, String model) =>
    PromptExpandConfig.fromImageApi(cfg, modelOverride: model);

/// 从**翻译引擎配置**构造 chat 配置。
///
/// 这是皮肤生成的主路：和汉化共用同一套 baseUrl / apiKey / model，
/// 用户只需在设置页配一次，不用再为皮肤生成单独维护一份 Key。
/// 这样也彻底避开「皮肤 Key 是 A 家的、地址是 B 家的」这类归属错配。
///
/// [modelOverride] 为空时用翻译自己的模型。配方对模型的要求是「能稳定
/// 输出 JSON」，翻译模型通常都满足。
/// 皮肤生成实际使用的文本模型。
///
/// 优先用独立的「皮肤生成模型」（强模型，锁配色/认 IP），老配置没填过
/// 才回退到汉化模型——这样升级前后行为都成立，不会突然要求用户重配。
String skinDesignModel(EngineConfig engine, String expandModel) {
  final e = expandModel.trim();
  return e.isNotEmpty ? e : engine.model.trim();
}

PromptExpandConfig recipeChatConfigFromEngine(
  EngineConfig engine, {
  String modelOverride = '',
}) {
  final m = modelOverride.trim().isNotEmpty
      ? modelOverride.trim()
      : engine.model.trim();
  return PromptExpandConfig(
    baseUrl: engine.baseUrl.trim(),
    apiKey: engine.apiKey.trim(),
    model: m,
  );
}

/// 用文本模型给角色名生成 JSON 皮肤配方。
Future<SkinRecipe> generateRecipe(
  ImageApiConfig cfg,
  String character, {
  required String model,
  bool slim = false,
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  RawRecipeObserver? onRawRecipe,
  /// 采样温度。生产链路不要传，保持 0.3（见 [generateRecipeFromEngine] 同名参数）。
  double temperature = 0.3,
}) {
  final chatCfg = recipeChatConfig(cfg, model);
  if (!chatCfg.configured) {
    throw const RecipeGenException('配写服务未配置：请先填写图像 API Key。');
  }
  return _generateRecipeWithChat(
    chatCfg,
    character,
    slim: slim,
    client: client,
    timeout: timeout,
    onRawRecipe: onRawRecipe,
    temperature: temperature,
  );
}

/// 用**翻译引擎配置**生成配方 —— 皮肤生成的主路。
///
/// 与 [generateRecipe] 的唯一区别是连接配置的来源：这条路直接吃
/// 汉化那套（`cfg.engine`），不再需要皮肤自己的 Key / 地址 / 模型。
/// 之所以单独开一个入口而不是复用 [generateRecipe]，是因为后者签名
/// 要的是 `ImageApiConfig`，硬塞 engine 得先造一个假的 presets，
/// 反而更容易出错。
Future<SkinRecipe> generateRecipeFromEngine(
  EngineConfig engine,
  String character, {
  String modelOverride = '',
  bool slim = false,
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  RawRecipeObserver? onRawRecipe,
  /// 采样温度。生产链路不要传，保持 0.3。
  ///
  /// 做成参数是为了 A/B 实测时能固定输出（见 `expand()` 同名参数注释）：
  /// 写死 0.3 时同一份样本两次生成会有 7–8 个字段同时不同，改动无法归因。
  double temperature = 0.3,

  /// 是否允许命中本地 canonical 预设。
  ///
  /// 带参考图时必须为 false：图是事实，canonical 是「我们认为这个角色长
  /// 什么样」。两者同时存在时如果仍走 canonical，用户会看到一张与参考图
  /// 无关的皮肤，而且没有任何报错 —— 静默走错路最难排查。
  bool allowPreset = true,

  /// 定向回炉的整改清单（见 `skin_review.dart` 的 `toRepairPrompt`）。
  ///
  /// 只在「上一轮审查没过」时传：拼在用户消息末尾，点名要修哪几项，其余
  /// 字段保持模型自己的设计。传了它就必须跳过 canonical —— 预设是固定写法，
  /// 改不了接缝和明度，走预设等于把整改请求丢掉。
  String repairHints = '',
}) {
  final chatCfg =
      recipeChatConfigFromEngine(engine, modelOverride: modelOverride);
  if (!chatCfg.configured) {
    throw const RecipeGenException(
      '未配置翻译接口：请先到「设置 → 翻译接口」填好 API 地址与 Key。',
    );
  }
  return _generateRecipeWithChat(
    chatCfg,
    character,
    slim: slim,
    allowPreset: allowPreset && repairHints.trim().isEmpty,
    repairHints: repairHints,
    client: client,
    timeout: timeout,
    onRawRecipe: onRawRecipe,
    temperature: temperature,
  );
}

/// 两个公开入口共用的实现：只管「拿 chat 配置去要 JSON 配方」。
Future<SkinRecipe> _generateRecipeWithChat(
  PromptExpandConfig chatCfg,
  String character, {
  required bool slim,
  bool allowPreset = true,
  String repairHints = '',
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  RawRecipeObserver? onRawRecipe,
  double temperature = 0.3,
}) async {
  final t = character.trim();
  if (t.isEmpty) throw const RecipeGenException('角色描述为空。');

  // canonical 角色先用本地标准配方，避免模型把披风主色扩散成全身纯色。
  // 带参考图时（allowPreset=false）必须跳过：否则用户传的图会被静默忽略。
  if (allowPreset) {
    final preset = canonicalRecipeFor(t);
    if (preset != null) return ensureCapeFromDescription(preset, t);
  }

  // 弱模型走精简提示词：长指令对小模型反而是干扰，容易输出非法 JSON。
  final systemPrompt = isWeakExpandModel(chatCfg.model)
      ? kRecipeGenSystemLite
      : kRecipeGenSystem;
  // 2400：实测普通配方已用约 819 token，旧值 1200 余量仅约 380，字段更细
  // 或模型啰嗦时 JSON 会被截断，parseRecipeResponse 只会报“不是合法 JSON”。
  // 智谱默认带思维链，必须显式关闭，否则额度会被 reasoning 吃光导致 content
  // 为空；若仍被 max_tokens 截断（finish_reason=length）自动翻倍预算重试一次。
  const baseMaxTokens = 2400;
  var maxTokens = baseMaxTokens;
  final thinkingParams = thinkingParamsFor(chatCfg.baseUrl, model: chatCfg.model);
  final messages = <Map<String, dynamic>>[
    {'role': 'system', 'content': systemPrompt},
    {
      'role': 'user',
      'content': 'Character to design as a Minecraft pixel skin: $t'
          '${slim ? '\nBody type: female, slim (Alex) model.' : '\nBody type: male, classic (Steve) model.'}'
          // 回炉清单放在最后：模型对消息末尾的指令服从度最高，而这里
          // 恰恰是需要它「只改这几项、别动其它」的地方。
          '${repairHints.trim().isEmpty ? '' : '\n\n${repairHints.trim()}'}',
    },
  ];
  final ownsClient = client == null;
  final effectiveClient = client ?? newHttpClient();
  late ChatChoiceView view;
  try {
    for (var attempt = 0; ; attempt++) {
      http.Response resp;
      try {
        resp = await postChatCompletionWithThinking(
          baseUrl: chatCfg.baseUrl,
          apiKey: chatCfg.apiKey,
          payload: {
            'model': chatCfg.model,
            'messages': messages,
            // 低温度让配色/结构稳定，避免旗舰模型自由发挥破坏 JSON。
            'temperature': temperature,
            'max_tokens': maxTokens,
          },
          thinkingParams: thinkingParams,
          timeout: timeout,
          client: effectiveClient,
        );
      } on http.ClientException catch (e) {
        throw RecipeGenException('配方接口网络错误：$e');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw RecipeGenException(
          '配方接口失败（${resp.statusCode}）：${chatCompletionError(resp)}',
        );
      }
      // 按 UTF-8 解码字节（不依赖响应头的 charset），避免中文角色名乱码。
      final bodyText = decodeChatBody(resp);
      Map<String, dynamic> map;
      try {
        final decoded = jsonDecode(bodyText);
        if (decoded is! Map<String, dynamic>) {
          throw const RecipeGenException('配方接口响应不是 JSON 对象。');
        }
        map = decoded;
      } on FormatException {
        throw const RecipeGenException('配方接口响应不是合法 JSON。');
      }
      final choices = map['choices'];
      if (choices is! List || choices.isEmpty) {
        throw const RecipeGenException('配方接口未返回内容。');
      }
      view = parseChatChoice(map);
      final needRetry = view.truncated ||
          (view.content.trim().isEmpty && view.hasReasoning);
      if (!needRetry) break;
      if (attempt >= 1) {
        throw RecipeGenException(
          view.truncated
              ? '配方接口输出被截断（max_tokens=$maxTokens 用尽，finish_reason=length）。'
              : '配方接口返回内容为空（模型思考耗尽了 max_tokens=$maxTokens）。',
        );
      }
      maxTokens = maxTokens * 2 > 8192 ? 8192 : maxTokens * 2;
    }
  } finally {
    // 原先自己 new 出来的 client 从不关闭，长会话里会攒下一堆连接。
    if (ownsClient) effectiveClient.close();
  }
  final content = view.content;
  if (content.trim().isEmpty) {
    throw const RecipeGenException('配方接口返回内容为空。');
  }
  try {
    // 顺序很重要：先把非法枚举值归一化，再做描述兜底。
    // 否则 "detailed|none" 这类值会绕过后面的判定。
    final recipe = normalizeEnumFields(ensureInnerDetail(parseRecipeResponse(content)));
    // 埋点钩子在补全之前触发：此刻的配方还保留着模型「没给值」的原貌。
    // 回调内部若抛异常不能影响主流程——埋点是旁路，不是必经之路。
    if (onRawRecipe != null) {
      try {
        onRawRecipe(recipe);
      } catch (_) {}
    }
    // 确定性兜底：披风按描述双向判定，纹样未点名则清空（防模型脑补格纹）。
    // 最后注入「已移出提示词」的恒定字段并挑花纹色 —— 必须排在清空之后，
    // 否则会给已被清掉的部位选色。
    return ensureCapeFromDescription(
      normalizeRenderFields(ensurePatternFromDescription(recipe, t)),
      t,
    );
  } on FormatException catch (e) {
    throw RecipeGenException('模型返回的配方不是合法 JSON：$e');
  }
}

/// 内置标准配方里各部位的实际颜色，作为「参考图上没看到的部位」的先验。
///
/// 为什么不写一张 zone → hex 的固定表：配方里的颜色是按 key 引用的（`base` /
/// `accent` / `glow`…），同一个 key 在不同角色身上是完全不同的色。只有走
/// `SkinRecipe.color()` 解析出来的，才是这个角色真正的颜色；写死表必然过期。
///
/// 返回 `null` 表示这个输入没有内置配方（不是"有配方但没颜色"）。
Map<String, String>? presetZoneColors(String input) {
  final r = canonicalRecipeFor(input);
  if (r == null) return null;
  String? hex(Color? c) {
    if (c == null) return null;
    return '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  final out = <String, String>{};
  void put(String zone, Color? c) {
    final h = hex(c);
    if (h != null) out[zone] = h;
  }

  put('inner_garment', r.color(r.body.base));
  put('outer_garment', r.color(r.outer.jacket));
  put('trim', r.color('trim') ?? r.color(r.outer.hatTrim));
  put('boots', r.color(r.legs.boot));
  put('belt', r.color(r.legs.belt));
  put('hair', r.color('hair') ?? r.color(r.outer.hat));
  put('skin', r.color(r.head.base));
  put('emblem', r.color(r.body.emblem));
  return out.isEmpty ? null : out;
}
