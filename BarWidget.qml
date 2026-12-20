import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Follows the status file omarchy-models writes (no polling: the file is
// watched). One text model runs at a time here, so "the running one" is the
// route. Left-click opens `switch` to change model; right-click runs `route`,
// which pins the running model as the default so Super+A and the launcher
// follow too, then opens an agent on it.
BarWidget {
  id: root
  moduleName: "catmux.localrouter"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string home: Quickshell.env("HOME") || ""

  // The one text model that is running, or null. Half-written file => keep last.
  property var running: null
  property string loadingRecipe: ""
  property bool routing: false

  function parseStatus(content) {
    try {
      var models = JSON.parse(content).models
      if (!models || typeof models !== "object") return
      var running = null
      var loading = ""
      for (var id in models) {
        var m = models[id]
        if (m.kind !== "text") continue
        if (m.unit === "active" && m.sub_state === "running") running = m
        else if (m.unit === "activating") loading = m.recipe
      }
      root.running = running
      root.loadingRecipe = loading
    } catch (e) {
      // keep the last good read
    }
  }

  FileView {
    path: root.home + "/.local/state/omarchy/agent-local/status.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.parseStatus(text())
    onLoadFailed: { root.running = null; root.loadingRecipe = "" }
  }

  // Pin the running model as the default so every launch path follows it,
  // then open an agent there. Not while a model is mid-load: nothing to
  // route to yet, and omarchy-agent would warm up a second one.
  Process {
    id: route
    command: [root.home + "/.config/omarchy/plugins/catmux.localrouter/route"]
    // A model stopped between the click and the run makes the script exit 1;
    // the widget must take the next click regardless.
    onExited: root.routing = false
  }

  function open() {
    if (!running || routing) return
    routing = true
    route.running = true
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.running ? "󰘚 " + root.running.name : (root.loadingRecipe ? "󰘚 " + strings.t("loading") : "󰘚 " + strings.t("none"))
    dimmed: !root.running && !root.loadingRecipe
    tooltipText: root.running ? strings.t("tooltip").arg(root.running.name) : strings.t("tooltipNone")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.open()
      else root.bar.run("xdg-terminal-exec -- " + root.home + "/.config/omarchy/plugins/catmux.localrouter/switch")
    }
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
}
