const home = window.screen.add("home")
const game = window.screen.add("game")

home.control.render((controls) => {
  controls.setRoot(
    controls.Empty().width(200).height(100)
      .onPointerDown((e) => home.navigate("game", {id: 100}))
  )
})

// implementasi scene/game nanti saja fokus control dulu
game.control.render(() => {
  const id = game.props.id
})
game.scene.render((scene) => {
  const id = game.props.id
  const world = scene.createWorld(...)
})
