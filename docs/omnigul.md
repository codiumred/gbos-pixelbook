# Acer Chromebook Plus 515 (CB515-2H, board OMNIGUL)

Hardware as read from a `chrome://system` export of the target laptop (ChromeOS 154, firmware
`Google_Omnigul.14505.930.0`, not enterprise-managed). Tags: VERIFIED = seen in that export,
INFERRED = reasoning, not yet tested.

| Area | Finding |
|---|---|
| CPU | VERIFIED: Core i3-1305U (Raptor Lake-P, Golden Cove + Gracemont), 8 GB RAM. Flags include `sha_ni avx_vnni gfni vaes vpclmulqdq`; **no `avx_ifma`**. |
| Missing-instruction emulator | INFERRED: only AVX-IFMA is missing (one site each in ~15 Rust binaries, e.g. libinput). The existing `kernel/isa_emu.c` handles it, so keep the kernel patch; it only runs on a trap and should be nearly free here. |
| Storage | VERIFIED: **NVMe** (Apacer 256 GB, PCIe), not eMMC and not UFS. UEFI sees it. `install/install_to_disk.sh` targets `/dev/mmcblk0` and needs a device argument for `/dev/nvme0n1` (partition naming `p1`). |
| Graphics | VERIFIED: Intel UHD (Alder Lake-P GT, PCI 8086:a7xx/ADL-P), ChromeOS loads `adlp_dmc`, `adlp_guc_70`, `tgl_huc`. INFERRED: needs `i915` in Google's kernel or Xe force-probe; check. |
| Wi-Fi | VERIFIED: Intel AX211 (CNVi), firmware `iwlwifi-so-a0-gf-a0-89`. |
| Bluetooth | VERIFIED: Intel USB 8087:0033. |
| Audio | VERIFIED: SOF on Raptor Lake (`sof-rpl.ri`), topology `sof-rpl-rt1019-rt5682.tplg`, machine driver `rpl_rt5682_def`: Realtek rt5682s headset codec + rt1019/rt1015p speaker amp, 0 DMICs in NHLT. Needs `sof-rpl.ri` and that topology (linux-firmware has both). Not the AVS driver used on the Pixelbook. |
| Touchpad | VERIFIED: Synaptics SYNA0000 06CB:91D5 on I2C-HID. |
| Touchscreen | VERIFIED: G2Touch GTCH7503 2A94:A841 on I2C-HID. |
| Webcam | VERIFIED: USB UVC, Quanta 0408:4052. |
| Keyboard / EC | VERIFIED: i8042 keyboard + Chrome EC (`cros_ec_buttons`), same family as the Pixelbook. |
| Security chip | VERIFIED: Cr50 (H1), RW 0.5.377; MrChromebox lists the write-protect method as CR50. |
| Firmware route | RW_LEGACY first (keeps ChromeOS and the stock firmware). Full ROM later, with the stock backup saved off the laptop. |

Not yet known: lid/suspend behaviour, keyboard top-row key map, keyboard backlight, whether Google's kernel
brings up this GPU.
