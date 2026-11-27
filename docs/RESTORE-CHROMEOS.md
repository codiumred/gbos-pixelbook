# Going back to ChromeOS

Written for the person who installed Googlebook OS and later wants the laptop back as a Chromebook (2026-11-26).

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

## If ChromeOS was kept next to Googlebook OS (the "keeping ChromeOS" install; NOT possible on the Acer, whose ChromeOS data is LVM)
What the install did (`install/install_to_disk.sh --beside-chromeos`, tested on a stand-in disk with the Acer's real partition
table, not yet on the laptop): ChromeOS's data partition (STATE, partition 1) was checked and shrunk to 32 GiB, **its files
kept**; Googlebook OS's partitions were appended after it, numbered 13 and up, in the space that freed up. ChromeOS's other
partitions were not touched. Our EFI partition is named `GB-ESP` (ChromeOS's own `EFI-SYSTEM` stays), and none of our
partitions reuse a ChromeOS name or type. The firmware's boot menu offers both systems; ChromeOS remains a one-key fallback.

**The old partition table is saved** as `chromeos-table.sfdisk`, on the USB stick used for the install and on the new EFI
partition (`/EFI/GBRUNCH/chromeos-table.sfdisk`). Copy it somewhere safe.

To remove Googlebook OS and keep ChromeOS, any Linux with `sfdisk`, `e2fsck` and `resize2fs` will do (tested in
`install/test_layout.sh`, test 6b, on a stand-in disk). **Before** anything else copy `chromeos-table.sfdisk` off the disk, because
step 1 deletes the partition it is on:

    sudo sfdisk /dev/nvme0n1 < chromeos-table.sfdisk     # 1. puts ChromeOS's original table back; our partitions are gone
    sudo e2fsck -f /dev/nvme0n1p1                        # 2. STATE is still the 32 GiB file system it was shrunk to
    sudo resize2fs /dev/nvme0n1p1                        # 3. grow it back to fill the partition

The ChromeOS recovery USB stick (above) does all of this in one go and is the answer if anything about it looks odd; it also
erases ChromeOS's data, which the steps above do not.

Things that are **not** yet verified on the real laptop (check them with the owner at the first install): that the firmware's
boot menu lists the Googlebook EFI partition next to ChromeOS and can be told to start it by default; that ChromeOS starts
normally after its data partition was shrunk (the file system check passes in tests; ChromeOS's own boot scripts are the
unknown); and the time the shrink takes on a real, full 230 GB file system.
