# CONTROL.md — Widget, Container & Event API

## Namespace `control` (dari `screen.render((control) => ...)`)
* `control.setRoot(widget)`
* `control.loadFont(path)` -> `boolean`
* `control.loadFont(name, path)` -> `boolean`
* `control.Animation` *(lihat `ANIMATION.md`)*
* `control.Empty()` -> `EmptyWidget`
* `control.List()` -> `ListWidget`
* `control.Relative()` -> `RelativeWidget`
* `control.Text(text?)` -> `TextWidget`

## Base Widget Methods (Semua Widget, Chainable)
* **Ukuran**
  * `.width(val)`
  * `.height(val)`
  * `.size(w, h?)`
* **Posisi, Alignment & Layer**
  * `.x(val)` / `.left(val)`
  * `.y(val)` / `.top(val)`
  * `.right(val)`
  * `.bottom(val)`
  * `.align(pos)`
    * `pos`: `"topLeft"` (`"top-left"`) | `"topCenter"` (`"top-center"`) | `"topRight"` (`"top-right"`) | `"centerLeft"` (`"center-left"`) | `"center"` | `"centerRight"` (`"center-right"`) | `"bottomLeft"` (`"bottom-left"`) | `"bottomCenter"` (`"bottom-center"`) | `"bottomRight"` (`"bottom-right"`)
  * `.center(bool?)`
  * `.centerX(bool?)`
  * `.centerY(bool?)`
  * `.zIndex(z)`
* **State & Animasi**
  * `.visible(bool)` / `.setVisible(bool)`
  * `.animation(anim)` / `.setAnimation(anim)`
* **Style** *(detail format di `STYLE.md`)*
  * `.background(color)` / `.setBackground(color)`
  * `.padding(...)` / `.setPadding(...)`
  * `.margin(...)` / `.setMargin(...)`
  * `.borderRadius(...)` / `.setBorderRadius(...)`
  * `.border(width, color?)` / `.setBorder(width, color?)`
* **Events** *(kembalikan `true` untuk menghentikan propagasi)*
  * `.onUpdate(fn(dtMs))`
  * `.onPointerDown(fn(ev))` -> `ev`: `{ x, y, button }`
  * `.onPointerMove(fn(ev))` -> `ev`: `{ x, y, button }`
  * `.onPointerUp(fn(ev))` -> `ev`: `{ x, y, button }`
  * `.onTouchDown(fn(ev))` -> `ev`: `{ touchId, fingerId, x, y, dx, dy, pressure, touchCount }`
  * `.onTouchMove(fn(ev))` -> `ev`: `{ touchId, fingerId, x, y, dx, dy, pressure, touchCount }`
  * `.onTouchUp(fn(ev))` -> `ev`: `{ touchId, fingerId, x, y, dx, dy, pressure, touchCount }`

## Container Methods (`List` & `Relative`, Chainable)
* `.children(widgetArray)`
* `.addChild(widget)`
* `.removeChild(widget)`
* `.clearChildren()`

## List Methods (`control.List()`, Chainable)
* **Flex Layout**
  * `.direction("vertical" | "horizontal" | "row")`
  * `.gap(px)`
  * `.alignItems("start" | "center" | "end" | "flex-end" | "stretch")`
  * `.justifyContent("start" | "center" | "end" | "flex-end" | "space-between" | "space-around" | "space-evenly")`
* **Scroll, Inertia & Scrollbar**
  * `.scrollable(bool)` / `.setScrollable(bool)`
  * `.scrollTo(offset)`
  * `.scrollBy(delta)`
  * `.getScrollOffset()` -> `number`
  * `.wheelSpeed(speed)`
  * `.inertia(bool | { enabled?: boolean, friction?: number })`
  * `.scrollbar(bool | "auto" | "always" | "never" | scrollbarConfig)`

## Text Methods (`control.Text(text?)`, Chainable)
* `.text(str)` / `.setText(str)`
* `.fontSize(px)` / `.setFontSize(px)`
* `.typeface(name)` / `.setTypeface(name)`
* `.color(color)` / `.setColor(color)`