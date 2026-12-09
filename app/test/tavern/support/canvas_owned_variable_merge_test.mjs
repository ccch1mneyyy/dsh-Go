import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { isDeepStrictEqual } from 'node:util';
import vm from 'node:vm';

const pagePath = process.env.DSH_CANVAS_PAGE;
assert.ok(pagePath, 'DSH_CANVAS_PAGE must name the production page');
const html = readFileSync(pagePath, 'utf8');
const scriptTag = '<script nonce="n0nce">';
const start = html.lastIndexOf(scriptTag), end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + scriptTag.length);
const parentScript = html.slice(start + scriptTag.length, end);
const INPUT = {
  "schema": "s238-tail-observation-v1",
  "context": {
    "id": "s238-context",
    "engineEpoch": "s238-epoch",
    "instanceId": "s238-instance",
    "chatId": "s238-chat",
    "characterId": "s238-card",
    "nodeId": null,
    "script": null
  },
  "engineEpoch": "s238-epoch",
  "lastSeq": 0,
  "pathRevision": "s238-path",
  "presetId": null,
  "personaId": null,
  "memberCharacterIds": [
    "s238-card"
  ],
  "resourceRefs": {},
  "domains": {
    "global": {
      "choice": "G",
      "merge": {
        "g": 1,
        "shared": "G"
      },
      "replace": [
        "G"
      ]
    },
    "character": {
      "choice": "C",
      "merge": {
        "c": 2,
        "shared": "C"
      },
      "replace": [
        "C"
      ]
    },
    "chat": {
      "choice": "H",
      "merge": {
        "h": 3,
        "shared": "H"
      },
      "replace": [
        "H"
      ]
    },
    "message": {
      "choice": "M",
      "merge": {
        "m": 4,
        "shared": "M"
      },
      "replace": [
        "M"
      ]
    }
  },
  "payload": {
    "markerKey": "s238CopyMarker",
    "markerValue": "s238-owned-message-branch-959",
    "itemCount": 256,
    "itemText": "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
  },
  "messages": [
    {
      "messageId": 0,
      "ref": {
        "chatId": "s238-chat",
        "nodeId": "s238-earlier"
      },
      "name": "C",
      "role": "assistant",
      "nativeRole": "assistant",
      "message": "earlier",
      "hidden": false,
      "speakerCharacterId": "s238-card",
      "hasData": true,
      "dataIssue": null,
      "extra": {},
      "swipeId": 0,
      "data": {
        "choice": "earlier",
        "onlyEarlier": true
      }
    },
    {
      "messageId": 1,
      "ref": {
        "chatId": "s238-chat",
        "nodeId": "s238-tail"
      },
      "name": "C",
      "role": "assistant",
      "nativeRole": "assistant",
      "message": "tail",
      "hidden": false,
      "speakerCharacterId": "s238-card",
      "hasData": true,
      "dataIssue": null,
      "extra": {},
      "swipeId": 0,
      "dataFrom": "message"
    }
  ],
  "variables": [
    {
      "domain": "global",
      "version": "s238-g-v0",
      "target": {
        "scope": "global",
        "characterId": null,
        "chatId": null,
        "messageId": null,
        "messageRef": null,
        "scriptOwner": null
      }
    },
    {
      "domain": "character",
      "version": "s238-c-v0",
      "target": {
        "scope": "character",
        "characterId": "s238-card",
        "chatId": null,
        "messageId": null,
        "messageRef": null,
        "scriptOwner": null
      }
    },
    {
      "domain": "chat",
      "version": "s238-h-v0",
      "target": {
        "scope": "chat",
        "characterId": null,
        "chatId": "s238-chat",
        "messageId": null,
        "messageRef": null,
        "scriptOwner": null
      }
    },
    {
      "domain": "message",
      "version": "s238-m-v0",
      "target": {
        "scope": "message",
        "characterId": null,
        "chatId": "s238-chat",
        "messageId": 1,
        "messageRef": {
          "chatId": "s238-chat",
          "nodeId": "s238-tail"
        },
        "scriptOwner": null
      }
    }
  ],
  "expected": {
    "choice": "M",
    "merge": {
      "g": 1,
      "c": 2,
      "h": 3,
      "m": 4,
      "shared": "M"
    },
    "replace": [
      "M"
    ]
  }
};
const hostStringify = JSON.stringify, hostParse = JSON.parse;
const copy = value => hostParse(Reflect.apply(hostStringify, JSON, [value]));
const markerText = '"s238CopyMarker":"s238-owned-message-branch-959"';
const own = (value, key) => value !== null && typeof value === 'object' &&
  Object.prototype.hasOwnProperty.call(value, key);

