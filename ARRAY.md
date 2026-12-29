# Antenna array plan

Status: planned, nothing built. It builds on Appendix B of the *ESP32-S3 Fox
Hunting Report* in [foxhunt-edu](https://github.com/anotherfifteen/foxhunt-edu).

Four antennas share one receiver through a switch. The phase difference between
them gives the direction of the signal, which strength alone cannot.

## It must

- take raw I/Q samples, because strength readings carry no phase
- return to a reference antenna often enough to track phase drift
- report each bearing together with the phone's angle, since a bearing is
  relative to the array
- say when a bearing is unreliable

## It must not

- transmit
- show a bearing before the array has been checked against known angles
- find devices that their owner has not paired (see the release rules in the
  [README](README.md))

## Numbers

| Quantity | Value | Basis |
| --- | --- | --- |
| Wavelength at 2437 MHz | 123 mm | Calculated |
| Largest spacing between neighbors | 61 mm, half a wavelength | Calculated; wider makes directions ambiguous |
| Phase error from 1 mm of extra coax | About 4 degrees | Calculated for a velocity factor of 0.7 |
| Phase drift for a 10 ppm clock difference | About 9 degrees per microsecond | Calculated; the real difference is unknown |

The drift is why the antennas cannot simply be measured one after another. It
has to be estimated from the reference antenna and removed.

## Order of work

1. Mark one scan with the present single antenna, as a baseline.
2. Capture I/Q from one antenna and measure the drift on real beacons.
3. Measure the phase of each switch path and cable with a VNA.
4. Test the array outdoors, on a turntable, against known angles.
5. Log the phone's angle and combine bearings from several places in the app.
6. Compare against the baseline indoors.

## What if it breaks

- **Reflections** can give a steady, confident and wrong bearing. Compare
  bearings from several places and reject those that do not cross.
- **A dead switch path** can look like a weak direction. Check every path's level
  before each session.
- **Settling after a switch** corrupts the first samples. Discard them, and
  measure how many.
- **Coupling between antennas** shifts their phase. Calibrate the finished array,
  not only its parts.

## Open questions

- Which switch, and does its control fit the board's free pins?
- Can the ESP32-S3 capture I/Q for a whole beacon with switching in step?
- ESP-SDR is GPL-3.0-or-later. Using its code sets the license of whatever is
  distributed with it.
