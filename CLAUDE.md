# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Another Redis Desktop Manager (ARDM) — a cross-platform (Windows/macOS/Linux) Redis GUI client. Vue 2 + Element UI renderer running inside Electron with full Node.js integration; Redis is accessed via ioredis directly from the renderer process (there is no backend server).

## Commands

```bash
npm install            # Windows: npm install --platform=win32
                       # Electron download blocked (China): ELECTRON_MIRROR="https://npmmirror.com/mirrors/electron/" npm install
                       # npm >= 12: if node_modules/electron/dist is missing after install, run: node node_modules/electron/install.js
npm start              # webpack-dev-server with HMR at localhost:9988 (renderer only, no window)
npm run electron       # in a SECOND terminal once start reaches 100%: launches the Electron shell loading localhost:9988
npm run lint           # eslint (airbnb-base + vue/essential) over src/**/*.{js,vue}, with --fix
npm run build          # production webpack build into dist/
npm run pack:prepare   # build + copy pack/electron/* into dist/ (required before packaging)
npm run pack:win       # electron-builder --project=dist (also pack:win32 / pack:mac / pack:linux)
pack/bin/pack.sh       # wrapper: node check + npm ci if needed + prepare + pack:<target> (win|win32|mac|linux, default host platform, non-native targets rejected)
pack/bin/pack.ps1      # PowerShell equivalent (-Target win,win32 -Install)
npm run build:theme    # rebuild Element UI light+dark CSS from theme/*.scss into static/theme/
```

- There is no test suite or test runner. Verify changes by running the app (`npm start` + `npm run electron`) against a local Redis.
- Dev port 9988 is hardcoded in `pack/electron/electron-main.js`. If portfinder falls back to another port because 9988 is occupied, the Electron window will not load — keep 9988 free.
- CI (`.github/workflows/build_*.yml`, triggered on release publish) uses Node 24: `npm ci && npm run pack:prepare && npm run pack:<os>:publish`. The webpack 4 toolchain needs `NODE_OPTIONS=--openssl-legacy-provider` on Node >= 17 (md4 hash); the `dev`/`build` scripts set it themselves via cross-env, so plain `npm start` / `npm run build` work.
- `font-list` 2.x is pure JS (no native build). npm >= 12 blocks install scripts by default, so ssh2's optional natives (`cpu-features`, `sshcrypto`) are not compiled; `build/webpack.base.conf.js` ignores `cpufeatures.node` via IgnorePlugin and ssh2 falls back to pure JS at runtime (the natives never loaded in Electron anyway — Node ABI mismatch).

## Architecture

### Two processes, two package.json files

- **Root `package.json`** — dev toolchain only (webpack 4, Vue 2, Electron as a devDependency). Its `version` field is NOT the release version.
- **`pack/electron/package.json`** — the manifest that actually ships: the app `version` (release number), `main: electron-main.js`, the electron-builder config, and runtime deps (`electron-updater`, `font-list`). `pack:prepare` copies `pack/electron/*` into `dist/`, and electron-builder packages `dist/` as the app root. Its `build.electronVersion` must match the Electron devDependency in the root package.json.

### Main process — `pack/electron/`

Plain CommonJS, not webpack-bundled. `electron-main.js` creates the window with `nodeIntegration: true`, `contextIsolation: false`, `sandbox: false` (required since Electron 20 for nodeIntegration) — the renderer freely `require`s Node/Electron modules; there is no preload script. Also handles: single-instance lock (skipped on macOS), window state persistence (`win-state.js`), auto-update via electron-updater (`update.js`, production only), system font listing (`font-manager.js`), IPC handlers (`getMainArgs`, `changeTheme`, `getTempPath`, window controls, `showOpenDialog`, security-scoped bookmark start/stop) and the `os-theme-updated` push event.

### Renderer — `src/`

Webpack target `electron-renderer`, alias `@` → `src/`. Vue 2 root in `main.js`; no Vuex, and `src/router/index.js` exists but is not mounted. Global prototypes: `$bus`, `$util`, `$storage`, `$shortcut`.

Component flow:

- `App.vue` = `Aside.vue` (connection sidebar, draggable width) + `Tabs.vue` (main area) + `UpdateCheck`.
- `Connections.vue` renders one `ConnectionWrapper.vue` per saved connection. It creates the ioredis client via `redisClient.js`, keeps a ping timer, and hosts `ConnectionMenu` / `OperateItem` (DB select, search) / `KeyList`.
- `KeyList.vue` loads keys incrementally with `scanBufferStream` (one stream per cluster node), never a blocking `KEYS` call. Tree view groups keys by separator via `util.keysToTree` and renders with `@qii404/vue-easy-tree` (virtual scrolling for massive key counts).
- `Tabs.vue` opens tabs in response to bus events (`clickedKey`, `openStatus`, `openCli`, `openDelBatch`, `memoryAnalysis`, `slowLog`). Tab kinds: status / cli / delbatch / memory / slowlog / key. A new key tab replaces the currently selected key tab unless `newTab` is set.
- `KeyDetail.vue` maps the Redis `TYPE` to a `components/contents/KeyContent*.vue` component (string, hash, set, zset, list, stream, ReJSON-RL / json / tair-json, array, vectorset, TSDB-TYPE).
- `FormatViewer.vue` is the value-format dropdown used by content components. It auto-detects the format once per content via `$util.is*` sniffers (Json, PHPSerialize, JavaSerialize, Pickle, Msgpack, Brotli, Gzip, Deflate, DeflateRaw, Protobuf) and renders the matching `components/viewers/Viewer*.vue`. Values > 20MB get `ViewerOverSize`. Custom formatters (`ViewerCustom`) execute user-configured external commands via `child_process` with `{KEY}` / `{VALUE}` / `{HEX}` / `{HEX_FILE}` placeholder substitution (README "Custom Viewer").
- Monaco editor is bundled with only the JSON language (`MonacoWebpackPlugin` in `build/webpack.{dev,prod}.conf.js`).

