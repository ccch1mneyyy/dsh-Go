// Never stringify the profile or turn it into JS values: Desktop may use
// custom tags and expressions that are opaque to this installer.
import { isAlias, isMap, isScalar, isSeq, parseDocument } from './desktop-profile-yaml.mjs';

const differs = 'Desktop hive entry differs. Check the Desktop profile before changing it.';

function equals(node, expected) {
  if (!node || node.tag || node.anchor) return false;
  if (Array.isArray(expected)) {
    return isSeq(node) && node.items.length === expected.length &&
      node.items.every((child, i) => equals(child, expected[i]));
  }
  if (expected && typeof expected === 'object') {
    return isMap(node) && node.items.length === Object.keys(expected).length &&
      node.items.every(({ key, value }) => isScalar(key) && !key.tag && !key.anchor &&
        Object.hasOwn(expected, key.value) && equals(value, expected[key.value]));
  }
  return isScalar(node) && node.value === expected;
}

// Read only the fields used for ownership. A referenced or merged operation
// can reserve our id, but removing its source could change another plugin.
function profileField(doc) {
  const cache = { id: new WeakMap(), insert: new WeakMap() };
  const pending = Symbol();
  function target(node) {
    if (!isAlias(node)) return node;
    const result = node.resolve(doc);
    if (!result) throw new Error('Unresolved alias in Desktop profile');
    return result;
  }
  function field(node, key) {
    const map = target(node);
    if (!isMap(map)) return undefined;
    const memo = cache[key];
    if (memo.has(map)) {
      const value = memo.get(map);
      if (value === pending) throw new Error('Cyclic merge in Desktop profile');
      return value;
    }
    memo.set(map, pending);
    const direct = map.items.find(p => target(p.key)?.value === key);
    let value;
    if (direct) value = target(direct.value);
    else {
      // Desktop readers may implement YAML 1.1 merge keys. Explicit fields
      // take precedence; an earlier merge source wins over a later one.
      for (const pair of map.items) {
        const k = target(pair.key);
        if (k?.tag !== 'tag:yaml.org,2002:merge' && (k?.tag || k?.type !== 'PLAIN' || k?.source !== '<<')) continue;
        const merge = target(pair.value);
        for (const source of isSeq(merge) ? merge.items : [merge]) {
          if (!isMap(target(source))) throw new Error('Invalid merge in Desktop profile');
          value = field(source, key);
          if (value !== undefined) break;
        }
        if (value !== undefined) break;
      }
    }
    memo.set(map, value);
    return value;
  }
  return field;
}

function inspect(text, entry) {
  const doc = parseDocument(text, { keepSourceTokens: true, resolveKnownTags: false });
  const list = doc.contents;
  if (doc.errors.length || !isSeq(list)) throw new Error('Expected a Desktop profile patch list');
  const field = profileField(doc);
  const sameId = node => field(node, 'id')?.value === entry.id;
  let index = -1;
  for (const [i, item] of list.items.entries()) {
    const insert = field(item, 'insert');
    if (!sameId(item) && !(isSeq(insert) && insert.items.some(sameId))) continue;
    if (index !== -1 || !equals(item, { insert: [entry] })) throw new Error(differs);
    index = i;
  }
  return { list, index };
}

// Keep comments written inside the removed operation as standalone comments.
// Strings containing '#' are scalars, not comment tokens.
function notes(item, start, end, nl) {
  const out = [];
  function walk(token) {
    if (!token || typeof token !== 'object') return;
    if (token.type === 'comment' && token.offset >= start && token.offset < end) out.push(token);
    else for (const child of Object.values(token)) walk(child);
  }
  walk(item);
  return out.sort((a, b) => a.offset - b.offset).map(t => t.source + nl).join('');
}

