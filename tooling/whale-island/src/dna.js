// Unified WhaleIslandDNA v1 Schema & Visual Preset Catalog
// Must stay 100% identical (names & ordering) with worker-registry and app-ui.

export const SCHEMA_VERSION = 1;

export const THEMES = [
  'cream_studio',
  'midnight_galaxy',
  'forest_letter',
  'sunset_amber',
  'deepsea_cabin',
  'sakura_loft',
];

export const LAYOUTS = [
  'classic_studio',
  'window_desk',
  'cozy_loft',
  'collector_gallery',
];

export const WINDOW_STYLES = [
  'arched_french',
  'porthole_brass',
  'bay_lattice',
];

export const WHALE_PALETTES = [
  'deepy_royal',
  'sakura_mochi',
  'matcha_mint',
  'taro_lavender',
  'honey_butter',
  'glacier_cyan',
  'midnight_ink',
  'peach_sunset',
];

export const WHALE_ACCESSORIES = [
  'starry_cap',
  'gold_crown',
  'beret_artist',
  'sprout_leaf',
  'sleep_mask',
];

export const ACCENT_PALETTES = [
  'terracotta_oat',
  'emerald_brass',
  'nordic_cobalt',
  'dusty_rose',
  'mustard_walnut',
  'sage_linen',
];

export const PLANT_STYLES = [
  'monstera',
  'fiddle_cactus',
  'olive_tree',
  'bonsai_pine',
];

export const HERO_PROPS = [
  'vinyl_turntable',
  'brass_telescope',
  'ship_bottle',
  'retro_arcade',
];

export const MOODS = [
  'night',
  'sunset',
  'morning',
];

export const DEFAULT_DNA = Object.freeze({
  schemaVersion: SCHEMA_VERSION,
  theme: 'cream_studio',
  layout: 'classic_studio',
  windowStyle: 'arched_french',
  whalePalette: 'deepy_royal',
  whaleAccessory: 'starry_cap',
  accentPalette: 'terracotta_oat',
  plantStyle: 'monstera',
  heroProp: 'vinyl_turntable',
  defaultMood: 'night',
});

function pickValid(value, allowed, fallback) {
  return typeof value === 'string' && allowed.includes(value) ? value : fallback;
}

export function normalizeDna(input = {}) {
  const src = input && typeof input === 'object' ? input : {};
  return {
    schemaVersion: SCHEMA_VERSION,
    theme: pickValid(src.theme, THEMES, DEFAULT_DNA.theme),
    layout: pickValid(src.layout, LAYOUTS, DEFAULT_DNA.layout),
    windowStyle: pickValid(src.windowStyle, WINDOW_STYLES, DEFAULT_DNA.windowStyle),
    whalePalette: pickValid(src.whalePalette, WHALE_PALETTES, DEFAULT_DNA.whalePalette),
    whaleAccessory: pickValid(src.whaleAccessory, WHALE_ACCESSORIES, DEFAULT_DNA.whaleAccessory),
    accentPalette: pickValid(src.accentPalette, ACCENT_PALETTES, DEFAULT_DNA.accentPalette),
    plantStyle: pickValid(src.plantStyle, PLANT_STYLES, DEFAULT_DNA.plantStyle),
    heroProp: pickValid(src.heroProp, HERO_PROPS, DEFAULT_DNA.heroProp),
    defaultMood: pickValid(src.defaultMood, MOODS, DEFAULT_DNA.defaultMood),
  };
}

// Deterministic FNV-1a 64-bit-like hex digest for preview fingerprinting
export function computeDnaHash(dnaInput) {
  const d = normalizeDna(dnaInput);
  const canonical = [
    d.schemaVersion,
    d.theme,
    d.layout,
    d.windowStyle,
    d.whalePalette,
    d.whaleAccessory,
    d.accentPalette,
    d.plantStyle,
    d.heroProp,
    d.defaultMood,
  ].join('|');
  let h1 = 0x811c9dc5;
  let h2 = 0x01000193;
  for (let i = 0; i < canonical.length; i++) {
    const ch = canonical.charCodeAt(i);
    h1 ^= ch;
    h1 = Math.imul(h1, 0x01000193);
    h2 ^= ch + (i * 31);
    h2 = Math.imul(h2, 0x85ebca6b);
  }
  const p1 = (h1 >>> 0).toString(16).padStart(8, '0');
  const p2 = (h2 >>> 0).toString(16).padStart(8, '0');
  return `wi1_${p1}${p2}`;
}

