# Going back to ChromeOS

Written for the person who installed Googlebook OS and later wants the laptop back as a Chromebook (2026-11-26; the
dual-boot section describes a design that is not built yet).

## The reliable way: a ChromeOS recovery USB stick
This always works, whatever state the disk is in, and it is the one thing to prepare **before** installing anything:
1. On any ChromeOS, Windows or Mac computer with Chrome, install the **Chromebook Recovery Utility**, pick the laptop's model
   (the Acer Chromebook Plus 515 CB515-2H is board OMNIGUL; the ID is printed in `chrome://system` or on the recovery screen),
   and write the image to a USB stick of at least 8 GB.
2. Boot the laptop with that stick plugged in and follow ChromeOS's recovery screens (on a laptop in developer mode, press
   the recovery key combination shown on the developer-mode screen).
3. Recovery rewrites the **whole internal disk**: partition table, ChromeOS, everything. Googlebook OS and the reserved
   `GBMAINT` partition are removed by that; there is nothing to delete by hand.

## Firmware
- The MrChromebox RW_LEGACY firmware that makes Googlebook OS bootable lives in the firmware chip, not on the disk. Leaving it
  installed is harmless: ChromeOS boots as before, and the alternate-bootloader entry simply has nothing to start.
- If you changed the default boot choice (see below) set it back with `sudo crossystem dev_default_boot=disk` in ChromeOS.
- Leaving developer mode (back to normal verified mode) is done from the developer-mode screen; do not press Space there
  unless you intend to wipe the device. Removing RW_LEGACY itself is done with MrChromebox's firmware utility, see
  https://mrchromebox.tech.

## Making the laptop start Googlebook OS by default (developer mode)
The firmware's developer screen starts the default choice after its timeout. In ChromeOS, open a shell
(Ctrl+Alt+T, then `shell`) and run `sudo crossystem dev_default_boot=altfw`; if that is refused try `legacy`; check with
`crossystem dev_default_boot`. This stores a setting in the firmware's non-volatile memory, not on the disk, so it survives an
install. (Value names differ between firmware generations; the first form is the current one.)

## If ChromeOS was kept next to Googlebook OS (dual boot, not built yet)
The design (docs/ROADMAP.md): ChromeOS stays in its own partitions, its data partition (STATE) is made smaller and
reformatted (ChromeOS creates a fresh one at its next start), and Googlebook OS is installed in the freed space. Then the
developer screen can start either one, and ChromeOS stays a one-key fallback for a non-technical user. To remove Googlebook OS
later: delete its partitions (numbers 13 and up) and let ChromeOS grow STATE again with a powerwash, or simply use the
recovery stick above, which is always enough.
