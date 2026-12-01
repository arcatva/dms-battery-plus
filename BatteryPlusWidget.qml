import QtQuick
import Quickshell
import Quickshell.Services.UPower
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins
import qs.DCommon.Widgets

PluginComponent {
    id: root

    layerNamespacePlugin: "battery-plus"

    readonly property string pid: "batteryPlus"

    // ── State ──

    property int timespanHours: SettingsData.getPluginSetting(pid, "timespanHours", 12)
    property var chargeSamples: []
    property real voltage: 0
    property bool loading: false

    // unique per instance — a shared debounce id would route results to only one instance
    readonly property string procId: pid + ".refresh." + Math.random().toString(36).slice(2)

    function setTimespan(hours) {
        timespanHours = hours
        SettingsData.setPluginSetting(pid, "timespanHours", hours)
    }

    // ── Data: UPower history over D-Bus (the root-only files under
    //    /var/lib/upower are not needed; GetHistory is user-accessible).
    //    Results are shared across instances (bar pill, CC, per-screen) via
    //    PluginService global vars, so opening the control center renders
    //    from cache instead of each instance spawning its own fetch. ──

    function loadFromGlobal() {
        const cached = PluginService.getGlobalVar(pid, "state", null)
        if (cached) {
            chargeSamples = cached.samples || []
            voltage = cached.voltage || 0
        }
    }

    Connections {
        target: PluginService
        function onGlobalVarChanged(changedPluginId, varName) {
            if (changedPluginId === root.pid && varName === "state")
                root.loadFromGlobal()
        }
    }

    function refreshIfStale() {
        const cached = PluginService.getGlobalVar(pid, "state", null)
        if (cached && Date.now() / 1000 - (cached.fetchedAt || 0) < 60) {
            loadFromGlobal()
            return
        }
        refresh()
    }

    function refresh() {
        // cold start: several instances land here together — let one fetch
        const startedAt = PluginService.getGlobalVar(pid, "fetchStartedAt", 0)
        const nowS = Date.now() / 1000
        if (nowS - startedAt < 10)
            return
        PluginService.setGlobalVar(pid, "fetchStartedAt", nowS)
        loading = true
        const cmd = "dev=$(upower -e | grep -m1 -i bat); [ -n \"$dev\" ] || exit 1; "
            + "gdbus call --system --dest org.freedesktop.UPower --object-path \"$dev\" --method org.freedesktop.UPower.Device.GetHistory charge 86400 288; "
            + "echo '===VOLT==='; "
            + "cat /sys/class/power_supply/BAT*/voltage_now 2>/dev/null | head -1"
        Proc.runCommand(procId, ["sh", "-c", cmd], function(stdout, exit) {
            if (root === null)
                return
            root.loading = false
            if (exit !== 0)
                return
            root.parseOutput(stdout)
        }, 50)
    }

    function parseOutput(output) {
        const voltIdx = output.indexOf("===VOLT===")
        if (voltIdx < 0)
            return
        const rx = /\((?:uint32 )?(\d{6,12}), ([0-9.]+), (?:uint32 )?(\d+)\)/g
        const text = output.substring(0, voltIdx)
        let list = []
        let m
        while ((m = rx.exec(text)) !== null) {
            const v = parseFloat(m[2])
            if (v <= 0)
                continue
            list.push({
                "t": parseInt(m[1]),
                "v": Math.min(100, v),
                "s": parseInt(m[3])
            })
        }
        list.sort((a, b) => a.t - b.t)
        chargeSamples = list
        const uv = parseInt(output.substring(voltIdx + 10).trim())
        voltage = isNaN(uv) ? 0 : uv / 1000000
        PluginService.setGlobalVar(pid, "state", {
            "samples": list,
            "voltage": voltage,
            "fetchedAt": Date.now() / 1000
        })
    }

    Timer {
        interval: 300000
        repeat: true
        running: true
        onTriggered: root.refreshIfStale()
    }

    Component.onCompleted: {
        loadFromGlobal()
        refreshIfStale()
    }

    // ── Derived stats ──

    // Average discharge power over the displayed window, from charge history + pack capacity
    readonly property real avgDrainW: {
        const cap = BatteryService.batteryCapacity
        if (cap <= 0 || chargeSamples.length < 2)
            return 0
        const t0 = Math.floor(Date.now() / 1000) - timespanHours * 3600
        let pct = 0
        let secs = 0
        for (let i = 1; i < chargeSamples.length; i++) {
            const a = chargeSamples[i - 1]
            const b = chargeSamples[i]
            if (b.t < t0 || b.s !== 2 || a.s !== 2)
                continue
            const dt = b.t - a.t
            if (dt <= 0 || dt > 1200 || a.v <= b.v)
                continue
            pct += a.v - b.v
            secs += dt
        }
        if (secs < 600)
            return 0
        return (pct / 100 * cap) / (secs / 3600)
    }

    // Estimated runtime on a full charge, from the measured average drain
    readonly property real fullChargeRuntimeH: {
        if (avgDrainW <= 0 || BatteryService.batteryCapacity <= 0)
            return 0
        return BatteryService.batteryCapacity / avgDrainW
    }

    function formatH(hours) {
        let h = Math.floor(hours)
        let m = Math.round((hours - h) * 60)
        if (m === 60) {
            h++
            m = 0
        }
        return h > 0 ? `${h}h ${m}m` : `${m}m`
    }

    // Usage since the battery was last unplugged (walk discharge samples back from now)
    readonly property string sinceUnplugLine: {
        if (BatteryService.isCharging || BatteryService.isPluggedIn)
            return ""
        const cs = chargeSamples
        if (cs.length < 2)
            return ""
        let i = cs.length - 1
        while (i > 0 && cs[i - 1].s === 2)
            i--
        const start = cs[i]
        const now = Math.floor(Date.now() / 1000)
        const dur = now - start.t
        if (dur < 300 || dur > 86400)
            return ""
        const used = Math.round(start.v - BatteryService.batteryLevel)
        if (used < 1)
            return ""
        return `Used ${used}% in ${formatH(dur / 3600)} on battery`
    }

    readonly property string statusLine: `${Math.round(BatteryService.batteryLevel)}% · ${BatteryService.batteryStatus}`

    readonly property color stateColor: {
        if (BatteryService.isLowBattery && !BatteryService.isCharging)
            return Theme.error
        if (BatteryService.isCharging || BatteryService.isPluggedIn)
            return Theme.primary
        return Theme.surfaceText
    }

    // ── Chart: phone-style charge history with hover readouts ──

    component BatteryChart: Item {
        id: chart

        required property var widget

        readonly property real padL: 6
        readonly property real padR: 12
        readonly property real padT: 16
        readonly property real padB: 22

        // samples older than this many seconds apart are treated as a recording gap
        readonly property int gapS: 1200

        property bool hoverVisible: false
        property real hoverX: 0
        property real hoverY: 0
        property string hoverLabel: ""
        property bool hoverCharging: false

        function isChargingState(s) {
            return s === 1 || s === 4 || s === 5
        }

        function updateHover(mx) {
            const cw = width - padL - padR
            const ch = height - padT - padB
            if (cw <= 0 || widget.chargeSamples.length === 0) {
                hoverVisible = false
                return
            }
            const now = Math.floor(Date.now() / 1000)
            const span = widget.timespanHours * 3600
            const t0 = now - span
            const t = t0 + (mx - padL) / cw * span
            let best = null
            let bd = Number.MAX_VALUE
            // unlike the paint path, exclude the pre-window buffer samples —
            // snapping to them would pin the dot at the left edge with an
            // out-of-window timestamp
            const all = widget.chargeSamples
            for (let i = 0; i < all.length; i++) {
                if (all[i].t < t0)
                    continue
                const d = Math.abs(all[i].t - t)
                if (d < bd) {
                    bd = d
                    best = all[i]
                }
            }
            if (!best || bd > span / 8) {
                hoverVisible = false
                return
            }
            hoverX = Math.min(Math.max(padL + (best.t - t0) / span * cw, padL), padL + cw)
            hoverY = padT + (100 - best.v) / 100 * ch
            hoverLabel = Qt.formatTime(new Date(best.t * 1000), "hh:mm") + " · " + Math.round(best.v) + "%"
            hoverCharging = isChargingState(best.s)
            hoverVisible = true
        }

        Canvas {
            id: canvas
            anchors.fill: parent
            renderStrategy: Canvas.Threaded

            onPaint: {
                const ctx = getContext("2d")
                ctx.reset()
                const padL = chart.padL
                const padR = chart.padR
                const padT = chart.padT
                const padB = chart.padB
                const cw = width - padL - padR
                const ch = height - padT - padB
                if (cw <= 0 || ch <= 0)
                    return

                const now = Math.floor(Date.now() / 1000)
                const span = chart.widget.timespanHours * 3600
                const t0 = now - span
                const X = t => padL + (t - t0) / span * cw
                const Y = v => padT + (100 - v) / 100 * ch

                const all = chart.widget.chargeSamples
                let pts = []
                for (let i = 0; i < all.length; i++) {
                    if (all[i].t >= t0 - 3600)
                        pts.push(all[i])
                }

                // soft grid: hairlines with labels floating above them
                const gridColor = Qt.rgba(Theme.outline.r, Theme.outline.g, Theme.outline.b, 0.10)
                const labelColor = Theme.withAlpha(Theme.surfaceVariantText, 0.8)
                ctx.lineWidth = 1
                ctx.strokeStyle = gridColor
                ctx.font = "9px sans-serif"
                ctx.fillStyle = labelColor
                ctx.textAlign = "left"
                ctx.textBaseline = "bottom"
                for (const v of [0, 50, 100]) {
                    ctx.beginPath()
                    ctx.moveTo(padL, Y(v))
                    ctx.lineTo(padL + cw, Y(v))
                    ctx.stroke()
                    ctx.fillText(v + "%", padL, Y(v) - 2)
                }

                // time ticks on round hours so labels never show odd minutes
                ctx.textBaseline = "top"
                ctx.textAlign = "center"
                const stepS = (chart.widget.timespanHours <= 12 ? 3 : 6) * 3600
                const d0 = new Date(t0 * 1000)
                const dayStart = new Date(d0.getFullYear(), d0.getMonth(), d0.getDate()).getTime() / 1000
                for (let tick = dayStart + Math.ceil((t0 - dayStart) / stepS) * stepS; tick <= now; tick += stepS) {
                    const x = X(tick)
                    if (x < padL + 18 || x > padL + cw - 18)
                        continue
                    ctx.strokeStyle = gridColor
                    ctx.beginPath()
                    ctx.moveTo(x, padT)
                    ctx.lineTo(x, padT + ch)
                    ctx.stroke()
                    ctx.fillText(Qt.formatTime(new Date(tick * 1000), "hh:mm"), x, padT + ch + 6)
                }

                if (pts.length < 2)
                    return

                // split into runs at recording gaps
                let runs = []
                let run = [pts[0]]
                for (let i = 1; i < pts.length; i++) {
                    if (pts[i].t - pts[i - 1].t > chart.gapS) {
                        runs.push(run)
                        run = []
                    }
                    run.push(pts[i])
                }
                runs.push(run)

                ctx.save()
                ctx.beginPath()
                ctx.rect(padL, padT, cw, ch)
                ctx.clip()

                const dischargeCol = Theme.primary
                const chargeCol = Theme.success
                const grad = ctx.createLinearGradient(0, padT, 0, padT + ch)
                grad.addColorStop(0, Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.20))
                grad.addColorStop(1, Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.0))

                // smooth path through points using quadratic midpoints
                function tracePath(rp) {
                    ctx.moveTo(X(rp[0].t), Y(rp[0].v))
                    if (rp.length === 2) {
                        ctx.lineTo(X(rp[1].t), Y(rp[1].v))
                        return
                    }
                    for (let i = 1; i < rp.length - 1; i++) {
                        const xc = (X(rp[i].t) + X(rp[i + 1].t)) / 2
                        const yc = (Y(rp[i].v) + Y(rp[i + 1].v)) / 2
                        ctx.quadraticCurveTo(X(rp[i].t), Y(rp[i].v), xc, yc)
                    }
                    ctx.lineTo(X(rp[rp.length - 1].t), Y(rp[rp.length - 1].v))
                }

                for (let r = 0; r < runs.length; r++) {
                    const rp = runs[r]
                    if (rp.length < 2)
                        continue

                    // fill only runs wide enough to read as area, not bars
                    if (X(rp[rp.length - 1].t) - X(rp[0].t) >= 8) {
                        ctx.beginPath()
                        tracePath(rp)
                        ctx.lineTo(X(rp[rp.length - 1].t), padT + ch)
                        ctx.lineTo(X(rp[0].t), padT + ch)
                        ctx.closePath()
                        ctx.fillStyle = grad
                        ctx.fill()
                    }

                    // stroke in sub-segments so charging spans get their own color
                    ctx.lineWidth = 2.5
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    let i = 1
                    while (i < rp.length) {
                        const charging = chart.isChargingState(rp[i].s)
                        let seg = [rp[i - 1]]
                        while (i < rp.length && chart.isChargingState(rp[i].s) === charging) {
                            seg.push(rp[i])
                            i++
                        }
                        ctx.beginPath()
                        tracePath(seg)
                        ctx.strokeStyle = charging ? chargeCol : dischargeCol
                        ctx.stroke()
                    }
                }

                // faint connectors across recording gaps
                ctx.setLineDash([2, 5])
                ctx.lineWidth = 1
                ctx.strokeStyle = Qt.rgba(Theme.outline.r, Theme.outline.g, Theme.outline.b, 0.35)
                for (let r = 1; r < runs.length; r++) {
                    const a = runs[r - 1][runs[r - 1].length - 1]
                    const b = runs[r][0]
                    ctx.beginPath()
                    ctx.moveTo(X(a.t), Y(a.v))
                    ctx.lineTo(X(b.t), Y(b.v))
                    ctx.stroke()
                }
                ctx.setLineDash([])

                ctx.restore()

                // marker on the newest sample — drawn unclipped so it isn't cut at the edge
                const last = pts[pts.length - 1]
                if (now - last.t < chart.gapS) {
                    ctx.beginPath()
                    ctx.arc(Math.min(X(last.t), padL + cw), Y(last.v), 3.5, 0, Math.PI * 2)
                    ctx.fillStyle = chart.isChargingState(last.s) ? chargeCol : dischargeCol
                    ctx.fill()
                }
            }
        }

        StyledText {
            anchors.centerIn: parent
            visible: chart.widget.chargeSamples.length < 2 && !chart.widget.loading
            text: "No battery history yet"
            color: Theme.surfaceVariantText
            font.pixelSize: Theme.fontSizeSmall
        }

        // ── Hover overlay: guide line, snapped dot, tooltip ──

        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
            onPositionChanged: mouse => chart.updateHover(mouse.x)
            onExited: chart.hoverVisible = false
        }

        Rectangle {
            visible: chart.hoverVisible
            x: chart.hoverX
            y: chart.padT
            width: 1
            height: chart.height - chart.padT - chart.padB
            color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.35)
        }

        Rectangle {
            visible: chart.hoverVisible
            x: chart.hoverX - width / 2
            y: chart.hoverY - height / 2
            width: 10
            height: 10
            radius: 5
            color: chart.hoverCharging ? Theme.success : Theme.primary
            border.color: Theme.surfaceContainerHigh
            border.width: 2
        }

        Rectangle {
            visible: chart.hoverVisible
            x: Math.min(Math.max(chart.hoverX - width / 2, 0), chart.width - width)
            y: chart.hoverY - height - 12 < 0 ? chart.hoverY + 12 : chart.hoverY - height - 12
            width: tipText.implicitWidth + Theme.spacingM * 2
            height: tipText.implicitHeight + Theme.spacingS * 2
            radius: Theme.cornerRadius
            color: Theme.surfaceContainerHighest
            border.color: Theme.outlineLight
            border.width: 1

            StyledText {
                id: tipText
                anchors.centerIn: parent
                text: chart.hoverLabel
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceText
            }
        }

        Connections {
            target: chart.widget
            function onChargeSamplesChanged() { canvas.requestPaint() }
            function onTimespanHoursChanged() { canvas.requestPaint() }
        }

        Connections {
            target: Theme
            function onPrimaryChanged() { canvas.requestPaint() }
            function onIsLightModeChanged() { canvas.requestPaint() }
        }

        // keep the "now" edge fresh while the chart is on screen
        Timer {
            interval: 60000
            repeat: true
            running: canvas.visible
            onTriggered: canvas.requestPaint()
        }

        Component.onCompleted: canvas.requestPaint()
    }

    // ── Panel: header, stat tiles, power profiles, history chart.
    //    Shared between the control center detail and the bar popout. ──

    component BatteryPanel: Item {
        id: panel

        required property var widget
        property bool inPopout: false

        // matches DMS conventions: popout cards use nestedSurface without border
        // (BatteryPopout), CC detail cards use surfaceLight on a nestedSurface base
        // (BatteryDetail)
        readonly property color tileColor: inPopout ? Theme.nestedSurface : Theme.surfaceLight
        readonly property int tileBorderWidth: inPopout ? 0 : 1

        implicitHeight: panelColumn.implicitHeight + Theme.spacingL + 170

        function isActiveProfile(profile) {
            if (typeof PowerProfiles === "undefined")
                return false
            return PowerProfiles.profile === profile
        }

        function setProfile(profile) {
            if (typeof PowerProfiles === "undefined") {
                ToastService.showError("power-profiles-daemon not available")
                return
            }
            PowerProfiles.profile = profile
            if (PowerProfiles.profile !== profile)
                ToastService.showError("Failed to set power profile")
        }

        Column {
            id: panelColumn
            width: parent.width
            spacing: Theme.spacingL

            Row {
                id: headerRow
                width: parent.width
                spacing: Theme.spacingM

                DIcon {
                    name: BatteryService.getBatteryIcon()
                    size: Theme.iconSizeLarge
                    color: panel.widget.stateColor
                    anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                    spacing: Theme.spacingXS
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Theme.iconSizeLarge - Theme.spacingM

                    Row {
                        spacing: Theme.spacingS

                        StyledText {
                            text: `${BatteryService.batteryLevel}%`
                            font.pixelSize: Theme.fontSizeXLarge
                            color: panel.widget.stateColor
                            font.weight: Font.Bold
                        }

                        StyledText {
                            text: BatteryService.batteryStatus
                            font.pixelSize: Theme.fontSizeLarge
                            color: panel.widget.stateColor
                            font.weight: Font.Medium
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    StyledText {
                        text: {
                            const time = BatteryService.formatTimeRemaining()
                            if (time === "Unknown")
                                return ""
                            return BatteryService.isCharging
                                ? "Time until full: " + time
                                : "Time remaining: " + time
                        }
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceTextMedium
                        visible: text.length > 0
                        elide: Text.ElideRight
                        width: parent.width
                    }

                    StyledText {
                        text: panel.widget.sinceUnplugLine
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceTextMedium
                        visible: text.length > 0
                        elide: Text.ElideRight
                        width: parent.width
                    }
                }
            }

            Grid {
                id: statsGrid
                width: parent.width
                columns: 3
                columnSpacing: Theme.spacingS
                rowSpacing: Theme.spacingS

                Repeater {
                    id: statsRepeater
                    model: {
                        let tiles = [
                            { "label": "Health", "value": BatteryService.batteryHealth },
                            { "label": "Capacity", "value": BatteryService.batteryCapacity > 0 ? BatteryService.batteryCapacity.toFixed(1) + " Wh" : "N/A" },
                            { "label": "Energy", "value": BatteryService.batteryEnergy > 0 ? BatteryService.batteryEnergy.toFixed(1) + " Wh" : "N/A" }
                        ]
                        if (panel.widget.voltage > 0)
                            tiles.push({ "label": "Voltage", "value": panel.widget.voltage.toFixed(1) + " V" })
                        if (panel.widget.avgDrainW > 0)
                            tiles.push({ "label": "Avg drain", "value": panel.widget.avgDrainW.toFixed(1) + " W" })
                        if (panel.widget.fullChargeRuntimeH > 0)
                            tiles.push({ "label": "Est. runtime", "value": panel.widget.formatH(panel.widget.fullChargeRuntimeH) })
                        return tiles
                    }

                    delegate: StyledRect {
                        required property var modelData
                        width: (statsGrid.width - Theme.spacingS * 2) / 3
                        height: 52
                        radius: Theme.cornerRadius
                        color: panel.tileColor
                        border.color: Theme.outlineLight
                        border.width: panel.tileBorderWidth

                        Column {
                            anchors.centerIn: parent
                            spacing: 2

                            StyledText {
                                text: modelData.label
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.primary
                                font.weight: Font.Medium
                                anchors.horizontalCenter: parent.horizontalCenter
                            }

                            StyledText {
                                text: modelData.value
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.surfaceText
                                font.weight: Font.Bold
                                anchors.horizontalCenter: parent.horizontalCenter
                            }
                        }
                    }
                }
            }

            Item {
                id: profileRow
                width: parent.width
                height: profileGroup.implicitHeight
                visible: profileGroup.profileModel.length > 0

                StyledText {
                    text: "Profile"
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceTextMedium
                    font.weight: Font.Medium
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                }

                DButtonGroup {
                    id: profileGroup
                    anchors.right: parent.right

                    property var profileModel: (typeof PowerProfiles !== "undefined")
                        ? [PowerProfile.PowerSaver, PowerProfile.Balanced].concat(PowerProfiles.hasPerformanceProfile ? [PowerProfile.Performance] : [])
                        : []

                    buttonHeight: 28
                    textSize: Theme.fontSizeSmall
                    checkEnabled: false
                    buttonPadding: Theme.spacingM
                    minButtonWidth: 0

                    model: profileModel.map(profile => Theme.getPowerProfileLabel(profile))
                    currentIndex: profileModel.findIndex(profile => panel.isActiveProfile(profile))
                    selectionMode: "single"
                    onSelectionChanged: (index, selected) => {
                        if (selected)
                            panel.setProfile(profileModel[index])
                    }
                }
            }

            Item {
                id: historyRow
                width: parent.width
                height: historyGroup.implicitHeight

                StyledText {
                    text: "History"
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceTextMedium
                    font.weight: Font.Medium
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                }

                DButtonGroup {
                    id: historyGroup
                    anchors.right: parent.right

                    readonly property var spans: [12, 24]

                    buttonHeight: 28
                    textSize: Theme.fontSizeSmall
                    checkEnabled: false
                    buttonPadding: Theme.spacingM
                    minButtonWidth: 0
                    model: spans.map(h => h + "h")
                    currentIndex: spans.indexOf(panel.widget.timespanHours)
                    selectionMode: "single"
                    onSelectionChanged: (index, selected) => {
                        if (selected)
                            panel.widget.setTimespan(spans[index])
                    }
                }
            }
        }

        StyledRect {
            anchors.top: panelColumn.bottom
            anchors.topMargin: Theme.spacingL
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            radius: Theme.cornerRadius
            color: panel.tileColor
            border.color: Theme.outlineLight
            border.width: panel.tileBorderWidth

            BatteryChart {
                anchors.fill: parent
                anchors.margins: Theme.spacingS
                widget: panel.widget
            }
        }
    }

    // ── Bar pill (mirrors the built-in Battery widget) ──

    readonly property color pillIconColor: {
        if (!BatteryService.batteryAvailable)
            return Theme.widgetIconColor
        if (BatteryService.isLowBattery && !BatteryService.isCharging)
            return Theme.error
        if (BatteryService.isCharging || BatteryService.isPluggedIn)
            return Theme.primary
        return Theme.widgetIconColor
    }

    horizontalBarPill: Component {
        Item {
            implicitWidth: hRow.implicitWidth
            implicitHeight: hRow.implicitHeight

            Row {
                id: hRow
                anchors.centerIn: parent
                spacing: 2

                DIcon {
                    name: BatteryService.getBatteryIcon()
                    size: root.iconSize
                    color: root.pillIconColor
                    anchors.verticalCenter: parent.verticalCenter
                }

                StyledText {
                    text: `${BatteryService.batteryLevel}%`
                    font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                    color: Theme.widgetTextColor
                    visible: BatteryService.batteryAvailable
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }

    verticalBarPill: Component {
        Item {
            implicitWidth: vCol.implicitWidth
            implicitHeight: vCol.implicitHeight

            Column {
                id: vCol
                anchors.centerIn: parent
                spacing: 1

                DIcon {
                    name: BatteryService.getBatteryIcon()
                    size: root.iconSize
                    color: root.pillIconColor
                    anchors.horizontalCenter: parent.horizontalCenter
                }

                StyledText {
                    text: BatteryService.batteryLevel.toString()
                    font.pixelSize: Theme.barTextSize(root.barThickness, root.barConfig?.fontScale, root.barConfig?.maximizeWidgetText)
                    color: Theme.widgetTextColor
                    visible: BatteryService.batteryAvailable
                    anchors.horizontalCenter: parent.horizontalCenter
                }
            }
        }
    }

    // ── Control center ──

    ccWidgetIcon: BatteryService.getBatteryIcon()
    ccWidgetPrimaryText: "Battery"
    ccWidgetSecondaryText: root.statusLine
    ccWidgetIsActive: BatteryService.isCharging

    onCcWidgetToggled: root.refresh()

    ccDetailContent: Component {
        Rectangle {
            width: parent.width
            // hug content like the built-in detail cards; only fill when space is short
            height: Math.min(parent.height, panelLoader.implicitHeight + Theme.spacingL * 2)
            radius: Theme.cornerRadius
            color: Theme.nestedSurface
            border.color: Theme.outlineMedium
            border.width: Theme.layerOutlineWidth

            BatteryPanel {
                id: panelLoader
                anchors.fill: parent
                anchors.margins: Theme.spacingL
                widget: root
            }
        }
    }

    ccDetailHeight: 540

    // ── Popout ──

    popoutContent: Component {
        // empty headerText hides PopoutComponent's whole header row including
        // its close button, so the panel starts at the top and we draw our own
        PopoutComponent {
            id: popout
            headerText: ""

            Item {
                width: parent.width
                implicitHeight: root.popoutHeight - Theme.spacingL

                BatteryPanel {
                    anchors.fill: parent
                    anchors.margins: Theme.spacingM
                    anchors.bottomMargin: Theme.spacingS
                    widget: root
                    inPopout: true
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.topMargin: Theme.spacingM
                    anchors.rightMargin: Theme.spacingM
                    width: 32
                    height: 32
                    radius: 16
                    color: popoutCloseArea.containsMouse ? Theme.errorHover : "transparent"

                    DIcon {
                        anchors.centerIn: parent
                        name: "close"
                        size: Theme.iconSize - 4
                        color: popoutCloseArea.containsMouse ? Theme.error : Theme.surfaceText
                    }

                    MouseArea {
                        id: popoutCloseArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPressed: {
                            if (popout.closePopout)
                                popout.closePopout()
                        }
                    }
                }
            }
        }
    }

    popoutWidth: 480
    popoutHeight: 560
}
