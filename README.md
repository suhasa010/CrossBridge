# CrossBridge for KOReader

Experimental, unofficial HTTP document receiver compatible with the mobile app [CrossPoint Sync by Zohaib Rauf](https://github.com/zabirauf/crosspoint-sync). Not affiliated with either CrossPoint project or KOReader. This is **not** the official CrossPoint reading-progress synchronization plugin.

## Status

Version 0.1.0 worked on a Kindle Basic (10th generation) with the iOS app's HTTP upload workflow. Version 0.2.1 is a release candidate with generalized private IPv4 subnet detection and firewall ownership handling; it needs device regression testing. Other devices are not supported or tested yet.

- Native Lua, no Python, SSH or FileSync required during operation.
- One HTTP listener (8085), optional mDNS and experimental UDP discovery. No WebSocket server.
- Accepts formats registered with KOReader plus ACSM tickets; uploads to `/mnt/us/documents/CrossPoint` (configurable through the KOReader menu).
- Streams uploads to temporary files, rejects duplicate filenames, disables deletion and rename.
- No authentication or TLS. Anyone on the allowed subnet may list folders or upload books while enabled. Use only on trusted private Wi-Fi. Never forward the port to the internet.

## Installation

Extract `crosspointbridge.koplugin` into KOReader's `plugins` directory, e.g. `/mnt/us/koreader/plugins/` on Kindle. Restart KOReader. Enable Wi-Fi and choose **CrossBridge > Start server** from the network menu. Enter the displayed IP and port in CrossPoint Sync (manual device connection). Select a book and use Send to CrossPoint. Disable the server when finished. It stops on suspend/exit; start again after waking if needed.

The plugin requires Kindle `wlan0`, `ifconfig`, `iptables` and privileges to manage firewall rules, plus KOReader's bundled LuaSocket and LuaFileSystem. Do not disable the device firewall. If startup fails, do not broaden the firewall rules to make it work.

## Autostart and file formats

Autostart is off by default. Enable **Start automatically with KOReader** in the CrossBridge menu to start on the next KOReader launch when private Wi-Fi is available. It does not turn Wi-Fi on. Manual stop, suspend and disconnect stop the server; automatic resume after suspend is controlled by a separate setting.

The receiver checks KOReader's registered document providers instead of a fixed EPUB extension list. ACSM is accepted explicitly, but opening or fulfilling it requires a compatible ACSM plugin and any required authorization. No conversion or DRM processing is performed. The mobile app may reject non-EPUB files before transfer: the inspected CrossPoint Sync source recognizes EPUB and selected XTEINK formats only. The receiver retains firmware compatibility version 0.9.0 to avoid advertising unsupported APIs. Other accepted formats can be sent via HTTP multipart clients, e.g. `curl -F 'file=@book.pdf' 'http://READER_IP:8085/upload?path=/'`.

## Measured footprint (v0.1.0)

On one Kindle Basic 10th generation, five samples per state: average RSS 44,268 KiB stopped and 44,604 KiB running (+336 KiB); PSS +326 KiB; threads unchanged at three. Source size 13,997 bytes, allocated storage 40 KiB. This measures activation overhead of the installed plugin, not total installation cost or upload peak. CPU, battery and repeated start/stop behavior have not been benchmarked. Version 0.2.1 has not been benchmarked.

## Protocol and attribution

The HTTP interface was developed for interoperability with the CrossPoint Sync mobile application: `GET /api/status`, `GET /api/files?path=/`, `POST /upload?path=/` (multipart), and `POST /mkdir` (multipart). Thanks to the CrossPoint Sync and KOReader developers. The status fields emulate the protocol rather than real ESP32 telemetry. No upstream application source is bundled. The upstream mobile project is AGPL-3.0-or-later; this project is licensed under AGPL-3.0-or-later.

See SECURITY.md and TESTING.md before distributing this release candidate.

##### NOTE: Made using AI but not AI slop


## Version 0.3.0

Version 0.2.1 passed regression testing on Kindle Basic
10th generation, including successful EPUB, TXT and ACSM
reception. ACSM transfer from the installed iOS app was
confirmed by device testing.

New features in v0.3.0:

- Configurable destination folder under /mnt/us/documents.
- Optional resume after sleep, disabled by default.
- IPv4 mDNS hostname: crossbridge.local:8085.
- Experimental UDP discovery on port 8134, disabled by default.
- Existing autostart and document-format support retained.

The UDP discovery protocol is experimental. The uploaded
iOS source snapshot supports manual device connection;
automatic discovery in the installed iOS app was verified through device testing.
No WebSocket server is implemented.

Use only on trusted private Wi-Fi. The hostname does not
implement conflict detection. Use the IP address if multiple
CrossBridge devices share a network.

Version 0.3.0 passed device regression testing on Kindle Basic 10th generation.
