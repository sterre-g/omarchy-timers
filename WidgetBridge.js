.pragma library

var activePort = null
var listeners = []

function current() {
  return activePort
}

function publish(port) {
  activePort = port
  for (const listener of listeners.slice()) listener()
}

function clear(port) {
  if (activePort === port) publish(null)
}

function watch(listener) {
  listeners.push(listener)
  listener()
}

function unwatch(listener) {
  listeners = listeners.filter(function (candidate) { return candidate !== listener })
}
