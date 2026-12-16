// What a member of a room is called. A member is one session, and an agent may have
// several in one room, so the agent's name does not tell them apart: each gets a name of
// its own when it sits down, which the person and the others know it by from then on.
// They are plants bees make honey of.
const NAMES = {
  zh: ['洋槐', '椴树', '桂花', '荔枝', '龙眼', '枇杷', '柑橘', '薄荷', '丁香', '苜蓿', '红枣', '石楠', '茴香', '紫云', '山茶', '杏子', '雪梨', '茉莉', '柚子', '忍冬', '荞麦', '芝麻', '乌桕', '百里'],
  en: ['Clover', 'Linden', 'Acacia', 'Heather', 'Sage', 'Thyme', 'Aster', 'Borage', 'Sorrel', 'Yarrow', 'Willow', 'Maple', 'Hazel', 'Laurel', 'Basil', 'Fennel', 'Sumac', 'Poppy', 'Daisy', 'Myrtle', 'Tupelo', 'Manuka', 'Tansy', 'Lotus'],
};

/**
 * A name for one more member of the room called `title`, in the language that is written
 * in: one nobody `here` has, and nobody `around` (the host's other rooms) while there are
 * such. Undefined once the room has had them all: that one goes by its agent's name.
 */
export function seatName(title, here, around = new Set()) {
  const free = NAMES[/[\u3400-\u9fff]/.test(title ?? '') ? 'zh' : 'en'].filter(name => !here.has(name));
  const rare = free.filter(name => !around.has(name)), from = rare.length > 0 ? rare : free;
  return from[Math.floor(Math.random() * from.length)];
}
