import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import "Model.js" as Model
import "WidgetBridge.js" as WidgetBridge

Item {
  id: root

  property string omarchyPath: ""
  property var shell: null
  property var manifest: null

  readonly property string statePath: (Quickshell.env("HOME") || "") + "/.local/state/omarchy/sterre-timers.json"
  property var customs: []
  property var customRuntimes: ({})
  property var removedRules: []
  property bool stateLoaded: false

  property var settings: ({})
  property string settingsKey: ""
  // Nothing autostarts on the defaults alone: a rule this entry turns off would
  // be running by the time its settings arrived, and stay running.
  property bool settingsReady: false
  property var rules: Model.buildRules(root.settings, root.removedRules)
  readonly property var restorableRules: Model.removedRules(root.settings, root.removedRules)
  property var runtimes: ({})
  property double nowMs: Date.now()

  readonly property int idlePauseMinutes: Model.clampInt(root.settings.idlePauseMinutes, 5, 0, 120)
  property var idlePaused: []

  readonly property var due: Model.nextDue(root.rules, root.runtimes, root.nowMs)
  readonly property string barText: root.due ? Model.compactLabel(root.due.runtime, root.nowMs) : ""
  readonly property string summaryText: Model.summary(root.rules, root.runtimes, root.nowMs)
  readonly property bool onBreak: {
    for (let i = 0; i < root.rules.length; i++) {
      const rt = root.runtimes[root.rules[i].id]
      if (rt && rt.running && rt.phase === "break") return true
    }
    return false
  }

  // Replacement bars cannot look up live service objects. This port exposes
  // detached timer state and the actions the widget needs.
  readonly property QtObject widgetPort: QtObject {
    readonly property var snapshot: JSON.parse(JSON.stringify({
      rules: root.rules,
      restorableRules: root.restorableRules,
      runtimes: root.runtimes,
      customs: root.customs,
      customRuntimes: root.customRuntimes,
      nowMs: root.nowMs,
      barText: root.barText,
      summaryText: root.summaryText,
      onBreak: root.onBreak,
      due: root.due
    }))

    function applySettings(value) { root.applySettings(value) }
    function registerWidget(widget) { root.registerWidget(widget) }
    function unregisterWidget(widget) { root.unregisterWidget(widget) }
    function addCustom(text) { return root.addCustom(text) }
    function removeCustom(index) { root.removeCustom(index) }
    function toggleCustom(index) { root.toggleCustom(index) }
    function toggleRule(id) { root.toggleRule(id) }
    function skipRule(id) { root.skipRule(id) }
    function resetRule(id) { root.resetRule(id) }
    function stopRule(id) { root.stopRule(id) }
    function removeRule(id) { root.removeRule(id) }
    function restoreRule(id) { root.restoreRule(id) }
  }

  function resolvedOmarchyPath() {
    return root.omarchyPath !== "" ? root.omarchyPath : (Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy")
  }

  // Every per-monitor bar widget pushes the same inline settings. Rebuild only
  // when they actually change, otherwise each push would restart the rules.
  function applySettings(next) {
    var key = JSON.stringify(next || {})
    if (key === root.settingsKey) return
    root.settingsKey = key
    root.settingsReady = true
    root.settings = next || {}
  }

  // Per-monitor bar widgets register here so the single IPC target can still
  // drive their panels, which is what the base Panel would have done if this
  // plugin did not need a singleton to own the clock.
  property var widgets: []

  function registerWidget(widget) {
    if (!widget || root.widgets.indexOf(widget) !== -1) return
    var next = root.widgets.slice()
    next.push(widget)
    root.widgets = next
  }

  function unregisterWidget(widget) {
    var index = root.widgets.indexOf(widget)
    if (index === -1) return
    var next = root.widgets.slice()
    next.splice(index, 1)
    root.widgets = next
  }

  function eachWidget(method) {
    for (let i = 0; i < root.widgets.length; i++) {
      const widget = root.widgets[i]
      if (widget && typeof widget[method] === "function") widget[method]()
    }
  }

  function focusedWidget() {
    for (let i = 0; i < root.widgets.length; i++) {
      if (root.widgets[i] && root.widgets[i].onFocusedScreen === true) return root.widgets[i]
    }
    return root.widgets.length > 0 ? root.widgets[0] : null
  }

  function callFocused(method) {
    var widget = root.focusedWidget()
    if (widget && typeof widget[method] === "function") widget[method]()
  }

  // Custom timers and the rule countdowns are written to disk, so a shell
  // restart does not lose a reminder you set this morning.
  function persist() {
    if (!root.stateLoaded) return
    stateFile.setText(JSON.stringify(
      Model.serializeState(root.customs, root.customRuntimes, root.runtimes, root.removedRules),
      null, 2) + "\n")
  }

  function loadState(raw) {
    var state = Model.parseState(raw)
    root.customs = state.customs
    root.customRuntimes = state.customRuntimes
    root.removedRules = state.removedRules
    root.stateLoaded = true
    root.restoreRules(state.ruleRuntimes)
  }

  function restoreRules(stored) {
    var now = Date.now()
    var next = {}
    var changed = false
    for (let i = 0; i < root.rules.length; i++) {
      const rule = root.rules[i]
      const restored = Model.restoreRuleRuntime(rule, stored ? stored[rule.id] : null, now)
      if (restored) {
        next[rule.id] = restored
        changed = true
      } else {
        next[rule.id] = root.runtimes[rule.id] || Model.idleRuntime()
      }
    }
    if (changed) root.runtimes = next
  }

  // Removing a rule drops its countdown with it, so restoring one later starts
  // it fresh rather than resuming a phase that ended hours ago.
  function removeRule(id) {
    if (Model.DEFAULT_RULE_IDS.indexOf(id) === -1 || root.removedRules.indexOf(id) !== -1) return
    var next = root.removedRules.slice()
    next.push(id)
    root.removedRules = next
    var runtimes = {}
    for (const key in root.runtimes) {
      if (key !== id) runtimes[key] = root.runtimes[key]
    }
    root.runtimes = runtimes
    root.persist()
  }

  function restoreRule(id) {
    var index = root.removedRules.indexOf(id)
    if (index === -1) return
    var next = root.removedRules.slice()
    next.splice(index, 1)
    root.removedRules = next
    root.persist()
  }

  function addCustom(text) {
    var parsed = Model.parseCustom(text)
    if (!parsed.ok) return parsed
    var next = root.customs.slice()
    next.push(parsed.entry)
    root.customs = next
    root.persist()
    return parsed
  }

  function removeCustom(index) {
    if (index < 0 || index >= root.customs.length) return
    var next = root.customs.slice()
    next.splice(index, 1)
    root.customs = next
    var runtimes = {}
    for (const key in root.customRuntimes) {
      const n = Number(key)
      if (n === index) continue
      runtimes[n > index ? n - 1 : n] = root.customRuntimes[key]
    }
    root.customRuntimes = runtimes
    root.persist()
  }

  function toggleCustom(index) {
    if (index < 0 || index >= root.customs.length) return
    var next = root.customs.slice()
    var copy = {}
    for (const key in next[index]) copy[key] = next[index][key]
    copy.enabled = copy.enabled === false
    next[index] = copy
    root.customs = next
    root.persist()
  }

  function customSummary() {
    if (root.customs.length === 0) return "no custom timers"
    var clock = Model.clockFrom(new Date())
    var lines = []
    for (let i = 0; i < root.customs.length; i++) {
      lines.push(root.customs[i].label + ": " + Model.describeCustom(root.customs[i])
        + ", " + Model.nextDueText(root.customs[i], root.customRuntimes[i], clock))
    }
    return lines.join("\n")
  }

  function runtimeFor(id) {
    var rt = root.runtimes[id]
    return rt ? rt : Model.idleRuntime()
  }

  function ruleById(id) {
    for (let i = 0; i < root.rules.length; i++) {
      if (root.rules[i].id === id) return root.rules[i]
    }
    return null
  }

  function setRuntime(id, runtime) {
    var next = {}
    for (const key in root.runtimes) next[key] = root.runtimes[key]
    next[id] = runtime
    root.runtimes = next
    root.persist()
  }

  function syncRuntimes() {
    var now = Date.now()
    var next = {}
    for (let i = 0; i < root.rules.length; i++) {
      const rule = root.rules[i]
      const prev = root.runtimes[rule.id]
      if (prev && prev.phase !== "idle") next[rule.id] = prev
      else next[rule.id] = rule.autostart && root.settingsReady ? Model.start(rule, now) : Model.idleRuntime()
    }
    root.runtimes = next
    root.nowMs = now
  }

  function toggleRule(id) {
    var rule = root.ruleById(id)
    if (!rule) return
    var rt = root.runtimeFor(id)
    var now = Date.now()
    if (rt.phase === "idle") root.setRuntime(id, Model.start(rule, now))
    else if (rt.running) root.setRuntime(id, Model.pause(rt, now))
    else root.setRuntime(id, Model.resume(rt, now))
  }

  function skipRule(id) {
    var rule = root.ruleById(id)
    if (!rule) return
    root.setRuntime(id, Model.skip(rule, root.runtimeFor(id), Date.now()))
  }

  function resetRule(id) {
    var rule = root.ruleById(id)
    if (!rule) return
    root.setRuntime(id, Model.start(rule, Date.now()))
  }

  function stopRule(id) {
    if (!root.ruleById(id)) return
    root.setRuntime(id, Model.idleRuntime())
  }

  function announce(event) {
    var note = Model.notificationFor(event)
    var base = root.resolvedOmarchyPath()

    Quickshell.execDetached([base + "/bin/omarchy-notification-send",
                             "-g", event.glyph,
                             "-u", note.urgency,
                             note.title, note.body])

    if (Model.boolOr(root.settings.sound, false)) {
      Quickshell.execDetached(["pw-play", event.phase === "break"
        ? "/usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga"
        : "/usr/share/sounds/freedesktop/stereo/complete.oga"])
    }

    if (event.breakScreen && root.shell && typeof root.shell.summon === "function") {
      root.shell.summon(root.pluginId(), JSON.stringify({ ruleId: event.ruleId,
                                                          label: event.label,
                                                          glyph: event.glyph,
                                                          seconds: event.seconds }))
    }
  }

  function enterIdle() {
    var now = Date.now()
    var out = Model.pauseForIdle(root.rules, root.runtimes, now, now - root.idlePauseMinutes * 60000)
    if (out.paused.length === 0) return
    root.idlePaused = out.paused
    root.runtimes = out.runtimes
    root.persist()
  }

  function leaveIdle() {
    if (root.idlePaused.length === 0) return
    root.runtimes = Model.resumeFromIdle(root.runtimes, root.idlePaused, Date.now())
    root.idlePaused = []
    root.persist()
  }

  function pluginId() {
    return (root.manifest && root.manifest.id) || "sterre.timers"
  }

  function tickAll() {
    var now = Date.now()
    root.nowMs = now

    var next = null
    for (let i = 0; i < root.rules.length; i++) {
      const rule = root.rules[i]
      const out = Model.tick(rule, root.runtimes[rule.id], now)
      if (!out.event) continue
      if (next === null) {
        next = {}
        for (const key in root.runtimes) next[key] = root.runtimes[key]
      }
      next[rule.id] = out.runtime
      root.announce(out.event)
    }
    if (next !== null) {
      root.runtimes = next
      root.persist()
    }

    root.tickCustoms()
  }

  function tickCustoms() {
    if (root.customs.length === 0) return
    var clock = Model.clockFrom(new Date())
    var next = null

    for (let i = 0; i < root.customs.length; i++) {
      const out = Model.customTick(root.customs[i], root.customRuntimes[i], clock)
      if (out.runtime === root.customRuntimes[i]) continue
      if (next === null) {
        next = {}
        for (const key in root.customRuntimes) next[key] = root.customRuntimes[key]
      }
      next[i] = out.runtime
      if (out.event) {
        Quickshell.execDetached([root.resolvedOmarchyPath() + "/bin/omarchy-notification-send",
                                 "-g", "\uf017", "-u", "normal", out.event.label, out.event.body])
      }
    }

    if (next !== null) {
      root.customRuntimes = next
      root.persist()
    }
  }

  FileView {
    id: stateFile
    path: root.statePath
    printErrors: false
    onLoaded: root.loadState(text())
    onLoadFailed: root.loadState("")
  }

  onRulesChanged: root.syncRuntimes()
  Component.onCompleted: {
    root.syncRuntimes()
    WidgetBridge.publish(root.widgetPort)
  }
  Component.onDestruction: WidgetBridge.clear(root.widgetPort)

  Timer {
    interval: 1000
    running: Model.needsTick(root.rules, root.runtimes, root.customs)
    repeat: true
    triggeredOnStart: true
    onTriggered: root.tickAll()
  }

  IdleMonitor {
    id: idleMonitor
    enabled: root.idlePauseMinutes > 0
    timeout: Math.max(1, root.idlePauseMinutes) * 60
    respectInhibitors: true
    onIsIdleChanged: idleMonitor.isIdle ? root.enterIdle() : root.leaveIdle()
  }

  onIdlePauseMinutesChanged: if (root.idlePauseMinutes === 0) root.leaveIdle()

  ShellIpc {
    target: "sterre.timers"

    function probe(): string {
      var states = []
      for (let i = 0; i < root.widgets.length; i++) {
        const w = root.widgets[i]
        states.push({ opened: w ? w.opened === true : null, hasOpen: w ? typeof w.open === "function" : false })
      }
      return JSON.stringify({ widgets: root.widgets.length, rules: root.rules.length, states: states })
    }
    function open(): void { root.callFocused("open") }
    function close(): void { root.eachWidget("close") }
    function toggle(): void { root.callFocused("toggle") }
    function status(): string { return Model.summary(root.rules, root.runtimes, Date.now()) }
    function customs(): string { return root.customSummary() }
    function focus(minutes: string): string {
      var n = Math.round(Number(minutes))
      if (!isFinite(n) || n < 1 || n > 180) return "focus length has to be 1 to 180 whole minutes"
      var widget = root.focusedWidget()
      if (!widget || typeof widget.setPomodoroMinutes !== "function") return "no widget to ask"
      widget.setPomodoroMinutes(n)
      return "focus length " + n + " min"
    }
    function add(text: string): string {
      var result = root.addCustom(text)
      return result.ok ? "added " + result.entry.label + " " + Model.describeCustom(result.entry) : result.error
    }
    function remove(index: string): string {
      var n = Number(index)
      if (!isFinite(n) || n < 1 || n > root.customs.length) return "no custom timer " + index
      var label = root.customs[n - 1].label
      root.removeCustom(n - 1)
      return "removed " + label
    }
    // `remove` already means a custom timer by index, so dropping a default
    // rule needs its own verb rather than an overload that guesses.
    function drop(id: string): string {
      if (Model.DEFAULT_RULE_IDS.indexOf(id) === -1) return "not a default rule: " + id
      root.removeRule(id)
      return "removed " + id + " from the list"
    }
    function restore(id: string): string {
      if (root.removedRules.indexOf(id) === -1) return "not removed: " + id
      root.restoreRule(id)
      return "restored " + id
    }
    function start(id: string): string {
      if (!root.ruleById(id)) return "unknown rule: " + id
      root.resetRule(id)
      return "started " + id
    }
    function stop(id: string): string {
      if (!root.ruleById(id)) return "unknown rule: " + id
      root.stopRule(id)
      return "stopped " + id
    }
    function skip(id: string): string {
      if (!root.ruleById(id)) return "unknown rule: " + id
      root.skipRule(id)
      return "skipped " + id
    }
    function pause(id: string): string {
      if (!root.ruleById(id)) return "unknown rule: " + id
      var rt = root.runtimeFor(id)
      if (rt.running) root.toggleRule(id)
      return "paused " + id
    }
    function resume(id: string): string {
      if (!root.ruleById(id)) return "unknown rule: " + id
      var rt = root.runtimeFor(id)
      if (!rt.running && rt.phase !== "idle") root.toggleRule(id)
      return "resumed " + id
    }
  }
}
