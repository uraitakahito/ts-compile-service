import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["test/**/*.test.ts"],
    environment: "node",
    clearMocks: true,
    // 試験の多くは本物の compile() を 1〜3 回呼ぶ。1 回ごとに lib.dom を含む TypeScript の program を初めから
    // 組んで型検査するので、長い物は 1 本に 2 秒ほどかかり、機械が混むと既定の 5 秒を越える
    // (CAPTURE-584。10 コアの機械で、1 分の load が 23 の時に 1.6 秒だった試験が、40〜48 の時に 7.4 秒)。速さを言う試験は無いので、上限は「止まった」を見分けるためだけに置く。
    testTimeout: 60_000,
  },
});