export function randomDna(seed = Date.now()) {
  let s = (seed ^ 0x9e3779b9) >>> 0;
  const next = () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = Math.imul(s ^ (s >>> 15), 1 | s);
    t ^= t + Math.imul(t ^ (t >>> 7), 61 | t);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const choose = (arr) => arr[Math.floor(next() * arr.length) % arr.length];
  return {
    schemaVersion: SCHEMA_VERSION,
    theme: choose(THEMES),
    layout: choose(LAYOUTS),
    windowStyle: choose(WINDOW_STYLES),
    whalePalette: choose(WHALE_PALETTES),
    whaleAccessory: choose(WHALE_ACCESSORIES),
    accentPalette: choose(ACCENT_PALETTES),
    plantStyle: choose(PLANT_STYLES),
    heroProp: choose(HERO_PROPS),
    defaultMood: choose(MOODS),
  };
}

export const THEME_PRESETS = {
  cream_studio: {
    labelZh: '海盐奶油木屋',
    labelEn: 'Cream Sea-Salt Studio',
    wallTop: '#efe7d9',
    wallMid: '#e6dccb',
    wallBot: '#d9ccb9',
    wainscotMain: '#f1e9db',
    wainscotPanel: '#e6dcc9',
    floorPlanks: [
      [212, 164, 112], [198, 148, 96], [224, 177, 125],
      [184, 134, 86], [206, 158, 106], [192, 142, 92],
    ],
    floorGrout: '#4d311d',
    woodDark: [62, 39, 25],
    woodMid: [116, 74, 45],
    metal: {
      name: 'antique_brass',
      frameColor: '#d9b061',
      rimHighlight: '#fff0c2',
      plaqueBg: ['#2d2216', '#3e2f1d', '#241b11'],
      inkTop: '#fff3ca',
      inkMid: '#f0c772',
      inkBot: '#c68f38',
      subInk: '#f4d99b',
      borderHex: '#e4bb6c',
    },
    vista: 'lighthouse_sea',
    curtainColor: '#f6eee1',
    curtainSheen: '#fff6e8',
    exteriorFlower: '#ec978b',
    deskDrawerColor: '#ede6d9',
    bgNight: 'radial-gradient(circle at 52% 44%, #18233c 0%, #0b1121 58%, #050811 100%)',
    bgSunset: 'radial-gradient(circle at 48% 42%, #3a2335 0%, #1c1220 56%, #0d0812 100%)',
    bgMorning: 'radial-gradient(circle at 50% 42%, #d2e4f4 0%, #98b8d6 58%, #6384a6 100%)',
  },
  midnight_galaxy: {
    labelZh: '午夜星云阁楼',
    labelEn: 'Midnight Galaxy Loft',
    wallTop: '#243159',
    wallMid: '#1d284c',
    wallBot: '#161f3d',
    wainscotMain: '#2b3966',
    wainscotPanel: '#1f2b50',
    floorPlanks: [
      [126, 94, 72], [112, 82, 62], [138, 104, 80],
      [102, 74, 56], [120, 88, 66], [110, 80, 60],
    ],
    floorGrout: '#281d17',
    woodDark: [38, 30, 44],
    woodMid: [88, 66, 58],
    metal: {
      name: 'obsidian_titanium',
      frameColor: '#e2c278',
      rimHighlight: '#fff6d8',
      plaqueBg: ['#141826', '#1e2740', '#0e111c'],
      inkTop: '#fff7d9',
      inkMid: '#f2cc78',
      inkBot: '#b88f42',
      subInk: '#d8e3ff',
      borderHex: '#e6c57a',
    },
    vista: 'nebula_stars',
    curtainColor: '#d9dff2',
    curtainSheen: '#eef2ff',
    exteriorFlower: '#9db4ff',
    deskDrawerColor: '#2a375e',
    bgNight: 'radial-gradient(circle at 52% 44%, #191d42 0%, #0a0c1f 58%, #04050e 100%)',
    bgSunset: 'radial-gradient(circle at 48% 42%, #382147 0%, #191029 56%, #0a0714 100%)',
    bgMorning: 'radial-gradient(circle at 50% 42%, #b5c9eb 0%, #7d96c4 58%, #4d628c 100%)',
  },
  forest_letter: {
    labelZh: '松林雨信书斋',
    labelEn: 'Forest Letter Study',
    wallTop: '#4c6d5d',
    wallMid: '#416051',
    wallBot: '#355043',
    wainscotMain: '#5a7868',
    wainscotPanel: '#456153',
    floorPlanks: [
      [164, 118, 76], [150, 106, 68], [176, 130, 86],
      [140, 96, 60], [158, 114, 72], [148, 104, 65],
    ],
    floorGrout: '#3a2414',
    woodDark: [56, 38, 24],
    woodMid: [110, 74, 44],
    metal: {
      name: 'forest_bronze',
      frameColor: '#cfa35a',
      rimHighlight: '#ffe8b5',
      plaqueBg: ['#1c2822', '#26382f', '#151f1a'],
      inkTop: '#fff0c4',
      inkMid: '#e8bc6b',
      inkBot: '#b58438',
      subInk: '#cde3d4',
      borderHex: '#d9ad60',
    },
    vista: 'rainy_pine_forest',
    curtainColor: '#ede6d6',
    curtainSheen: '#fbf6ea',
    exteriorFlower: '#e8b36b',
    deskDrawerColor: '#d9d2c0',
    bgNight: 'radial-gradient(circle at 52% 44%, #162922 0%, #0a1410 58%, #040907 100%)',
    bgSunset: 'radial-gradient(circle at 48% 42%, #352b22 0%, #191410 56%, #0b0907 100%)',
    bgMorning: 'radial-gradient(circle at 50% 42%, #c9dfd4 0%, #8eb0a0 58%, #587868 100%)',
  },
  sunset_amber: {
    labelZh: '琥珀暖橘画室',
    labelEn: 'Sunset Amber Atelier',
    wallTop: '#ecd4be',
    wallMid: '#e2c3a8',
    wallBot: '#d4b092',
    wainscotMain: '#f0dbc7',
    wainscotPanel: '#e3c7ad',
    floorPlanks: [
      [182, 120, 76], [168, 108, 66], [194, 132, 86],
      [156, 98, 58], [176, 116, 72], [164, 104, 64],
    ],
    floorGrout: '#472615',
    woodDark: [72, 38, 24],
    woodMid: [132, 78, 46],
    metal: {
      name: 'champagne_gold',
      frameColor: '#e0b366',
      rimHighlight: '#fff0c9',
      plaqueBg: ['#332016', '#462c1d', '#261710'],
      inkTop: '#fff4d0',
      inkMid: '#f2c472',
      inkBot: '#c7883a',
      subInk: '#f7dab0',
      borderHex: '#e6b86a',
    },
    vista: 'golden_coast',
    curtainColor: '#faeee0',
    curtainSheen: '#fff7eb',
    exteriorFlower: '#f28b66',
    deskDrawerColor: '#f2e2d2',
    bgNight: 'radial-gradient(circle at 52% 44%, #2d1e2a 0%, #140d15 58%, #080509 100%)',
    bgSunset: 'radial-gradient(circle at 48% 42%, #4a2824 0%, #241313 56%, #110808 100%)',
    bgMorning: 'radial-gradient(circle at 50% 42%, #f0dac4 0%, #c9a68a 58%, #8f6e58 100%)',
  },
  deepsea_cabin: {
    labelZh: '深海潜艇船舱',
    labelEn: 'Deep-Sea Brass Cabin',
    wallTop: '#244b63',
    wallMid: '#1d3e54',
    wallBot: '#153145',
    wainscotMain: '#2d5770',
    wainscotPanel: '#1f4259',
    floorPlanks: [
      [162, 122, 86], [148, 110, 76], [174, 134, 96],
      [138, 100, 68], [156, 118, 82], [146, 108, 74],
    ],
    floorGrout: '#2d2016',
    woodDark: [44, 34, 28],
    woodMid: [104, 72, 48],
    metal: {
      name: 'nautical_platinum',
      frameColor: '#dfc07c',
      rimHighlight: '#fff7de',
      plaqueBg: ['#132433', '#1c354a', '#0d1924'],
      inkTop: '#fff7dc',
      inkMid: '#ebd08d',
      inkBot: '#b8964e',
      subInk: '#bce6f5',
      borderHex: '#e2c580',
    },
    vista: 'deepsea_ocean',
    curtainColor: '#dce9ee',
    curtainSheen: '#f0f8fa',
    exteriorFlower: '#69c9c4',
    deskDrawerColor: '#315870',
    bgNight: 'radial-gradient(circle at 52% 44%, #102a3b 0%, #071520 58%, #030a10 100%)',
    bgSunset: 'radial-gradient(circle at 48% 42%, #242b3f 0%, #101624 56%, #070a12 100%)',
    bgMorning: 'radial-gradient(circle at 50% 42%, #bddce6 0%, #7ba9bd 58%, #477185 100%)',
  },
  sakura_loft: {
    labelZh: '樱吹雪和风阁楼',
    labelEn: 'Sakura Blossom Loft',
    wallTop: '#f3e3e6',
    wallMid: '#ead5d9',
    wallBot: '#dec4ca',
    wainscotMain: '#f7ebed',
    wainscotPanel: '#ebd7dc',
    floorPlanks: [
      [218, 184, 146], [206, 170, 132], [228, 195, 158],
      [196, 160, 122], [212, 178, 140], [202, 166, 128],
    ],
    floorGrout: '#7a5d47',
    woodDark: [94, 62, 50],
    woodMid: [152, 108, 82],
    metal: {
      name: 'rose_gold',
      frameColor: '#e3a69c',
      rimHighlight: '#ffe8e3',
      plaqueBg: ['#332026', '#462d35', '#25171c'],
      inkTop: '#fff0ec',
      inkMid: '#f4bfb5',
      inkBot: '#c7837a',
      subInk: '#f9d8d4',
      borderHex: '#e8aea4',
    },
    vista: 'sakura_hills',
    curtainColor: '#fcf1f3',
    curtainSheen: '#fff8fa',
    exteriorFlower: '#f5a3b8',
    deskDrawerColor: '#f7ecee',
    bgNight: 'radial-gradient(circle at 52% 44%, #2a1e33 0%, #140e1c 58%, #09060d 100%)',
    bgSunset: 'radial-gradient(circle at 48% 42%, #47283a 0%, #241320 56%, #110810 100%)',
    bgMorning: 'radial-gradient(circle at 50% 42%, #f4dfe6 0%, #d4b0be 58%, #997685 100%)',
  },
};

