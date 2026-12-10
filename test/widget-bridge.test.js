const assert = require("node:assert/strict")
const { readFileSync } = require("node:fs")
const { join } = require("node:path")
const { createContext, runInContext } = require("node:vm")

const bridge = createContext()
const source = readFileSync(join(__dirname, "..", "WidgetBridge.js"), "utf8")
runInContext(source.replace(/^\.pragma library\n/, ""), bridge)

const stockPorts = []
const hostedPorts = []
const stock = () => stockPorts.push(bridge.current())
const hosted = () => hostedPorts.push(bridge.current())
const original = {}
const replacement = {}

bridge.watch(stock)
bridge.watch(hosted)
bridge.publish(original)
bridge.publish(replacement)
bridge.clear(original)
bridge.unwatch(hosted)
bridge.clear(replacement)

assert.deepEqual(stockPorts, [null, original, replacement, null])
assert.deepEqual(hostedPorts, [null, original, replacement])
