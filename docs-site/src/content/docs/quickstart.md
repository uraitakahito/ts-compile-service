---
title: Quickstart
description: Run the image, check that it is alive, and compile one capture script from the command line
---

## Run the image

The image is published to GitHub Container Registry for `linux/arm64` and needs no
configuration:

```sh
container run -d --name ts-compile -p 127.0.0.1:8080:8080 \
  ghcr.io/uraitakahito/ts-compile-service:v0.6.1

curl -s http://127.0.0.1:8080/healthz
# {"ok":true,"typescript":"6.0.3","hostTypes":"v0.13.0"}
```

`typescript` is the compiler version baked into the image. `hostTypes` is the tag of
capture-scripts whose `types/host.d.ts` the image carries. Every answer to `/compile` is made
with these two.

On Docker, replace `container` with `docker`; the arguments are the same.

## Compile one capture script

`POST /compile` takes the capture scripts as capture-ledger stores them: id, version, phase, the
TypeScript source, and the sha256 of that source. The hash is not decoration. A capture script whose hash
does not match its source is refused (see [API](/api/)).

```sh
src='globalThis.__bh.report({ remaining: __bh.remainingMs });'
sha=$(printf '%s' "$src" | shasum -a 256 | cut -d' ' -f1)

curl -s -H 'content-type: application/json' http://127.0.0.1:8080/compile -d "$(cat <<EOF
{"variableNames":[],"scripts":[{"id":"hello","version":1,"phase":"behavior",
  "source":$(printf '%s' "$src" | jq -Rs .),"sha256":"$sha","options":{}}]}
EOF
)"
```

The answer is the same list with `source` and `sha256` replaced by the JavaScript and _its_
hash, plus which compiler produced it:

```json
{
  "typescript": "6.0.3",
  "hostTypes": "v0.13.0",
  "cached": false,
  "scripts": [
    {
      "id": "hello",
      "version": 1,
      "phase": "behavior",
      "source": "\"use strict\";\nglobalThis.__bh.report({ remaining: __bh.remainingMs });\n",
      "sha256": "…",
      "options": {}
    }
  ],
  "declarations": [{ "id": "hello", "params": [], "unreadable": false }]
}
```

Send the same list again and `cached` is `true`. The service remembers the JavaScript of recent
inputs by their sequence of hashes, so the second and later levels of a crawl cost nothing. The
names, `phase` and `options` in the answer are always the ones you sent.

## When it does not type-check

```sh
src='const n: number = "x"; globalThis.__bh.report({ n });'
```

Sent the same way, this gets a **422** with the diagnostics and no JavaScript at all, not even for
other capture scripts in the same request that were fine:

```json
{
  "message": "1 件の誤り",
  "typescript": "6.0.3",
  "diagnostics": [
    {
      "file": "x.ts",
      "line": 1,
      "col": 7,
      "code": "TS2322",
      "message": "Type 'string' is not assignable to type 'number'."
    }
  ]
}
```

The flow in capture-scheduler turns this into a failed crawl level with the diagnostics as the
reason. That is the point of the service: a broken capture script never reaches the page.

## Configuration

Three environment variables, read once at startup:

| Variable               | Default   | Notes                                                                         |
| ---------------------- | --------- | ----------------------------------------------------------------------------- |
| `PORT`                 | `8080`    | Port to listen on                                                             |
| `HOST`                 | `0.0.0.0` | Binds all interfaces; the service is meant to be called from other containers |
| `TS_COMPILE_CACHE_MAX` | `256`     | How many recent catalogues to remember (LRU, keyed by the sequence of hashes) |

## In a compose stack

capture-scheduler runs the service as `ts-compile` next to Windmill. No port is published: the
only caller is the Windmill worker, which reaches it by name.

```yaml
# docker-compose.yml (capture-scheduler)
services:
  ts-compile:
    image: ghcr.io/uraitakahito/ts-compile-service:v0.6.1
    environment:
      - PORT=8080
      - HOST=0.0.0.0
    mem_limit: 512mb
```

The flow finds it through the Windmill workspace variable `u/admin/ts_compile_url`, which the
scheduler's `dev:up` sets from `TS_COMPILE_URL` (default
`http://ts-compile.capture-scheduler:8080`). The scheduler's `doctor` has a probe,
`worker→ts-compile`, that goes red when the worker cannot reach the service.

## From a checkout

```sh
pnpm install
pnpm run build
pnpm start          # node dist/src/main.js
```

Run `pnpm start` from the repository root. The service reads the host-type copy
(`types/host.d.ts`) and the pin (`capture-scripts.pin`) relative to the current directory, in a
checkout as in the container.