export const WHALE_PALETTE_PRESETS = {
  deepy_royal: {
    labelZh: '深海皇家蓝',
    top: '#3a63e8',
    mid: '#4a72f2',
    low: '#5a82fa',
    fin: '#466ef0',
    bellyTop: '#e8edf8',
    bellyMid: '#f7f4ec',
    bellyBot: '#efeae0',
    sheen: '#c8dbff',
    blush: '#f28b98',
    blushSheen: '#ffdbe0',
    stitch: '#1b2036',
    bubbleTint: '#d8f0ff',
    bubbleGlow: '#6db6ff',
  },
  sakura_mochi: {
    labelZh: '樱花麻薯粉',
    top: '#df7e9c',
    mid: '#eb93ae',
    low: '#f5aec3',
    fin: '#e88da9',
    bellyTop: '#f9edf0',
    bellyMid: '#fcf7f4',
    bellyBot: '#f5eae6',
    sheen: '#ffe0ea',
    blush: '#ee6f84',
    blushSheen: '#ffc9d3',
    stitch: '#331d28',
    bubbleTint: '#ffe8f2',
    bubbleGlow: '#ff9ec4',
  },
  matcha_mint: {
    labelZh: '宇治抹茶薄荷',
    top: '#529c7d',
    mid: '#65b392',
    low: '#7ec9a8',
    fin: '#5eab8a',
    bellyTop: '#edf5ef',
    bellyMid: '#f8f6ee',
    bellyBot: '#eeeae0',
    sheen: '#d2f5e4',
    blush: '#f0948c',
    blushSheen: '#ffdcd6',
    stitch: '#1d2f27',
    bubbleTint: '#e2fff4',
    bubbleGlow: '#78e0b8',
  },
  taro_lavender: {
    labelZh: '香芋奶紫',
    top: '#7566c2',
    mid: '#8a7bd6',
    low: '#a194e6',
    fin: '#8273cf',
    bellyTop: '#efedf9',
    bellyMid: '#f8f5f2',
    bellyBot: '#efeae6',
    sheen: '#ded8ff',
    blush: '#ef8da4',
    blushSheen: '#ffd8e2',
    stitch: '#231e3a',
    bubbleTint: '#eee8ff',
    bubbleGlow: '#a694ff',
  },
  honey_butter: {
    labelZh: '蜂蜜黄油奶',
    top: '#d4943b',
    mid: '#e3a954',
    low: '#f0be71',
    fin: '#dea24b',
    bellyTop: '#f9f2e4',
    bellyMid: '#fcf8ef',
    bellyBot: '#f4ecde',
    sheen: '#ffebc2',
    blush: '#eb7d6d',
    blushSheen: '#ffd4cc',
    stitch: '#362417',
    bubbleTint: '#fff5dc',
    bubbleGlow: '#ffc966',
  },
  glacier_cyan: {
    labelZh: '冰川晴海青',
    top: '#3f96ba',
    mid: '#55aed1',
    low: '#72c5e3',
    fin: '#4ea7cb',
    bellyTop: '#ebf5fa',
    bellyMid: '#f7f8fa',
    bellyBot: '#edf1f5',
    sheen: '#d4f1ff',
    blush: '#f08a92',
    blushSheen: '#ffd9dd',
    stitch: '#192a38',
    bubbleTint: '#dcf7ff',
    bubbleGlow: '#6cd5ff',
  },
  midnight_ink: {
    labelZh: '星夜墨蓝',
    top: '#253359',
    mid: '#314475',
    low: '#415991',
    fin: '#2e406e',
    bellyTop: '#dde4f2',
    bellyMid: '#f3f1eb',
    bellyBot: '#e7e4dc',
    sheen: '#9fb8f5',
    blush: '#e37e93',
    blushSheen: '#ffc9d6',
    stitch: '#101526',
    bubbleTint: '#d6e6ff',
    bubbleGlow: '#78a8ff',
  },
  peach_sunset: {
    labelZh: '白桃落日橘',
    top: '#db7460',
    mid: '#ea8974',
    low: '#f5a38e',
    fin: '#e5816c',
    bellyTop: '#faeee8',
    bellyMid: '#fcf6f0',
    bellyBot: '#f5eae2',
    sheen: '#ffded4',
    blush: '#e36474',
    blushSheen: '#ffc9d0',
    stitch: '#361e1c',
    bubbleTint: '#ffece4',
    bubbleGlow: '#ff9d7a',
  },
};

