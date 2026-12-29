# graverobber

<img src="app/graverobber/Assets.xcassets/AppIcon.appiconset/graverobber-icon.png" width="128" alt="graverobber icon: a dithered skull beside a red crosshair">

See radio signals through an iPhone. An ESP32-S3 measures the strength of a
2.4 GHz transmitter, and the phone will paint those readings onto the room as
a 3D heatmap in AR.

It follows on from the receiver described in the *ESP32-S3 Fox Hunting Report* in
[foxhunt-edu](https://github.com/anotherfifteen/foxhunt-edu). The write-up of the
app is in [graverobber App Report.pdf](graverobber%20App%20Report.pdf).

## Status

| Stage | What it proves | State |
| --- | --- | --- |
| 1. USB link | The phone reads live signal strength over a USB-C cable | Works. Readings checked on a Mac, about 9 a second; the page loads on an iPhone with its Wi-Fi and Bluetooth off |
| 2. AR app | Readings are placed at the phone's position in the room | Works on an iPhone 16 Pro Max. About 1.9 m off in the one scan checked |
| 3. Antenna array | Direction, not just strength | [Planned](ARRAY.md) |

## Why a cable

The phone's own Wi-Fi and Bluetooth use the same 2.4 GHz band and would sit
right beside the receiver. With a cable, both can be switched off. The board
appears to the phone as a USB Ethernet adapter (CDC-NCM) at `192.168.77.1`. It
offers no gateway or DNS server, so the phone should keep using mobile data.

## Hardware

- ESP32-S3 board marked N16R8 (16 MB flash) with a **native USB** port
- USB-C data cable
- iPhone with USB-C (target: iPhone 16 Pro Max, iOS 27.2.1)
- The fox: a 2.4 GHz access point that you own

The board's printed antenna is used for now. In the report, a fingertip on it
lowered the level by about 21 dB, which suggests that it is the active antenna
and the coaxial connector is not. That was a single uncontrolled test.

## Flash it

This replaces the firmware on the board, including ESP-SDR.

```sh
python3 -m venv venv
venv/bin/pip install esptool
venv/bin/esptool --chip esp32s3 write-flash 0x0 graverobber-firmware.bin
```

Use the port marked UART or COM. Once this firmware is running, the native port
is a network adapter and cannot be used for flashing unless you hold BOOT, tap
RST and release BOOT.

## Test stage 1

1. Connect the board's **native USB** port to the iPhone.
2. Turn off Wi-Fi and Bluetooth in the Settings app. The Control Center buttons
   only disconnect; they do not switch the radios off.
3. Open `http://192.168.77.1` in Safari.
4. Enter the name of your 2.4 GHz network and tap Set.
5. Walk around. The number should rise towards the access point.

| What you see | Meaning |
| --- | --- |
| No page | Wrong port, charge-only cable, or iOS did not accept the adapter. Look for "Ethernet" in Settings |
| "Searching for the fox" for more than 10 s | The network is 5 GHz only, hidden, or out of range |
| "Nothing heard for a moment" now and then | Normal. An idle access point sends only about 10 beacons a second |

## AR app

Needs Xcode, an iPhone on iOS 18 or later, and an Apple Account (a free one
works, but the app must be reinstalled every 7 days).

1. Open `app/graverobber.xcodeproj`.
2. Under Signing & Capabilities, choose your team. If Xcode says the bundle
   identifier is taken, change it to one of your own.
3. Connect the iPhone and press Run.
4. Swap the cable to the board and open the app from the Home Screen.

Hold the board against the phone and walk slowly. The camera view turns dark,
and heat spreads over the walls and furniture near the places you have been:
purple is weak, pale yellow is strong. The menu can turn the
heat off or show its color scale.

**The heat is an estimate.** Signal strength is only measured where the phone
is. The app takes the median in each 25 cm cube, about two wavelengths, and
fills the space between with an average weighted toward the nearest readings.
Heat fades out from 1.5 to 3.5 m from the nearest reading, so dark areas mean
"not measured", not "no signal". Those distances are display choices, not
physics.

LiDAR gives the distance to each surface, so the heat is painted in the right
place. It does not measure the signal, and it fades out beyond about 5 m.
The green circle shows where the transmitter probably is, and shrinks as you
cover more of the room. It is worked out from signal strength alone, and
appears once its radius is 4 m or less. It is sized to hold the transmitter
about 80% of the time. That has been checked in simulation
(`app/test/locate.swift`). Against a real router it was
1.9 m off in the one scan checked so far.

Export saves the measured cubes, not the estimate, as CSV.

The color scale only widens during a scan, so a color keeps about the same
meaning. Clear resets it. 

Test the logic on a Mac, from `app/`:

```sh
swiftc -o /tmp/grtest test/main.swift graverobber/SignalCore.swift && /tmp/grtest
mkdir -p /tmp/gr && cp test/heat.swift /tmp/gr/main.swift
swiftc -O -o /tmp/gr/heat /tmp/gr/main.swift graverobber/HeatPipeline.swift && /tmp/gr/heat /tmp/gr/heat.png
```

## Interface

`GET /rssi`

```json
{"v":1,"fox_set":true,"locked":true,"channel":6,"seq":412,"mean_dbm":-54.3,"peak_dbm":-52,"frames":3,"age_ms":38}
```

A new reading has a new `seq`. Readings are averaged as power over 100 ms.
`age_ms` says how old the reading is; ignore old ones when mapping.

`POST /fox` with the network name as the body chooses the fox. It is saved on
the board.

## Measuring accuracy

Hold the phone against the router and choose **I'm at the router** in the menu.
The app says how far off the circle was and saves the position with the scan, so
the locator can be tuned on real data. The phone keeps its latest 30 scans, and
`app/test/replay.swift` replays them. Choose **Start over** for each new scan.

First result, one scan and one router: 1.9 m off, inside the circle. A
fingertip on the antenna lowered the reading by about 15 to 20 dB while touching
the router, so the receiver was not saturated there. The readings are still
weaker at the router (-38 dBm) than 1.3 m away (-24 dBm at best), most likely
because of the antenna's angle.

## Recognizing signals

`signals/graverobber_signals.py` works with a board running
[ESP-SDR](https://github.com/ESPARGOS/esp-sdr) in place of the graverobber
firmware. It tells Wi-Fi, Bluetooth and microwave ovens apart by width, time on
air and drift. It saves spectrograms only, never the raw samples.

```sh
python3 -m venv venv && venv/bin/pip install numpy pyserial
venv/bin/python graverobber_signals.py selftest
venv/bin/python graverobber_signals.py record /dev/cu.usbmodemXXXX bluetooth
venv/bin/python graverobber_signals.py check
```

This is a plain rule, and it has been tested on made-up signals only. It is the
score that a neural network on the board has to beat.

## Before any release

The development build looks for one router that the developer owns. A public
version must not be able to find other people's devices, so it needs:

- **Pairing first.** Only devices that have been authenticated can be found.
- **Approval on both sides**, such as a button press on the tag being added.
- **Tags with changing codes** that only the paired app can recognize.
- **Routers only after joining** them once with their password. The board
  transmits while it does that.
- **No phones or wearables.** Pairing proves that someone held the device for a
  minute, not that its owner agreed to be found.
- Radio approval and a check of the law in every country where it is sold.

## Limits

- Levels are the chip's own RSSI estimate. They are good for comparing places,
  not for absolute power.
- Indoors, reflections move the level by several dB over a few centimeters.
- It measures one access point at a time, not every signal in the band.

## Receive-only and private by design

The scan is passive and the board never joins a network. It compares each
frame's transmitter address with the fox's and keeps only the signal strength.
It does not store or forward frame contents or other devices' addresses. Check
the law on radio reception where you live.

## Build it yourself

Needs ESP-IDF 5.4 or 5.5 (built with 5.5).

```sh
cd firmware
idf.py build
cd test
cc -Wall -Werror -I../main test_window.c ../main/graverobber_window.c -lm -o test_window && ./test_window
```

## License

[MIT](LICENSE). Use it for anything, including products you sell, as long as you
keep the copyright notice. The ready-made firmware file also contains
[third-party software](third-party/README.md).
