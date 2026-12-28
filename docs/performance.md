# Performance

## Summary

We tested Android and Debian 13 with GNOME on the same TB323FU in October 2026.
On Debian we used the default settings in Open Device Helper.
Most results are single runs. The [storage results](#storage) use four Linux runs.

| Area | Android | Linux | Notes |
|---|---|---|---|
| CPU, Geekbench 7 single / multi | 3142 / 10520 | 3096 / 10121 (98 % / 96 %) | with memlat (patches 0120-0127); without it: 3038 / 9951 |
| Memory bandwidth (copy) | 25.7 GB/s | 25.6 GB/s | same |
| Memory latency, 64 MiB random | 68 ns | 69 ns | without memlat: 127 ns |
| GPU compute, Geekbench 7 OpenCL | 19204 | 20167 (105 %) | the project's Mesa build; Debian's Mesa 26.1.6: 7559 (39 %), see [GPU](#gpu) |
| GPU raw throughput (clpeak) | — | FP32 3.05 TFLOPS, 66 GB/s | Debian's Mesa 26.1.6; about 83 % of the theoretical 3.7 TFLOPS |
| Storage, sequential read / write | 2.7 / 1.8 GB/s | 4.4 / 1.9 GB/s | Android's /data is encrypted (inline crypto) |
| Storage, 4K random read QD1 / 4 jobs | 13.6k / 459k IOPS | 13.1k / 401k IOPS | with MCQ (patch 0119); see [Storage](#storage) |
| Video decode, 4K | — | H.264 319 fps, HEVC 531 fps | hardware decoder (iris); 40 Mbit/s test clips |
| NPU, ResNet50 INT8 / Llama 3.2 3B Q4_0 | — | 1.5 ms / 1732 tok/s prompt, 28 tok/s generation | Hexagon NPU with Qualcomm's runtimes; see [NPU](#npu) |

## Against published Android results

Linux on this tablet against results published for other Snapdragon 8 Elite Gen 5 devices (Android):

| Benchmark | Linux | Published (Android) |
|---|---|---|
| Geekbench 6 CPU single / multi | 3641 / 11175 | about 3655–3710 / 10758–11672 |
| Speedometer 3.1 (Chromium 150) | 22.5 | 18.1 (OnePlus 15), 23 (Xiaomi 17), 46 (Galaxy S26 Ultra) |
| JetStream 2.2 (Chromium 150) | 389.5 | about 281–295 (Chrome) |
| Geekbench 6 Vulkan | 26977 (the project's Mesa build), 18099 (Debian's Mesa 26.1.6) | about 27200–29700 |
| Geekbench 6 OpenCL | 23034 (the project's Mesa build), 9657 (Mesa main) | about 24000 |
| GravityMark 1.89 Vulkan, 1920×1080, 200k asteroids | 5482 (32.8 fps, Mesa 26.1.6) | no Adreno 840 entries; Adreno 830: 3530–4568 |

With Debian's Mesa 26.1.6, Geekbench 6 OpenCL fails one result check (Particle Physics) and scores 2593. Graphics
(GravityMark) is above the Adreno 830 phones. With the distribution's Mesa the loss is in GPU compute only; the
project's Mesa build closes it (see [GPU](#gpu)).

## CPU and memory

Two kernel changes closed most of the CPU gap:

- **Patch 0117** gives the scheduler the two core sizes, so a busy thread leaves the small cores (Geekbench 6
  single-core 2288 → 3590).
- **Patches 0120-0127** (Qualcomm's memlat series, still carried on Linux 7.4) start the memory-latency governor
  in the CPU control firmware. Without it DDR stays at a low clock and random memory access takes twice as long as
  on Android.

| Kernel | GB7 single | GB7 multi |
|---|---|---|
| without memlat | 3038 | 9951 |
| without memlat, GNOME stopped | 3016 | 9999 |
| with memlat | 3096 | 10121 |
| Android | 3142 | 10520 |

Per workload (Geekbench 7), single-core is about 97 % of Android. Multi-core is level except three long all-core
workloads: Asset Compression 83 %, Clang 89 %, Ray Tracer 91 %. There the clocks fall within seconds to 2.0–2.9 GHz
(small cores, 3.63 GHz maximum) and 2.7–3.1 GHz (large cores, 4.61 GHz) at about 100 °C, without the operating
system reporting throttling, so the limit comes from the firmware. Android's clocks there were not measured.

## GPU

The GPU clocks up to 1200 MHz (Android's limit too); clpeak gives FP32 3.05 TFLOPS and 66 GB/s (Debian's Mesa
26.1.6). OpenGL uses the distribution's Mesa (freedreno). For Vulkan and OpenCL compute the project provides its own
Mesa build (Turnip and rusticl for the Adreno 840) alongside the distribution's. In Open Device Helper, go to
**Updates → Graphics Drivers** (**Performance → Graphics Drivers** in 0.4.13). You can also run
`tb323fu-ctl mesa update` or install from the `mesa-*` releases. See
[Graphics drivers](helper.md#graphics-drivers-mesa); what the build changes in Mesa is shown patch by patch at
[mesa-a8xx](https://joonhoekim.github.io/mesa-a8xx/).

| Benchmark | Debian's Mesa 26.1.6 | the project's Mesa (2026.10.06.3) | Android |
|---|---|---|---|
| Geekbench 7 OpenCL | 7559 | 20167 | 19204 |
| Geekbench 6 OpenCL | 2593 (fails one result check) | 23034 | about 24000 (published, other devices) |
| Geekbench 6 Vulkan | 18099 | 26977 | about 27200–29700 (published, other devices) |

Default GPU clock settings (performance profile), no clock pinning. With Debian's Mesa, OpenCL scores 39 % of
Android in Geekbench 7; the cause is in Mesa's compute paths, not the kernel. The project's build gives the same
results as upstream Mesa on OpenCL-CTS and the Vulkan CTS (dEQP-VK) compute and synchronization groups.

## NPU

The Hexagon NPU (HTP v81) in the compute DSP runs on the mainline kernel as it is (FastRPC; no project patch) with
the open [fastrpc](https://github.com/quic/fastrpc) library, in an unsigned protection domain. The runtimes are
not part of the project: Qualcomm's QNN SDK (QAIRT) for neural networks and llama.cpp's Hexagon backend for language
models. Power and an Android comparison were not measured.

| Model (QNN, `qnn-net-run`) | Per inference, with the RPC | Accelerator time |
|---|---|---|
| MobileNetV2 FP16 | 1.35 ms | 1.06 ms |
| MobileNetV2 INT8 | 1.31 ms | 1.03 ms |
| ResNet50 FP16 | 2.19 ms | 1.85 ms |
| ResNet50 INT8 | 1.52 ms | 1.23 ms |

Average of 208 back-to-back runs; backend settings `vtcm_mb: 0` and graph optimization level 3 (INT8) or 2 (FP16).

| Language model, Q4_0 (llama.cpp, Hexagon backend) | Prompt (pp512) | Generation (tg64) |
|---|---|---|
| Llama 3.2 3B Instruct | 1732 tok/s | 28.4 tok/s |
| Qwen3 4B Instruct 2507 | 1408 tok/s | 24.0 tok/s |
| Qwen3 8B | 824 tok/s | 13.6 tok/s |

llama.cpp needs `GGML_HEXAGON_DMA64=0`.[^why-dma64]

## Storage

The October Linux results are medians of four runs on t42 (Linux 7.3-rc4). The tests used UFS 4.1,
`fio` with `io_uring`, an 8 GiB file and direct I/O for 20 seconds per test. Android used the same
engine and file size. Other Android options were not recorded. See [Running it yourself](#running-it-yourself).

| Test | Android | Linux |
|---|---|---|
| Sequential read, 1 MiB, QD32 | 2686 MB/s | 4421 MB/s |
| Sequential write, 1 MiB, QD32 | 1819 MB/s | 1906 MB/s (one run of four: 2481) |
| 4 KiB random read IOPS, QD1 / QD32 / 4 jobs × QD32 | 13.6k / 208k / 459k | 13.1k / 231k / 401k |
| 4 KiB random write IOPS, QD1 / QD32 / 4 jobs × QD32 | 25.9k / 50.8k / 48.2k | 28.4k / 38.6k / 48.9k |

Patch 0119 turns on the controller's multi-queue mode (MCQ). Without 0119 and the memlat patches, 4K random read
is 8.5k IOPS at QD1 and 178k with 4 jobs. Patch 0128 keeps the MCQ state over suspend.[^why-mcq-suspend]
The I/O engine matters at low queue depth. In the earlier tests, `libaio` was slower than `io_uring`
at QD1.

## Linux 7.4 on NixOS

We tested t73 first, then booted the t74 release candidate on the same NixOS 27.05 installation
in December 2026. Both boots used Open Device Helper 0.4.13 and the project's Mesa 2026.12.08.2.
The t73 kernel had the 0258 Wi-Fi fix loaded as a replacement module.

| Test | Linux 7.3 (t73) | Linux 7.4 (t74) |
|---|---:|---:|
| Memory copy, `C copy` | 26.35 GB/s | 26.69 GB/s |
| 64 MiB single random read, `MADV_NOHUGEPAGE` | 69.0 ns | 69.3 ns |
| 64 MiB single random read, `MADV_HUGEPAGE` | 68.3 ns | 68.4 ns |
| UFS sequential read, 1 MiB, QD32 | 4,271 MB/s | 4,282 MB/s |
| UFS random read, 4 KiB, QD1 | 10,783 IOPS | 10,843 IOPS |
| UFS random read, 4 KiB, 4 jobs × QD32 | 414,800 IOPS | 408,134 IOPS |
| GPU FP32 throughput | 3.64 TFLOPS | 3.64 TFLOPS |
| GPU global memory bandwidth | 71.0 GB/s | 71.0 GB/s |

The GPU medians matched at the precision shown. The largest difference between the UFS medians was
1.6% for the four-job test. The ranges overlapped on all three workloads. Sequential reads ranged from
4,237 to 4,288 MB/s on t73 and from 4,204 to 4,290 MB/s on t74.

**Memory.** We ran tinymembench 0.4.9 once per kernel, pinned to CPU 7.

**Storage.** fio 3.42 read the same 8 GiB file on ext4 using direct I/O and `io_uring`. Both boots exposed
nine UFS hardware queues and used `mq-deadline`. Each result is the median of three 20-second runs.
QD is the number of outstanding requests per job. The four-job figures are totals.

**GPU.** clpeak 3.1.0 used Rusticl on the Adreno 840. For each test we took the highest result across
the five vector widths in each run, then the median of three runs. Rusticl warned that it could not
detect Mesa's patched libclc. These tests measure throughput. They do not check compute correctness.
See the [reproduction commands](#kernel-comparison).

## Running it yourself

### Kernel comparison

Use the same system and driver for both kernels. Close other applications and check the settings after
each boot. When `FollowPowerProfiles` is off, Open Device Helper's `Profile` can differ from the system
power profile. Keep both profiles, CPU boost and the thermal profile the same across runs.

```sh
uname -r
powerprofilesctl get
tb323fu-ctl gpu
tb323fu-ctl thermal
```

For both December runs, `powerprofilesctl get` reported `balanced`. Both CPU clusters used `schedutil`.
The GPU used `simple_ondemand` with limits of 160–1200 MHz. On the TB323FU, CPU 7 is one of the two large cores.

```sh
taskset -c 7 tinymembench
```

Read the plain `C copy` line in MB/s. For latency, use the first value (single random read) on the
`67108864` row in each table. The two tables show the advice passed to `madvise`. They do not tell
you which pages the kernel actually allocated.

Choose a directory on UFS with at least 8 GiB free. Run this preparation step **once** and save the file
path for the second boot. The file must survive a reboot.

```sh
F=$(mktemp /var/tmp/tb323fu-fio.XXXXXXXX) || exit 1
printf 'Test file: %s\n' "$F"
fio --name=prep --filename="$F" --size=8G --rw=write --bs=1M --direct=1 --ioengine=io_uring --iodepth=32
```

Run this block on each kernel. Set `F` to the saved path after rebooting. Each round reads the same file
for 20 seconds per workload. The four jobs share the file and report a combined result.

```sh
(
    set -e
    test -f "$F" && test "$(stat -c %s "$F")" = 8589934592 || exit 1
    read_test() {
        fio --name=t --filename="$F" --readonly --size=8G --direct=1 --ioengine=io_uring \
            --runtime=20 --time_based --group_reporting --rw="$1" --bs="$2" --iodepth="$3" \
            --numjobs="$4" --output-format=json |
            jq -e '.jobs[0] | select(.error == 0) | {MB_s: (.read.bw_bytes / 1000000), IOPS: .read.iops}'
    }
    for round in 1 2 3; do
        printf 'Round %s\n' "$round"
        read_test read 1M 32 1
        read_test randread 4k 1 1
        read_test randread 4k 32 4
    done
)
```

To repeat the GPU tests, run the following command three times with the same OpenCL driver.

```sh
clpeak --opencl --single-precision-compute --global-memory-bandwidth
```

After both boots, remove the test file with `rm -- "$F"`.

### October benchmarks

The Geekbench preview builds need an Internet connection and upload every result to the Geekbench Browser.
Close other programs and keep the tablet on a charger with Bypass charging off.

```sh
./geekbench7 --cpu                                   # Geekbench 7 Linux AArch64 preview
sudo apt install ocl-icd-libopencl1 clinfo clpeak    # the OpenCL loader; the driver comes from the project's Mesa
tb323fu-mesa run ./geekbench7 --gpu OpenCL          # with the project's Mesa (or log in again after `tb323fu-ctl mesa on`)
tb323fu-mesa run clpeak
sudo apt install tinymembench fio jq
tinymembench                                         # copy bandwidth; latency in the 67108864 row
```

For the October storage matrix, add `read_test randread 4k 32 1` to each round. The write tests used the
same block sizes, queue depths and job counts with `write` and `randwrite` on the disposable file.

[^why-dma64]: With 64-bit DMA, llama.cpp maps the weights with a fastrpc flag that the open library did not have when this was measured.
[^why-mcq-suspend]: Without it, each resume ended in a controller error reset, the controller ran on without its per-queue interrupts (about 254k IOPS with 4 jobs) and now and then failed to resume.