export const ACCENT_PALETTE_PRESETS = {
  terracotta_oat: {
    labelZh: '陶土燕麦',
    primaryFabric: '#e2a666',
    secondaryFabric: '#789cb8',
    neutralFabric: '#efe7da',
    ceramicAccent: '#c46548',
    lampShade: '#1b5e43',
    lampShadeGlow: '#124a2f',
    rugBase: '#ebe2d3',
    rugStripes: ['#ba6849', '#364d6e', '#d99e63'],
    blanket: '#e08a78',
    blanketSheen: '#ffd8cc',
    nestYarn: '#ddd2c2',
    deskMat: '#1e2b42',
    mugGlaze: '#f7f1e6',
    vinylSleeves: ['#c95b49', '#325282', '#d9a452'],
    floorShadeTint: '#ffe5b8',
  },
  emerald_brass: {
    labelZh: '翡翠黄铜',
    primaryFabric: '#3f7d67',
    secondaryFabric: '#d6ad5c',
    neutralFabric: '#ece7db',
    ceramicAccent: '#a86348',
    lampShade: '#18543d',
    lampShadeGlow: '#0f3d2b',
    rugBase: '#e6e3d6',
    rugStripes: ['#2c6854', '#c99b49', '#5a8f7b'],
    blanket: '#4c8872',
    blanketSheen: '#c8f0e0',
    nestYarn: '#dcd6c8',
    deskMat: '#172d27',
    mugGlaze: '#edf2ea',
    vinylSleeves: ['#2e6b56', '#c99c4a', '#9c5640'],
    floorShadeTint: '#ffebc2',
  },
  nordic_cobalt: {
    labelZh: '北欧钴蓝',
    primaryFabric: '#5377b0',
    secondaryFabric: '#d69d5c',
    neutralFabric: '#eaeef2',
    ceramicAccent: '#bf6c52',
    lampShade: '#284a7d',
    lampShadeGlow: '#1a345c',
    rugBase: '#e6eaf0',
    rugStripes: ['#34568b', '#cf8e4a', '#7c9bc4'],
    blanket: '#6383b5',
    blanketSheen: '#d6e5ff',
    nestYarn: '#dadde2',
    deskMat: '#19263d',
    mugGlaze: '#eef3f8',
    vinylSleeves: ['#345891', '#d4954c', '#c25e4a'],
    floorShadeTint: '#f5e8d4',
  },
  dusty_rose: {
    labelZh: '烟粉玫瑰',
    primaryFabric: '#c98590',
    secondaryFabric: '#879db5',
    neutralFabric: '#f3ebea',
    ceramicAccent: '#b86a68',
    lampShade: '#8a4658',
    lampShadeGlow: '#5e2b39',
    rugBase: '#f0e7e6',
    rugStripes: ['#b8707c', '#6e8399', '#d8a59e'],
    blanket: '#d6949f',
    blanketSheen: '#ffe0e5',
    nestYarn: '#e6dad8',
    deskMat: '#2c2030',
    mugGlaze: '#faf0f1',
    vinylSleeves: ['#bd6e7d', '#6e84a3', '#dba08c'],
    floorShadeTint: '#ffe3dc',
  },
  mustard_walnut: {
    labelZh: '姜黄胡桃',
    primaryFabric: '#d49a3f',
    secondaryFabric: '#58756c',
    neutralFabric: '#ede5d5',
    ceramicAccent: '#b55c3c',
    lampShade: '#9e6820',
    lampShadeGlow: '#6e4512',
    rugBase: '#ece4d5',
    rugStripes: ['#c78a2c', '#47615a', '#b35636'],
    blanket: '#c98a42',
    blanketSheen: '#ffe5bd',
    nestYarn: '#dfd4c1',
    deskMat: '#2b231c',
    mugGlaze: '#f7f0df',
    vinylSleeves: ['#c4882b', '#49695e', '#b55638'],
    floorShadeTint: '#ffe4b0',
  },
  sage_linen: {
    labelZh: '鼠尾草亚麻',
    primaryFabric: '#7f9c7d',
    secondaryFabric: '#c7a780',
    neutralFabric: '#eeebe2',
    ceramicAccent: '#b57258',
    lampShade: '#4a6b4d',
    lampShadeGlow: '#2f4732',
    rugBase: '#ece9df',
    rugStripes: ['#688567', '#b8946e', '#9eb398'],
    blanket: '#90a88a',
    blanketSheen: '#e0f0da',
    nestYarn: '#e0dcd0',
    deskMat: '#212e24',
    mugGlaze: '#f4f2ea',
    vinylSleeves: ['#648263', '#bd9568', '#b56c54'],
    floorShadeTint: '#f7ebd4',
  },
};

