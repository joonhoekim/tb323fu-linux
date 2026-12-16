# userspace/libcamera

Patches for [libcamera](https://libcamera.org) 0.8.0: what the two cameras of the tablet need from the simple
pipeline handler and its software ISP (SoftISP). An unpatched 0.8.0 does not know the sensors, so its exposure regulation falls back to
small fixed steps, and it has no autofocus.

The NixOS module (`services.tb323fu.camera.libcamera`, on by default) builds PipeWire and WirePlumber against libcamera 0.8.0 with these
patches ([`packaging/nix/libcamera.nix`](../../packaging/nix/libcamera.nix)); `services.tb323fu.camera.mainsFrequency` selects the 50 Hz
flicker period. For Debian and Ubuntu there is a package, [`packaging/libcamera`](../../packaging/libcamera/README.md)
(experimental). Elsewhere, apply the patches to the 0.8.0 sources in the
order of their numbers. The tuning files are part of the [platform files](../platform/README.md) (`libcamera/ipa-patched/softisp/`).

| Patch | What it does |
|---|---|
| `0001` debayer_egl: Debayer pixel for pixel and scale in a second pass | Scales the picture with a filter instead of skipping pixels, and takes exposure and white balance from the area the output shows instead of the top-left corner of the sensor. Costs GPU time, see below |
| `0002` sensor: Add GalaxyCore GC08A8 and Samsung S5KJNS | Gain formula, black level and control delays of the two sensors |
| `0003` agc: Take analogue gain limits and a flicker period from the tuning data | Keeps the gain in the range the sensor follows and the exposure time at a multiple of the mains flicker period |
| `0004` softisp: agc: Fix the luminance estimate of dark frames and the loop delay | Exposure that does not oscillate after a start or a change of light |
| `0005` software_isp: Add focus statistics | A contrast figure over the central half of the picture, on every frame while the autofocus scans, for unpacked and 10-bit packed raw formats (the CAMSS delivers packed) |
| `0006` software_isp: Let the IPA move the focus lens | Also closes the lens device while the camera is not streaming. WirePlumber otherwise keeps the rear lens powered all the time |
| `0007` softisp: Add a contrast detection autofocus | Continuous autofocus for the rear camera. It moves the lens from where it is towards higher contrast, with every frame, and turns round when the picture gets worse. When the result is not as sharp as the scan promised (a loaded system), it scans again slowly. A session starts where the previous one focused. Controls `AfMode`, `AfTrigger`, `LensPosition` |
| `0008` ipa: awb: Take the first white balance result of a session at once | The right colors from the start. The picture was green at first and took more than a second to turn |
| `0009` ipa: softisp: Compute parameters before the first frame | The first frame after the camera is opened has black level, white balance and color correction too |
| `0010` software_isp: Allow lens shading gains up to 8, `0011`, `0016`, `0020`, `0023` | Lens shading correction: the corners are as bright as the middle, and exposure and white balance take the correction into account |
| `0012` blc: Subtract veiling flare, `0014` adjust: Take default contrast and saturation from tuning | Off: the tuning files do not use them yet |
| `0013` shaders: Apply the contrast curve after the gamma | The `Contrast` control turns around mid grey |
| `0015` software_isp: Add noise reduction and sharpening, `0019`, `0022` | A last GPU pass on the output picture, stronger at higher gain |
| `0017` softisp: Allow exposures longer than the default frame | Off: needs `maxFrameDuration` in the tuning file, and lowers the frame rate in dim light |
| `0018` agc: Apply the digital gain | Gain beyond the limit of the sensor |
| `0021` software_isp: Add a temporal noise filter | Averages with the previous picture where the two differ by no more than the noise |

The tuning files for this libcamera are in `ipa-patched`, not in `ipa`: libcamera refuses a file with an algorithm it does not have, and
then shows no processed picture at all.

The patches came from [surface-pro-9-linux](https://github.com/joonhoekim/surface-pro-9-linux) and were adapted: packed raw formats in
`0001` and `0005`, the two sensors in `0002`, a wider tolerance in `0003`, and a receiver without frame start events in `0004`. They are
changes to libcamera and carry the license of the files they touch ([REUSE.toml](../../REUSE.toml) has it per patch).

## Measurements

On the tablet, kernel-t71, 2026-12-15 and 16, indoor light, 1280×720 unless noted.

| | libcamera 0.8.0 | with the patches |
|---|---|---|
| Front exposure | 4–6 s to settle, ended at the maximum gain (16x) | within 5 % after at most 11 frames (0.4 s), from a dark and from an overexposed start |
| Rear exposure | still climbing after 10 s, ended at the maximum gain | within 5 % after at most 15 frames (0.5 s) |
| Rear focus | none | 0.7 s after the start (22 frames), with a dark or overexposed start up to 1 s. From nine start positions over the whole lens range: 0.2–0.5 s of scan (7–15 frames), all within 12 of each other |
| White balance | 1–1.5 s to settle, starting from a green picture | settled from the first frame |
| Rear lens while idle | powered | off |
| Software ISP time per frame, front / rear | 4.9 / 6.2 ms | 13.6 / 15.1 ms at 1920×1080 (30 fps kept) |
| Noise of the rear picture, mean difference of two frames of a still scene (green, 0–255) | 4.6 | 0.3 |

Both sensors apply exposure and gain two frames after the write. The front gain is linear over its whole range (1x to 16x). The rear gain is
linear to 64x and constant above; kernel patch 0249 corrects the driver's range, which went to 80x.

About 4 ms (front) and 5.5 ms (rear) of the time per frame is the copy of the raw picture to the GPU: the CAMSS driver ignores the line
length the GPU needs for a direct import.

Not measured: colour against a chart (the matrices in the tuning files are those of the tablet's Android; by eye the rear camera's colours are on par with it), which lens positions stand for infinity and the nearest focus, refocusing on a new scene, and
12-bit packed formats.
