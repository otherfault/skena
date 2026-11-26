# CORE.md — Core, Screen, Navigasi & Async API

## Console
* `console.log(...args)`
* `console.warn(...args)`
* `console.error(...args)`

## Window
* `window.width()` -> `number`
* `window.height()` -> `number`
* `window.setTitle(title)`
* `window.quit()`

## Screen & Navigasi (`window.screen`)
* `window.screen.add(name)` -> `Screen` *(screen pertama otomatis menjadi root stack)*
* `window.screen.transition(transitionConfig)` *(set transisi default global)*
* `window.screen.push(name, props?, transition?)` *(tambah screen ke atas stack)*
* `window.screen.navigate(name, props?, transition?)` *(ganti screen aktif di puncak stack)*
* `window.screen.pop(transition?)` *(kembali ke screen sebelumnya; otomatis membalik arah transisi `push` jika tanpa argumen)*
* `window.screen.destroy(name)` *(hapus screen & bebaskan resource)*

## Screen Instance (`const scr = window.screen.add(name)`)
* **Properti**
  * `scr.name`: `string`
  * `scr.props`: `object` *(data dari argumen `props` saat `push` / `navigate`)*
* **Builder & Transisi (Chainable)**
  * `scr.render((control) => { ... })`
  * `scr.transition(transitionConfig)` *(set transisi default khusus screen ini)*
* **Navigasi**
  * `scr.push(name, props?, transition?)`
  * `scr.navigate(name, props?, transition?)`
  * `scr.pop(transition?)`
  * `scr.destroy(name?)` *(tanpa argumen akan menghapus `scr` itu sendiri)*
* **Lifecycle Hooks (Chainable)**
  * `scr.onReady((screen) => { ... })`
  * `scr.onResumed((screen) => { ... })`
  * `scr.onPaused((screen) => { ... })`
  * `scr.onDestroyed((screen) => { ... })`

## Konfigurasi `transitionConfig`
* **String Preset:** `"none"` | `"fade"` | `"slideLeft"` (`"slide-left"`) | `"slideRight"` (`"slide-right"`) | `"slideUp"` (`"slide-up"`) | `"slideDown"` (`"slide-down"`) | `"zoom"` | `"zoomIn"` (`"zoom-in"`) | `"zoomOut"` (`"zoom-out"`)
* **Object Config:**
  * `type` / `transition`: nama preset di atas
  * `duration`: `number` (ms, default `280`)
  * `easing`: `"linear"` | `"ease-in"` (`"easeIn"`) | `"ease-out"` (`"easeOut"`) | `"ease-in-out"` (`"easeInOut"`) | `"back-out"` (`"backOut"`)
  * `enter` / `exit` *(custom transition)*:
    * `translate`: `{ from?: number | [x, y] | { x, y }, to?: number | [x, y] | { x, y } }`
    * `scale`: `{ from?: number | [sx, sy] | { x, y }, to?: number | [sx, sy] | { x, y } }`
    * `opacity`: `{ from?: number, to?: number }`

## Network
* `fetch(url, options?)` -> `Promise<Response>`
  * `res.ok`: `boolean`
  * `res.status`: `number`
  * `res.statusText`: `string`
  * `res.json()` -> `Promise<any>`
  * `res.text()` -> `Promise<string>`

## Timers
* `setTimeout(fn, delayMs?, ...args)` -> `timerId`
* `setTimeOut(fn, delayMs?, ...args)` -> `timerId`
* `setInterval(fn, intervalMs?, ...args)` -> `timerId`
* `clearTimeout(timerId)`
* `clearInterval(timerId)`