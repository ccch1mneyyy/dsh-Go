import { createReadStream } from 'node:fs';
import { pipeline } from 'node:stream';
import * as zlib from 'node:zlib';

const strict = { rejectGarbageAfterEnd: true };
let nativeMultiframe;
async function supportsMultiframe() {
  // Probe this build once, including downstream runtimes with backports.
  try {
    const frame = zlib.zstdCompressSync('x');
    const stream = zlib.createZstdDecompress(strict);
    stream.end(Buffer.concat([frame, frame]));
    let count = 0;
    for await (const chunk of stream) count += chunk.length;
    return count === 2;
  } catch { return false; }
}

export async function* readZstdFile(file) {
  const native = await (nativeMultiframe ??= supportsMultiframe());
  const decoder = zlib.createZstdDecompress(strict);
  // The async iterator propagates pipeline errors and closes the file on early return.
  yield* pipeline(createReadStream(file), ...(native ? [] : [frameAlignedZstd]), decoder, () => {});
}

// Older Node zstd streams drop bytes following a completed frame in the same
// write. Split at real frame boundaries; libzstd still handles decoding/checksums.
export async function* frameAlignedZstd(source) {
  const input = source[Symbol.asyncIterator]();
  let chunk = Buffer.alloc(0), pos = 0, start = 0;
  async function nextChunk() {
    do {
      const next = await input.next();
      if (next.done) return false;
      chunk = next.value;
    } while (!chunk.length);
    pos = start = 0;
    return true;
  }

  // Forward original slices at I/O boundaries; only decode the small LE fields
  // needed to walk the frame. Never buffer a whole frame (or skippable payload).
  async function* take(size, read = false) {
    let value = 0, seen = 0;
    while (seen < size) {
      if (pos === chunk.length) {
        if (pos > start) yield chunk.subarray(start, pos);
        if (!await nextChunk()) throw new Error('Incomplete Zstandard frame');
      }
      const n = Math.min(size - seen, chunk.length - pos);
      if (read) value += chunk.readUIntLE(pos, n) * 256 ** seen;
      pos += n;
      seen += n;
    }
    return value;
  }
  const field = size => take(size, true);

  try {
    while (pos < chunk.length || await nextChunk()) {
      const id = yield* field(4);
      // RFC 8878 §3.1.2: skippable payloads are opaque, including any magic bytes.
      if (id >= 0x184d2a50 && id <= 0x184d2a5f) {
        const size = yield* field(4);
        yield* take(size);
      } else {
        if (id !== 0xfd2fb528) throw new Error('Invalid Zstandard frame');
        // §3.1.1: optional window descriptor, dictionary ID and content size.
        const flags = yield* field(1);
        const single = (flags >> 5) & 1;
        const dictId = [0, 1, 2, 4][flags & 3];
        const contentSize = [single, 2, 4, 8][flags >> 6];
        yield* take(1 - single + dictId + contentSize);
        let block;
        do {
          block = yield* field(3);
          const type = (block >> 1) & 3;
          if (type === 3) throw new Error('Reserved Zstandard block type');
          yield* take(type === 1 ? 1 : block >>> 3); // RLE stores one byte.
        } while (!(block & 1));
        if (flags & 4) yield* take(4);
      }
      if (pos > start) yield chunk.subarray(start, pos);
      start = pos;
    }
  } finally {
    await input.return?.();
  }
}
