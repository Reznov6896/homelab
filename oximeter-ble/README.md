# BLE pulse oximeter in Home Assistant, without its app

A consumer Bluetooth fingertip oximeter (sold as JKS50C, it advertises as `OXIMETER` and calls itself `HealthTree-BLE` once connected), read by a small bridge on the server and published to Home Assistant, with no phone and no cloud. The device broadcasts nothing: the bridge connects, decodes its frames and drops a reading rather than publishing a bad one. No real measurement appears in this repository.

## Use

Needs Linux with BlueZ, a Bluetooth adapter and [Bleak](https://github.com/hbldh/bleak) (`python3-bleak` on Ubuntu). From this folder:

```bash
sudo apt install python3-bleak
sudo install -m 755 oximeter_bridge.py /usr/local/bin/
sudo install -m 644 oximeter-bridge.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now oximeter-bridge
curl http://127.0.0.1:8102/state
```

Switch the device on with a finger inside, the reading comes about 25 s later. [`home-assistant.yaml`](home-assistant.yaml) has the two sensors. The settings are at the top of [`oximeter_bridge.py`](oximeter_bridge.py).

It's a general version of the bridge in service here, tested with [a fake device](../tests/test_oximeter_bridge.py) that sends the frames below. The results on this page come from the one in service, with the real device.

## Protocol

- Advertisements carry only the serial number: passive BLE listening cannot work. The third-party component tried first had no oximeter code (checked in its source) and was removed.
- Connect and subscribe to the notification characteristic: service `FFE0`, characteristic `FFE1`, as the vendor app does.
- Frame format: not the common 5-byte format on that service (the usual decoder finds no valid frame). Frames are 69 bytes, split into 20-byte packets (20 + 20 + 20 + 9). The bridge buffers packets and resynchronises on the sync byte + length. Decoding validated against the device's display. Layout, worked out from captures:

| Byte | Content |
| --- | --- |
| 0 | `0xFF`, sync |
| 1 | `0x44` (68), length, this byte included |
| 2, 3 | `0x01 0x00` |
| 4 | SpO₂, in % |
| 5 | pulse, in beats per minute |
| 6, 7 | counter, 16 bits, low byte first |
| 8 | always `0x17`, meaning unknown |
| 9 to 68 | zeros, three `0x7F`, then the pulse curve (not decoded) |

## What the bridge does

1. connects as soon as the device is on with a finger inside;
2. discards the first 12 s (values show up at once but take 5 to 10 s to settle);
3. reads 13 s more and keeps the median;
4. rejects the reading if SpO₂ moved by more than 2 points or the pulse by more than 12 bpm during those 13 s (3 of the first 7 readings were rejected).

`/state` gives the last reading, the number of readings published and refused, and the last error. It only answers on `127.0.0.1`, and the values don't go to the log.

## Home Assistant side

- Trigger-based template sensors keep the value from measurement time. A selector picks the set of sensors to update, the others don't change.
- Race between two sensors: SpO₂ and pulse come from the same poll but update one after the other; the trigger listened to one and required the other to be readable, and sometimes it was not yet. The trigger now listens to both, and each sensor keeps its own previous value.
- Sparse readings: charts read long-term statistics (requires `unique_id`) instead of raw history. With raw history the card never finished loading.

## Bugs it had

- 32 h of "no Bluetooth adapter" while the container reported healthy (its health check only tested the web server). Cause: the bridge started before the system Bluetooth stack; Bleak opens its D-Bus connection once and never reopens it. The hardware was fine, since a fresh process in the same container saw the adapter.
  Fix: the bridge became a systemd service with `After=` / `Wants=bluetooth.service` and automatic restart; the bridge also stops by itself after 30 errors in a row or 10 minutes without a finished cycle, and systemd starts a new one.
- Monitoring reads the content: with the adapter unplugged the bridge still answered `200` with the error in its body. The status-code check stayed green; the content check went red. The server's health check now reads the content too.
- Sticky error: a transient Bluetooth error kept `last error` set for 17 h. The field is now cleared as soon as a cycle ends cleanly.
- "No reading" is normal when the device is off, so the check only looks at the bridge: it answers, and it has no error.