export const LAYOUT_LABELS = {
  classic_studio: { zh: '经典书房', en: 'Classic Studio' },
  window_desk: { zh: '临窗工位', en: 'Window Desk' },
  cozy_loft: { zh: '慵懒阁楼', en: 'Cozy Loft' },
  collector_gallery: { zh: '星章收藏馆', en: 'Collector Gallery' },
};

export const WINDOW_LABELS = {
  arched_french: { zh: '拱形法式窗', en: 'Arched French' },
  porthole_brass: { zh: '黄铜舷窗', en: 'Brass Porthole' },
  bay_lattice: { zh: '格栅飘窗', en: 'Bay Lattice' },
};

export const ACCESSORY_LABELS = {
  starry_cap: { zh: '星星睡帽', en: 'Starry Cap' },
  gold_crown: { zh: '鎏金小皇冠', en: 'Gold Crown' },
  beret_artist: { zh: '画家贝雷帽', en: 'Artist Beret' },
  sprout_leaf: { zh: '发芽小嫩叶', en: 'Sprout Leaf' },
  sleep_mask: { zh: '云朵眼罩', en: 'Sleep Mask' },
};

export const PLANT_LABELS = {
  monstera: { zh: '龟背竹', en: 'Monstera' },
  fiddle_cactus: { zh: '琴叶柱仙人掌', en: 'Fiddle Cactus' },
  olive_tree: { zh: '橄榄小树', en: 'Olive Tree' },
  bonsai_pine: { zh: '松柏盆景', en: 'Bonsai Pine' },
};

export const HERO_PROP_LABELS = {
  vinyl_turntable: { zh: '黑胶唱机', en: 'Vinyl Turntable' },
  brass_telescope: { zh: '黄铜望远镜', en: 'Brass Telescope' },
  ship_bottle: { zh: '航海瓶中船', en: 'Ship in Bottle' },
  retro_arcade: { zh: '复古迷你街机', en: 'Retro Mini Arcade' },
};
