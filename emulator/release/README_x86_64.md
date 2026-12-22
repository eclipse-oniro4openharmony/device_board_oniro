# Oniro Emulator Image

This archive contains the QEMU image files required to run the Oniro emulator:
OpenHarmony 7.0 (emulator_x86_64), with the SceneBoard system UI and the Oniro
app set (Oniro App Store, FlorisBoard, Oniro camera, Super Bright Flashlight).

On an Apple Silicon Mac or another arm64 host, use the arm64 emulator
(`oniro_emulator_arm64.zip`) instead: it runs with the host's hypervisor, while
this one would run under emulation, several times slower.

## QEMU Installation

The emulator requires **QEMU** (`qemu-system-x86_64`) to be installed on your
system.

- Debian/Ubuntu: `sudo apt install qemu-system-x86 qemu-system-gui qemu-system-modules-opengl`
- macOS (Homebrew): `brew install qemu`
- Windows and others: [https://www.qemu.org/download/](https://www.qemu.org/download/)

On Linux the emulator uses KVM: `/dev/kvm` must exist and your user must be in
the `kvm` group.

## Running the Emulator

To start the emulator, use the appropriate script for your operating system:

- **Linux / macOS:**
  ```bash
  ./run.sh                 # window (GTK; Cocoa on macOS)
  ./run.sh --headless      # VNC on localhost:5900, serial on telnet :4444
  ./run.sh --help          # memory, CPUs, resolution, ports, display, audio
  ```

- **Windows** (needs Git Bash or MSYS2):
  ```powershell
  .\run.bat
  ```

> **Note for Windows Users:**
> The emulator requires **Hyper-V** to be enabled on your system.

### Enabling Hyper-V on Windows

1. Open **Start Menu** and search for “Turn Windows features on or off”.
2. In the Windows Features dialog, check the boxes for:
   - **Hyper-V**
   - **Hyper-V Management Tools**
   - **Hyper-V Platform**
3. Click **OK** and wait for the changes to apply.

Restart your system after running the above command.

The first boot takes about a minute while the system installs its apps.

## Using the Emulator

- **Input:** the mouse works as a finger. A click is a tap and dragging is a
  swipe: drag up from the bottom of the lock screen to unlock, from the bottom
  edge to go home, from the top to open the notification panel. A right click
  is Back. The keyboard types as usual.
- **Phone window:** `./run.sh --display device` draws a phone around the screen,
  with side keys and a toolbar: back, home, power, volume, rotate, screenshot
  (saved in Pictures) and size. Rotating turns the window and the emulator's
  accelerometer; apps that support it, such as Photos, switch to landscape.
  Drag the phone's edge to move the window; closing it stops the emulator. It
  shows at most about 30 frames per second, less than the plain window. Linux
  (x86_64) and Windows only for now.
- **Power button:** Machine > Power Down in the window menu turns the screen
  off and on again. The screen also turns off after 10 minutes idle; a click
  wakes it.
- **Graphics:** the emulator renders with your computer's OpenGL, normally on
  the GPU, when QEMU supports it, and in software otherwise. The launcher prints
  which one it picked ("Rendering"). If the window stays black, start it with
  `./run.sh --gpu off` (`.\run.bat --gpu off` on
  Windows). Homebrew's QEMU on macOS has no support for
  it and renders in software.
- **Audio:** the emulator plays through your speakers and records from your
  default microphone. `run.sh` picks the host backend (CoreAudio on macOS,
  DirectSound on Windows, the PulseAudio or PipeWire server on a Linux
  desktop); choose another with `--audio`, e.g. `--audio pipewire` or
  `--audio none`.
- **Sensors:** the virtual accelerometer, gyroscope, magnetic field, ambient
  light, barometer, proximity, humidity and temperature sensors read their
  values from system parameters:
  ```bash
  hdc shell param set emulator.sensor.accelerometer "0 9.81 0"   # held upright
  ```
- **Location:** a simulated GNSS receiver reports `emulator.gnss.location`
  once location is on (Control Center > Location). It starts in London:
  ```bash
  hdc shell param set emulator.gnss.location "48.8584 2.2945 35"   # lat lon [alt]
  ```
- **Cellular:** a simulated LTE modem with a SIM on the "Oniro" network gives
  signal bars, outgoing calls (no audio) and SMS both ways:
  ```bash
  hdc shell param set emulator.modem.signal 2                    # 0-4 bars
  hdc shell param set emulator.modem.sms "+447700900123 Hello"   # incoming SMS
  hdc shell param set emulator.modem.call +447700900123          # incoming call
  hdc shell param set emulator.modem.call hangup
  ```
- **Camera:** the Camera app previews and photographs a test pattern with a
  live timestamp (the Linux `vivid` driver).
- **Web:** ArkWeb (Chromium 144) runs on x86_64, so in-app WebViews (the
  ArkUI `Web` component) render pages. The Browser app is in the image but not
  installed; install it with
  `hdc shell bm install -p /system/app/com.ohos.browser/`.
- **Unverified apps:** HAPs whose signature cannot be verified (unsigned,
  signed with an untrusted certificate, or modified after signing) install
  without asking, e.g. `hdc install entry-default-unsigned.hap`. To be asked
  each time instead, run
  `hdc shell param set persist.bms.unverified_hap.policy prompt`; `deny`
  refuses them, as a stock OpenHarmony image does. Apps built with the
  HarmonyOS SDK install too, but those that need Huawei Mobile Services do
  not run.
- **WiFi:** `./run.sh --wifi` gives the guest WiFi instead of ethernet:
  Settings > WLAN lists the open network "VirtWifi". Ethernet then only
  carries hdc.
- **Shared folder, /data size, several emulators:**
  ```bash
  ./run.sh --shared-dir ~/shared     # host folder at /mnt/host in the guest
  ./run.sh --userdata-size 16G       # grow /data (never shrinks)
  ./run.sh --instance 1              # a second emulator, hdc 127.0.0.1:55556
  ```
  An instance keeps its `/data` in `instances/N` next to the images; delete
  that directory to reset it. The shared folder needs a QEMU with 9p support
  (Linux, macOS).

## Connecting to the Emulator with HDC

Once the emulator is running, you can connect to it using **HDC**:

```bash
hdc tconn 127.0.0.1:55555
```

> **Note:**
> `hdc` is included in the OpenHarmony SDK toolchain.

To start again from a clean state, restore `userdata.img` from this archive.

## Rebuilding the Images

To reproduce or modify the emulator images, follow the build instructions provided in the [Oniro Board Support Packages repository](https://github.com/eclipse-oniro4openharmony/device_board_oniro).

## License

This project is licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).
You may obtain a copy of the License at:

```
http://www.apache.org/licenses/LICENSE-2.0
```

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and limitations under the License.
