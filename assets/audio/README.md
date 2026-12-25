# Background music assets

## Source

- Track: **boss** — Jamesketed (album 《雷霆战机》)
- NetEase Cloud Music song id: **498731779**
- Source page: <https://music.163.com/song?id=498731779>
- Downloaded through NetEase's public outer-url endpoint on 2026-12-25.
- The original stream is 90.63 s, 44.1 kHz stereo MP3, 128 kb/s. The record's
  game loop uses exactly the first **90.000 s**.

The music remains the property of its composer/rights holder. These files are
included only as the user-requested background track for this personal course
project; do not redistribute them commercially.

## Files

| File | Purpose |
|---|---|
| `boss_bgm_90s.mp3` | Trimmed + 3 dB preview/listening copy, with fades. Copy this to a normal music player. |
| `boss_bgm_90s.img` | Raw microSD boot image for the FPGA player. Write this to a **dedicated** microSD card (see below). |

The `.img` is raw mono signed-16-bit little-endian PCM at 22.05 kHz, exactly
3,969,000 bytes (1,984,500 samples), padded with 24 zero bytes to 3,969,024
bytes = 7,752 sectors of 512 bytes. **Sector 0 is sample 0; there is no
filesystem or WAV header.** The RTL reads sectors 0..7751 and wraps to 0.

Both files have a 20 ms fade-in and 20 ms fade-out and -3 dB gain to avoid
clicks at the loop boundary. The hardware replays one loop in 89.9976 s
(100 MHz / 4535 = 22,050.7 Hz × 1,984,512 samples).

## Write the microSD image (one-time)

1. Use a **dedicated microSD card** (all existing contents will be erased).
2. On Windows, write `boss_bgm_90s.img` to the card with **Win32DiskImager**
   or **balenaEtcher**; on Linux/macOS: `sudo dd if=boss_bgm_90s.img of=/dev/sdX bs=4M status=progress`.
3. Eject safely, insert the card into the Nexys A7 **microSD slot (J1)**.
4. Do not mount/reformat the card on a PC afterwards. It is intentionally not
   a FAT disk.

If no card is present, or the card is not the raw image, the game is still
fully playable; only the music is silent and the audio controller keeps
retrying initialization in the background.

## Regenerate the assets

Install `ffmpeg` and run from the repository root:

```powershell
ffmpeg -y -i original.mp3 -t 90 `
  -af "afade=t=in:st=0:d=0.02,afade=t=out:st=89.98:d=0.02,volume=-3dB" `
  -codec:a libmp3lame -b:a 192k assets/audio/boss_bgm_90s.mp3
ffmpeg -y -i original.mp3 -t 90 `
  -af "afade=t=in:st=0:d=0.02,afade=t=out:st=89.98:d=0.02,volume=-3dB" `
  -ac 1 -ar 22050 -f s16le -acodec pcm_s16le assets/audio/boss_bgm_90s.pcm
```

Then pad the `.pcm` to the next 512-byte boundary and save as
`assets/audio/boss_bgm_90s.img` (on this build the script pads 24 bytes).
