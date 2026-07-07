import QtQuick
import qs.Common
import qs.Widgets

// Phone-style charge history chart drawn from UPower samples in theme colors.
// Discharge segments use Theme.primary, charging segments Theme.success;
// recording gaps (suspend, upowerd restarts) become dashed connectors.
// Hovering snaps a dot to the nearest sample with a time · level tooltip.
Item {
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
        const all = widget.chargeSamples
        for (let i = 0; i < all.length; i++) {
            if (all[i].t < t0 - 3600)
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