Cross-component communication uses the event bus (`src/bus.js`, a bare Vue instance), not Vuex. Key events: `closeConnection`, `openConnection`, `refreshConnections`, `commandLog`, `reloadSettings`, `refreshViewers`, `update-check`.

### Redis layer — `src/redisClient.js`

Connection factory for standalone / cluster / sentinel, plus SSH variants built on `tunnel-ssh`: SSH+cluster opens a tunnel per master node and builds an ioredis `natMap`; SSH+sentinel resolves the master address, then tunnels to it. TLS and ACL (username) are supported. It monkey-patches `Redis.prototype.sendCommand` to (a) enforce readonly mode by rejecting commands in `writeCMD` (`src/commands.js`) and (b) emit `commandLog` bus events with timing for the Command Log panel. `hgetall` replies are transformed into `[field, value]` pairs; `stringNumbers: true` keeps big integers safe. `src/commands.js` also holds command syntax metadata for CLI autocomplete.

### Binary safety

Keys and values are `Buffer`s end-to-end (ioredis `*Buffer*` APIs). Use `$util.bufToString` / `bufToHex` / `xToBuffer` / `bufVisible` (`src/util.js`) for display and conversion; never assume UTF-8 strings. Non-visible buffers round-trip through a `\xNN` hex representation.

### Persistence — `src/storage.js`

Everything lives in `localStorage`: connections (object keyed by unique id, `order` field for drag-sort), connection groups, `settings`, `customFormatters`, `protobufStore` (profiles + per-key bindings), and per-connection keys suffixed with the connection name (`cliTips_<name>`, `lastSelectedDb_<name>`, `customDbName_<name>`, `searchTips_<name>`). Deleting a connection cleans up its suffixed keys.

### Theming

Element UI is re-themed from source: `theme/build-{light,dark}.scss` import `element-theme-chalk` src plus `overrides.scss` (and `dark-variables.scss` for dark), compiled by `npm run build:theme` into `static/theme/{light,dark}/index.css`. At runtime the inline script in `index.html` swaps the `#theme-link` stylesheet and toggles the `dark-mode` class on `<body>`; component styles target `.dark-mode ...` selectors. OS theme changes arrive via the `os-theme-updated` IPC event. After editing `theme/*.scss` you must re-run `build:theme` — webpack does not compile these files.

### i18n

vue-i18n with 13 languages in `src/i18n/langs/*.js`, merged with Element UI locales in `src/i18n/i18n.js`. App strings live under the `message.*` namespace (`$t('message.xxx')`). No fallback locale is configured, so a key missing from a language file renders as the raw key path — add new keys to all language files.

### Startup extras — `src/addon.js`

Applies font/zoom settings, opens external http links in the system browser, and parses CLI launch args (`--host`, `--ssh-*`, `--cluster`, `--sentinel-*`, `--ssl*`, `--save`, `--readonly`; full list in README) fetched from the main process via `getMainArgs`, creating a one-time connection unless `--save` is passed.

## Electron 44 upgrade notes

The app runs on Electron 44 (`electron_up_to_44` branch): root devDependency `electron ^44.12.1`, `build.electronVersion` in `pack/electron/package.json` must stay in sync with it. The `remote` module (removed in Electron 14) is gone — renderer file pickers use `ipcRenderer.invoke('showOpenDialog', options[, withWindow])` and macOS MAS security-scoped bookmarks use `sendSync('startAccessingSecurityScopedResource' / 'stopAccessingSecurityScopedResource')` with a token standing in for remote's closer function (sendSync preserves remote's synchronous semantics). `ipcRenderer` / `webFrame` / `shell` / `clipboard` are still imported directly in the renderer, which only works because `nodeIntegration` stays on and `sandbox` stays off — do not "harden" these without migrating every renderer `require` (ioredis, fs, child_process, …) to a preload/IPC architecture.

Other upgrade constraints kept in place: webpack 4 toolchain (needs `NODE_OPTIONS=--openssl-legacy-provider` on Node >= 17), `electron-updater` 6.x in `pack/electron/package.json`, `font-list` 2.x (pure JS). When bumping Electron again, check `electron-builder` compatibility and the `desktopName` advisory it prints for Linux.
