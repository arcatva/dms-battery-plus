import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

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
    //    /var/lib/upower are not needed; GetHistory is user-accessible) ──

    function refresh() {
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
    }

    Timer {
        interval: 300000
        repeat: true
        running: true
        onTriggered: root.refresh()
    }

    Component.onCompleted: refresh()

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
        const h = Math.floor(hours)
        const m = Math.round((hours - h) * 60)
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

                DankIcon {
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

                DankIcon {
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

            Loader {
                id: panelLoader
                anchors.fill: parent
                anchors.margins: Theme.spacingL
                // Qt.resolvedUrl sidesteps the cache-busting query string DMS
                // appends to the root component URL, which breaks implicit
                // same-directory type resolution
                Component.onCompleted: setSource(Qt.resolvedUrl("BatteryPanel.qml"), { "widget": root })
            }
        }
    }

    ccDetailHeight: 540

    // ── Popout ──

    popoutContent: Component {
        PopoutComponent {
            id: popout
            headerText: ""
            showCloseButton: true

            Item {
                width: parent.width
                implicitHeight: root.popoutHeight - popout.headerHeight - popout.detailsHeight - Theme.spacingL

                Loader {
                    anchors.fill: parent
                    Component.onCompleted: setSource(Qt.resolvedUrl("BatteryPanel.qml"), { "widget": root, "inPopout": true })
                }
            }
        }
    }

    popoutWidth: 480
    popoutHeight: 560
}
