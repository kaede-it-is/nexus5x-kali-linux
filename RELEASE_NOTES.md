# Kali + Waydroid + dual-boot (6.12.112)

Linux 6.12.112 on the LG Nexus 5X (bullhead, MSM8992).

- Kali arm64 on USB/SD, Android left in internal storage
- Dual-boot menu in `recovery`; Android still boots on a normal power-on
- QCA6174 internal Wi-Fi and Realtek/ath9k_htc monitor mode
- BadUSB, USB gadget/host, Waydroid
- Prebuilt boot images for rev_1.0 and rev_1.01

This is an experiment. Read `KALI.md` before flashing anything. Verify
downloads with `SHA256SUMS`. The Kali root filesystem is optional; build it
with `scripts/make-kali-usb.sh` or use a clean, audited release image.

## Known issues

- No modem, calls, SMS, LTE, Bluetooth, audio, camera, sensors or battery
  gauge in the mainline kernel.
- About one boot in six can leave the panel on the Google logo; reboot and use
  the matching `-keep.img`.
- Internal QCA6174 monitor mode captures frames; injection is limited by its
  firmware. Use a supported external adapter for injection.
- Waydroid on 2 GB RAM is tight; close apps and keep zram enabled.
