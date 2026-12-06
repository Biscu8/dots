import Quickshell
import Quickshell.Wayland
import Quickshell.Services.Pam
import Quickshell.Services.UPower
import Quickshell.Networking
import Quickshell.Services.Pipewire
import Quickshell.Services.Notifications
import Quickshell.Io
import QtQuick
import QtQuick.Layouts

import Niri

import "./wallpaper"

ShellRoot {
	id: shellRoot

	// Shared clock available to all panels and the lock screen
	SystemClock {
		id: clock
		precision: SystemClock.Minutes
	}
	Niri {
		id: niri
		Component.onCompleted: connect()

		onConnected: console.log("Connected to niri")
		onErrorOccurred: function(error) {
			console.error("Connection error:", error)
		}
	}

	// Shared brightness value (accessible from all panels)
	property string brightnessValue: "0%"

	// --- Layer 1: Background (wallpaper, one per screen) ---
	Variants {
		model: Quickshell.screens

		PanelWindow {
			required property var modelData
			screen: modelData

			visible: true
			WlrLayershell.layer: WlrLayer.Background
			color: "transparent"

			anchors {
				top: true
				bottom: true
				left: true
				right: true
			}

			Wallpaper { }
		}
	}

	// Brightness process (singleton, outside Variants)
	Process {
		id: brightnessProcess
		running: false
		command: [ "/usr/bin/brightnessctl", "-m" ]
		stdout: StdioCollector {
			onStreamFinished: {
				const text = this.text.split(",");
				console.log("[brightness] Process output:", this.text, "parsed text[3]:", text[3]);
				brightnessValue = text[3];
				console.log("[brightness] brightnessValue now:", brightnessValue);
				root.showStatus("Brightness \u00b7 " + brightnessValue);
			}
		}
	}

	// Brightness IpcHandler (singleton, outside Variants)
	IpcHandler {
		target: "brightness"
		function brightnessChanged(): void {
			brightnessProcess.running = true;
		}
	}

	// --- Layer 2: Notification panel (one per screen) ---
	Variants {
		model: Quickshell.screens

		PanelWindow {
			required property var modelData
			screen: modelData

			id: root

			visible: true

			WlrLayershell.layer: WlrLayer.Overlay

			anchors {
				top: true
				right: true
			}

			implicitWidth: 384
			implicitHeight: 64

			color: "transparent"

			// --------------------------------------------------
			// Status state
			// --------------------------------------------------

			property string statusText: ""
			property bool shown: false

			function showStatus(message) {
				statusText = message

				rootDismissTimer.stop()
				visible = true
				shown = true
				text.color = "#F3EBEEF3"
				text.font.family = "IBM Plex Sans"
				hideTimer.interval = 6000
				hideTimer.restart()
			}

			function showUrgent(message) {
				statusText = message

				rootDismissTimer.stop()
				visible = true
				shown = true
				hideTimer.interval = 12000
				text.color = "#F3FAF289"
				text.font.family = "IBM Plex Sans Bold"
				hideTimer.restart()
			}

			Timer {
				id: hideTimer
				interval: 6000
				repeat: false

				onTriggered: {
					root.shown = false
					rootDismissTimer.restart()
					text.color = "#F3EBEEF3"
					text.font.family = "IBM Plex Sans"
					interval = 6000
				}
			}

			Timer {
				id: rootDismissTimer
				interval: 350
				repeat: false
				onTriggered: {
					if (!root.shown)
						root.visible = false
				}
			}

			// --------------------------------------------------
			// Battery
			// --------------------------------------------------

			property int batteryReference: -1

			function updateBattery() {
				const battery = UPower.displayDevice

				if (!battery.ready)
					return

				const current = Math.round(battery.percentage * 100)

				if (batteryReference < 0) {
					batteryReference = current
					return
				}

				if (!UPower.onBattery) {
					batteryReference = current
					return
				}

				if (current % 10 === 0) {
					if (status.shown) {
						statusBat.text = "Battery \u00b7 " + current + " %"
					} else if (current <= 20) {
						showUrgent("Battery low \u00b7 " + current + " %")
					} else {
						showStatus("Battery \u00b7 " + current + " %")
					}
					batteryReference = current
				}
			}

			Connections {
				target: UPower.displayDevice

				function onReadyChanged() {
					root.updateBattery()
				}

				function onPercentageChanged() {
					root.updateBattery()
				}
			}

			Connections {
				target: UPower

				function onOnBatteryChanged() {
					root.batteryReference = -1
					root.updateBattery()

					root.showStatus(
						UPower.onBattery ? "Running on battery" : "Power connected"
					)
				}
			}

			// Network
			property var wifiDevice: {
				const devices = Networking.devices.values
				for (let i = 0; i < devices.length; i++) {
					if (devices[i].type === DeviceType.Wifi)
						return devices[i]
				}
				return null
			}

			function updateNetwork() {
				const device = root.wifiDevice
				if (device === null || !device.connected)
					return "No networks"

				const networks = device.networks.values
				for (let i = 0; i < networks.length; i++) {
					const network = networks[i]
					if (network.connected) {
						return network.name + " \u00b7 "
							+ Math.round(network.signalStrength * 100) + " %"
					}
				}
				return "No networks"
			}

			function refreshNetwork() {
				root.showStatus(root.updateNetwork())
			}

			Connections {
				target: root.wifiDevice

				function onConnectedChanged() {
					root.refreshNetwork()
				}
			}

			Component.onCompleted: root.refreshNetwork()

			// --------------------------------------------------
			// Audio
			// --------------------------------------------------

			property var audioSink: Pipewire.defaultAudioSink

			property real lastVolume: -1
			property var lastMuted: null

			PwObjectTracker {
				objects: [root.audioSink]
			}

			function syncAudioBaseline() {
				if (!audioSink || !audioSink.ready || !audioSink.audio)
					return

				lastVolume = audioSink.audio.volume
				lastMuted = audioSink.audio.muted
			}

			onAudioSinkChanged: {
				lastVolume = -1
				lastMuted = null
				syncAudioBaseline()
			}

			Connections {
				target: root.audioSink

				function onReadyChanged() {
					root.syncAudioBaseline()
				}
			}

			Connections {
				target: root.audioSink ? root.audioSink.audio : null

				function onVolumeChanged() {
					if (!root.audioSink || !root.audioSink.ready)
						return

					const current = root.audioSink.audio.volume

					if (root.lastVolume < 0) {
						root.lastVolume = current
						return
					}

					const previous = root.lastVolume
					root.lastVolume = current

					if (Math.abs(current - previous) < 0.005)
						return

					const direction = current > previous
						? "increased"
						: "decreased"

					root.showStatus(
						"Volume " + direction + " \u00b7 "
						+ Math.round(current * 100) + "%"
					)
				}

				function onMutedChanged() {
					if (!root.audioSink || !root.audioSink.ready)
						return

					const muted = root.audioSink.audio.muted

					if (root.lastMuted === null) {
						root.lastMuted = muted
						return
					}

					if (muted === root.lastMuted)
						return

					root.lastMuted = muted
					root.showStatus(muted ? "Audio muted" : "Audio unmuted")
				}
			}

			// --------------------------------------------------
			// Visuals
			// --------------------------------------------------

			Rectangle {
				id: widget

				anchors.fill: parent
				anchors.margins: 8

				transform: Translate {
					y: root.shown ? 0 : -root.implicitHeight
					Behavior on y {
						NumberAnimation {
							duration: 350
							easing.type: Easing.OutCubic
						}
					}
				}

				color: "#F3191C23"
				border.color: "#636C7D"
				border.width: 2
				radius: 8

				Text {
					id: text
					anchors.centerIn: parent

					width: parent.width - 24

					horizontalAlignment: Text.AlignHCenter
					verticalAlignment: Text.AlignVCenter

					color: "#F3EBEEF3"
					text: root.statusText
					font.pixelSize: 14
					font.family: "IBM Plex Sans"

					elide: Text.ElideRight
				}
			}

			// The panel is passive: clicks pass through its visible area.
			mask: Region {
				item: widget
				intersection: Intersection.Xor
			}

			// Notify on brightness value change
			Connections {
				target: shellRoot
				function onBrightnessValueChanged() {
					root.showStatus("Brightness \u00b7 " + brightnessValue)
				}
			}

		}
	}

	// --- Layer 3: Status panel (singleton) ---
	PanelWindow {
		id: status
		WlrLayershell.layer: WlrLayer.Overlay
		visible: false
		property bool shown: false
		color: "transparent"

		implicitWidth: content.implicitWidth + 64
		implicitHeight: content.implicitHeight + 32

		function setShown(value) {
			if (value) {
				statusDismissTimer.stop()
				visible = true
				shown = true
			} else if (shown) {
				shown = false
				statusDismissTimer.restart()
			}
		}

		Timer {
			id: statusDismissTimer
			interval: 350
			repeat: false
			onTriggered: {
				if (!status.shown)
					status.visible = false
			}
		}

		anchors {
			top: true
			right: true
		}

		Rectangle {
			id: statusWidget
			anchors.fill: parent
			anchors.margins: 8

			transform: Translate {
				y: status.shown ? 0 : -status.implicitHeight
				Behavior on y {
					NumberAnimation {
						duration: 350
						easing.type: Easing.OutCubic
					}
				}
			}

			color: "#F3191C23"
			border.color: "#636C7D"
			border.width: 2
			radius: 8
			ColumnLayout {
				id: content
				anchors.centerIn: parent
				spacing: 8
				Text {
					Layout.alignment: Qt.AlignHCenter
					text: Qt.formatDateTime(clock.date, "hh:mm")
					color: "#F3EBEEF3"
					font.pointSize: 40
				}
				Text {
					Layout.alignment: Qt.AlignHCenter
					text: {
						const day = parseInt(Qt.formatDateTime(clock.date, "d"))
						let str = ""
						switch(day) {
							case 1: str = "st"; break
							case 2: str = "nd"; break
							case 3: str = "rd"; break
							default: str = "th"
						}
						const month = Qt.formatDateTime(clock.date, "dddd, MMMM ")
						const year = Qt.formatDateTime(clock.date, " yyyy")
						return month + day + str + year
					}
					font.pointSize: 20
					color: "#F3EBEEF3"
				}
				Text {
					id: statusBat
					Layout.alignment: Qt.AlignHCenter
					text: "Battery \u00b7 " + Math.round(UPower.displayDevice.percentage * 100) + " %"
					font.pointSize: 20
					color: "#F3EBEEF3"
				}
				Text {
					id: net
					property var netw
					Layout.alignment: Qt.AlignHCenter
					text: {
						if (Networking.devices === null || Networking.devices === undefined)
							return "No networks"
						for (let i = 0; i < Networking.devices.values.length; i++) {
							const device = Networking.devices.values[i]
							if (device.connected) {
								for (let j = 0; j < device.networks.values.length; j++) {
									netw = device.networks.values[j]
									if (netw === undefined || netw === null)
										continue
									if (netw.connected)
										return netw.name + " \u00b7 " + Math.round(netw.signalStrength * 100) + " %"
								}
							}
						}
						return "No networks"
					}
					font.pointSize: 20
					color: "#F3EBEEF3"
				}
				Text {
					id: display
					Layout.alignment: Qt.AlignHCenter
					text: "Brightness \u00b7 " + brightnessValue
					font.pointSize: 20
					color: "#F3EBEEF3"
				}
			}
		}

		IpcHandler {
			target: "status"
			function toggle() {
				status.setShown(!status.shown)
			}
			function showStatus() {
				status.setShown(true)
				hideStatusTimer.restart()
			}
		}
		Timer {
			id: hideStatusTimer
			interval: 3000
			repeat: false
			onTriggered: {
				status.setShown(false)
			}
		}
	}

	// --- Lock screen (fullscreen, one instance) ---
	IpcHandler {
		target: "lock"

		function toggle(): void {
			lock.locked = !lock.locked
		}
		function showLock(): void {
			lock.locked = true
		}
	}

	WlSessionLock {
		id: lock
		locked: true
		surface: Component {
			WlSessionLockSurface {
				Image {
					id: wallpaper
					anchors.fill: parent
					source: "/home/Biscu1ts/Wallpapers/ina3.jpg"
					fillMode: Image.PreserveAspectCrop
					width: 1920
					height: 1200
					asynchronous: true
					mipmap: true
				}

				Rectangle {
					id: rec
					anchors.centerIn: parent
					property int padding: 64
					width: col.width + padding
					height: col.height + padding
					color: "#F3191C23"
					border.color: "#636C7D"
					border.width: 2
					radius: 8
					Column {
						id: col
						anchors.centerIn: parent
						spacing: 16
						Text {
							text: {
								const day = parseInt(Qt.formatDateTime(clock.date, "d"))
								let str = ""
								switch(day) {
									case 1: str = "st"; break
									case 2: str = "nd"; break
									case 3: str = "rd"; break
									default: str = "th"
								}
								const month = Qt.formatDateTime(clock.date, "dddd, MMMM ")
								const year = Qt.formatDateTime(clock.date, " yyyy")
								return month + day + str + year
							}
							anchors.horizontalCenter: parent.horizontalCenter
							font.pointSize: 40
							font.family: "IBM Plex Sans"
							color: "#F3EBEEF3"
						}
						Text {
							text: Qt.formatDateTime(clock.date, "hh:mm")
							anchors.horizontalCenter: parent.horizontalCenter
							font.pointSize: 80
							color: "#F3EBEEF3"
							height: contentHeight + 16
						}
						Rectangle {
							anchors.horizontalCenter: parent.horizontalCenter
							width: 384
							height: 64
							border.color: "#636C7D"
							border.width: 2
							radius: 8
							color: "#F3242836"
							TextInput {
								id: password
								anchors.centerIn: parent
								echoMode: TextInput.Password
								color: "#F3EBEEF3"
								font.pointSize: 24
								clip: true
								focus: true
								onAccepted: {
									authStatus.text = ""
									if (!pam.start()) {
										authStatus.text = "Could not start authentication"
									}
								}
							}
						}
					}
					Text {
						id: authStatus
						text: ""
						anchors.horizontalCenter: parent.horizontalCenter
						font.pointSize: 18
						color: "#F3FAF289"
						height: contentHeight + 16
					}
				}
				PamContext {
					id: pam
					config: "quickshell"

					onPamMessage: {
						if (responseRequired) {
							respond(password.text)
							password.text = ""
						}
					}

					onCompleted: result => {
						if (result === PamResult.Success) {
							lock.locked = false
						} else {
							authStatus.text = "Authentication failed"
							password.text = ""
							password.forceActiveFocus()
						}
					}
				}
			}
		}
	}
}