function assembled(kind) {
  const payload = {
    s238CopyMarker: INPUT.payload.markerValue,
    items: Array.from({ length: INPUT.payload.itemCount },
      (_, index) => ({ index, text: INPUT.payload.itemText })),
  };
  const domains = copy(INPUT.domains), expected = copy(INPUT.expected);
  if (kind === 'top') {
    domains.message.payload = copy(payload);
    expected.payload = copy(payload);
  } else {
    for (const [domain, key, number, label] of [
      ['global', 'g', 1, 'G'], ['character', 'c', 2, 'C'],
      ['chat', 'h', 3, 'H'], ['message', 'm', 4, 'M'],
    ]) domains[domain].merge.branch = { [key]: number, list: [label] };
    domains.message.merge.branch.payload = copy(payload);
    expected.merge.branch = { g: 1, c: 2, h: 3, m: 4, list: ['M'], payload: copy(payload) };
  }
  const messages = INPUT.messages.map(spec => {
    const value = spec.dataFrom === 'message' ? domains.message : spec.data;
    return {
      messageId: spec.messageId, ref: copy(spec.ref), name: spec.name,
      role: spec.role, nativeRole: spec.nativeRole, message: spec.message,
      hidden: spec.hidden, speakerCharacterId: spec.speakerCharacterId,
      hasData: spec.hasData, data: copy(value), rawData: copy(value),
      dataIssue: spec.dataIssue, extra: copy(spec.extra), swipeId: spec.swipeId,
      swipes: [{
        ref: copy(spec.ref), swipeId: spec.swipeId, text: spec.message,
        hasData: spec.hasData, data: copy(value), rawData: copy(value),
        dataIssue: spec.dataIssue, info: {},
      }],
    };
  });
  return {
    kind, expected,
    messageBytes: Buffer.byteLength(hostStringify(domains.message), 'utf8'),
    snapshot: {
      context: copy(INPUT.context), engineEpoch: INPUT.engineEpoch,
      lastSeq: INPUT.lastSeq, pathRevision: INPUT.pathRevision, messages,
      variables: INPUT.variables.map(spec => ({
        target: copy(spec.target), version: spec.version, value: copy(domains[spec.domain]),
      })),
      presetId: INPUT.presetId, personaId: INPUT.personaId,
      memberCharacterIds: copy(INPUT.memberCharacterIds), resourceRefs: copy(INPUT.resourceRefs),
    },
  };
}

async function canvas(kind) {
  // All input assembly precedes the counter. No Dart wire serializer is simulated as executed.
  const fixture = assembled(kind), posts = [], calls = [];
  const chat = { children: [], addEventListener() {} };
  const window = {
    setTimeout, clearTimeout, addEventListener() {},
    document: { getElementById: () => chat },
    customElements: { get: () => true },
    IntersectionObserver: class {},
    DshTavern: { postMessage: value => {
      const message = hostParse(value);
      posts.push(message);
      if (message.type === 'call') calls.push(message);
    } },
  };
  window.window = window;
  vm.createContext(window);
  vm.runInContext(parentScript, window, { filename: 'owned-variable-merge-parent.js' });
  const ready = window.dsh.scripts.ready();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].method, 'snapshot');
  assert.ok(calls[0].id !== null && calls[0].id !== undefined);
  const snapshotId = calls[0].id;
  window.dsh.answer(copy({ id: snapshotId, ok: true, result: fixture.snapshot }));
  assert.equal(await ready, true);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].id, snapshotId);
  assert.equal(typeof window.getAllVariables, 'function');
  return { ...fixture, window, posts, calls, snapshotId, publicGetterCalls: 0 };
}

function domainPayload(value, kind) {
  if (kind === 'top') return own(value, 'payload') ? value.payload : undefined;
  return own(value, 'merge') && own(value.merge, 'branch') &&
    own(value.merge.branch, 'payload') ? value.merge.branch.payload : undefined;
}

