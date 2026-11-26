# ANIMATION.md — Transformasi, Keyframe, Sequence & Preset API

## Factory (`control.Animation`)
* `control.Animation.create(config?)` -> `AnimationHandle`
* `control.Animation.sequence(stepsArray, config?)` -> `AnimationHandle` *(maks. 16 step)*

## Konfigurasi `create(config)`
* `translate`: `number` | `[x, y]` | `{ x, y }` | `{ from: vec2, to: vec2 }`
* `scale`: `number` | `[sx, sy]` | `{ x, y }` | `{ from: vec2, to: vec2 }`
* `opacity`: `number` | `{ from: number, to: number }` *(rentang `0.0` – `1.0`)*
* `rotate`: `number` | `{ from: number, to: number }` *(dalam derajat)*
* `duration`: `number` (ms, default `300`)
* `delay`: `number` (ms, default `0`)
* `easing`: `"linear"` | `"ease-in"` (`"easeIn"`) | `"ease-out"` (`"easeOut"`) | `"ease-in-out"` (`"easeInOut"`) | `"back-out"` (`"backOut"`)
* `yoyo`: `boolean` (default `false`)
* `loop`: `boolean` | `number` (`true` / `-1` = infinite, `N` = N siklus, `false` / `1` = 1x)
* `onComplete`: `() => void`

## Konfigurasi `sequence(stepsArray, config?)`
* `delay`: `number` (ms, default `0`)
* `yoyo`: `boolean` (default `false`)
* `loop`: `boolean` | `number` (`true` / `-1` = infinite, `N` = N siklus, `false` / `1` = 1x)
* `onComplete`: `() => void`

## Presets (`control.Animation.<preset>`, `auto_play = true`)
* `control.Animation.zoomIn` *(scale `0.6 -> 1.0`, opacity `0 -> 1`, `320ms`, `back-out`)*
* `control.Animation.zoomOut` *(scale `1.0 -> 0.6`, opacity `1 -> 0`, `260ms`, `ease-in`)*
* `control.Animation.fadeIn` *(opacity `0.0 -> 1.0`, `300ms`, `ease-out`)*
* `control.Animation.fadeOut` *(opacity `1.0 -> 0.0`, `250ms`, `ease-in`)*
* `control.Animation.slideUp` *(translate `[0, 24] -> [0, 0]`, opacity `0 -> 1`, `320ms`, `ease-out`)*
* `control.Animation.slideDown` *(translate `[0, -24] -> [0, 0]`, opacity `0 -> 1`, `320ms`, `ease-out`)*
* `control.Animation.bounce` *(translate `[0, 0] -> [0, -12]`, `350ms`, `ease-in-out`, `yoyo`, `loop`)*
* `control.Animation.pulse` *(scale `1.0 -> 1.08`, `500ms`, `ease-in-out`, `yoyo`, `loop`)*

## AnimationHandle Methods (Chainable)
* **Mutator**
  * `.duration(ms)`
  * `.delay(ms)`
  * `.easing(name)`
  * `.yoyo(bool?)`
  * `.loop(bool | count?)`
  * `.onComplete(fn)`
* **Playback**
  * `.play()`
  * `.pause()`
  * `.stop()`

## Widget Binding
* `widget.animation(anim)` / `widget.setAnimation(anim)`