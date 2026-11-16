# Status

Tested on one Pixelbook (2017, i5-7Y57, 8 GB, board EVE) with Googlebook OS builds 16452207 and 16658739 (Lenovo
"ruby" recovery, Android 17). "Verified" means seen on the device or in its logs.

**Current build.** The build uses the newest build Google lists (`scripts/pins.sh` explains why). The last build tested on
the device is 16658739 (CL3B.260622.276.R4, Android 17 SDK 37.1, security patch 2026-10-01). Google's setup needed it. It has the same kernel as the older build. On the
Pixelbook, the author ran it from a USB stick and from the internal storage, finished Google's setup and uses it as normal.
The detailed re-check of each item in the table below (sound, camera and so on) was done on the older build.

## Works (verified on the device)

| Area | Notes |
|---|---|
| Boot, setup, Google sign-in, Play Store | First boot and setup take about 20 minutes from a USB stick. |
| Graphics | i915 + Vulkan (ANV) on HD Graphics 615. |
| Wi-Fi, Bluetooth | Intel 7265. Bluetooth pairs with speakers, TVs, phones. |
| Touchscreen, touchpad | Touchpad needed a kernel fix (it reported a phantom touch at the centre before every real touch). |
| Keyboard, top-row keys | Back, refresh, full screen, overview, brightness, play/pause, volume. |
| Screen brightness | Over the panel's DPCD (eDP AUX) channel, like ChromeOS. |
| Webcam | Needed the DMA-BUF system heap module, which nothing loaded on this hardware. |
| Speakers | Needed a fix in Google's AVS audio driver (array overrun that froze the machine). |
| Lid close/open | The screen turns off and the lock screen appears; the machine stays awake (see Suspend). |
| Quick Share | Works. |

## Does not work

| Area | Why |
|---|---|
| Continue On (phone app streaming) | The phone checks the laptop's Play Integrity verdict. That needs hardware attestation keys registered with Google at the factory; this build uses a software key store (from AOSP), whose keys Google's server rejects ("Device not registered"). Not fixable without faking attestation, which this project will not do. |
| Phone-assisted setup | Fails to connect to the phone. Likely the Bluetooth controller cannot advertise twice at once (inferred). Manual sign-in works. |
| Suspend | Closing the lid let Android suspend the machine and it never resumed, so suspend is blocked with a wake lock. The battery drains with the lid closed. |
| Over-the-air updates | None. Updating means rebuilding and reflashing. |
| Keyboard backlight | Not controllable: the Pixelbook's keyboard light is a Chrome EC LED (`chromeos::kbd_backlight`), which Android only handles for lights that belong to the keyboard device itself. |

## Installing to the internal eMMC

Available (see [INSTALL.md](INSTALL.md#b-install-to-the-pixelbook-erases-chromeos)), with persistent app data. Tested in QEMU with an emulated eMMC behind an SDHCI
controller: the installer, the boot from the eMMC, /data on disk and its persistence across a second boot. The install
also worked on a Pixelbook (build 16658739).

## Not tested yet

Headphone jack and microphones (v13 switches on their routing the way ChromeOS does, with `audio/pbmixer.conf`), HDMI audio over USB-C, stylus, external displays, battery life, suspend with the full
UEFI ROM (the suspend-test entries are there for it).

## Performance

Missing CPU instructions are emulated by the kernel. The worst cases (SHA-256 and SHA-1 hashing, zlib checksums)
have fast paths or a replacement library; what remains is mostly GFNI and wide AES. Expect noticeably slower app
start-up than on ChromeOS, especially during the first setup when apps are compiled.

## Security

Weaker than a stock Googlebook: the boot chain is unlocked (verified boot state "orange"), keys live in a software key
store, and the image adds a few SELinux rules. Do not rely on it for sensitive data.
