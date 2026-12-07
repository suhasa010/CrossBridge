# Release candidate checklist

- [ ] Install on Kindle and start/stop with SSH and FileSync disabled.
- [ ] Verify status, folder listing, folder creation and small/large EPUB upload from iOS.
- [ ] Confirm file hashes match source and duplicate uploads are refused.
- [ ] Interrupt upload; check no final or temporary file remains.
- [ ] Try invalid paths, oversized requests and malformed multipart data.
- [ ] Confirm port closes and only plugin-owned firewall rule disappears on stop/suspend.
- [ ] Test another private subnet and rejection of public IP / invalid mask.
- [ ] Repeat start/stop at least 20 times; measure memory, idle CPU and upload performance.
- [ ] Confirm license choice and attribution before publication.

The previous v0.1.0 was tested by the user on a real Kindle. This candidate has not been run on that device.

## v0.2.1 additions

- [ ] Fresh install: autostart is unchecked and port closed.
- [ ] Enable autostart, restart with Wi-Fi connected; verify port opens.
- [ ] Restart offline, connect Wi-Fi; verify startup without enabling Wi-Fi automatically.
- [ ] Disable autostart and restart; verify port stays closed.
- [ ] Upload PDF and ACSM via HTTP multipart, verify hashes and directory listing.
- [ ] Verify unsupported extensions remain rejected and EPUB transfers still work.
