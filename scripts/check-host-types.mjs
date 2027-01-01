#!/usr/bin/env node
/**
 * `types/host.d.ts` が、`capture-scripts.pin` の tag の `types/host.d.ts` と 1 バイトも違わないことを見る。
 * `src/vendor/read-params.ts` が、その tag の `tools/read-params.ts` と 1 バイトも違わないことと、依存の `zod` のバージョンが、
 * その tag の dev の依存と同じことも見る。
 *
 * 受け皿 `__bh` の型は capture-scripts が正で、ここに在るのは写し。写しがずれると、向こうの CI で通った TS が
 * ここで 422 になる (逆も)。submodule にしないのは、写す物が 1 ファイルだから —— raw を 1 回引けば足りる。
 *
 * network が要る。落ちたら、pin か写しのどちらかがずれている (どちらが正しいかは中身を見て決める)。
 * 一時の 5xx は get が取り直す。4 回とも 5xx・429 で落ちたなら、ずれではなく GitHub の障害。
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const pin = readFileSync(join(root, "capture-scripts.pin"), "utf8").trim();
if (!/^v\d+\.\d+\.\d+$/.test(pin)) {
  process.stderr.write(`capture-scripts.pin は tag (vX.Y.Z) であること: ${JSON.stringify(pin)}\n`);
  process.exit(1);
}

// raw.githubusercontent.com は一時の 5xx を返すことがあり、1 度で落とすと CI がたまに落ちる (CAPTURE-608)。
// 取って本文を読み終えるまでを 1 回とし、5xx・429・繋がらない・本文の途中の切れ・20 秒の時間切れ (本文を読む間も数える) は、
// 2・4・8 秒を空けて 4 回まで取る。4xx (tag が無い時の 404 など) は取り直さずに返す。4 回目の 5xx・429 も返し、呼んだ側が状態の code を出す。
async function get(url, attempts = 4, delay = 2000) {
  for (let attempt = 1; ; attempt++) {
    try {
      const res = await fetch(url, { signal: AbortSignal.timeout(20_000) });
      const text = await res.text();
      if ((res.status < 500 && res.status !== 429) || attempt >= attempts) {
        return { ok: res.ok, status: res.status, text };
      }
      process.stderr.write(`${url} → ${String(res.status)}。`);
    } catch (error) {
      if (attempt >= attempts) throw error;
      process.stderr.write(`${url} → ${String(error)}。`);
    }
    const wait = delay * 2 ** (attempt - 1);
    process.stderr.write(
      `${String(wait)}ms 待って取り直す (${String(attempt)}/${String(attempts - 1)})\n`,
    );
    await sleep(wait);
  }
}

const url = `https://raw.githubusercontent.com/uraitakahito/capture-scripts/${pin}/types/host.d.ts`;
const res = await get(url);
if (!res.ok) {
  process.stderr.write(
    `${url} → ${String(res.status)}。tag が無いか、その tag に types/host.d.ts が無い\n`,
  );
  process.exit(1);
}
const upstream = res.text;
const copy = readFileSync(join(root, "types", "host.d.ts"), "utf8");
if (upstream !== copy) {
  process.stderr.write(
    `types/host.d.ts が capture-scripts ${pin} の物と違う。` +
      "capture-scripts が正 —— 写し直すか、pin を上げること\n",
  );
  process.exit(1);
}
process.stdout.write(`✓ types/host.d.ts は capture-scripts ${pin} と同じ\n`);

// 宣言を読む係。向こうの check とここの判定が食い違うと、向こうで通った宣言がここで BH0002 になる (逆も)
const readerUrl = `https://raw.githubusercontent.com/uraitakahito/capture-scripts/${pin}/tools/read-params.ts`;
const readerRes = await get(readerUrl);
if (!readerRes.ok) {
  process.stderr.write(`${readerUrl} → ${String(readerRes.status)}\n`);
  process.exit(1);
}
if (readerRes.text !== readFileSync(join(root, "src", "vendor", "read-params.ts"), "utf8")) {
  process.stderr.write(
    `src/vendor/read-params.ts が capture-scripts ${pin} の物と違う。capture-scripts が正 —— 写し直すか、pin を上げること\n`,
  );
  process.exit(1);
}
process.stdout.write(`✓ src/vendor/read-params.ts は capture-scripts ${pin} と同じ\n`);

// Zod のバージョン。向こうの tsc とここの型検査が違う Zod を読むと、向こうの CI で通った TS がここで 422 になる (逆も)
const manifestUrl = `https://raw.githubusercontent.com/uraitakahito/capture-scripts/${pin}/package.json`;
const manifestRes = await get(manifestUrl);
if (!manifestRes.ok) {
  process.stderr.write(`${manifestUrl} → ${String(manifestRes.status)}\n`);
  process.exit(1);
}
const theirs = JSON.parse(manifestRes.text).devDependencies?.zod;
const ours = JSON.parse(readFileSync(join(root, "package.json"), "utf8")).dependencies?.zod;
if (theirs !== ours) {
  process.stderr.write(
    `zod のバージョンが capture-scripts ${pin} と違う (あちら ${String(theirs)}・こちら ${String(ours)})。揃えること\n`,
  );
  process.exit(1);
}
process.stdout.write(`✓ zod ${String(ours)} は capture-scripts ${pin} と同じ\n`);