// Compare syntax nodes rather than invoking toJS(), expanding aliases or
// resolving custom expressions. The surrounding text and document directives
// are unchanged; scalar source, style and tag describe the original value.
function sameNode(a, b) {
  if (a == null || b == null) return a === b;
  if (a.tag !== b.tag || a.anchor !== b.anchor) return false;
  if (isScalar(a)) return isScalar(b) && a.type === b.type && a.source === b.source &&
    (a.source !== undefined || Object.is(a.value, b.value));
  if (isAlias(a)) return isAlias(b) && a.source === b.source;
  if (isMap(a)) return isMap(b) && a.flow === b.flow && a.items.length === b.items.length &&
    a.items.every((pair, i) => sameNode(pair.key, b.items[i].key) && sameNode(pair.value, b.items[i].value));
  return isSeq(a) && isSeq(b) && a.flow === b.flow && a.items.length === b.items.length &&
    a.items.every((child, i) => sameNode(child, b.items[i]));
}

// A syntax-valid result alone is not enough: a dangling explicit-key token
// can turn a neighboring mapping into the key of a different operation.
function checkedEdit(text, list, index, entry, action) {
  const after = inspect(text, entry);
  const beforeItems = list.items.filter((_, i) => i !== index);
  const afterItems = after.list.items.filter((_, i) => i !== after.index);
  if ((after.index !== -1) !== (action === 'on') ||
      list.tag !== after.list.tag || list.anchor !== after.list.anchor ||
      beforeItems.length !== afterItems.length ||
      !beforeItems.every((node, i) => sameNode(node, afterItems[i]))) throw new Error(differs);
  return text;
}

function removeRanges(text, edits) {
  let result = '', cursor = 0;
  for (const [start, end, keep] of edits.sort((a, b) => a[0] - b[0])) {
    if (start < cursor || end < start || end > text.length) throw new Error(differs);
    result += text.slice(cursor, start) + keep;
    cursor = end;
  }
  return result + text.slice(cursor);
}

function without(text, list, i, nl) {
  const item = list.srcToken.items[i], [start, valueEnd, end] = list.items[i].range;
  if (list.flow) {
    // Commas belong to the following CST item (including a trailing comma).
    // An explicit pair's '?' also belongs to the item's start tokens, not
    // its AST range. Delete both separately from the value so intervening
    // whitespace and comments stay exactly where the user wrote them.
    const comma = [list.srcToken.items[i + 1], item]
      .map(row => row?.start.find(t => t.type === 'comma')).find(Boolean);
    const indicator = item.start.find(t => t.type === 'explicit-key-ind');
    const comments = notes(item, start, valueEnd, nl);
    const edits = [[start, valueEnd, comments ? ' ' + comments : '']];
    for (const token of [comma, indicator]) {
      if (token) edits.push([token.offset, token.offset + token.source.length, '']);
    }
    return removeRanges(text, edits);
  }
  const dash = item.start.find(t => t.type === 'seq-item-ind');
  const left = dash.offset - dash.indent;
  const keep = notes(item, left, end, nl);
  const empty = list.items.length === 1
    ? ' '.repeat(dash.indent) + '[]' + (text.slice(left, end).endsWith('\n') ? nl : '') : '';
  return text.slice(0, left) + keep + empty + text.slice(end);
}

export function desktopPatch(text, entry, action) {
  // A BOM is an encoding marker, not indentation (not even before '-').
  const bom = text.startsWith('\uFEFF') ? '\uFEFF' : '';
  const body = text.slice(bom.length);
  const { list, index } = inspect(body, entry);
  const installed = index !== -1;
  if (action === 'status') return installed;
  const nl = text.includes('\r\n') ? '\r\n' : '\n';
  if (action === 'off') return installed
    ? bom + checkedEdit(without(body, list, index, nl), list, index, entry, action) : text;
  if (action !== 'on') throw new Error('expected desktop-hive on, off or status');
  if (installed) return text;
  const row = JSON.stringify({ insert: [entry] });
  const at = list.srcToken.offset + (list.flow ? 1 : 0);
  const addition = list.flow ? row + (list.items.length ? ',' : '')
    : '- ' + row + nl + ' '.repeat(list.srcToken.indent);
  const next = body.slice(0, at) + addition + body.slice(at);
  return bom + checkedEdit(next, list, index, entry, action);
}
