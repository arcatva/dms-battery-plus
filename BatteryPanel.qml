import QtQuick
import Quickshell.Services.UPower
import qs.Common
import qs.Services
import qs.Widgets

// The full battery panel: header, stat tiles, power profiles, history chart.
// Shared between the control center detail and the bar popout.
Item {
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

            DankIcon {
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

            DankButtonGroup {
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

            DankButtonGroup {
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
