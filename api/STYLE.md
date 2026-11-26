# STYLE.md — Dimensi, Warna, Box Model & Scrollbar Style

## Format Tipe Nilai
* `color`: `"#RRGGBB"` | `0xRRGGBB`
* `dim` (`width`, `height`, `size`): `number` (px) | `"100px"` | `"50%"` | `"auto"` | `null` | `undefined`
* `offset` (`x`, `y`, `left`, `top`, `right`, `bottom`): `number` (px) | `"20px"` | `"10%"` | `"auto"` | `null` | `undefined`

## Background
* `.background(color)` / `.setBackground(color)`

## Border & Border Radius
* `.border(width, color?)` / `.setBorder(width, color?)` *(default `color`: `0xFFFFFF` jika `width > 0`)*
* `.borderRadius(all)` / `.setBorderRadius(all)`
* `.borderRadius(topLeft, topRight, bottomRight, bottomLeft)` / `.setBorderRadius(topLeft, topRight, bottomRight, bottomLeft)`

## Padding & Margin
* **Padding**
  * `.padding(all)` / `.setPadding(all)`
  * `.padding(vertical, horizontal)` / `.setPadding(vertical, horizontal)`
  * `.padding(top, right, bottom, left)` / `.setPadding(top, right, bottom, left)`
  * `.padding({ all?, vertical?, horizontal?, top?, right?, bottom?, left? })` / `.setPadding({...})`
* **Margin**
  * `.margin(all)` / `.setMargin(all)`
  * `.margin(vertical, horizontal)` / `.setMargin(vertical, horizontal)`
  * `.margin(top, right, bottom, left)` / `.setMargin(top, right, bottom, left)`
  * `.margin({ all?, vertical?, horizontal?, top?, right?, bottom?, left? })` / `.setMargin({...})`

## Tipografi (`Text`)
* `.fontSize(px)` / `.setFontSize(px)`
* `.typeface(name)` / `.setTypeface(name)`
* `.color(color)` / `.setColor(color)`

## Scrollbar Config (`List.scrollbar(config)`)
* `visibility` / `show`: `"auto"` | `"always"` | `"never"` | `boolean`
* `thickness` / `width` / `size`: `number` (min `2.0`, default `6.0`)
* `minLength`: `number` (min `8.0`, default `24.0`)
* `margin`: `number` (default `3.0`)
* `radius` / `borderRadius`: `number` (default `3.0`)
* `hideDelay`: `number` (ms, default `850.0`)
* `color` / `thumbColor`: `color`
* `activeColor`: `color`
* `trackColor`: `color`
* `interactive`: `boolean` (default `true`)