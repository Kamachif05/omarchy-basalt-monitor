import QtQuick
import QtQuick.Controls as Controls
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Basalt LLM server monitor: the decode speed in the bar while a request
// runs, dimmed while idle, with a details card on click. The metrics come
// from Basalt's /metrics endpoint, either over plain HTTP on this machine
// or through SSH on a remote one ("ssh <host> curl …"), so the server can
// live anywhere the machine can reach passwordlessly.
BarWidget {
  id: root
  moduleName: "io.github.kamachif05.basalt"

  Commons.Translations { id: catalog; directory: Qt.resolvedUrl("i18n") }

  // Omarchy's catalog follows the shell. Load Russian separately only for an override.
  Commons.WatchedFile {
    id: russianFile
    path: strings.language === "ru" && catalog.baseLanguage !== "ru" ? catalog.catalogPath("ru") : ""
  }

  QtObject {
    id: strings
    readonly property string language: root.setting("language", "en")
    readonly property var russian: russianFile.text ? catalog.parseCatalog(russianFile.text) : null

    function t(key) {
      if (language === "system" || (language === "ru" && catalog.baseLanguage === "ru")) return catalog.t(key)
      if (language === "ru" && russian) {
        var value = russian[key]
        if (typeof value === "string" && value !== "") return value
      }
      var english = catalog.englishStrings[key]
      return typeof english === "string" && english !== "" ? english : key
    }
  }

  // ------------------------------------------------------------- settings

  readonly property string host: String(setting("host", "")).trim()
  readonly property int port: {
    var p = Math.round(Number(setting("port", 8080)))
    return p >= 1 && p <= 65535 ? p : 8080
  }
  readonly property int refreshMs: {
    var s = Math.round(Number(setting("refreshSec", 5)))
    if (!(s >= 1 && s <= 60)) s = 5
    return s * 1000
  }
  readonly property string iconText: {
    var g = String(setting("icon", "")).trim()
    return g !== "" ? g : "\u{F09D1}"
  }

  // A metrics dump is tens of kilobytes; this is the hard ceiling. The fetch
  // pipes curl through `head -c <cap>`, so the stream can never buffer more
  // than this, on the local and the SSH path alike. A truncated body fails
  // to parse and reads as unreachable, which is the point.
  readonly property int maxMetricsBytes: 1048576

  // The SSH target is the user's own setting, but it travels as ssh's
  // destination: keep it to host-shaped characters so it can never look like
  // something else, and pass it after `--` so option parsing ends there too.
  readonly property bool sshTargetValid: /^[A-Za-z0-9@._:\-\[\]]+$/.test(root.host)

  // ----------------------------------------------------------- server data

  property var metrics: ({})
  property bool reachable: false
  property bool popupOpen: false
  property bool refreshPending: false
  property real lastOkAt: 0
  property var modelList: []
  property string pendingModel: ""
  property string modelError: ""
  readonly property string endpoint: host + "/" + port

  property string candidate: ""
  readonly property bool canSwitch: popupOpen && !settingsOpen && reachable && !busy && queued === 0
    && !pendingModel && !modelList.some(m => m.status.value === "loading")
  onCanSwitchChanged: if (!canSwitch) candidate = ""
  onPopupOpenChanged: {
    candidate = ""
    if (popupOpen) fetchModels()
  }
  function selectModel(name) {
    if (!canSwitch || candidate || !modelList.some(m => m.id === name && m.status.value === "unloaded")) return
    candidate = name
    cancelSwitch.forceActiveFocus()
  }
  function confirmSwitch() {
    if (!candidate || !canSwitch || modelProc.running) return
    var name = candidate
    candidate = ""
    modelRequest(name)
  }
  onEndpointChanged: {
    candidate = ""
    modelList = []
    if (popupOpen) Qt.callLater(fetchModels)
  }

  function updateCatalog(data) {
    if (!Array.isArray(data)) throw Error("Invalid model catalog")
    const rows = []
    const seen = new Set()
    const states = ["loaded", "unloaded", "loading", "starting", "failed"]
    for (const entry of data) {
      const id = entry?.id
      const value = entry?.status?.value
      if (typeof id !== "string" || id.length > 128 || !id.trim()
          || /[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]/.test(id)
          || !states.includes(value) || seen.has(id)) continue
      if (rows.length === 256) {
        modelError = strings.t("model.limit")
        break
      }
      seen.add(id)
      rows.push({id, status: {value}})
    }
    // Avoid resetting scroll position and keyboard selection on each poll.
    if (rows.length !== modelList.length || rows.some((row, i) =>
        row.id !== modelList[i].id || row.status.value !== modelList[i].status.value))
      modelList = rows
  }

  function fetchModels() {
    if (!modelProc.running && !pendingModel) modelRequest("")
  }

  function modelRequest(name) {
    if (modelProc.running || (root.host && !root.sshTargetValid)) return
    if (name && (!reachable || busy || queued || !modelList.some(m => m.id === name && m.status.value === "unloaded"))) return
    modelError = ""
    pendingModel = name
    modelProc.target = endpoint
    var args = ["curl", "-fsS", "--max-time", name ? "90" : "8", "--max-filesize", "1048576"]
    if (name) args.push("--json", JSON.stringify({model: name}))
    args.push("http://127.0.0.1:" + port + (name ? "/v1/load" : "/v1/models"))
    // SSH runs one remote shell command. Quote every argument, including JSON.
    modelProc.command = host ? ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "--", host,
      args.map(a => "'" + a.replace(/'/g, "'\\''") + "'").join(" ")] : args
    modelProc.running = true
  }

  Process {
    id: modelProc
    property string target
    stdout: StdioCollector { id: modelReply; waitForEnd: true }
    onExited: function(code) {
      var requested = root.pendingModel
      root.pendingModel = ""
      if (target !== root.endpoint) {
        if (root.popupOpen) Qt.callLater(root.fetchModels)
        return
      }
      try {
        var reply = JSON.parse(modelReply.text)
        if (code !== 0) throw Error()
        if (requested) {
          if (!reply.loaded || reply.model !== requested) throw Error()
          root.refresh()
          Qt.callLater(root.fetchModels)
        } else {
          root.updateCatalog(reply.data)
          if (root.candidate && !root.modelList.some(m => m.id === root.candidate && m.status.value === "unloaded")) root.candidate = ""
        }
      } catch (e) {
        root.candidate = ""
        root.modelList = []
        root.modelError = strings.t(requested ? "model.failed" : "model.unavailable")
      }
    }
  }

  Timer {
    interval: 5000
    running: root.popupOpen && !root.settingsOpen && !root.pendingModel
    repeat: true
    onTriggered: root.fetchModels()
  }

  function close() { popupOpen = false }
  function openPopup() { popupOpen = true }
  function openSettings() { popupOpen = true; settingsOpen = true }

  // ------------------------------------------------------------- settings

  property bool settingsOpen: false
  property string settingsError: ""

  onSettingsOpenChanged: {
    if (settingsOpen) {
      settingsError = ""
      hostField.text = root.host
      portField.text = String(setting("port", 8080))
      refreshField.text = String(setting("refreshSec", 5))
      // The panel primes keyboard focus on open; hand it to the first field
      // so typing can start right after the gear click.
      Qt.callLater(function() {
        if (root.settingsOpen) hostField.forceActiveFocus()
      })
    }
  }

  // Writes through the scoped shell API the bar hands every widget; the
  // entry is replaced wholesale, so every other inline key is carried over.
  function saveSettings() {
    var h = String(hostField.text || "").trim()
    var p = Math.round(Number(portField.text))
    var r = Math.round(Number(refreshField.text))
    if (h !== "" && !/^[A-Za-z0-9@._:\-\[\]]+$/.test(h)) {
      settingsError = strings.t("error.host")
      return
    }
    if (!(p >= 1 && p <= 65535)) {
      settingsError = strings.t("error.port")
      return
    }
    if (!(r >= 1 && r <= 60)) {
      settingsError = strings.t("error.refresh")
      return
    }
    var next = ({})
    for (var k in settings) {
      if (k !== "host" && k !== "port" && k !== "refreshSec") next[k] = settings[k]
    }
    next.host = h
    next.port = p
    next.refreshSec = r
    var api = bar && bar.shell && typeof bar.shell.updateEntryInline === "function" ? bar.shell : null
    if (!api) {
      settingsError = strings.t("error.save")
      return
    }
    api.updateEntryInline(moduleName, next)
    settingsOpen = false
    refresh()
  }

  ShellIpc {
    target: "io.github.kamachif05.basalt"

    function refresh(): void { root.broadcast("refresh") }
    function open(): void { root.broadcast("openPopup") }
    function close(): void { root.broadcast("close") }
    function settings(): void { root.broadcast("openSettings") }
  }

  function refresh() {
    // An SSH target that is not host-shaped is not run at all: the widget
    // reads as unreachable until the setting is fixed.
    if (root.host !== "" && !root.sshTargetValid) {
      root.reachable = false
      return
    }
    if (fetchProc.running) refreshPending = true
    else fetchProc.running = true
  }

  function ingest(text) {
    var body = String(text || "").trim()
    // head -c already capped the stream at maxMetricsBytes; this is a
    // second line of defence for anything odd that still arrives.
    if (body.length === 0 || body.length > root.maxMetricsBytes || body.charAt(0) !== "{") {
      root.reachable = false
      return
    }
    try {
      var obj = JSON.parse(body)
      if (obj && obj.live && obj.engine) {
        root.metrics = obj
        root.reachable = true
        root.lastOkAt = Date.now()
      } else {
        root.reachable = false
      }
    } catch (e) {
      root.reachable = false
    }
  }

  readonly property var live: (metrics && metrics.live) ? metrics.live : ({})
  readonly property var engine: (metrics && metrics.engine) ? metrics.engine : ({})
  readonly property var hardware: (metrics && metrics.hardware) ? metrics.hardware : ({})
  readonly property var totals: (metrics && metrics.totals) ? metrics.totals : ({})
  readonly property var history: (metrics && metrics.history) ? metrics.history : ({})
  readonly property var gpuList: (hardware.gpus instanceof Array) ? hardware.gpus : []
  readonly property var gpu: gpuList.length > 0 ? gpuList[0] : null
  readonly property var recent: (metrics.requests instanceof Array) ? metrics.requests : []
  readonly property var lastRequest: recent.length > 0 ? recent[0] : null

  // Decode speed over the last 60 seconds, one sample per second.
  readonly property var speedHistory: (history.tok_s instanceof Array) ? history.tok_s : []

  readonly property string serverState: String(live.state || "idle")
  readonly property bool busy: root.reachable && root.serverState !== "idle"
  readonly property real liveTokS: Number(live.tok_s) > 0 ? Number(live.tok_s) : 0
  readonly property int queued: Number(live.queued) || 0

  // ------------------------------------------------------------- formatting

  function fmt(value, decimals) {
    var n = Number(value)
    if (!isFinite(n)) return "—"
    return Commons.I18n.formatNumber(n, decimals === undefined ? 0 : decimals)
  }

  function gib(bytes) {
    var n = Number(bytes)
    if (!isFinite(n) || n <= 0) return "—"
    return Commons.I18n.formatNumber(n / 1073741824, 1)
  }

  function uptimeText() {
    var since = Number(totals.since)
    if (!since || !isFinite(since)) return "—"
    var secs = Math.max(0, Math.round(Date.now() / 1000 - since))
    var h = Math.floor(secs / 3600)
    var m = Math.floor((secs % 3600) / 60)
    if (h > 0) return strings.t("value.hours").arg(root.fmt(h)).arg(root.fmt(m))
    if (m > 0) return root.fmt(m) + " min"
    return root.fmt(secs) + " s"
  }

  // --------------------------------------------------------------- fetching

  Process {
    id: fetchProc
    // The local pipeline caps what reaches this widget: ssh's output goes
    // through a local head -c, so nothing the remote host sends can buffer
    // more than maxMetricsBytes here, whatever the remote side does. The
    // remote curl is capped the same way as a first line of defence.
    // The port is rounded and range-checked above, so it is a plain number
    // inside these strings; the host is single-quoted and its character
    // class (sshTargetValid) holds no shell metacharacters, so it cannot
    // escape the quotes.
    command: root.host !== ""
      ? (root.sshTargetValid
        ? ["sh", "-c",
           "ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -- '" + root.host + "' 'curl -s -m 8 http://127.0.0.1:" + root.port + "/metrics' | head -c " + root.maxMetricsBytes]
        : ["true"])
      : ["sh", "-c", "curl -s -m 3 http://127.0.0.1:" + root.port + "/metrics | head -c " + root.maxMetricsBytes]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.ingest(text)
    }
    onExited: function(exitCode) {
      if (root.refreshPending) {
        root.refreshPending = false
        Qt.callLater(root.refresh)
      }
    }
  }

  Timer {
    interval: root.refreshMs
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ------------------------------------------------------------------- bar

  readonly property string barText: {
    if (!root.reachable) return root.iconText
    if (root.busy && root.liveTokS > 0) {
      return root.iconText + "  " + Commons.I18n.formatNumber(Math.round(root.liveTokS))
    }
    return root.iconText
  }

  readonly property string tooltipText: {
    if (!root.reachable) return strings.t("tooltip.offline")
    var model = String(engine.model || "")
    if (root.busy) {
      return strings.t("tooltip.busy").arg(model)
        .arg(Commons.I18n.formatNumber(Math.round(root.liveTokS)))
    }
    return strings.t("tooltip.idle").arg(model)
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    active: root.busy
    dimmed: !root.reachable
    tooltipText: root.tooltipText
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refresh()
      else root.popupOpen = !root.popupOpen
    }
  }

  // ---------------------------------------------------------- popup pieces

  component SectionTitle: Text {
    property string label: ""
    textFormat: Text.PlainText
    text: label
    color: Qt.alpha(Commons.Color.popups.text, 0.55)
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    font.bold: true
  }

  component KV: Row {
    property string label: ""
    property string value: ""
    spacing: Style.space(8)
    Text {
      textFormat: Text.PlainText
      text: parent.label
      color: Qt.alpha(Commons.Color.popups.text, 0.65)
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      width: Style.space(160)
    }
    Text {
      textFormat: Text.PlainText
      text: parent.value
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }
  }

  component Sparkline: Canvas {
    property var values: []
    property real peak: 0
    property color lineColor: Commons.Color.accent

    onValuesChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    onPeakChanged: requestPaint()

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var vals = values
      if (!vals || vals.length === 0) return
      var w = width
      var h = height
      var max = peak > 0 ? peak : 1
      var n = vals.length
      var stepX = n > 1 ? w / (n - 1) : w

      // baseline
      ctx.beginPath()
      ctx.moveTo(0, h - 0.5)
      ctx.lineTo(w, h - 0.5)
      ctx.strokeStyle = Qt.alpha(lineColor, 0.25)
      ctx.lineWidth = 1
      ctx.stroke()

      // line
      ctx.beginPath()
      for (var j = 0; j < n; j++) {
        var x = j * stepX
        var y = h - 1 - Math.min(1, (Number(vals[j]) || 0) / max) * (h - 3)
        if (j === 0) ctx.moveTo(x, y)
        else ctx.lineTo(x, y)
      }
      ctx.strokeStyle = lineColor
      ctx.lineWidth = 1.5
      ctx.stroke()

      // fill under the line
      ctx.lineTo(w, h)
      ctx.lineTo(0, h)
      ctx.closePath()
      ctx.fillStyle = Qt.alpha(lineColor, 0.13)
      ctx.fill()
    }
  }

  // KeyboardPanel, not PopupCard: an xdg-popup never gets keyboard focus on
  // its own, so the settings form could not be typed into. The panel primes
  // focus at map time and dismisses on outside clicks like the card did.
  KeyboardPanel {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(contentCol.implicitHeight)

    Column {
      id: contentCol
      width: parent.width
      spacing: Style.space(6)

      // header: model, version, state, gear
      Row {
        id: headerRow
        width: parent.width
        spacing: Style.space(8)
        Text {
          id: modelText
          width: Math.min(implicitWidth, Math.max(0, headerRow.width - stateText.implicitWidth
            - (versionText.visible ? versionText.implicitWidth : 0) - 3 * headerRow.spacing - Style.space(20)))
          elide: Text.ElideMiddle
          textFormat: Text.PlainText
          text: String(root.engine.model || "Basalt")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }
        Text {
          id: versionText
          visible: String(root.engine.version || "") !== ""
          textFormat: Text.PlainText
          text: "v" + String(root.engine.version || "")
          color: Qt.alpha(Commons.Color.popups.text, 0.55)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          anchors.verticalCenter: parent.verticalCenter
        }
        Text {
          id: stateText
          textFormat: Text.PlainText
          text: root.reachable ? root.serverState : strings.t("value.offline")
          color: !root.reachable ? Commons.Color.urgent
            : (root.busy ? Commons.Color.accent : Qt.alpha(Commons.Color.popups.text, 0.65))
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }
        Item {
          width: Math.max(0, headerRow.width - modelText.implicitWidth
            - (versionText.visible ? versionText.implicitWidth : 0)
            - stateText.implicitWidth - 3 * headerRow.spacing - Style.space(20))
          height: 1
        }
        Text {
          textFormat: Text.PlainText
          text: "\u{F013}"
          color: Qt.alpha(Commons.Color.popups.text, root.settingsOpen ? 0.9 : 0.45)
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          anchors.verticalCenter: parent.verticalCenter
          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.settingsOpen = !root.settingsOpen
          }
        }
      }

      Item { width: 1; height: Style.space(2) }

      Column {
        width: parent.width
        visible: !root.settingsOpen && (root.modelList.length > 1 || modelNotice.visible)
        spacing: Style.space(3)
        ListView {
          id: picker
          width: parent.width
          readonly property int rowHeight: Style.space(30)
          spacing: Style.space(3)
          height: Math.max(0, Math.min(count, 4) * (rowHeight + spacing) - spacing)
          clip: true
          cacheBuffer: 0
          activeFocusOnTab: true
          keyNavigationEnabled: true
          boundsBehavior: Flickable.StopAtBounds
          Controls.ScrollBar.vertical: Controls.ScrollBar { policy: Controls.ScrollBar.AsNeeded }
          model: root.modelList
          delegate: Rectangle {
            id: choice
            required property var modelData
            readonly property bool selected: modelData.status.value === "loaded"
            readonly property bool loading: root.pendingModel === modelData.id || modelData.status.value === "loading"
            width: picker.width - (picker.count > 4 ? Style.space(16) : 0)
            height: picker.rowHeight
            readonly property bool available: root.canSwitch && !root.candidate && modelData.status.value === "unloaded"
            Accessible.role: available ? Accessible.Button : Accessible.StaticText
            Accessible.name: modelData.id + " " + modelData.status.value
            Accessible.onPressAction: if (available) root.selectModel(modelData.id)
            Keys.onReturnPressed: root.selectModel(modelData.id)
            Keys.onSpacePressed: root.selectModel(modelData.id)
            color: Qt.alpha(Commons.Color.accent, tap.pressed ? 0.32 : selected ? 0.2 : tap.containsMouse ? 0.15 : 0.05)
            border.color: activeFocus || selected ? Commons.Color.accent : "transparent"
            Text {
              anchors.centerIn: parent
              width: parent.width - Style.space(16)
              textFormat: Text.PlainText
              elide: Text.ElideMiddle
              text: (choice.loading ? strings.t("model.loading") : choice.selected ? "✓ " : "") + choice.modelData.id
              color: choice.selected ? Commons.Color.accent : Commons.Color.popups.text
              opacity: choice.available || choice.selected || choice.loading ? 1 : 0.55
              font.family: Style.font.family
              font.pixelSize: Style.font.body
            }
            MouseArea {
              id: tap
              enabled: choice.available
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.selectModel(choice.modelData.id)
            }
          }
        }
        Column {
          visible: root.candidate !== ""
          width: parent.width
          spacing: Style.space(6)
          Keys.onEscapePressed: root.candidate = ""
          Text {
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            color: Commons.Color.popups.text
            text: strings.t("model.confirm").arg(root.candidate)
          }
          Row {
            spacing: Style.space(8)
            Button {
              id: cancelSwitch
              text: strings.t("model.cancel")
              onClicked: root.candidate = ""
            }
            Button {
              text: strings.t("model.switch")
              enabled: root.canSwitch && !modelProc.running
              onClicked: root.confirmSwitch()
            }
          }
        }
        Text {
          id: modelNotice
          visible: text !== ""
          text: root.modelError
          textFormat: Text.PlainText
          color: Commons.Color.urgent
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          width: parent.width
          wrapMode: Text.Wrap
        }
      }

      // now
      SectionTitle { label: strings.t("section.now"); visible: root.reachable }
      KV {
        visible: root.busy
        label: strings.t("label.speed")
        value: root.fmt(root.liveTokS, 1) + " tok/s"
      }
      KV {
        visible: root.busy && String(root.live.phase || "") !== ""
        label: strings.t("label.phase")
        value: String(root.live.phase || "")
      }
      KV {
        visible: root.busy && Number(root.live.generated) > 0
        label: strings.t("label.generated")
        value: root.fmt(root.live.generated) + " tok · " + root.fmt(root.live.elapsed_s, 1) + " s"
      }
      KV {
        visible: root.reachable && (root.busy || root.queued > 0)
        label: strings.t("label.queue")
        value: root.fmt(root.queued) + " · " + strings.t("label.slots") + " "
          + root.fmt(root.live.slots ? root.live.slots.active : 0) + "/"
          + root.fmt(root.live.slots ? root.live.slots.total : 0)
      }

      Column {
        id: speedChart
        visible: root.reachable && root.speedHistory.length > 0
        width: parent.width
        spacing: Style.space(3)

        readonly property real peak: {
          var m = 0
          for (var i = 0; i < root.speedHistory.length; ++i)
            m = Math.max(m, Number(root.speedHistory[i]) || 0)
          return m
        }

        Row {
          id: titleRow
          width: parent.width
          spacing: Style.space(6)
          SectionTitle { id: chartTitle; label: strings.t("section.speedHistory") }
          Item {
            width: Math.max(0, titleRow.width - chartTitle.implicitWidth - peakText.implicitWidth - 2 * titleRow.spacing)
            height: 1
          }
          Text {
            id: peakText
            text: speedChart.peak > 0 ? strings.t("value.max").arg(root.fmt(speedChart.peak)) + " tok/s" : ""
            textFormat: Text.PlainText
            color: Qt.alpha(Commons.Color.popups.text, 0.45)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }

        Sparkline {
          width: parent.width
          height: Style.space(44)
          values: root.speedHistory
          peak: speedChart.peak
        }
      }

      // gpu
      SectionTitle { label: strings.t("section.gpu"); visible: root.reachable && root.gpu !== null }
      KV {
        visible: root.reachable && root.gpu !== null
        label: strings.t("label.load")
        value: root.gpu !== null ? root.fmt(root.gpu.util) + " %" : ""
      }
      KV {
        visible: root.reachable && root.gpu !== null && Number(root.gpu.mem_total) > 0
        label: strings.t("label.vram")
        value: root.gpu !== null && Number(root.gpu.mem_total) > 0
          ? root.gib(root.gpu.mem_used) + " / " + root.gib(root.gpu.mem_total) + " GiB · "
            + root.fmt(Number(root.gpu.mem_used) / Number(root.gpu.mem_total) * 100) + " %"
          : ""
      }
      KV {
        visible: root.reachable && root.gpu !== null && Number(root.gpu.temp) > 0
        label: strings.t("label.temp")
        value: root.gpu !== null && Number(root.gpu.temp) > 0 ? root.fmt(root.gpu.temp) + " °C" : ""
      }
      KV {
        visible: root.reachable && root.gpu !== null && Number(root.gpu.power) > 0
        label: strings.t("label.power")
        value: root.gpu !== null && Number(root.gpu.power) > 0
          ? root.fmt(root.gpu.power) + (Number(root.gpu.power_limit) > 0
            ? " / " + root.fmt(root.gpu.power_limit) + " W" : " W")
          : ""
      }

      // experts
      SectionTitle {
        label: strings.t("section.experts")
        visible: root.reachable && Number(root.engine.expert_total) > 0
      }
      KV {
        visible: root.reachable && Number(root.engine.expert_total) > 0
        label: strings.t("label.cache")
        value: root.fmt(root.engine.expert_slots) + " / " + root.fmt(root.engine.expert_total)
          + " (" + root.fmt(Number(root.engine.expert_slots) / Number(root.engine.expert_total) * 100) + " %)"
      }
      KV {
        visible: root.reachable && Number(root.engine.ram_experts_mib) > 0
        label: strings.t("label.ramExperts")
        value: root.fmt(Number(root.engine.ram_experts_mib) / 1024, 1) + " GiB"
      }
      // last request
      SectionTitle { label: strings.t("section.last"); visible: root.reachable && root.lastRequest !== null }
      KV {
        visible: root.reachable && root.lastRequest !== null
        label: strings.t("label.output")
        value: root.lastRequest !== null
          ? root.fmt(root.lastRequest.output_tokens) + " tok · "
            + root.fmt(root.lastRequest.decode_tok_s, 1) + " tok/s"
          : ""
      }
      KV {
        visible: root.reachable && root.lastRequest !== null && root.lastRequest.hit_rate !== null
        label: strings.t("label.hit")
        value: root.lastRequest !== null && root.lastRequest.hit_rate !== null
          ? root.fmt(Number(root.lastRequest.hit_rate) * 100) + " %"
          : ""
      }
      KV {
        visible: root.reachable && root.lastRequest !== null && Number(root.lastRequest.ttft_s) > 0
        label: strings.t("label.ttft")
        value: root.lastRequest !== null && Number(root.lastRequest.ttft_s) > 0
          ? root.fmt(root.lastRequest.ttft_s, 2) + " s"
          : ""
      }

      // totals
      SectionTitle { label: strings.t("section.totals"); visible: root.reachable }
      KV {
        visible: root.reachable
        label: strings.t("label.requests")
        value: root.fmt(root.totals.requests)
      }
      KV {
        visible: root.reachable
        label: strings.t("label.written")
        value: root.fmt(root.totals.written)
      }
      KV {
        visible: root.reachable
        label: strings.t("label.uptime")
        value: root.uptimeText()
      }

      // offline: point at the settings
      Text {
        visible: !root.reachable && !root.settingsOpen
        textFormat: Text.PlainText
        text: strings.t("hint.offline")
        color: Commons.Color.accent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.underline: offlineHint.hot
        wrapMode: Text.WordWrap
        width: parent.width
        MouseArea {
          id: offlineHint
          anchors.fill: parent
          hoverEnabled: true
          property bool hot: false
          cursorShape: Qt.PointingHandCursor
          onEntered: offlineHint.hot = true
          onExited: offlineHint.hot = false
          onClicked: root.settingsOpen = true
        }
      }

      // settings
      Item { width: 1; height: Style.space(2); visible: root.settingsOpen }
      SectionTitle { label: strings.t("section.settings"); visible: root.settingsOpen }
      TextField {
        id: hostField
        visible: root.settingsOpen
        width: parent.width
        placeholderText: strings.t("placeholder.host")
        onAccepted: root.saveSettings()
      }
      Row {
        visible: root.settingsOpen
        width: parent.width
        spacing: Style.space(8)
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(3)
          SectionTitle { label: strings.t("label.port") }
          TextField {
            id: portField
            width: parent.width
            onAccepted: root.saveSettings()
          }
        }
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(3)
          SectionTitle { label: strings.t("label.refresh") }
          TextField {
            id: refreshField
            width: parent.width
            onAccepted: root.saveSettings()
          }
        }
      }
      Button {
        visible: root.settingsOpen
        text: strings.t("action.save")
        onClicked: root.saveSettings()
      }
      Text {
        visible: root.settingsOpen && root.settingsError !== ""
        textFormat: Text.PlainText
        text: root.settingsError
        color: Commons.Color.urgent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
        width: parent.width
      }
    }
  }
}