function readMerged(fixture) {
  const realmJSON = vm.runInContext('JSON', fixture.window);
  const descriptor = Object.getOwnPropertyDescriptor(realmJSON, 'stringify');
  const original = descriptor.value;
  assert.notEqual(realmJSON, JSON);
  assert.notEqual(original, hostStringify);
  const measurement = {
    successfulMarkerStringifies: 0, returnedJsonUtf8Bytes: 0,
    categories: { payload: 0, 'message-domain': 0, unknown: 0 }, records: [],
  };
  let armed = false, value;
  function countedStringify(...args) {
    const serialized = Reflect.apply(original, this, args);
    if (armed && typeof serialized === 'string' && serialized.includes(markerText)) {
      const root = args[0], nested = domainPayload(root, fixture.kind);
      const category = own(root, 's238CopyMarker') &&
        root.s238CopyMarker === INPUT.payload.markerValue ? 'payload' :
        own(nested, 's238CopyMarker') &&
        nested.s238CopyMarker === INPUT.payload.markerValue ? 'message-domain' : 'unknown';
      const bytes = Buffer.byteLength(serialized, 'utf8');
      measurement.successfulMarkerStringifies += 1;
      measurement.returnedJsonUtf8Bytes += bytes;
      measurement.categories[category] += 1;
      measurement.records.push({ category, returnedJsonUtf8Bytes: bytes });
    }
    return serialized;
  }
  Object.defineProperty(realmJSON, 'stringify', { ...descriptor, value: countedStringify });
  try {
    armed = true;
    fixture.publicGetterCalls += 1;
    value = fixture.window.getAllVariables();
  } finally {
    armed = false;
    Object.defineProperty(realmJSON, 'stringify', descriptor);
    assert.deepEqual(Object.getOwnPropertyDescriptor(realmJSON, 'stringify'), descriptor);
    assert.equal(realmJSON.stringify, original);
    assert.equal(JSON.stringify, hostStringify);
    assert.equal(JSON.parse, hostParse);
  }
  assert.equal(fixture.calls.length, 1, 'no RPC beyond the answered snapshot');
  assert.equal(fixture.calls[0].id, fixture.snapshotId);
  // The comparison copy happens after full restoration and outside the measured window.
  return { value, normalized: copy(value), measurement, restored: true, additionalRpc: 0 };
}

function measuredCost(read) {
  return {
    calls: read.measurement.successfulMarkerStringifies,
    bytes: read.measurement.returnedJsonUtf8Bytes,
    categories: read.measurement.categories,
  };
}
function expectedCost(fixture) {
  return {
    calls: 1, bytes: fixture.messageBytes,
    categories: { payload: 0, 'message-domain': 1, unknown: 0 },
  };
}
function diagnostic(fixture, reads) {
  return {
    kind: fixture.kind, snapshotId: fixture.snapshotId, publicGetterCalls: fixture.publicGetterCalls,
    callRequests: fixture.calls, notificationCount: fixture.posts.length - fixture.calls.length,
    expectedSingleMessageDomainBytes: fixture.messageBytes,
    reads: reads.map(read => ({
      fullEquality: isDeepStrictEqual(read.normalized, fixture.expected),
      restored: read.restored, additionalRpc: read.additionalRpc, measurement: read.measurement,
    })),
  };
}

test('merged variables retain one isolated encoding of the top message payload', async t => {
  const fixture = await canvas('top');
  const read = readMerged(fixture);
  t.diagnostic(JSON.stringify(diagnostic(fixture, [read])));
  assert.equal(fixture.publicGetterCalls, 1);
  assert.deepEqual(read.normalized, fixture.expected);
  assert.equal(Object.prototype.hasOwnProperty.call(read.normalized, 'onlyEarlier'), false);
  // All behavior, restoration, RPC and diagnostic work precedes the cost assertion.
  assert.deepEqual([measuredCost(read)], [expectedCost(fixture)]);
});

test('recursive owned merges keep returned nested objects and arrays isolated', async t => {
  const fixture = await canvas('nested');
  const first = readMerged(fixture);
  first.value.merge.g = -99;
  first.value.merge.branch.payload.items[0].text = 'changed by caller';
  first.value.merge.branch.payload.items.push({ index: 256, text: 'added by caller' });
  first.value.merge.branch.list.push('caller');
  first.value.replace.push('caller');
  const mutated = copy(first.value);
  const second = readMerged(fixture);
  t.diagnostic(JSON.stringify({
    ...diagnostic(fixture, [first, second]),
    mutated: {
      g: mutated.merge.g, firstText: mutated.merge.branch.payload.items[0].text,
      items: mutated.merge.branch.payload.items.length, list: mutated.merge.branch.list,
      replace: mutated.replace,
    },
  }));
  assert.equal(fixture.publicGetterCalls, 2);
  assert.deepEqual(first.normalized, fixture.expected);
  assert.deepEqual(second.normalized, fixture.expected);
  assert.deepEqual({
    g: mutated.merge.g, firstText: mutated.merge.branch.payload.items[0].text,
    items: mutated.merge.branch.payload.items.length, list: mutated.merge.branch.list,
    replace: mutated.replace,
  }, { g: -99, firstText: 'changed by caller', items: 257, list: ['M', 'caller'], replace: ['M', 'caller'] });
  assert.notEqual(first.value, second.value);
  assert.notEqual(first.value.merge.branch.payload, second.value.merge.branch.payload);
  assert.notEqual(first.value.merge.branch.list, second.value.merge.branch.list);
  // Both calls and all output/isolation checks finish before either budget can fail.
  assert.deepEqual([measuredCost(first), measuredCost(second)], [expectedCost(fixture), expectedCost(fixture)]);
});
