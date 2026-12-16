// What a member of a room is called. A member is one session, and an agent may have
// several in one room, so the agent's name does not tell them apart: each gets a name of
// its own when it sits down, which the person and the others know it by from then on.
//
// The names of one room are of one kind, and rooms on a host are of different kinds while
// there are kinds left, so a name also tells which room its bearer is of. No name is in two
// kinds: the kind of a room is read off the names it has.
export const KINDS = [
  { // plants bees make honey of
    zh: ['洋槐', '椴树', '桂花', '荔枝', '龙眼', '枇杷', '柑橘', '薄荷', '丁香', '苜蓿', '红枣', '石楠', '茴香', '紫云', '山茶', '杏子', '雪梨', '茉莉', '柚子', '忍冬', '荞麦', '芝麻', '乌桕', '百里'],
    en: ['Clover', 'Linden', 'Acacia', 'Heather', 'Sage', 'Thyme', 'Aster', 'Borage', 'Sorrel', 'Yarrow', 'Willow', 'Maple', 'Hazel', 'Laurel', 'Basil', 'Fennel', 'Sumac', 'Poppy', 'Daisy', 'Myrtle', 'Tupelo', 'Manuka', 'Tansy', 'Lotus'],
  },
  { // stones
    zh: ['琥珀', '玛瑙', '翡翠', '珊瑚', '青金', '碧玺', '松石', '欧泊', '水晶', '黑曜', '琉璃', '青玉', '墨玉', '紫晶', '月光', '托帕'],
    en: ['Amber', 'Agate', 'Jade', 'Coral', 'Lapis', 'Opal', 'Topaz', 'Garnet', 'Onyx', 'Pearl', 'Ruby', 'Beryl', 'Jasper', 'Quartz', 'Zircon', 'Spinel'],
  },
  { // stars
    zh: ['天狼', '织女', '参宿', '大角', '心宿', '毕宿', '轩辕', '天津', '河鼓', '开阳', '摇光', '天枢', '天璇', '天玑', '玉衡', '北落'],
    en: ['Sirius', 'Vega', 'Altair', 'Rigel', 'Deneb', 'Capella', 'Antares', 'Polaris', 'Mira', 'Spica', 'Castor', 'Pollux', 'Regulus', 'Procyon', 'Arcturus', 'Canopus'],
  },
  { // animals
    zh: ['白鹭', '云雀', '雪鸮', '赤狐', '灰鲸', '水獭', '松鼠', '游隼', '麋鹿', '雨燕', '猞猁', '海豚', '鹈鹕', '岩羊', '金雕', '夜鹭'],
    en: ['Heron', 'Lark', 'Otter', 'Lynx', 'Finch', 'Wren', 'Osprey', 'Marten', 'Ibis', 'Swift', 'Puffin', 'Stoat', 'Kestrel', 'Egret', 'Robin', 'Plover'],
  },
  { // sweets
    zh: ['汤圆', '年糕', '青团', '麻薯', '豆沙', '芋泥', '糯米', '杏仁', '栗子', '山楂', '话梅', '莲子', '桃酥', '米酿', '茶冻', '梅子'],
    en: ['Mochi', 'Scone', 'Miso', 'Nori', 'Udon', 'Pesto', 'Praline', 'Truffle', 'Waffle', 'Bagel', 'Nougat', 'Sorbet', 'Toffee', 'Crumpet', 'Pecan', 'Fudge'],
  },
  { // teas
    zh: ['龙井', '毛尖', '普洱', '白毫', '银针', '寿眉', '滇红', '祁红', '乌龙', '单丛', '水仙', '岩茶', '雀舌', '瓜片', '猴魁', '金骏'],
    en: ['Assam', 'Darjeeling', 'Oolong', 'Sencha', 'Matcha', 'Keemun', 'Ceylon', 'Pekoe', 'Chai', 'Rooibos', 'Jasmine', 'Hojicha', 'Yunnan', 'Gyokuro', 'Bancha', 'Nilgiri'],
  },
  { // the twenty-four terms of the year; winds
    zh: ['立春', '雨水', '惊蛰', '春分', '清明', '谷雨', '立夏', '小满', '芒种', '夏至', '小暑', '大暑', '立秋', '处暑', '白露', '秋分', '寒露', '霜降', '立冬', '小雪', '大雪', '冬至', '小寒', '大寒'],
    en: ['Zephyr', 'Mistral', 'Sirocco', 'Chinook', 'Bora', 'Levant', 'Monsoon', 'Foehn', 'Harmattan', 'Khamsin', 'Ostro', 'Gregale', 'Libeccio', 'Ponente', 'Simoom', 'Etesian'],
  },
  { // colours
    zh: ['月白', '天青', '黛蓝', '胭脂', '藕荷', '竹青', '秋香', '鸦青', '绛紫', '妃色', '缃色', '霁蓝', '松绿', '赭石', '石青', '苍绿'],
    en: ['Indigo', 'Ochre', 'Sienna', 'Umber', 'Azure', 'Cobalt', 'Crimson', 'Saffron', 'Teal', 'Mauve', 'Sepia', 'Russet', 'Celadon', 'Vermilion', 'Cerulean', 'Ivory'],
  },
  { // mountains
    zh: ['昆仑', '太行', '祁连', '秦岭', '天山', '衡山', '泰山', '华山', '嵩山', '峨眉', '武夷', '雁荡', '黄山', '庐山', '长白', '贺兰'],
    en: ['Denali', 'Fuji', 'Etna', 'Olympus', 'Rainier', 'Shasta', 'Elbrus', 'Matterhorn', 'Eiger', 'Logan', 'Whitney', 'Kenya', 'Atlas', 'Hood', 'Sinai', 'Teide'],
  },
];

const any = from => from[Math.floor(Math.random() * from.length)];

/**
 * A name for one more member of the room called `title`, in the language that is written
 * in and of the kind the names `here` are of: one nobody here has, and nobody `around` (the
 * host's other rooms) while there are such. Undefined once the room has had them all: that
 * one goes by its agent's name.
 */
export function seatName(title, here, around = new Set()) {
  const kinds = KINDS.map(kind => kind[/[\u3400-\u9fff]/.test(title ?? '') ? 'zh' : 'en']);
  const unused = kinds.filter(kind => !kind.some(name => around.has(name)));
  const kind = kinds.find(each => each.some(name => here.has(name))) ?? any(unused.length > 0 ? unused : kinds);
  const free = kind.filter(name => !here.has(name)), rare = free.filter(name => !around.has(name));
  return any(rare.length > 0 ? rare : free);
}
